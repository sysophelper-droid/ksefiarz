import Foundation

/// Rodzaj dłużnika decydujący o wysokości odsetek ustawowych za opóźnienie
/// w transakcjach handlowych (art. 4 pkt 3 ustawy z 8.03.2013 r.
/// o przeciwdziałaniu nadmiernym opóźnieniom w transakcjach handlowych).
public enum CommercialDebtorKind: String, CaseIterable, Sendable {
    /// Każdy dłużnik poza publicznym podmiotem leczniczym (lit. b):
    /// stopa referencyjna NBP + 10 p.p.
    case standard
    /// Podmiot publiczny będący podmiotem leczniczym (lit. a):
    /// stopa referencyjna NBP + 8 p.p.
    case publicHealthcare
}

/// Stawki ogłoszone na jedno półrocze.
public struct StatutoryInterestRate: Equatable, Sendable {
    public let year: Int
    /// 1 = 1.01–30.06, 2 = 1.07–31.12 (art. 11b ustawy).
    public let half: Int
    /// Stopa roczna (%) dla dłużnika niebędącego publicznym podmiotem leczniczym.
    public let standardPercent: Double
    /// Stopa roczna (%) dla publicznego podmiotu leczniczego.
    public let publicHealthcarePercent: Double
    /// Obwieszczenie ministra, z którego pochodzą stawki.
    public let source: String

    public func percent(for debtor: CommercialDebtorKind) -> Double {
        switch debtor {
        case .standard: return standardPercent
        case .publicHealthcare: return publicHealthcarePercent
        }
    }
}

/// Odsetki ustawowe za opóźnienie w transakcjach handlowych — stawki
/// z obwieszczeń w Monitorze Polskim (art. 11c ustawy).
///
/// Stopa jest stała w półroczu: decyduje stopa referencyjna NBP z 1 stycznia
/// albo 1 lipca (art. 11b), więc zmiana stóp w trakcie półrocza nic nie
/// zmienia, a opóźnienie przez kilka półroczy liczy się osobno za każde.
///
/// Podział na dwa rodzaje dłużnika obowiązuje od 1.01.2020; wcześniej dla
/// wszystkich była to stopa referencyjna + 8 p.p. Nowe stawki obejmują też
/// transakcje zawarte przed 2020 r. — w części odsetek wymagalnych po
/// 1.01.2020 (art. 20 ust. 3 ustawy z 19.07.2019, Dz.U. poz. 1649).
///
/// Nowe obwieszczenie = nowy wiersz na końcu tabeli.
public enum StatutoryInterestRates {

    public static let table: [StatutoryInterestRate] = [
        rate(2016, 1, 9.5, 9.5, "M.P. 2016 poz. 43"),
        rate(2016, 2, 9.5, 9.5, "M.P. 2016 poz. 601"),
        rate(2017, 1, 9.5, 9.5, "M.P. 2017 poz. 10"),
        rate(2017, 2, 9.5, 9.5, "M.P. 2017 poz. 686"),
        rate(2018, 1, 9.5, 9.5, "M.P. 2018 poz. 139"),
        rate(2018, 2, 9.5, 9.5, "M.P. 2018 poz. 671"),
        rate(2019, 1, 9.5, 9.5, "M.P. 2019 poz. 42"),
        rate(2019, 2, 9.5, 9.5, "M.P. 2019 poz. 671"),
        rate(2020, 1, 11.5, 9.5, "M.P. 2020 poz. 2"),
        rate(2020, 2, 10.1, 8.1, "M.P. 2020 poz. 610"),
        rate(2021, 1, 10.1, 8.1, "M.P. 2020 poz. 1212"),
        rate(2021, 2, 10.1, 8.1, "M.P. 2021 poz. 591"),
        rate(2022, 1, 11.75, 9.75, "M.P. 2022 poz. 8"),
        rate(2022, 2, 16, 14, "M.P. 2022 poz. 636"),
        rate(2023, 1, 16.75, 14.75, "M.P. 2022 poz. 1263"),
        rate(2023, 2, 16.75, 14.75, "M.P. 2023 poz. 626"),
        rate(2024, 1, 15.75, 13.75, "M.P. 2023 poz. 1465"),
        rate(2024, 2, 15.75, 13.75, "M.P. 2024 poz. 546"),
        rate(2025, 1, 15.75, 13.75, "M.P. 2024 poz. 1106"),
        rate(2025, 2, 15.25, 13.25, "M.P. 2025 poz. 602"),
        rate(2026, 1, 14, 12, "M.P. 2025 poz. 1257"),
        rate(2026, 2, 13.75, 11.75, "M.P. 2026 poz. 642"),
        rate(2027, 1, 13.75, 11.75, "M.P. 2026 poz. 1231"),
    ]

    private static func rate(
        _ year: Int, _ half: Int, _ standard: Double, _ healthcare: Double, _ source: String
    ) -> StatutoryInterestRate {
        StatutoryInterestRate(
            year: year, half: half,
            standardPercent: standard, publicHealthcarePercent: healthcare,
            source: source
        )
    }
}

/// Odcinek opóźnienia liczony jedną stopą (oba krańce włącznie).
public struct InterestPeriod: Equatable, Sendable {
    /// Skąd pochodzi stopa odcinka.
    public enum Basis: Equatable, Sendable {
        /// Stopa ogłoszona na to półrocze.
        case announced
        /// Dni po ostatnim znanym obwieszczeniu — przyjęto ostatnią stopę.
        case afterLastAnnouncement
        /// Dni sprzed początku tabeli — przyjęto najstarszą stopę.
        case beforeFirstAnnouncement
        /// Stopa podana przez użytkownika (np. umowna).
        case manual
    }

    public let start: Date
    public let end: Date
    public let days: Int
    public let ratePercent: Double
    /// Obwieszczenie w Monitorze Polskim; nil dla stopy ręcznej.
    public let source: String?
    public let basis: Basis
}

/// Sposób ustalenia stopy odsetek w wezwaniu i nocie odsetkowej.
public enum InterestRateMode: Equatable, Sendable {
    /// Stawki ustawowe z tabeli, osobno za każde półrocze.
    case statutory(CommercialDebtorKind)
    /// Jedna stopa roczna (%) za cały okres opóźnienia.
    case manual(Double)

    /// Tryb wynikający z ustawienia `demand.interestRate`: brak zapisanej
    /// wartości = stawki ustawowe, wartość zapisana (także przez starszą
    /// wersję aplikacji) = stopa ręczna, brana bez żadnej korekty.
    public init(storedManualRate: Double?, debtor: CommercialDebtorKind) {
        if let storedManualRate {
            self = .manual(storedManualRate)
        } else {
            self = .statutory(debtor)
        }
    }

    public var isManual: Bool {
        if case .manual = self { return true }
        return false
    }
}
