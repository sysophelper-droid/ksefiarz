import Foundation

/// Rodzaj dokumentu windykacyjnego. Kolejność przypadków odpowiada
/// ścieżce eskalacji: przypomnienie → wezwanie → nota → dane do EPU.
public enum PaymentDemandKind: String, CaseIterable, Identifiable, Sendable {
    /// Miękkie przypomnienie o płatności: same salda, bez odsetek
    /// i bez zapowiedzi drogi sądowej.
    case reminder = "przypomnienie"
    /// Wezwanie do zapłaty: kwoty główne (salda) + odsetki do dnia wezwania.
    case demand = "wezwanie"
    /// Nota odsetkowa: same odsetki naliczone od zaległych faktur.
    case interestNote = "nota"
    /// Dane do pozwu EPU (e-sąd) — nie jest pismem do dłużnika, lecz
    /// kompletem danych do formularza na e-sad.gov.pl (bez PDF).
    case epu = "epu"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .reminder: return "Przypomnienie o płatności"
        case .demand: return "Wezwanie do zapłaty"
        case .interestNote: return "Nota odsetkowa"
        case .epu: return "Dane do pozwu EPU (e-sąd)"
        }
    }

    /// Czy dokument nalicza odsetki (przypomnienie ich nie zawiera; dane
    /// EPU wskazują odsetki opisowo — „do dnia zapłaty” — bez kwoty).
    public var includesInterest: Bool {
        switch self {
        case .demand, .interestNote: return true
        case .reminder, .epu: return false
        }
    }

    /// Działanie windykacyjne odnotowywane na fakturach po utworzeniu
    /// dokumentu tego rodzaju.
    public var collectionAction: DebtCollectionAction {
        switch self {
        case .reminder: return .reminder
        case .demand: return .demand
        case .interestNote: return .interestNote
        case .epu: return .epu
        }
    }
}

/// Pozycja wezwania/noty — jedna zaległa faktura z naliczonymi odsetkami.
public struct PaymentDemandItem: Equatable, Sendable {
    public let invoiceNumber: String
    public let issueDate: Date
    public let dueDate: Date
    /// Saldo pozostałe do zapłaty (w walucie faktury).
    public let outstanding: Double
    /// Dni opóźnienia (od dnia po terminie do dnia dokumentu).
    public let daysOverdue: Int
    /// Odsetki naliczone od salda (w walucie faktury).
    public let interest: Double
    public let currency: String
    /// Odcinki opóźnienia z zastosowanymi stopami — podstawa kwoty
    /// `interest`; puste, gdy dokument nie nalicza odsetek.
    public var interestPeriods: [InterestPeriod] = []
}

/// Naliczanie odsetek za opóźnienie i budowa pozycji wezwania do zapłaty.
/// Domyślnie odsetki ustawowe za opóźnienie w transakcjach handlowych,
/// osobno za każde półrocze (`StatutoryInterestRates`); użytkownik może
/// zamiast nich wymusić jedną własną stopę, np. umowną.
public enum PaymentDemandEngine {

    /// Odcinki opóźnienia od dnia po terminie płatności do `asOf` włącznie.
    /// Suma ich dni zawsze równa się `daysOverdue` — dni spoza tabeli stawek
    /// dostają najbliższą znaną stopę i jawne oznaczenie w `basis`.
    public static func interestPeriods(
        from dueDate: Date,
        to asOf: Date,
        mode: InterestRateMode,
        table: [StatutoryInterestRate] = StatutoryInterestRates.table
    ) -> [InterestPeriod] {
        guard daysOverdue(dueDate: dueDate, asOf: asOf) > 0 else { return [] }
        // Półrocza są gregoriańskie niezależnie od kalendarza systemu.
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = Calendar.current.timeZone
        let last = calendar.startOfDay(for: asOf)

        func day(after date: Date, by days: Int = 1) -> Date {
            calendar.startOfDay(for: calendar.date(byAdding: .day, value: days, to: date) ?? date)
        }
        func firstDay(year: Int, half: Int) -> Date {
            calendar.date(from: DateComponents(year: year, month: half == 1 ? 1 : 7, day: 1)) ?? .distantFuture
        }
        func period(
            _ start: Date, _ end: Date, _ percent: Double, _ source: String?, _ basis: InterestPeriod.Basis
        ) -> InterestPeriod {
            let days = (calendar.dateComponents([.day], from: start, to: end).day ?? 0) + 1
            return InterestPeriod(
                start: start, end: end, days: days,
                ratePercent: percent, source: source, basis: basis
            )
        }

        var cursor = day(after: calendar.startOfDay(for: dueDate))
        let debtor: CommercialDebtorKind
        switch mode {
        case .manual(let percent):
            return [period(cursor, last, percent, nil, .manual)]
        case .statutory(let kind):
            debtor = kind
        }

        var periods: [InterestPeriod] = []
        for row in table where cursor <= last {
            let rowStart = firstDay(year: row.year, half: row.half)
            let rowEnd = day(
                after: row.half == 1
                    ? firstDay(year: row.year, half: 2)
                    : firstDay(year: row.year + 1, half: 1),
                by: -1
            )
            if cursor < rowStart {
                let end = min(last, day(after: rowStart, by: -1))
                periods.append(period(
                    cursor, end, row.percent(for: debtor), row.source, .beforeFirstAnnouncement
                ))
                cursor = day(after: end)
            }
            if cursor <= rowEnd, cursor <= last {
                let end = min(last, rowEnd)
                periods.append(period(cursor, end, row.percent(for: debtor), row.source, .announced))
                cursor = day(after: end)
            }
        }
        if cursor <= last, let newest = table.last {
            periods.append(period(
                cursor, last, newest.percent(for: debtor), newest.source, .afterLastAnnouncement
            ))
        }
        return periods
    }

    /// Odsetki proste: saldo × Σ(stopa% × dni) / 365, zaokrąglone do groszy
    /// RAZ, na końcu pozycji — zaokrąglanie każdego półrocza osobno
    /// dokładałoby do pół grosza błędu na odcinek. Rok liczy 365 dni także
    /// w roku przestępnym (29 lutego jest zwykłym dniem opóźnienia).
    public static func interest(amount: Double, periods: [InterestPeriod]) -> Double {
        // Decimal: przy sumie kilku stóp błąd binarny Double potrafi
        // przesunąć dokładne pół grosza na złą stronę. Saldo najpierw do
        // groszy — liczymy od kwoty, którą widać na dokumencie.
        let percentDays = periods.reduce(Decimal(0)) { sum, period in
            sum + exactDecimal(period.ratePercent) * Decimal(period.days)
        }
        let balance = roundedToCents(exactDecimal(amount))
        guard balance > 0, percentDays > 0 else { return 0 }
        let value = roundedToCents(balance * percentDays / Decimal(36_500))
        // Przez całkowite grosze: `doubleValue` ułamka dziesiętnego gubi
        // ostatni bit (298,22 → 298,21999999999997).
        return NSDecimalNumber(decimal: value * 100).doubleValue / 100
    }

    private static func roundedToCents(_ value: Decimal) -> Decimal {
        var source = value
        var result = Decimal()
        NSDecimalRound(&result, &source, 2, .plain)
        return result
    }

    /// Odsetki od kwoty za okres od dnia po terminie do `asOf`.
    public static func interest(
        amount: Double,
        from dueDate: Date,
        to asOf: Date,
        mode: InterestRateMode
    ) -> Double {
        interest(amount: amount, periods: interestPeriods(from: dueDate, to: asOf, mode: mode))
    }

    /// Liczba w zapisie dziesiętnym, jaki widzi użytkownik (13.1 → 13,1).
    private static func exactDecimal(_ value: Double) -> Decimal {
        Decimal(string: "\(value)", locale: Locale(identifier: "en_US_POSIX")) ?? Decimal(value)
    }

    /// Stopy zastosowane w pozycjach dokumentu, bez powtórzeń: odcinki
    /// z tego samego obwieszczenia scalone do wspólnego zakresu dat.
    public static func appliedRates(in items: [PaymentDemandItem]) -> [InterestPeriod] {
        var merged: [InterestPeriod] = []
        for period in items.flatMap(\.interestPeriods) {
            guard let index = merged.firstIndex(where: {
                $0.source == period.source && $0.basis == period.basis
                    && $0.ratePercent == period.ratePercent
            }) else {
                merged.append(period)
                continue
            }
            // Dłuższy odcinek zawiera krótszy: wszystkie kończą się na granicy
            // półrocza albo w dniu dokumentu, różni je tylko początek.
            if period.days > merged[index].days { merged[index] = period }
        }
        return merged.sorted { $0.start < $1.start }
    }

    /// Ostrzeżenia dla użytkownika o stopach, które mogą nie być właściwe.
    /// - Parameter buyerTaxID: identyfikator dłużnika; pusty może oznaczać
    ///   konsumenta, którego stawki transakcji handlowych nie dotyczą.
    public static func interestWarnings(
        mode: InterestRateMode,
        items: [PaymentDemandItem],
        buyerTaxID: String
    ) -> [String] {
        if case .manual(let percent) = mode {
            return percent > 0 ? [] : [
                "Stopa własna wynosi \(percentText(percent)) — odsetki nie zostaną naliczone."
            ]
        }
        let consumerWarning = buyerTaxID.contains(where: \.isNumber) ? [] : [
            "Dłużnik nie ma NIP. Jeżeli to konsument, stawki transakcji handlowych są za wysokie — "
                + "należą się odsetki z art. 481 Kodeksu cywilnego. Wybierz „Własna” i wpisz właściwą stopę."
        ]
        return consumerWarning + appliedRates(in: items).compactMap { period in
            let range = "\(dateText(period.start))–\(dateText(period.end))"
            let rate = "\(percentText(period.ratePercent)) (\(period.source ?? ""))"
            switch period.basis {
            case .afterLastAnnouncement:
                return "Aplikacja nie zna stopy ogłoszonej na okres \(range) — przyjęto ostatnią "
                    + "znaną: \(rate). Przed wysłaniem dokumentu sprawdź nowe obwieszczenie "
                    + "w Monitorze Polskim."
            case .beforeFirstAnnouncement:
                return "Tabela stawek nie obejmuje okresu \(range) — przyjęto najstarszą znaną: "
                    + "\(rate). Sprawdź stawki dla tego okresu i przedawnienie roszczenia."
            case .announced, .manual:
                return nil
            }
        }
    }

    /// Stopa do wyświetlenia, np. „13,75%”.
    public static func percentText(_ percent: Double) -> String {
        percent.formatted(
            .number.precision(.fractionLength(0...6)).locale(Locale(identifier: "pl_PL"))
        ) + "%"
    }

    /// Data w zapisie liczbowym, np. „01.07.2026”.
    public static func dateText(_ date: Date) -> String {
        dateFormatter.string(from: date)
    }

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "dd.MM.yyyy"
        formatter.locale = Locale(identifier: "pl_PL")
        return formatter
    }()

    /// Liczba dni opóźnienia — od dnia następującego po terminie płatności
    /// do wskazanego dnia (pełne dni kalendarzowe).
    public static func daysOverdue(dueDate: Date, asOf: Date) -> Int {
        let calendar = Calendar.current
        let from = calendar.startOfDay(for: dueDate)
        let to = calendar.startOfDay(for: asOf)
        return max(0, calendar.dateComponents([.day], from: from, to: to).day ?? 0)
    }

    /// Pozycje dokumentu dla wskazanych faktur: tylko zaległe (po terminie),
    /// nieopłacone i widoczne; saldo uwzględnia wpłaty częściowe.
    /// `interestMode` nil = dokument bez odsetek (przypomnienie, dane EPU).
    public static func items(
        for invoices: [Invoice],
        interestMode: InterestRateMode?,
        asOf: Date = .now
    ) -> [PaymentDemandItem] {
        invoices.compactMap { invoice in
            guard !invoice.isArchivedOrHidden, !invoice.isPaid,
                  let due = invoice.paymentDueDate, due < asOf,
                  invoice.outstandingAmount > 0 else { return nil }
            let periods = interestMode.map {
                interestPeriods(from: due, to: asOf, mode: $0)
            } ?? []
            return PaymentDemandItem(
                invoiceNumber: invoice.invoiceNumber,
                issueDate: invoice.issueDate,
                dueDate: due,
                outstanding: invoice.outstandingAmount,
                daysOverdue: daysOverdue(dueDate: due, asOf: asOf),
                interest: interest(amount: invoice.outstandingAmount, periods: periods),
                currency: CurrencyCode.normalizedOrPLN(invoice.currency),
                interestPeriods: periods
            )
        }
        .sorted { $0.dueDate < $1.dueDate }
    }

    /// Sumy per waluta (pozycje mogą mieć różne waluty faktur).
    public static func totals(
        of items: [PaymentDemandItem]
    ) -> [(currency: String, outstanding: Double, interest: Double)] {
        var byCurrency: [String: (outstanding: Double, interest: Double)] = [:]
        for item in items {
            byCurrency[item.currency, default: (0, 0)].outstanding += item.outstanding
            byCurrency[item.currency, default: (0, 0)].interest += item.interest
        }
        return byCurrency
            .map { (currency: $0.key, outstanding: $0.value.outstanding, interest: $0.value.interest) }
            .sorted { $0.currency < $1.currency }
    }
}
