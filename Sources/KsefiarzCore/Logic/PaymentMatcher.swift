import Foundation

/// Propozycja dopasowania operacji bankowej do faktury — do zatwierdzenia
/// przez użytkownika (aplikacja sama niczego nie księguje).
public struct PaymentMatchProposal: Identifiable, Sendable {
    public enum Confidence: Int, Comparable, Sendable {
        /// Pełny numer KSeF jednoznacznie wskazuje dokument.
        case ksefNumber = 3
        /// Numer faktury odnaleziony w tytule przelewu.
        case invoiceNumber = 2
        /// Kwota operacji równa saldu dokładnie jednej faktury.
        case uniqueAmount = 1
        /// Brak dopasowania.
        case none = 0

        public static func < (lhs: Confidence, rhs: Confidence) -> Bool {
            lhs.rawValue < rhs.rawValue
        }

        public var isPreselected: Bool { self >= .invoiceNumber }

        public var displayName: String {
            switch self {
            case .ksefNumber: return "numer KSeF w tytule"
            case .invoiceNumber: return "numer faktury w tytule"
            case .uniqueAmount: return "zgodna kwota salda"
            case .none: return "brak dopasowania"
            }
        }
    }

    public let id = UUID()
    public let transaction: BankTransaction
    /// Identyfikator dopasowanej faktury (nil = operacja bez dopasowania).
    public let invoiceID: UUID?
    public let confidence: Confidence
}

/// Dopasowywanie operacji z wyciągu do nieopłaconych faktur.
/// Wpływy (kwoty dodatnie) są zestawiane z fakturami sprzedażowymi,
/// wypływy — z zakupowymi. Porównania kwot dotyczą salda pozostałego
/// do zapłaty, więc płatności częściowe zawężają kolejne dopasowania.
@MainActor
public enum PaymentMatcher {

    /// Normalizacja do porównań „numer w tytule”: tylko litery i cyfry,
    /// wielkość liter bez znaczenia (FV/2026/06/001 ≡ „fv 2026 06 001”).
    static func normalized(_ text: String) -> String {
        String(text.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
            .lowercased()
    }

    /// Odczytujemy także identyfikatory nieznane lokalnie. NIP i data
    /// wewnątrz numeru KSeF mogą zawierać np. cały numer własny „1/2027”.
    private static func references(in transaction: BankTransaction) -> (
        numbers: Set<String>, hasCollectiveID: Bool, otherText: [String]
    ) {
        var numbers = Set<String>()
        var hasCollectiveID = false
        var otherText: [String] = []

        func removingReferences(from text: String, matching pattern: Regex<(Substring, Substring)>) -> String {
            guard text.utf8.count >= 32 else { return text }
            return text.replacing(pattern) { match in
                if match.1.hasPrefix("IZ") {
                    hasCollectiveID = true
                } else {
                    numbers.insert(normalized(String(match.0)))
                }
                // Nie sklejaj fragmentów po obu stronach usuniętego numeru.
                return "\n"
            }
        }

        // Najpierw pełny zapis. Inaczej sąsiadujący NRB wraz z początkiem
        // NIP mógłby zostać uznany za osobny identyfikator bez myślników.
        // Gdy bank zastąpił część lub wszystkie myślniki spacjami, dodatkowo
        // sprawdzamy zapis daty, by nie brać dowolnych 32 cyfr za numer KSeF.
        let compactPattern = #/[0-9]{10}(IZ[0-9]{6}|[2-9][0-9]{3}(?:0[1-9]|1[0-2])(?:0[1-9]|[12][0-9]|3[01]))[0-9A-F]{14}/#
        for field in [transaction.title, transaction.counterparty] {
            let compact = field.filter { !$0.isWhitespace && $0 != "|" }.uppercased()
            let rest = removingReferences(from: compact, matching: KSeFPaymentReference.identifierPattern)
            let remainder = removingReferences(from: rest.filter { $0 != "-" }, matching: compactPattern)
            otherText += remainder.split(separator: "\n").map { normalized(String($0)) }
        }
        return (numbers, hasCollectiveID, otherText)
    }

    /// Buduje propozycje dopasowań dla wszystkich operacji wyciągu.
    public static func proposals(
        transactions: [BankTransaction],
        invoices: [Invoice]
    ) -> [PaymentMatchProposal] {
        // Kandydaci: faktury z niedomkniętym saldem, bez ukrytych.
        let candidates = invoices.filter { !$0.isPaid && !$0.isArchivedOrHidden && $0.outstandingAmount > PaymentLedger.tolerance }
        let sales = candidates.filter { $0.kind == .sales }
        let purchases = candidates.filter { $0.kind == .purchase }

        return transactions.map { transaction in
            let pool = transaction.amount >= 0 ? sales : purchases
            return proposal(for: transaction, in: pool)
        }
    }

    /// Dopasowanie pojedynczej operacji w podanej puli faktur.
    static func proposal(
        for transaction: BankTransaction,
        in pool: [Invoice]
    ) -> PaymentMatchProposal {
        let refs = references(in: transaction)
        let amount = abs(transaction.amount)
        let unmatched = PaymentMatchProposal(transaction: transaction, invoiceID: nil, confidence: .none)

        // Jednej operacji zbiorczej nie przypisujemy do pojedynczej faktury,
        // nawet jeśli jej saldo albo numer własny pasuje do opisu.
        guard !refs.hasCollectiveID, refs.numbers.count <= 1 else { return unmatched }

        // 1. Numer KSeF ma pierwszeństwo również przy zapłacie częściowej.
        let fallback: [Invoice]
        if let number = refs.numbers.first {
            let hits = pool.filter { $0.ksefId.map(normalized) == number }
            guard hits.count <= 1 else { return unmatched }
            if let hit = hits.first {
                return PaymentMatchProposal(
                    transaction: transaction, invoiceID: hit.id, confidence: .ksefNumber
                )
            }
            // Wyklucz dokumenty z innym, znanym numerem KSeF.
            fallback = pool.filter { KSeFPaymentReference.number($0.ksefId) == nil }
        } else {
            fallback = pool
        }

        // 2. Numer własny poza identyfikatorami (najdłuższe numery najpierw —
        // „FV/2026/06/0012” nie może dopasować się do „FV/2026/06/001”).
        let byNumber = fallback
            .map { (invoice: $0, number: normalized($0.invoiceNumber)) }
            .filter { candidate in
                !candidate.number.isEmpty && refs.otherText.contains { $0.contains(candidate.number) }
            }
            .sorted { $0.number.count > $1.number.count }
        if let hit = byNumber.first {
            // Przy kilku trafieniach preferujemy zgodność kwoty z saldem.
            let best = byNumber.first {
                abs($0.invoice.outstandingAmount - amount) < PaymentLedger.tolerance
            } ?? hit
            return PaymentMatchProposal(
                transaction: transaction,
                invoiceID: best.invoice.id,
                confidence: .invoiceNumber
            )
        }

        // 3. Kwota równa saldu dokładnie jednej faktury.
        let byAmount = fallback.filter {
            abs($0.outstandingAmount - amount) < PaymentLedger.tolerance
        }
        if byAmount.count == 1, let match = byAmount.first {
            return PaymentMatchProposal(
                transaction: transaction,
                invoiceID: match.id,
                confidence: .uniqueAmount
            )
        }

        return unmatched
    }

    /// Księguje zatwierdzone propozycje. Zwraca liczbę zapisanych wpłat.
    @discardableResult
    public static func apply(
        _ proposals: [PaymentMatchProposal],
        invoices: [Invoice]
    ) -> Int {
        var applied = 0
        for proposal in proposals {
            guard let invoiceID = proposal.invoiceID,
                  let invoice = invoices.first(where: { $0.id == invoiceID }) else { continue }
            let note = [proposal.transaction.title, proposal.transaction.counterparty]
                .filter { !$0.isEmpty }
                .joined(separator: " — ")
            guard PaymentLedger.register(
                amount: abs(proposal.transaction.amount),
                date: proposal.transaction.date,
                note: note,
                source: .bankImport,
                on: invoice
            ) != nil else { continue }
            applied += 1
        }
        return applied
    }
}
