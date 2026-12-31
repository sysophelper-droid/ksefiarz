import Foundation
import Testing
@testable import KsefiarzCore

// MARK: - Pomocnicze

private let ksefNumber = "5260250274-20260310-0123456789AB-CD"

private func day(_ text: String) -> Date {
    FA2Format.dateFormatter.date(from: text)!
}

/// Chwila po zakończeniu roku 2026 — bez uwagi o niezakończonym okresie.
private let afterYear = Date(timeIntervalSince1970: 1_804_500_000) // 2027-03-08

private func makeOptions(
    year: Int = 2026,
    startDate: Date? = nil,
    endDate: Date? = nil,
    purpose: JPKEWPOptions.Purpose = .first,
    taxOfficeCode: String = "1219",
    subjectKind: JPKEWPOptions.SubjectKind = .naturalPerson,
    nip: String = "526-025-02-74",
    companyName: String = "",
    firstName: String = "Łucja",
    lastName: String = "Żółć-Gęślą",
    birthDate: String = "1980-05-31",
    email: String = "",
    usesCashMethod: Bool = false
) -> JPKEWPOptions {
    JPKEWPOptions(
        year: year, startDate: startDate, endDate: endDate, purpose: purpose,
        taxOfficeCode: taxOfficeCode, subjectKind: subjectKind, nip: nip,
        companyName: companyName, firstName: firstName, lastName: lastName,
        birthDate: birthDate, email: email, usesCashMethod: usesCashMethod
    )
}

private func sale(
    _ number: String,
    _ date: String = "2026-03-10",
    net: Double = 100,
    rate: RyczaltRate? = nil,
    buyerNIP: String = "5260250274",
    ksefId: String? = ksefNumber,
    currency: String = "PLN",
    exchangeRate: Double = 0,
    documentType: String = "VAT",
    notes: String = "",
    kind: Invoice.Kind = .sales
) -> Invoice {
    let invoice = Invoice(
        invoiceNumber: number, issueDate: day(date),
        sellerName: "Moja Firma", sellerNIP: "5260250274", sellerAddress: "ul. Sprzedawcy 1",
        buyerName: "Odbiorca", buyerNIP: buyerNIP, buyerAddress: "ul. Nabywcy 2",
        netAmount: net, vatAmount: 0, grossAmount: net,
        documentType: documentType, currency: currency, exchangeRate: exchangeRate, kind: kind
    )
    invoice.ksefId = ksefId
    invoice.ryczaltRateRaw = rate?.rawValue ?? ""
    invoice.ryczaltNotes = notes
    return invoice
}

private func generate(
    _ invoices: [Invoice],
    _ options: JPKEWPOptions = makeOptions(),
    countries: [String: String] = [:],
    generatedAt: Date = afterYear
) -> JPKEWPResult {
    JPKEWPGenerator.generate(
        invoices: invoices, options: options, defaultRate: .r8_5,
        contractorCountries: countries, generatedAt: generatedAt
    )
}

/// Wartości wszystkich elementów o danej nazwie (bez prefiksu), w kolejności pliku.
private func values(_ name: String, in xml: String?) throws -> [String] {
    let document = try XMLDocument(xmlString: try #require(xml))
    return try document.nodes(forXPath: "//*[local-name()='\(name)']").map { $0.stringValue ?? "" }
}

/// Ewidencja z wszystkimi przypadkami brzegowymi naraz.
private func richLedger() -> [Invoice] {
    var invoices = RyczaltRate.allCases.enumerated().map { index, rate in
        sale("FV/\(index + 1)/2026", "2026-0\(index + 1)-15", net: 1000.1 + Double(index) / 3, rate: rate)
    }
    invoices.append(sale("KOR/1/2026", "2026-05-20", net: -250.55, rate: .r12, documentType: "KOR", notes: "Korekta — błąd „ceny” & rabat <5%>"))
    invoices.append(sale("EUR/1", "2026-06-01", net: 333.33, buyerNIP: "DE123456789", currency: "EUR", exchangeRate: 4.2537))
    invoices.append(sale("GR/1", "2026-06-02", buyerNIP: "EL123456789"))
    invoices.append(sale("CH/1", "2026-06-03", buyerNIP: "CHE-123.456.789"))
    invoices.append(sale("PARAGON/1", "2026-07-01", net: 0.1, buyerNIP: "", ksefId: nil))
    invoices.append(sale("Zażółć/gęślą/jaźń", "2026-07-02", net: 0.2, ksefId: nil))

    let corrected = sale("KOREKTA-RĘCZNA", "2026-08-01", net: 999)
    corrected.ryczaltAmountOverride = 1229.27
    corrected.ryczaltEventDate = day("2026-12-31")
    corrected.ryczaltEntryDate = day("2027-01-15")
    invoices.append(corrected)

    let hidden = sale("UKRYTA", net: 5000)
    hidden.isArchivedOrHidden = true
    let excluded = sale("WYKLUCZONA", net: 6000)
    excluded.isExcludedFromRyczalt = true
    invoices += [hidden, excluded, sale("ZAKUP", net: 7000, kind: .purchase), sale("ROK-2027", "2027-01-02", net: 8000)]
    return invoices
}

@Suite("Generator JPK_EWP(4) — roczna ewidencja przychodów")
struct JPKEWPGeneratorTests {

    // MARK: Nagłówek i podatnik

    @Test("Nagłówek ma kod JPK_EWP (4), cel, pełny rok i kod urzędu")
    func naglowek() throws {
        let xml = try #require(generate([sale("FV/1")]).xml)
        #expect(xml.contains(#"<KodFormularza kodSystemowy="JPK_EWP (4)" wersjaSchemy="1-0">JPK_EWP</KodFormularza>"#))
        #expect(xml.contains(#"xmlns="http://jpk.mf.gov.pl/wzor/2024/10/30/10301/""#))
        #expect(try values("WariantFormularza", in: xml) == ["4"])
        #expect(try values("CelZlozenia", in: xml) == ["1"])
        #expect(try values("DataWytworzeniaJPK", in: xml).first?.hasSuffix("Z") == true)
        #expect(try values("DataOd", in: xml) == ["2026-01-01"])
        #expect(try values("DataDo", in: xml) == ["2026-12-31"])
        #expect(try values("KodUrzedu", in: xml) == ["1219"])
    }

    @Test("Korekta ma cel 2 i zawiera całą ewidencję")
    func korekta() throws {
        let result = generate([sale("FV/1"), sale("FV/2")], makeOptions(purpose: .correction))
        #expect(try values("CelZlozenia", in: result.xml) == ["2"])
        #expect(try values("LiczbaWierszy", in: result.xml) == ["2"])
    }

    @Test("Osoba fizyczna: dane w przestrzeni etd, e-mail i kasowy PIT tylko po podaniu")
    func osobaFizyczna() throws {
        let plain = try #require(generate([sale("FV/1")]).xml)
        #expect(plain.contains("<etd:NIP>5260250274</etd:NIP>"))
        #expect(plain.contains("<etd:ImiePierwsze>Łucja</etd:ImiePierwsze>"))
        #expect(plain.contains("<etd:DataUrodzenia>1980-05-31</etd:DataUrodzenia>"))
        #expect(!plain.contains("<Email>"))
        #expect(!plain.contains("Kasowy_PIT"))

        let full = generate([sale("FV/1")], makeOptions(email: "jan@firma.pl", usesCashMethod: true))
        #expect(try values("Email", in: full.xml) == ["jan@firma.pl"])
        #expect(try values("Kasowy_PIT", in: full.xml) == ["1"])
        #expect(full.warnings.contains { $0.contains("Metoda kasowa") })
    }

    @Test("Spółka: pełna nazwa zamiast danych osoby")
    func spolka() throws {
        let options = makeOptions(
            subjectKind: .organization, companyName: "Nowak & Syn s.c.",
            firstName: "", lastName: "", birthDate: ""
        )
        let xml = try #require(generate([sale("FV/1")], options).xml)
        #expect(xml.contains("<PelnaNazwa>Nowak &amp; Syn s.c.</PelnaNazwa>"))
        #expect(!xml.contains("OsobaFizyczna"))
    }

    // MARK: Zgodność z ewidencją

    @Test("Suma, liczba, kolejność i kwoty zgadzają się z podsumowaniem widoku i CSV co do grosza")
    func zgodnoscSum() throws {
        let invoices = richLedger()
        let rows = RyczaltEngine.rows(from: invoices, period: .init(year: 2026), defaultRate: .r8_5)
        let summary = RyczaltEngine.summary(for: rows)
        let csv = RyczaltCSVExporter.csv(for: rows).split(separator: "\n").map { $0.components(separatedBy: ";") }
        let result = generate(invoices)
        let total = try #require(try values("SumaPrzychodow", in: result.xml).first)

        #expect(total == String(format: "%.2f", summary.totalRevenue))
        #expect(total == csv.last?[15].replacingOccurrences(of: ",", with: "."))
        #expect(result.totalRevenue == summary.totalRevenue)
        #expect(try values("LiczbaWierszy", in: result.xml) == ["\(rows.count)"])
        #expect(result.rowCount == rows.count)

        let csvRows = csv.dropFirst().dropLast()
        #expect(try values("K_1", in: result.xml) == csvRows.map { $0[0] })
        #expect(try values("K_2", in: result.xml) == csvRows.map { $0[1] })
        #expect(try values("K_3", in: result.xml) == csvRows.map { $0[2] })
        #expect(try values("K_4", in: result.xml) == csvRows.map { $0[4] })
        #expect(try values("K_8", in: result.xml) == csvRows.map { $0[15].replacingOccurrences(of: ",", with: ".") })

        // Sumy per stawka: K_8 zgrupowane po K_9 = podsumowanie widoku.
        var byRate: [String: Double] = [:]
        for (rate, value) in zip(try values("K_9", in: result.xml), try values("K_8", in: result.xml)) {
            byRate[rate, default: 0] += try #require(Double(value))
        }
        for rate in RyczaltRate.allCases {
            #expect(abs((byRate[rate.rawValue] ?? 0) - (summary.revenueByRate[rate] ?? 0)) < 0.001)
        }
    }

    @Test("Plik pomija zakupy, ukryte, wykluczone i inne lata, a ręczne korekty uwzględnia")
    func selekcja() throws {
        let numbers = try values("K_4", in: generate(richLedger()).xml)
        for omitted in ["UKRYTA", "WYKLUCZONA", "ZAKUP", "ROK-2027"] {
            #expect(!numbers.contains(omitted))
        }
        // Wpis za grudzień dokonany w styczniu jest dozwolony (§ 6 rozporządzenia).
        #expect(numbers.last == "KOREKTA-RĘCZNA")
        let xml = generate(richLedger()).xml
        #expect(try values("K_2", in: xml).last == "2027-01-15")
        #expect(try values("K_3", in: xml).last == "2026-12-31")
        #expect(try values("K_8", in: xml).last == "1229.27")
    }

    @Test("Kwoty: waluta obca w PLN, korekta ujemna, grosze i zero")
    func kwoty() throws {
        let xml = generate([
            sale("1", net: 333.33, currency: "EUR", exchangeRate: 4.2537),
            sale("2", net: -0.05), sale("3", net: 0), sale("4", net: -1250.5),
        ]).xml
        #expect(try values("K_8", in: xml) == ["1417.89", "-0.05", "0.00", "-1250.50"])
        #expect(try values("SumaPrzychodow", in: xml) == ["167.34"])
    }

    @Test("Stawki aplikacji to dokładnie słownik stawek schemy")
    func stawki() throws {
        let xml = generate(RyczaltRate.allCases.map { sale($0.rawValue, rate: $0) }).xml
        #expect(Set(try values("K_9", in: xml)) == ["17", "15", "14", "12.5", "12", "10", "8.5", "5.5", "3"])
        #expect(try values("K_9", in: generate([sale("domyślna")]).xml) == ["8.5"])
    }

    // MARK: Numer KSeF, kontrahent, uwagi

    @Test("K_5 tylko dla poprawnego numeru KSeF; błędny format daje uwagę")
    func numerKSeF() throws {
        let result = generate([
            sale("A", "2026-01-01"), sale("B", "2026-01-02", ksefId: nil),
            sale("C", "2026-01-03", ksefId: "5260250274-20260310-zły"),
        ])
        #expect(try values("K_5", in: result.xml) == [ksefNumber])
        #expect(result.warnings.contains { $0.hasPrefix("C: numer KSeF") })
        #expect(result.warnings.contains { $0.contains("Wpisy bez numeru KSeF: 1 (B)") })
    }

    @Test("Identyfikator kontrahenta: kraj osobno, a numer VAT UE razem z prefiksem", arguments: [
        ("526-025-02-74", "PL", "5260250274"),
        ("PL5260250274", "PL", "PL5260250274"),
        (" DE 123456789 ", "DE", "DE 123456789"),
        ("EL123456789", "GR", "EL123456789"),
        ("XI123456789", "XI", "XI123456789"),
        ("CHE-123.456.789", "CH", "CHE-123.456.789"),
        ("12-3456789", "US", "12-3456789"),
    ])
    func identyfikator(raw: String, country: String, number: String) {
        let countries = ["CHE123456789": "CH", "123456789": "US"]
        let result = JPKEWPGenerator.contractorIdentifier(raw, contractorCountries: countries)
        #expect(result.country == country)
        #expect(result.number == number)
    }

    @Test("Nieznany kraj i tekst zamiast numeru dają uwagi, brak numeru jest dozwolony")
    func identyfikatorNiepelny() throws {
        let result = generate([
            sale("OBCY", "2026-01-01", buyerNIP: "NIP 1234567890"),
            sale("TEKST", "2026-01-02", buyerNIP: "brak"),
            sale("KONSUMENT", "2026-01-03", buyerNIP: " "),
        ])
        #expect(try values("K_6", in: result.xml).isEmpty)
        #expect(try values("K_7", in: result.xml) == ["NIP 1234567890"])
        #expect(result.warnings.contains { $0.hasPrefix("OBCY: nie udało się ustalić kraju") })
        #expect(result.warnings.contains { $0.hasPrefix("TEKST: „brak” nie jest identyfikatorem") })
        #expect(result.warnings.contains { $0.contains("kontrahenta: 1 (KONSUMENT)") })
    }

    @Test("Słownik kontrahentów: prefiks UE przed symbolem kraju, Polska niczego nie dowodzi")
    func krajeZeSlownika() {
        func contractor(_ nip: String, ue: String = "", country: String) -> Contractor {
            let result = Contractor()
            result.nip = nip
            result.uePrefix = ue
            result.countryCode = country
            return result
        }
        let countries = JPKEWPGenerator.contractorCountries(from: [
            contractor("CHE-123.456.789", country: "ch"),
            contractor("999", ue: "EL", country: "PL"),
            contractor("111", country: "PL"),
            contractor("222", country: "Szwajcaria"),
            contractor("", country: "US"),
        ])
        #expect(countries == ["CHE123456789": "CH", "999": "GR"])
    }

    @Test("Uwagi trafiają do K_10 bez zbędnych odstępów, a znaki XML są zabezpieczone")
    func uwagi() throws {
        let result = generate([sale("A & B <1>", notes: " zapłata\n 2026-04-01 "), sale("Z")])
        #expect(try values("K_10", in: result.xml) == ["zapłata 2026-04-01"])
        #expect(try values("K_4", in: result.xml).first == "A & B <1>")
    }

    // MARK: Okres

    @Test("Rozpoczęcie i zakończenie ewidencji w trakcie roku wyznacza DataOd i DataDo")
    func okresCzesciowy() throws {
        let options = makeOptions(startDate: day("2026-03-10"), endDate: day("2026-09-30"))
        // Granice okresu włącznie.
        let result = generate([sale("A", "2026-03-10"), sale("B", "2026-09-30")], options)
        #expect(try values("DataOd", in: result.xml) == ["2026-03-10"])
        #expect(try values("DataDo", in: result.xml) == ["2026-09-30"])
        #expect(result.rowCount == 2)
    }

    @Test("Wpis spoza okresu blokuje zapis zamiast po cichu wypaść z sumy")
    func wpisPozaOkresem() {
        let options = makeOptions(startDate: day("2026-03-01"))
        let result = generate([sale("WCZESNA", "2026-02-28"), sale("B")], options)
        #expect(result.xml == nil)
        #expect(result.rowCount == 2)
        #expect(result.problems.count == 1)
        #expect(result.problems.first?.hasPrefix("WCZESNA: data przychodu 2026-02-28") == true)
    }

    @Test("Błędne granice okresu i rok sprzed obowiązku są zgłaszane")
    func bledneOkresy() {
        let reversed = generate([sale("A", "2026-06-01")], makeOptions(startDate: day("2026-07-01"), endDate: day("2026-05-01")))
        #expect(reversed.problems.contains { $0.contains("późniejszy niż jej koniec") })
        let otherYear = generate([sale("A")], makeOptions(startDate: day("2025-07-01")))
        #expect(otherYear.problems.contains { $0.contains("muszą przypadać w 2026 r.") })
        let tooEarly = generate([sale("A", "2025-06-01")], makeOptions(year: 2025))
        #expect(tooEarly.xml == nil)
        #expect(tooEarly.problems.contains { $0.contains("od 2026 r.") })
    }

    @Test("Eksport przed końcem okresu daje uwagę, po nim już nie")
    func okresNiezakonczony() {
        func hasWarning(_ now: String) -> Bool {
            generate([sale("A")], generatedAt: day(now)).warnings.contains { $0.contains("jeszcze się nie zakończył") }
        }
        #expect(hasWarning("2026-12-31"))
        #expect(!hasWarning("2027-01-01"))
    }

    // MARK: Lista problemów

    @Test("Komplet braków podatnika jest wypisany naraz, a plik nie powstaje")
    func brakiPodatnika() {
        let options = makeOptions(
            taxOfficeCode: "", nip: "5260250275", firstName: " ", lastName: "", birthDate: "31.05.1980", email: "adres"
        )
        let result = generate([sale("A")], options)
        #expect(result.xml == nil)
        #expect(result.problems.count == 6)
        for fragment in ["kod urzędu", "NIP podatnika", "imię podatnika", "nazwisko podatnika", "RRRR-MM-DD", "e-mail"] {
            #expect(result.problems.contains { $0.contains(fragment) })
        }
        let company = generate([sale("A")], makeOptions(subjectKind: .organization))
        #expect(company.problems == ["Uzupełnij nazwę firmy w Ustawieniach."])
    }

    @Test("Data urodzenia musi istnieć i leżeć w przeszłości", arguments: [
        "1980-02-30", "1980-5-31", "1899-12-31", "2030-01-01", "1980-05-31x", "",
    ])
    func dataUrodzenia(value: String) {
        #expect(generate([sale("A")], makeOptions(birthDate: value)).problems.count == 1)
    }

    @Test("Kod urzędu spoza słownika MF blokuje zapis", arguments: ["9999", "3024", "121", "12190"])
    func kodUrzedu(value: String) {
        let result = generate([sale("A")], makeOptions(taxOfficeCode: value))
        #expect(result.problems == ["Kodu urzędu skarbowego „\(value)” nie ma w słowniku Ministerstwa Finansów."])
    }

    @Test("Zbyt długie dane blokują zapis zamiast zostać po cichu obcięte")
    func dlugosci() {
        let long = String(repeating: "ą", count: 257)
        #expect(generate([sale(long)]).problems.count == 1)
        #expect(generate([sale("A", notes: long)]).problems.count == 1)
        #expect(generate([sale("A", notes: String(long.dropLast()))]).problems.isEmpty)
        // Rozłożone „ą” to dwa punkty kodowe, a tak liczy XSD.
        let decomposed = String(repeating: "a\u{328}", count: 129)
        #expect(generate([sale("A", notes: decomposed)]).problems.count == 1)
        #expect(generate([sale("A")], makeOptions(firstName: String(repeating: "x", count: 31))).problems.count == 1)
    }

    @Test("Brak kursu waluty, numeru dowodu i błędna kwota są problemami z numerem wpisu")
    func brakiWpisow() {
        let huge = sale("OGROMNA", "2026-01-03")
        huge.ryczaltAmountOverride = 1e300
        let badEntry = sale("DATA", "2026-01-04")
        badEntry.ryczaltEntryDate = day("2062-01-04")
        let result = generate([
            sale("EUR/1", "2026-01-01", currency: "EUR"), sale(" ", "2026-01-02"), huge, badEntry,
        ])
        #expect(result.xml == nil)
        #expect(result.problems.count == 4)
        #expect(result.problems.contains { $0.hasPrefix("EUR/1: Brak kursu PLN") })
        #expect(result.problems.contains { $0 == "Wpis 2: brak numeru dowodu księgowego." })
        #expect(result.problems.contains { $0.hasPrefix("OGROMNA: kwota przychodu") })
        #expect(result.problems.contains { $0.hasPrefix("DATA: data wpisu 2062-01-04") })
    }

    @Test("Pusta ewidencja nie tworzy pliku, bo schema wymaga co najmniej jednego wiersza")
    func pustaEwidencja() {
        let result = generate([])
        #expect(result.xml == nil)
        #expect(result.problems.count == 1)
        #expect(result.problems.first?.contains("Brak wpisów w ewidencji za 2026 r.") == true)
    }

    @Test("Długie listy wpisów bez danych są skracane do pięciu numerów")
    func skracanieList() {
        let invoices = (1...7).map { sale("P/\($0)", "2026-01-0\($0)", ksefId: nil) }
        #expect(generate(invoices).warnings.contains {
            $0.contains("bez numeru KSeF: 7 (m.in. P/1, P/2, P/3, P/4, P/5)")
        })
    }

    // MARK: Obowiązek i nazwy

    @Test("Pierwszy rok obowiązku: 2026 dla JPK_V7M, 2027 dla pozostałych")
    func pierwszyRok() {
        #expect(JPKEWPObligation.firstYear(isActiveVATPayer: true, vatCycle: .monthly) == 2026)
        #expect(JPKEWPObligation.firstYear(isActiveVATPayer: true, vatCycle: .quarterly) == 2027)
        #expect(JPKEWPObligation.firstYear(isActiveVATPayer: false, vatCycle: .monthly) == 2027)
        #expect(JPKEWPObligation.summary.contains("30.04.2027"))
    }

    @Test("Opcje arkusza mają polskie nazwy i stabilne identyfikatory")
    func nazwyOpcji() {
        #expect(JPKEWPOptions.Purpose.allCases.map(\.id) == [1, 2])
        #expect(JPKEWPOptions.Purpose.allCases.map(\.displayName) == ["Pierwszy plik (1)", "Korekta (2)"])
        #expect(JPKEWPOptions.SubjectKind.allCases.map(\.id) == ["fizyczna", "niefizyczna"])
        #expect(JPKEWPOptions.SubjectKind.allCases.map(\.displayName) == ["Osoba fizyczna", "Spółka (np. cywilna, jawna)"])
    }
}

// MARK: - Walidacja oficjalną schemą

/// Uruchamiane ze zmienną `JPK_EWP_XSD` = ścieżka do ewp4.xsd z importami
/// przestawionymi na pliki lokalne (przepis w ARCHITECTURE.md).
@Suite("JPK_EWP(4) — walidacja oficjalnym XSD (xmllint)")
struct JPKEWPSchemaValidationTests {
    static let schemaPath = ProcessInfo.processInfo.environment["JPK_EWP_XSD"]

    private func xmllint(_ xml: String) throws -> (valid: Bool, output: String) {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("jpk-ewp-\(UUID().uuidString).xml")
        try Data(xml.utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xmllint")
        process.arguments = ["--nonet", "--noout", "--schema", try #require(Self.schemaPath), file.path]
        process.standardError = pipe
        try process.run()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        return (process.terminationStatus == 0, output)
    }

    @Test("Pliki z generatora przechodzą walidację XSD", .enabled(if: schemaPath != nil))
    func plikiZgodne() throws {
        let company = makeOptions(
            purpose: .correction, taxOfficeCode: "1471", subjectKind: .organization,
            companyName: "Żółw & Wspólnicy „Łąka” s.c.", email: "biuro@firma.pl", usesCashMethod: true
        )
        let partial = makeOptions(startDate: day("2026-03-10"), endDate: day("2026-09-30"), email: "a@b")
        let cases: [(String, JPKEWPResult)] = [
            ("pełna ewidencja", generate(richLedger(), countries: ["CHE123456789": "CH"])),
            ("korekta spółki", generate(richLedger(), company)),
            ("okres częściowy", generate([sale("A", "2026-03-10"), sale("B", "2026-09-30", net: -5, ksefId: nil)], partial)),
            ("suma ujemna", generate([sale("KOR", net: -99.99, buyerNIP: "brak", ksefId: "zły")])),
            ("limity długości", generate([sale(String(repeating: "ż", count: 256), notes: String(repeating: "&", count: 256))])),
        ]
        for (name, result) in cases {
            #expect(result.problems.isEmpty, "\(name): \(result.problems)")
            let check = try xmllint(try #require(result.xml))
            #expect(check.valid, "\(name): \(check.output)")
        }
    }

    @Test("Kontrola próby: xmllint odrzuca plik ze zmienioną stawką i zerową liczbą wierszy", .enabled(if: schemaPath != nil))
    func plikNiezgodny() throws {
        let xml = try #require(generate([sale("A")]).xml)
        #expect(try !xmllint(xml.replacingOccurrences(of: "<K_9>8.5</K_9>", with: "<K_9>2</K_9>")).valid)
        #expect(try !xmllint(xml.replacingOccurrences(of: "<LiczbaWierszy>1<", with: "<LiczbaWierszy>0<")).valid)
    }

    @Test("Słowniki urzędów i krajów są identyczne z XSD", .enabled(if: schemaPath != nil))
    func slowniki() throws {
        let folder = URL(fileURLWithPath: try #require(Self.schemaPath)).deletingLastPathComponent()
        func enumeration(_ file: String) throws -> Set<String> {
            let document = try XMLDocument(contentsOf: folder.appendingPathComponent(file))
            return Set(try document.nodes(forXPath: "//*[local-name()='enumeration']/@value").compactMap(\.stringValue))
        }
        #expect(try enumeration("KodyUrzedowSkarbowych_v8-0E.xsd") == JPKEWPSchema.taxOfficeCodes)
        #expect(try enumeration("KodyKrajow_v10-0E.xsd") == JPKEWPSchema.countryCodes)
    }
}
