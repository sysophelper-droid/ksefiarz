import Foundation

/// Dane nagłówka i podatnika do pliku JPK_EWP(4).
public struct JPKEWPOptions: Sendable {
    /// Cel złożenia (tns:TCelZlozenia). Wartość 0 („na żądanie”) jest
    /// pominięta: eksport dotyczy wyłącznie obowiązkowego pliku rocznego.
    public enum Purpose: Int, CaseIterable, Identifiable, Sendable {
        case first = 1
        case correction = 2

        public var id: Int { rawValue }

        public var displayName: String {
            switch self {
            case .first: return "Pierwszy plik (1)"
            case .correction: return "Korekta (2)"
            }
        }
    }

    /// Rodzaj podatnika — decyduje o wariancie węzła Podmiot1.
    public enum SubjectKind: String, CaseIterable, Identifiable, Sendable {
        case naturalPerson = "fizyczna"
        case organization = "niefizyczna"

        public var id: String { rawValue }

        public var displayName: String {
            switch self {
            case .naturalPerson: return "Osoba fizyczna"
            case .organization: return "Spółka (np. cywilna, jawna)"
            }
        }
    }

    /// Rok podatkowy, którego dotyczy ewidencja.
    public var year: Int
    /// Dzień rozpoczęcia ewidencji, jeśli nie był to 1 stycznia.
    public var startDate: Date?
    /// Ostatni dzień ewidencji, jeśli nie był to 31 grudnia.
    public var endDate: Date?
    public var purpose: Purpose
    /// Czterocyfrowy kod urzędu skarbowego (KodUrzedu).
    public var taxOfficeCode: String
    public var subjectKind: SubjectKind
    public var nip: String
    /// Pełna nazwa — tylko dla spółki.
    public var companyName: String
    /// Imię, nazwisko i data urodzenia (RRRR-MM-DD) — tylko dla osoby fizycznej.
    public var firstName: String
    public var lastName: String
    public var birthDate: String
    /// Adres e-mail (nieobowiązkowy).
    public var email: String
    /// Znacznik Kasowy_PIT.
    public var usesCashMethod: Bool

    public init(
        year: Int,
        startDate: Date? = nil,
        endDate: Date? = nil,
        purpose: Purpose = .first,
        taxOfficeCode: String,
        subjectKind: SubjectKind,
        nip: String,
        companyName: String = "",
        firstName: String = "",
        lastName: String = "",
        birthDate: String = "",
        email: String = "",
        usesCashMethod: Bool = false
    ) {
        self.year = year
        self.startDate = startDate
        self.endDate = endDate
        self.purpose = purpose
        self.taxOfficeCode = taxOfficeCode
        self.subjectKind = subjectKind
        self.nip = nip
        self.companyName = companyName
        self.firstName = firstName
        self.lastName = lastName
        self.birthDate = birthDate
        self.email = email
        self.usesCashMethod = usesCashMethod
    }
}

/// Wynik generowania JPK_EWP(4).
public struct JPKEWPResult: Sendable {
    /// Gotowy dokument albo nil, gdy lista `problems` nie jest pusta —
    /// niepoprawnego pliku nie da się więc zapisać.
    public let xml: String?
    /// EWPCtrl/LiczbaWierszy.
    public let rowCount: Int
    /// EWPCtrl/SumaPrzychodow — równa podsumowaniu widoku i sumie w CSV.
    public let totalRevenue: Double
    /// Braki i błędy, które trzeba usunąć przed zapisem.
    public let problems: [String]
    /// Uwagi do sprawdzenia; nie blokują zapisu.
    public let warnings: [String]
}

/// Kogo i od kiedy dotyczy przesyłanie ewidencji (art. 15 ust. 12 ustawy
/// o ryczałcie, art. 66 ust. 1 ustawy z 29.10.2021 w brzmieniu Dz.U. 2023
/// poz. 1059).
public enum JPKEWPObligation {
    public static let summary = """
        Ewidencję przychodów przesyła się raz w roku, w terminie zeznania rocznego (do 30 kwietnia). \
        Podatnicy składający JPK_V7M robią to po raz pierwszy za 2026 r. (do 30.04.2027), pozostali, \
        w tym rozliczający VAT kwartalnie i zwolnieni z VAT, za 2027 r. (wiosną 2028). \
        O obowiązku decyduje stan na dzień założenia ewidencji za dany rok.
        """

    /// Pierwszy rok objęty obowiązkiem według ustawień VAT w aplikacji.
    public static func firstYear(isActiveVATPayer: Bool, vatCycle: TaxSettlementCycle) -> Int {
        isActiveVATPayer && vatCycle == .monthly ? 2026 : 2027
    }
}

/// Generator pliku JPK_EWP(4) — ewidencji przychodów (ryczałt) przesyłanej
/// po zakończeniu roku do urzędu skarbowego.
///
/// Wiersze pochodzą wprost z `RyczaltEngine.rows`, więc plik ma tę samą
/// selekcję, kolejność i kwoty co widok ewidencji i CSV. Fakty zweryfikowane
/// w XSD, broszurze MF (październik 2025), rozporządzeniu Dz.U. 2025 poz. 1294
/// i odpowiedziach MF do JPK_PD:
/// - pliku nie wolno dzielić na dowolne okresy (pyt. 118); okres krótszy niż
///   rok oznacza tylko rozpoczęcie albo zakończenie ewidencji w trakcie roku,
/// - K_6 to kod kraju nadania identyfikatora, także „PL”; K_7 to numer jak na
///   fakturze, dla VAT UE RAZEM z prefiksem kraju (pyt. 153) — inaczej niż
///   w JPK_V7 i JPK_FA,
/// - LiczbaWierszy musi być większa od zera, więc pustej ewidencji schema
///   nie pozwala przesłać.
public enum JPKEWPGenerator {

    /// - Parameter contractorCountries: kraje nadania identyfikatorów ze
    ///   słownika kontrahentów (`contractorCountries(from:)`), używane tylko
    ///   dla numerów, z których samych kraju nie widać.
    public static func generate(
        invoices: [Invoice],
        options: JPKEWPOptions,
        defaultRate: RyczaltRate,
        contractorCountries: [String: String] = [:],
        generatedAt: Date = .now,
        calendar: Calendar = .current
    ) -> JPKEWPResult {
        var problems: [String] = []
        var warnings: [String] = []

        let rows = RyczaltEngine.rows(
            from: invoices, period: .init(year: options.year),
            defaultRate: defaultRate, calendar: calendar
        )
        let period = period(for: options, calendar: calendar, problems: &problems)
        let header = headerElement(options, period: period, generatedAt: generatedAt, problems: &problems)
        let subject = subjectElement(options, generatedAt: generatedAt, problems: &problems)

        // Sumowanie w groszach — bez błędów zaokrągleń liczb zmiennoprzecinkowych.
        var totalGrosze = 0
        var rowElements = ""
        var withoutTaxID: [String] = []
        var withoutKSeF: [String] = []
        for row in rows {
            let label = rowLabel(row)
            if let warning = row.warning { problems.append("\(label): \(warning)") }
            let day = calendar.startOfDay(for: row.revenueDate)
            if day < period.from || day > period.to {
                problems.append(
                    "\(label): data przychodu \(dayText(row.revenueDate)) wypada poza okresem pliku (\(dayText(period.from)) – \(dayText(period.to))). Popraw okres albo datę przychodu, albo wyklucz wpis z ewidencji."
                )
            }
            guard let grosze = grosze(row.amountPLN) else {
                problems.append("\(label): kwota przychodu jest poza zakresem dopuszczalnym w pliku.")
                continue
            }
            totalGrosze += grosze
            if JPKEWPSchema.token(row.contractorTaxID).isEmpty { withoutTaxID.append(label) }
            if JPKEWPSchema.token(row.ksefNumber).isEmpty { withoutKSeF.append(label) }
            rowElements += rowElement(
                row, label: label, grosze: grosze, contractorCountries: contractorCountries,
                problems: &problems, warnings: &warnings
            )
        }

        if rows.isEmpty {
            problems.append(
                "Brak wpisów w ewidencji za \(options.year) r. Schema JPK_EWP(4) wymaga co najmniej jednego wiersza, dlatego pustej ewidencji nie da się zapisać — sposób postępowania ustal z księgowością."
            )
        }
        if calendar.startOfDay(for: generatedAt) <= period.to {
            warnings.append(
                "Okres pliku jeszcze się nie zakończył (ostatni dzień: \(dayText(period.to))). Ewidencję przesyła się po zakończeniu roku, z kompletem wpisów."
            )
        }
        if options.usesCashMethod {
            warnings.append(
                "Metoda kasowa: aplikacja przyjmuje datę przychodu z faktury, a nie z zapłaty. Sprawdź i w razie potrzeby popraw daty wpisów w ewidencji."
            )
        }
        if !withoutKSeF.isEmpty {
            warnings.append(
                "Wpisy bez numeru KSeF: \(enumeration(withoutKSeF)). To poprawne tylko dla dokumentów wystawionych poza KSeF."
            )
        }
        if !withoutTaxID.isEmpty {
            warnings.append(
                "Wpisy bez identyfikatora podatkowego kontrahenta: \(enumeration(withoutTaxID)). To poprawne przy sprzedaży konsumentom; dla firm sprawdź dane na fakturze."
            )
        }

        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <JPK xmlns="\(JPKEWPSchema.namespace)" xmlns:etd="\(JPKEWPSchema.typesNamespace)">
        \(header)\(subject)\(rowElements)  <EWPCtrl>
            <LiczbaWierszy>\(rows.count)</LiczbaWierszy>
            <SumaPrzychodow>\(amount(totalGrosze))</SumaPrzychodow>
          </EWPCtrl>
        </JPK>
        """

        return JPKEWPResult(
            xml: problems.isEmpty ? xml : nil,
            rowCount: rows.count,
            totalRevenue: Double(totalGrosze) / 100,
            problems: problems,
            warnings: warnings
        )
    }

    /// Kraje nadania identyfikatorów ze słownika kontrahentów, po
    /// znormalizowanym numerze. Pierwszeństwo ma prefiks UE, bo „Symbol kraju”
    /// opisuje adres. Polska jest wartością domyślną tego pola, więc niczego
    /// nie dowodzi i nie trafia do wyniku.
    public static func contractorCountries(from contractors: [Contractor]) -> [String: String] {
        var result: [String: String] = [:]
        for contractor in contractors {
            let identifier = ContractorHistory.normalizedTaxID(contractor.nip)
            let raw = [contractor.uePrefix, contractor.countryCode]
                .map { JPKEWPSchema.token($0).uppercased() }
                .first { !$0.isEmpty } ?? ""
            let country = isoCountry(raw)
            guard !identifier.isEmpty, country != "PL",
                  JPKEWPSchema.countryCodes.contains(country) else { continue }
            result[identifier] = country
        }
        return result
    }

    // MARK: Nagłówek i podatnik

    private static func period(
        for options: JPKEWPOptions, calendar: Calendar, problems: inout [String]
    ) -> (from: Date, to: Date) {
        if !JPKEWPSchema.years.contains(options.year) {
            problems.append("Struktura JPK_EWP(4) i obowiązek jej przesyłania dotyczą ewidencji od 2026 r.")
        }
        func day(_ month: Int, _ day: Int) -> Date {
            calendar.date(from: DateComponents(year: options.year, month: month, day: day)) ?? .distantPast
        }
        let from = options.startDate.map(calendar.startOfDay(for:)) ?? day(1, 1)
        let to = options.endDate.map(calendar.startOfDay(for:)) ?? day(12, 31)
        let isInYear = { calendar.component(.year, from: $0) == options.year }
        if !isInYear(from) || !isInYear(to) {
            problems.append("Początek i koniec ewidencji muszą przypadać w \(options.year) r.")
        } else if from > to {
            problems.append("Początek ewidencji jest późniejszy niż jej koniec.")
        }
        return (from, to)
    }

    private static func headerElement(
        _ options: JPKEWPOptions, period: (from: Date, to: Date),
        generatedAt: Date, problems: inout [String]
    ) -> String {
        let office = JPKEWPSchema.token(options.taxOfficeCode)
        if office.isEmpty {
            problems.append("Uzupełnij kod urzędu skarbowego (cztery cyfry).")
        } else if !JPKEWPSchema.taxOfficeCodes.contains(office) {
            problems.append("Kodu urzędu skarbowego „\(office)” nie ma w słowniku Ministerstwa Finansów.")
        }
        return """
          <Naglowek>
            <KodFormularza kodSystemowy="JPK_EWP (4)" wersjaSchemy="1-0">JPK_EWP</KodFormularza>
            <WariantFormularza>4</WariantFormularza>
            <CelZlozenia>\(options.purpose.rawValue)</CelZlozenia>
            <DataWytworzeniaJPK>\(FA2Format.timestampFormatter.string(from: generatedAt))</DataWytworzeniaJPK>
            <DataOd>\(dayText(period.from))</DataOd>
            <DataDo>\(dayText(period.to))</DataDo>
            <KodUrzedu>\(escape(office))</KodUrzedu>
          </Naglowek>

        """
    }

    private static func subjectElement(
        _ options: JPKEWPOptions, generatedAt: Date, problems: inout [String]
    ) -> String {
        let nip = JPKEWPSchema.nip(options.nip)
        if nip == nil { problems.append("Uzupełnij prawidłowy NIP podatnika w Ustawieniach.") }

        // Pola osoby fizycznej pochodzą z typu etd i wymagają jego prefiksu;
        // pola spółki oraz e-mail należą do przestrzeni JPK_EWP.
        var fields: String
        let node: String
        switch options.subjectKind {
        case .naturalPerson:
            node = "OsobaFizyczna"
            let firstName = required(options.firstName, "imię podatnika", max: 30, problems: &problems)
            let lastName = required(options.lastName, "nazwisko podatnika", max: 81, problems: &problems)
            let birthDate = JPKEWPSchema.token(options.birthDate)
            if !isBirthDate(birthDate, before: generatedAt) {
                problems.append("Podaj datę urodzenia podatnika w formacie RRRR-MM-DD, np. 1980-05-31.")
            }
            fields = """
                  <etd:NIP>\(nip ?? "")</etd:NIP>
                  <etd:ImiePierwsze>\(escape(firstName))</etd:ImiePierwsze>
                  <etd:Nazwisko>\(escape(lastName))</etd:Nazwisko>
                  <etd:DataUrodzenia>\(escape(birthDate))</etd:DataUrodzenia>

            """
        case .organization:
            node = "OsobaNiefizyczna"
            let name = required(options.companyName, "nazwę firmy w Ustawieniach", max: 240, problems: &problems)
            fields = """
                  <NIP>\(nip ?? "")</NIP>
                  <PelnaNazwa>\(escape(name))</PelnaNazwa>

            """
        }

        let email = JPKEWPSchema.token(options.email)
        if !email.isEmpty {
            if !JPKEWPSchema.isEmail(email) {
                problems.append("Adres e-mail „\(email)” jest nieprawidłowy — popraw go albo zostaw pole puste.")
            }
            fields += "      <Email>\(escape(email))</Email>\n"
        }
        let cashMethod = options.usesCashMethod ? "    <Kasowy_PIT>1</Kasowy_PIT>\n" : ""
        return """
          <Podmiot1 rola="Podatnik">
            <\(node)>
        \(fields)    </\(node)>
        \(cashMethod)  </Podmiot1>

        """
    }

    /// Ścisły zapis RRRR-MM-DD istniejącego dnia w zakresie etd:TData.
    private static func isBirthDate(_ value: String, before limit: Date) -> Bool {
        guard value.count == 10, value >= "1900-01-01",
              let date = FA2Format.dateFormatter.date(from: value) else { return false }
        return dayText(date) == value && date < limit
    }

    // MARK: Wiersz ewidencji

    private static func rowElement(
        _ row: RyczaltEngine.Row, label: String, grosze: Int,
        contractorCountries: [String: String],
        problems: inout [String], warnings: inout [String]
    ) -> String {
        let entryDate = dayText(row.entryDate)
        if !("1900-01-01"..."2050-12-31").contains(entryDate) {
            problems.append("\(label): data wpisu \(entryDate) jest poza zakresem dopuszczalnym w pliku.")
        }
        let documentNumber = JPKEWPSchema.token(row.documentNumber)
        if documentNumber.isEmpty {
            problems.append("\(label): brak numeru dowodu księgowego.")
        } else if JPKEWPSchema.length(documentNumber) > 256 {
            problems.append("\(label): numer dowodu jest dłuższy niż 256 znaków.")
        }
        let notes = JPKEWPSchema.token(row.notes)
        if JPKEWPSchema.length(notes) > 256 {
            problems.append("\(label): uwagi są dłuższe niż 256 znaków — skróć je w ewidencji.")
        }

        var xml = "  <EWPWiersz>\n"
        func add(_ name: String, _ value: String) {
            xml += "    <\(name)>\(escape(value))</\(name)>\n"
        }
        add("K_1", String(row.ordinal))
        add("K_2", entryDate)
        add("K_3", dayText(row.revenueDate))
        add("K_4", documentNumber)

        let ksefNumber = JPKEWPSchema.token(row.ksefNumber)
        if JPKEWPSchema.isKSeFNumber(ksefNumber) {
            add("K_5", ksefNumber)
        } else if !ksefNumber.isEmpty {
            // Numeru z KSeF nie da się poprawić w aplikacji, więc nie blokujemy zapisu.
            warnings.append("\(label): numer KSeF „\(ksefNumber)” ma nieprawidłowy format — pominięto go w pliku.")
        }

        let taxID = contractorIdentifier(row.contractorTaxID, contractorCountries: contractorCountries)
        if let country = taxID.country { add("K_6", country) }
        if let number = taxID.number { add("K_7", number) }
        if let number = taxID.number, taxID.country == nil {
            warnings.append(
                "\(label): nie udało się ustalić kraju nadania identyfikatora „\(number)” — pole K_6 pominięto. Dodaj kontrahenta z tym numerem do słownika i ustaw mu prefiks UE albo symbol kraju."
            )
        } else if taxID.number == nil, !JPKEWPSchema.token(row.contractorTaxID).isEmpty {
            warnings.append(
                "\(label): „\(JPKEWPSchema.token(row.contractorTaxID))” nie jest identyfikatorem podatkowym — pominięto go w pliku."
            )
        }

        add("K_8", amount(grosze))
        // Wartości `RyczaltRate` są tożsame ze słownikiem tns:TStawkaPodatku.
        add("K_9", row.rate.rawValue)
        if !notes.isEmpty { add("K_10", notes) }
        return xml + "  </EWPWiersz>\n"
    }

    /// Kraj nadania (K_6) i numer (K_7) z identyfikatora kontrahenta.
    /// Numer zostaje taki jak na fakturze; polski NIP tylko bez separatorów.
    static func contractorIdentifier(
        _ raw: String, contractorCountries: [String: String]
    ) -> (country: String?, number: String?) {
        let number = JPKEWPSchema.token(raw)
        // Tekst bez cyfr („brak”, „-”) nie jest identyfikatorem.
        guard number.contains(where: \.isNumber), JPKEWPSchema.length(number) <= 50 else { return (nil, nil) }
        if let nip = JPKEWPSchema.nip(number) { return ("PL", nip) }

        let normalized = number.uppercased().filter { $0.isLetter || $0.isNumber }
        let prefix = String(normalized.prefix(2))
        if JPKEWPSchema.vatPrefixes.contains(prefix) { return (isoCountry(prefix), number) }
        return (contractorCountries[ContractorHistory.normalizedTaxID(number)], number)
    }

    /// Prefiks VAT → kod kraju ISO ze słownika schemy (Grecja: EL → GR).
    private static func isoCountry(_ code: String) -> String { code == "EL" ? "GR" : code }

    // MARK: Pomocnicze

    private static func rowLabel(_ row: RyczaltEngine.Row) -> String {
        let number = JPKEWPSchema.token(row.documentNumber)
        return number.isEmpty ? "Wpis \(row.ordinal)" : number
    }

    private static func enumeration(_ labels: [String]) -> String {
        let shown = labels.prefix(5).joined(separator: ", ")
        return labels.count > 5 ? "\(labels.count) (m.in. \(shown))" : "\(labels.count) (\(shown))"
    }

    private static func required(
        _ value: String, _ name: String, max: Int, problems: inout [String]
    ) -> String {
        let text = JPKEWPSchema.token(value)
        if text.isEmpty {
            problems.append("Uzupełnij \(name).")
        } else if JPKEWPSchema.length(text) > max {
            problems.append("Skróć \(name) — plik dopuszcza najwyżej \(max) znaków.")
        }
        return text
    }

    /// Kwota w groszach; nil poza zakresem, w którym Double jest dokładny.
    private static func grosze(_ value: Double) -> Int? {
        guard value.isFinite, abs(value) < 10_000_000_000_000 else { return nil }
        return Int((value * 100).rounded())
    }

    /// tns:TKwotowy — kropka i dwa miejsca po przecinku.
    private static func amount(_ grosze: Int) -> String {
        let value = grosze.magnitude
        return "\(grosze < 0 ? "-" : "")\(value / 100)." + String(format: "%02d", Int(value % 100))
    }

    private static func dayText(_ date: Date) -> String {
        FA2Format.dateFormatter.string(from: date)
    }

    private static func escape(_ value: String) -> String {
        FA2XMLGenerator.escape(value)
    }
}
