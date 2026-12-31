import Foundation

/// Stawka podatku z pozycji dokumentu.
///
/// Obejmuje pełny słownik `TStawkaPodatku` z FA(3) oraz wartości, które mogą
/// wystąpić w danych spoza tego słownika: zryczałtowany zwrot 6,5% (FA_RR),
/// ogólne „np” z FA(2) i stawkę nierozpoznaną. Modele SwiftData i kopie
/// zapasowe przechowują tekst — odczytuj go WYŁĄCZNIE przez `recognized(_:)`
/// albo `init(stored:)`, nigdy przez `init(rawValue:)`: dawna wartość „0”
/// nie ma własnego przypadku i oznacza krajowe 0% („0 KR”).
public enum VATRate: String, CaseIterable, Identifiable, Sendable {
    case standard = "23"
    /// Stawka podstawowa sprzed 2011 r.
    case standardHistorical = "22"
    case reducedFirst = "8"
    /// 7% — zryczałtowany zwrot podatku (FA_RR) oraz historyczna stawka
    /// obniżona pierwsza na zwykłej fakturze.
    case rr = "7"
    case reducedSecond = "5"
    /// Ryczałt dla taksówek osobowych (art. 114 ustawy o VAT).
    case taxiFlatRate = "4"
    case taxiFlatRateStatutory = "3"
    /// Historyczny zryczałtowany zwrot podatku — wyłącznie FA_RR.
    case rrHistorical = "6.5"
    /// Krajowa sprzedaż ze stawką 0% (bez WDT i eksportu).
    case zero = "0 KR"
    /// 0% — wewnątrzwspólnotowa dostawa towarów.
    case zeroIntraCommunity = "0 WDT"
    /// 0% — eksport towarów.
    case zeroExport = "0 EX"
    case exempt = "zw"
    /// Krajowe odwrotne obciążenie.
    case reverseCharge = "oo"
    /// Dostawy i usługi poza terytorium kraju, z wyłączeniem art. 100 ust. 1
    /// pkt 4 ustawy oraz OSS.
    case outsideCountry = "np I"
    /// Usługi z art. 100 ust. 1 pkt 4 ustawy (nabywca z innego państwa UE).
    case outsideCountryEUService = "np II"
    /// Ogólne „np” z FA(2) — nie wiadomo, czy chodzi o „np I”, czy „np II”.
    case outsideCountryUnspecified = "np"
    /// Brak stawki albo tekst spoza słownika. Nigdy nie zastępujemy go po
    /// cichu stawką podstawową — użytkownik musi wskazać właściwą.
    case unrecognized = ""

    public var id: String { rawValue }

    // MARK: Odczyt zapisanych wartości

    /// Rozpoznaje stawkę zapisaną w bazie, kopii zapasowej, imporcie lub XML.
    /// Zwraca `nil` dla pustego tekstu i wartości spoza słownika.
    public static func recognized(_ text: String) -> VATRate? {
        let compact = text.lowercased()
            .filter { !$0.isWhitespace && $0 != "%" }
            .replacingOccurrences(of: ",", with: ".")
        guard !compact.isEmpty else { return nil }

        if compact.contains(where: \.isLetter) {
            switch compact.replacingOccurrences(of: ".", with: "") {
            case "0kr": return .zero
            case "0wdt": return .zeroIntraCommunity
            case "0ex": return .zeroExport
            case "zw": return .exempt
            case "oo": return .reverseCharge
            case "npi": return .outsideCountry
            case "npii": return .outsideCountryEUService
            case "np": return .outsideCountryUnspecified
            default: return nil
            }
        }
        switch Double(compact) {
        case 23: return .standard
        case 22: return .standardHistorical
        case 8: return .reducedFirst
        case 7: return .rr
        case 6.5: return .rrHistorical
        case 5: return .reducedSecond
        case 4: return .taxiFlatRate
        case 3: return .taxiFlatRateStatutory
        // Rekordy sprzed słownika FA(3) i dokumenty FA(2).
        case 0: return .zero
        default: return nil
        }
    }

    /// Stawka z zapisanego tekstu; nieznana wartość daje `.unrecognized`.
    public init(stored text: String) {
        self = Self.recognized(text) ?? .unrecognized
    }

    // MARK: Prezentacja i wyliczenia

    public var displayName: String {
        switch self {
        case .standard, .standardHistorical, .reducedFirst, .rr, .reducedSecond,
             .taxiFlatRate, .taxiFlatRateStatutory, .rrHistorical:
            return "\(rawValue)%"
        case .zero: return "0%"
        case .zeroIntraCommunity: return "0% WDT"
        case .zeroExport: return "0% eksport"
        case .exempt: return "zw."
        case .reverseCharge, .outsideCountry, .outsideCountryEUService,
             .outsideCountryUnspecified:
            return rawValue
        case .unrecognized: return "(wybierz)"
        }
    }

    /// Etykieta zapisanej stawki — nierozpoznany tekst pokazujemy bez zmian.
    public static func displayName(stored text: String) -> String {
        recognized(text)?.displayName ?? text
    }

    /// Mnożnik do wyliczenia kwoty VAT.
    public var multiplier: Double {
        switch self {
        case .standard: return 0.23
        case .standardHistorical: return 0.22
        case .reducedFirst: return 0.08
        case .rr: return 0.07
        case .rrHistorical: return 0.065
        case .reducedSecond: return 0.05
        case .taxiFlatRate: return 0.04
        case .taxiFlatRateStatutory: return 0.03
        case .zero, .zeroIntraCommunity, .zeroExport, .exempt, .reverseCharge,
             .outsideCountry, .outsideCountryEUService, .outsideCountryUnspecified,
             .unrecognized:
            return 0
        }
    }

    // MARK: Słowniki struktur

    /// Kod w polu P_12 FA(3) (`TStawkaPodatku`); `nil`, gdy stawki nie da się
    /// zapisać w tej strukturze.
    public var fa3Code: String? {
        switch self {
        case .rrHistorical, .outsideCountryUnspecified, .unrecognized: return nil
        default: return rawValue
        }
    }

    /// Kod w polu P_12 JPK_FA(4) — uboższy słownik niż w FA(3): jedno „0”
    /// i jedno „np”.
    public var jpkFACode: String? {
        switch self {
        case .zero, .zeroIntraCommunity, .zeroExport: return "0"
        case .outsideCountry, .outsideCountryEUService, .outsideCountryUnspecified: return "np"
        case .rrHistorical, .unrecognized: return nil
        default: return rawValue
        }
    }

    /// Stawki zryczałtowanego zwrotu podatku dopuszczone w FA_RR(1).
    public var isFlatRateRefund: Bool { self == .rr || self == .rrHistorical }

    /// Stawka, przy której podatek rozlicza nabywca — faktura musi zawierać
    /// wyrazy „odwrotne obciążenie” (art. 106e ust. 1 pkt 18, P_18 = 1).
    /// Dla „np II” wynika to wprost z definicji w art. 100 ust. 1 pkt 4:
    /// zobowiązanym do zapłaty podatku jest usługobiorca.
    public var requiresReverseChargeNote: Bool {
        self == .reverseCharge || self == .outsideCountryEUService
    }

    // MARK: Wybór w formularzach

    /// Stawki proponowane na nowych fakturach. Aplikacja wystawia dokumenty
    /// dla nabywców z polskim NIP, więc 0% oznacza tu wyłącznie sprzedaż krajową.
    public static let issuable: [VATRate] = [
        .standard, .reducedFirst, .reducedSecond, .zero, .exempt,
    ]

    public static let flatRateRefunds: [VATRate] = [.rr, .rrHistorical]

    /// Lista do selektora stawki. Kody spoza oferty (WDT, eksport, oo, np,
    /// stawki historyczne) pojawiają się tylko wtedy, gdy dokument już je ma —
    /// inaczej edycja lub korekta musiałaby zmienić stawkę.
    /// - Parameters:
    ///   - base: stawki dostępne zawsze,
    ///   - documentRates: stawki z dokumentu, który użytkownik edytuje/koryguje,
    ///   - current: bieżący wybór (zawsze obecny na liście).
    public static func choices(
        base: [VATRate] = issuable,
        documentRates: Set<VATRate> = [],
        current: VATRate
    ) -> [VATRate] {
        var extras = documentRates.union([current])
        if extras.contains(.outsideCountryUnspecified) {
            // „np” z FA(2) trzeba w FA(3) doprecyzować.
            extras.formUnion([.outsideCountry, .outsideCountryEUService])
        }
        return base + allCases.filter { extras.contains($0) && !base.contains($0) }
    }
}

// MARK: - Podstawa zwolnienia z podatku

/// Podstawa zwolnienia z VAT (art. 106e ust. 1 pkt 19 ustawy o VAT) —
/// dokładnie jedno z pól P_19A, P_19B albo P_19C.
public struct VATExemptionBasis: Codable, Equatable, Sendable {

    /// Rodzaj wskazanej podstawy; wartość surowa to sufiks pola P_19x.
    public enum Kind: String, Codable, CaseIterable, Identifiable, Sendable {
        case act = "A"
        case directive = "B"
        case other = "C"

        public var id: String { rawValue }

        public var displayName: String {
            switch self {
            case .act: return "Przepis ustawy lub aktu wykonawczego"
            case .directive: return "Przepis dyrektywy 2006/112/WE"
            case .other: return "Inna podstawa prawna"
            }
        }

        /// Przykładowa treść do podpowiedzi w polu (nigdy nie jest wpisywana).
        public var example: String {
            switch self {
            case .act: return "np. art. 113 ust. 1 i 9 albo art. 43 ust. 1 pkt … ustawy o VAT"
            case .directive: return "np. art. 132 ust. 1 lit. … dyrektywy 2006/112/WE"
            case .other: return "np. nazwa aktu i przepis przyznający zwolnienie"
            }
        }

        /// Nazwa pola — wspólna dla FA(3) i JPK_FA(4).
        public var elementName: String { "P_19\(rawValue)" }
    }

    /// Limit długości z XSD (TZnakowy / TZnakowyJPK).
    public static let maxLength = 256

    public var kind: Kind
    public var text: String

    public init(kind: Kind = .act, text: String) {
        self.kind = kind
        self.text = text
    }

    /// Podstawa z zapisanych pól; `nil`, gdy treść jest pusta albo rodzaj
    /// nieznany (nie zgadujemy).
    public init?(kindRaw: String, text: String) {
        guard let kind = Kind(rawValue: kindRaw) else { return nil }
        let basis = VATExemptionBasis(kind: kind, text: text)
        guard !basis.normalizedText.isEmpty else { return nil }
        self = basis
    }

    /// Treść bez otaczających i powtórzonych białych znaków (typ `xsd:token`).
    public var normalizedText: String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Podstawa gotowa do zapisu; `nil`, gdy treść jest pusta.
    public var normalized: VATExemptionBasis? {
        let value = normalizedText
        return value.isEmpty ? nil : VATExemptionBasis(kind: kind, text: value)
    }
}
