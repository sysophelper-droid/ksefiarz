import Foundation
import PDFKit
import SwiftData
import Testing
@testable import KsefiarzCore

// MARK: - Pomocnicze

private func day(_ text: String) -> Date { FA2Format.dateFormatter.date(from: text)! }

private func draftLine(_ rate: VATRate, net: Double = 100, name: String? = nil) -> InvoiceLineDraft {
    InvoiceLineDraft(name: name ?? "Pozycja \(rate.rawValue)", unitNetPrice: net, vatRate: rate)
}

private func makeDraft(
    _ lines: [InvoiceLineDraft],
    basis: VATExemptionBasis? = nil,
    correction: Bool = false
) -> InvoiceDraft {
    InvoiceDraft(
        invoiceNumber: "FV/1/12/2026",
        issueDate: day("2026-12-10"),
        sellerName: "ACME Sp. z o.o.", sellerNIP: "5260250274",
        sellerAddress: "ul. Prosta 1, 00-001 Warszawa",
        buyerName: "Kontrahent S.A.", buyerNIP: "1111111111",
        lines: lines,
        exemptionBasis: basis,
        correction: correction ? InvoiceCorrectionInfo(
            originalNumber: "FV/9/11/2026", originalIssueDate: day("2026-11-10"),
            originalKsefNumber: nil, reason: "Zwrot"
        ) : nil
    )
}

private func makeSale(_ lines: [(rate: String, net: Double, vat: Double)], number: String = "FV/1/12/2026") -> Invoice {
    let net = lines.reduce(0) { $0 + $1.net }
    let vat = lines.reduce(0) { $0 + $1.vat }
    let invoice = Invoice(
        invoiceNumber: number, issueDate: day("2026-12-10"),
        sellerName: "ACME Sp. z o.o.", sellerNIP: "5260250274",
        sellerAddress: "ul. Prosta 1, 00-001 Warszawa",
        buyerName: "Kontrahent S.A.", buyerNIP: "1111111111",
        netAmount: net, vatAmount: vat, grossAmount: net + vat, kind: .sales
    )
    invoice.lines = lines.enumerated().map { offset, line in
        InvoiceLine(
            index: offset + 1, name: "Pozycja \(line.rate)", unitNetPrice: line.net,
            netAmount: line.net, vatRate: line.rate, vatAmount: line.vat
        )
    }
    return invoice
}

private let v7Options = JPKV7Options(
    year: 2026, month: 12, sellerNIP: "5260250274", sellerName: "ACME Sp. z o.o.",
    email: "biuro@acme.pl", taxOfficeCode: "1219"
)

private let jpkFAOptions = JPKFAOptions(
    dateFrom: day("2026-12-01"), dateTo: day("2026-12-31"),
    sellerNIP: "5260250274", sellerName: "ACME Sp. z o.o.", taxOfficeCode: "1219",
    wojewodztwo: "MAZOWIECKIE", powiat: "Warszawa", gmina: "Warszawa",
    nrDomu: "1", miejscowosc: "Warszawa", kodPocztowy: "00-001"
)

/// Po jednej fakturze na każdy kod FA(3) — kwota netto jest inna dla każdego.
private func salesForEveryCode() -> [Invoice] {
    VATRate.allCases.filter { $0.fa3Code != nil }.enumerated().map { offset, rate in
        let net = Double((offset + 1) * 100)
        return makeSale(
            [(rate.rawValue, net, (net * rate.multiplier * 100).rounded() / 100)],
            number: "FV/\(offset + 1)/12/2026"
        )
    }
}

private let statutoryBasis = VATExemptionBasis(kind: .act, text: "art. 113 ust. 1 i 9 ustawy o VAT")

// MARK: - Słownik

@Suite("Słownik stawek VAT FA(3)")
struct VATRateDictionaryTests {

    @Test("Słownik obejmuje dokładnie 14 kodów TStawkaPodatku")
    func fa3Dictionary() {
        let codes = Set(VATRate.allCases.compactMap(\.fa3Code))
        #expect(codes == ["23", "22", "8", "7", "5", "4", "3", "0 KR", "0 WDT",
                          "0 EX", "zw", "oo", "np I", "np II"])
    }

    @Test("Zapisane wartości są rozpoznawane, a dawne „0” oznacza krajowe 0%", arguments: [
        ("0", VATRate.zero), ("0%", .zero), ("0 KR", .zero), ("0 kr", .zero),
        ("0 WDT", .zeroIntraCommunity), ("0 EX", .zeroExport),
        ("23", .standard), ("23,00%", .standard), ("22", .standardHistorical),
        ("6.5", .rrHistorical), ("6,5", .rrHistorical), ("7", .rr),
        ("zw", .exempt), ("ZW.", .exempt), ("oo", .reverseCharge),
        ("np I", .outsideCountry), ("np II", .outsideCountryEUService),
        ("np", .outsideCountryUnspecified),
    ])
    func recognized(text: String, rate: VATRate) {
        #expect(VATRate.recognized(text) == rate)
        #expect(VATRate(stored: text) == rate)
    }

    @Test("Nieznana stawka nie zamienia się w 23%", arguments: ["19", "", "abc", "0 XX", "nan"])
    func unknown(text: String) {
        #expect(VATRate.recognized(text) == nil)
        #expect(VATRate(stored: text) == .unrecognized)
        #expect(VATRate(stored: text).multiplier == 0)
        #expect(VATRate.displayName(stored: text) == text)
    }

    @Test("Wybór stawek: nowa faktura bez kodów zagranicznych, dokument zachowuje własne")
    func choices() {
        #expect(VATRate.choices(current: .standard) == [.standard, .reducedFirst, .reducedSecond, .zero, .exempt])
        let correction = VATRate.choices(documentRates: [.zeroIntraCommunity], current: .standard)
        #expect(correction.contains(.zeroIntraCommunity))
        #expect(!correction.contains(.zeroExport))
        // „np” z FA(2) trzeba doprecyzować, więc lista podsuwa oba warianty.
        let legacy = VATRate.choices(documentRates: [.outsideCountryUnspecified], current: .outsideCountryUnspecified)
        #expect(legacy.contains(.outsideCountry) && legacy.contains(.outsideCountryEUService))
        #expect(VATRate.choices(current: .unrecognized).contains(.unrecognized))
        #expect(VATRate.choices(base: VATRate.flatRateRefunds, current: .rr) == [.rr, .rrHistorical])
    }
}

// MARK: - FA(3)

@Suite("FA(3) — kody stawek, sumy i podstawa zwolnienia")
struct FA3RatesAndExemptionTests {

    @Test("Każdy kod trafia do P_12 i właściwej sumy", arguments: [
        (VATRate.standard, "P_13_1"), (.standardHistorical, "P_13_1"),
        (.reducedFirst, "P_13_2"), (.rr, "P_13_2"), (.reducedSecond, "P_13_3"),
        (.taxiFlatRate, "P_13_4"), (.taxiFlatRateStatutory, "P_13_4"),
        (.zero, "P_13_6_1"), (.zeroIntraCommunity, "P_13_6_2"), (.zeroExport, "P_13_6_3"),
        (.exempt, "P_13_7"), (.outsideCountry, "P_13_8"),
        (.outsideCountryEUService, "P_13_9"), (.reverseCharge, "P_13_10"),
    ])
    func sums(rate: VATRate, field: String) throws {
        let xml = FA2XMLGenerator.generateXML(for: makeDraft([draftLine(rate)], basis: statutoryBasis))
        #expect(xml.contains("<P_12>\(rate.rawValue)</P_12>"))
        #expect(xml.contains("<\(field)>100.00</\(field)>"))
        #expect(xml.components(separatedBy: "<P_13_").count == 2)
        // P_18 dla odwrotnego obciążenia (krajowego i usług z art. 100).
        let reverse = rate == .reverseCharge || rate == .outsideCountryEUService
        #expect(xml.contains("<P_18>\(reverse ? 1 : 2)</P_18>"))
        // Odczyt zwraca ten sam kod.
        #expect(try FA2XMLParser.parse(xml: xml).lines.first?.vatRate == rate.rawValue)
    }

    @Test("Waluta obca: podatek taksówek ma przeliczenie P_14_4W")
    func taxiForeignCurrency() {
        var draft = makeDraft([draftLine(.taxiFlatRate)])
        draft.currency = "EUR"
        draft.exchangeRate = 4
        let xml = FA2XMLGenerator.generateXML(for: draft)
        #expect(xml.contains("<P_14_4>4.00</P_14_4>"))
        #expect(xml.contains("<P_14_4W>16.00</P_14_4W>"))
    }

    @Test("Pozycja „zw” daje P_19 i dokładnie jedną podstawę", arguments: VATExemptionBasis.Kind.allCases)
    func exemption(kind: VATExemptionBasis.Kind) throws {
        let basis = VATExemptionBasis(kind: kind, text: "  przepis A & B\n ust. 1 ")
        let draft = makeDraft([draftLine(.exempt), draftLine(.standard)], basis: basis)
        #expect(InvoiceValidator.validate(draft).isEmpty)
        let xml = FA2XMLGenerator.generateXML(for: draft)
        #expect(xml.contains("<P_19>1</P_19>"))
        #expect(xml.contains("<P_19\(kind.rawValue)>przepis A &amp; B ust. 1</P_19\(kind.rawValue)>"))
        #expect(!xml.contains("P_19N"))
        for other in VATExemptionBasis.Kind.allCases where other != kind {
            #expect(!xml.contains("<P_19\(other.rawValue)>"))
        }
        let parsed = try FA2XMLParser.parse(xml: xml)
        #expect(parsed.exemptionBasis == VATExemptionBasis(kind: kind, text: "przepis A & B ust. 1"))
        #expect(Invoice(from: parsed, kind: .sales).exemptionBasis == parsed.exemptionBasis)
    }

    @Test("Bez pozycji „zw” jest P_19N, nawet gdy podstawa jest wpisana")
    func noExemption() throws {
        let draft = makeDraft([draftLine(.standard), draftLine(.zero)], basis: statutoryBasis)
        #expect(draft.effectiveExemptionBasis == nil)
        let xml = FA2XMLGenerator.generateXML(for: draft)
        #expect(xml.contains("<P_19N>1</P_19N>"))
        #expect(!xml.contains("<P_19>"))
        #expect(try FA2XMLParser.parse(xml: xml).exemptionBasis == nil)
    }

    @Test("Walidator blokuje brak podstawy i zbyt długą treść")
    func exemptionValidation() {
        let lines = [draftLine(.exempt)]
        #expect(InvoiceValidator.validate(makeDraft(lines)) == [.missingExemptionBasis])
        #expect(InvoiceValidator.validate(makeDraft(lines, basis: .init(text: " \n "))) == [.missingExemptionBasis])
        #expect(InvoiceValidator.validate(makeDraft(lines, basis: .init(text: String(repeating: "a", count: 257))))
            == [.exemptionBasisTooLong])
        #expect(InvoiceValidator.validate(makeDraft(lines, basis: statutoryBasis)).isEmpty)
    }

    @Test("Walidator blokuje stawki, których FA(3) nie zapisze")
    func rateValidation() {
        #expect(InvoiceValidator.validate(makeDraft([draftLine(.unrecognized, name: "X")])) == [.unrecognizedLineVATRate(1)])
        #expect(InvoiceValidator.validate(makeDraft([draftLine(.outsideCountryUnspecified)])) == [.ambiguousOutsideCountryRate(1)])
        #expect(InvoiceValidator.validate(makeDraft([draftLine(.rr)])) == [.invalidStandardInvoiceRate(1)])
        // Korekta historycznej faktury z 7% zachowuje stawkę; 6,5% nigdy.
        #expect(InvoiceValidator.validate(makeDraft([draftLine(.rr)], correction: true)).isEmpty)
        #expect(InvoiceValidator.validate(makeDraft([draftLine(.rrHistorical)], correction: true)) == [.invalidStandardInvoiceRate(1)])
        // Pozycja OSS nie używa polskiej stawki.
        var oss = draftLine(.unrecognized, name: "OSS")
        oss.ossRate = 19
        #expect(InvoiceValidator.validate(makeDraft([oss])).isEmpty)
        // Wartość spoza słownika nigdy nie trafia do P_12.
        #expect(!FA2XMLGenerator.generateXML(for: makeDraft([draftLine(.rrHistorical)])).contains("<P_12>"))
    }

    @Test("Faktura bez pozycji z VAT innym niż 23% jest blokowana zamiast cichej stawki podstawowej")
    func linelessDraft() {
        var draft = makeDraft([])
        draft.netAmount = 100; draft.vatAmount = 23; draft.grossAmount = 123
        #expect(InvoiceValidator.validate(draft).isEmpty)
        draft.vatAmount = 0; draft.grossAmount = 100
        #expect(InvoiceValidator.validate(draft) == [.linesRequiredForVATRate])
    }

    @Test("Korekta i edycja zachowują „0 WDT”, „np II” oraz podstawę zwolnienia")
    func correctionKeepsRates() {
        let original = makeSale([("0 WDT", 100, 0), ("np II", 50, 0), ("zw", 10, 0)])
        original.exemptionBasis = statutoryBasis
        let draft = InvoiceDraft(from: original)
        #expect(draft.lines.map(\.vatRate) == [.zeroIntraCommunity, .outsideCountryEUService, .exempt])
        #expect(draft.vatAmount == 0)
        #expect(draft.exemptionBasis == statutoryBasis)
        let copy = InvoicePreset(draft: draft).draft()
        #expect(copy.lines.map(\.vatRate) == draft.lines.map(\.vatRate))
        #expect(copy.exemptionBasis == statutoryBasis)
    }

    @Test("FA(2): rodzaj „0” i „np” wynika z wypełnionego pola sumy")
    func fa2Rates() throws {
        func parsedRate(_ rate: String, _ sums: String) throws -> String? {
            let xml = FA2XMLGenerator.generateXML(for: makeDraft([draftLine(.zero)]))
                .replacingOccurrences(of: "<P_12>0 KR</P_12>", with: "<P_12>\(rate)</P_12>")
                .replacingOccurrences(of: "<P_13_6_1>100.00</P_13_6_1>", with: sums)
            return try FA2XMLParser.parse(xml: xml).lines.first?.vatRate
        }
        #expect(try parsedRate("0", "<P_13_6_1>100.00</P_13_6_1>") == "0 KR")
        #expect(try parsedRate("0", "<P_13_6_2>100.00</P_13_6_2>") == "0 WDT")
        #expect(try parsedRate("0", "<P_13_6_3>100.00</P_13_6_3>") == "0 EX")
        #expect(try parsedRate("0", "<P_13_6_1>50.00</P_13_6_1><P_13_6_2>50.00</P_13_6_2>") == "0 KR")
        #expect(try parsedRate("np", "<P_13_9>100.00</P_13_9>") == "np II")
        #expect(try parsedRate("np", "") == "np")
        #expect(try parsedRate("19", "") == "19")
    }

    @Test("Podstawa zwolnienia starszych faktur jest odczytywana z zachowanego XML")
    func basisFromRawXML() {
        let invoice = makeSale([("zw", 100, 0)])
        #expect(invoice.documentExemptionBasis == nil)
        invoice.rawXmlContent = FA2XMLGenerator.generateXML(for: makeDraft([draftLine(.exempt)], basis: statutoryBasis))
        #expect(invoice.exemptionBasis == nil)
        #expect(invoice.documentExemptionBasis == statutoryBasis)
        // Dokument z dawnym P_19N nie dostaje zmyślonej podstawy.
        invoice.rawXmlContent = FA2XMLGenerator.generateXML(for: makeDraft([draftLine(.standard)]))
        #expect(invoice.documentExemptionBasis == nil)
    }

    @Test("Konwersja proformy z pozycją „zw” wymaga podstawy dopiero na fakturze")
    func proformaConversion() {
        let proforma = ProformaDraft(
            proformaNumber: "PF/1", issueDate: day("2026-12-10"),
            sellerName: "ACME Sp. z o.o.", sellerNIP: "5260250274",
            sellerAddress: "ul. Prosta 1, 00-001 Warszawa",
            buyerName: "Kontrahent S.A.", buyerNIP: "1111111111",
            lines: [draftLine(.exempt)]
        )
        #expect(ProformaValidator.validate(proforma).isEmpty)
        var invoice = proforma.invoiceDraft(issueDate: day("2026-12-11"))
        invoice.invoiceNumber = "FV/2"
        #expect(InvoiceValidator.validate(invoice) == [.missingExemptionBasis])
        var unknown = proforma
        unknown.lines = [draftLine(.unrecognized, name: "X")]
        #expect(ProformaValidator.validate(unknown) == [.unrecognizedLineVATRate(1)])
    }
}

// MARK: - Ewidencje i eksporty

@Suite("Stawki FA(3) w JPK_V7, JPK_FA, VAT-UE i WAPRO")
struct VATRateRegistersTests {

    @Test("JPK_V7: kody trafiają do K_10–K_13, K_21, K_22, a K_12 jest częścią K_11")
    func v7Buckets() {
        let invoice = makeSale([
            ("zw", 10, 0), ("np I", 20, 0), ("np II", 30, 0), ("0", 40, 0), ("0 KR", 1, 0),
            ("0 WDT", 50, 0), ("0 EX", 60, 0), ("22", 100, 22), ("7", 200, 14),
        ])
        let result = JPKV7Generator.generate(invoices: [invoice], options: v7Options)
        for expected in [
            "<K_10>10.00</K_10>", "<K_11>50.00</K_11>", "<K_12>30.00</K_12>",
            "<K_13>41.00</K_13>", "<K_17>200.00</K_17>", "<K_18>14.00</K_18>",
            "<K_19>100.00</K_19>", "<K_20>22.00</K_20>", "<K_21>50.00</K_21>", "<K_22>60.00</K_22>",
            "<P_10>10</P_10>", "<P_11>50</P_11>", "<P_12>30</P_12>", "<P_13>41</P_13>",
            "<P_21>50</P_21>", "<P_22>60</P_22>",
            // Bez podwójnego liczenia P_12: 10+50+41+200+100+50+60.
            "<P_37>511</P_37>", "<P_38>36</P_38>",
        ] {
            #expect(result.xml.contains(expected), "brak \(expected)")
        }
        #expect(result.salesNetTotal == 511)
        #expect(result.outputVAT == 36)
        #expect(result.warnings.isEmpty)
    }

    @Test("JPK_V7: przypadki bez pola dają jawne ostrzeżenie zamiast K_19", arguments: [
        ("oo", 0.0, "odwrotne obciążenie"), ("4", 4.0, "taksówek"), ("3", 3.0, "taksówek"),
        ("6.5", 6.5, "6,5%"), ("19", 19.0, "nieznana stawka „19”"),
    ])
    func v7Unassigned(rate: String, vat: Double, text: String) {
        let result = JPKV7Generator.generate(
            invoices: [makeSale([(rate, 100, vat), (rate, 100, vat)])], options: v7Options
        )
        #expect(!result.xml.contains("<K_"))
        #expect(result.outputVAT == 0 && result.salesNetTotal == 0)
        let warnings = result.warnings.filter { $0.contains(text) }
        #expect(warnings.count == 1) // raz na fakturę, z sumą kwot
        #expect(warnings.first?.contains("200.00") == true)
    }

    @Test("JPK_V7: „np” z FA(2) idzie do K_11 z prośbą o sprawdzenie K_12")
    func v7UnspecifiedOutside() {
        let result = JPKV7Generator.generate(invoices: [makeSale([("np", 100, 0)])], options: v7Options)
        #expect(result.xml.contains("<K_11>100.00</K_11>"))
        #expect(!result.xml.contains("<K_12>"))
        #expect(result.warnings.contains { $0.contains("K_12") })
    }

    @Test("Prognoza VAT używa tych samych kwot i ostrzeżeń co JPK_V7")
    func forecastConsistency() {
        let invoices = salesForEveryCode() + [makeSale([("19", 100, 19)], number: "FV/OBCA")]
        let jpk = JPKV7Generator.generate(invoices: invoices, options: v7Options)
        let forecast = TaxCalendarEngine.snapshot(
            invoices: invoices, taxForm: .kpir, defaultRyczaltRate: .r8_5,
            incomeTaxMethod: .linear, incomeTaxCycle: .monthly, vatCycle: .monthly,
            now: day("2026-12-20")
        ).forecast
        #expect(forecast.outputVAT == jpk.outputVAT)
        #expect(Set(forecast.warnings) == Set(jpk.warnings))
    }

    @Test("JPK_FA: kody FA(3) są zawężane do słownika P_12, a P_19A–C niosą podstawę")
    func jpkFA() {
        let invoice = makeSale([
            ("0 KR", 1, 0), ("0 WDT", 2, 0), ("0 EX", 4, 0), ("np I", 10, 0), ("np II", 20, 0), ("zw", 5, 0),
        ])
        invoice.exemptionBasis = VATExemptionBasis(kind: .directive, text: "art. 132 ust. 1 lit. c dyrektywy")
        let result = JPKFAGenerator.generate(invoices: [invoice], options: jpkFAOptions)
        #expect(result.xml.contains("<P_13_6>7.00</P_13_6>"))
        #expect(result.xml.contains("<P_13_5>30.00</P_13_5>"))
        #expect(result.xml.components(separatedBy: "<P_12>0</P_12>").count == 4)
        #expect(result.xml.components(separatedBy: "<P_12>np</P_12>").count == 3)
        #expect(result.xml.contains("<P_18>true</P_18>"))
        #expect(result.xml.contains("<P_19>true</P_19>\n    <P_19B>art. 132 ust. 1 lit. c dyrektywy</P_19B>"))
        #expect(!result.xml.contains("<P_13_1>"))
        #expect(result.warnings.isEmpty)
    }

    @Test("JPK_FA: nieznana stawka nie trafia do P_13_1")
    func jpkFAUnknown() {
        let result = JPKFAGenerator.generate(invoices: [makeSale([("19", 100, 19)])], options: jpkFAOptions)
        #expect(!result.xml.contains("<P_13_"))
        #expect(result.warnings.contains { $0.contains("nieznana stawka „19”") })
    }

    @Test("VAT-UE: „0 WDT” to towar, „np II” usługa, a krajowe „0 KR” nie wchodzi")
    func vatUE() {
        let invoice = makeSale([("0 WDT", 100, 0), ("np II", 200, 0), ("0 KR", 400, 0), ("0 EX", 800, 0)])
        invoice.buyerNIP = "DE123456789"
        let result = VATUEGenerator.generate(invoices: [invoice], options: VATUEOptions(
            year: 2026, month: 12, sellerNIP: "5260250274", sellerName: "ACME", taxOfficeCode: "1219"
        ))
        #expect(result.totalWDT == 100)
        #expect(result.totalServices == 200)
        #expect(result.warnings.contains { $0.contains("krajową stawką 0%") })
    }

    @Test("WAPRO: KOD_VAT pochodzi ze słownika formatu, uproszczenia są zgłaszane")
    func wapro() throws {
        let invoice = makeSale([("0 KR", 1, 0), ("0 WDT", 2, 0), ("np II", 3, 0), ("oo", 4, 0), ("zw", 5, 0)])
        let result = try WaproXMLExporter.export(invoices: [invoice])
        let xml = try XMLDocument(data: result.data)
        let codes = try xml.nodes(forXPath: "//POZYCJA_DOKUMENTU/KOD_VAT").compactMap(\.stringValue)
        #expect(codes == ["0", "0", "NP", "NP", "ZW"])
        let sums = try xml.nodes(forXPath: "//VAT/STAWKA/NETTO").compactMap(\.stringValue)
        #expect(sums == ["3.00", "7.00", "5.00"])
        #expect(result.warnings.count == 3)
    }

    @Test("Import CSV: „0” to krajowe 0%, kody FA(3) i nieznane stawki są zachowane")
    func bulkImport() {
        func plan(rate: String, vat: String = "") -> BulkImportPlan {
            let sheet = TabularSheet(name: "Faktury", rows: [
                ["Numer", "Data", "Kontrahent", "Netto", "VAT", "Brutto", "Pozycja", "Netto pozycji", "Stawka", "VAT pozycji"],
                ["FV/1", "2026-12-10", "Klient", "100", "0", "100", "Pozycja", "100", rate, vat],
            ])
            return BulkImportEngine.plan(
                sheet: sheet, entity: .invoices,
                mapping: [.invoiceNumber: 0, .invoiceIssueDate: 1, .invoiceContractorName: 2,
                          .invoiceNet: 3, .invoiceVAT: 4, .invoiceGross: 5, .lineName: 6,
                          .lineNet: 7, .lineVATRate: 8, .lineVAT: 9],
                options: .init(company: .init(name: "Moja Firma", nip: "5260250274"))
            )
        }
        func importedRate(_ rate: String, vat: String = "") -> String? {
            plan(rate: rate, vat: vat).invoices.first?.lines.first?.vatRate
        }
        #expect(importedRate("0") == "0 KR")
        #expect(importedRate("0%") == "0 KR")
        #expect(importedRate("0 WDT") == "0 WDT")
        #expect(importedRate("np II") == "np II")
        #expect(importedRate("zwolniona") == "zw")
        #expect(importedRate("19%") == "19")
        #expect(plan(rate: "19%").issues.contains { $0.message.contains("spoza słownika") })
        #expect(importedRate("") == "23")
        #expect(importedRate("", vat: "0") == "")
    }
}

// MARK: - PDF

@Suite("Wydruk — podstawa zwolnienia i odwrotne obciążenie")
struct VATTaxNotesPDFTests {

    @Test("Adnotacje w wersji polskiej i dwujęzycznej")
    func notes() {
        let invoice = makeSale([("zw", 100, 0), ("oo", 50, 0)])
        invoice.exemptionBasis = statutoryBasis
        #expect(InvoicePDFTaxNotes.notes(for: invoice, labels: .init(bilingual: false)) == [
            "Podstawa zwolnienia z VAT: art. 113 ust. 1 i 9 ustawy o VAT", "Odwrotne obciążenie",
        ])
        #expect(InvoicePDFTaxNotes.notes(for: invoice, labels: .init(bilingual: true)) == [
            "Podstawa zwolnienia z VAT / VAT exemption basis: art. 113 ust. 1 i 9 ustawy o VAT",
            "Odwrotne obciążenie / Reverse charge",
        ])
        invoice.documentTypeRaw = "PRO"
        #expect(InvoicePDFTaxNotes.notes(for: invoice, labels: .init(bilingual: false)).isEmpty)
        #expect(InvoicePDFTaxNotes.notes(for: makeSale([("23", 100, 23)]), labels: .init(bilingual: true)).isEmpty)
    }

    @MainActor
    @Test("Podstawa zwolnienia jest czytelna w wygenerowanym PDF", arguments: [false, true])
    func rendered(bilingual: Bool) throws {
        let invoice = makeSale([("zw", 100, 0), ("0 KR", 50, 0)])
        invoice.exemptionBasis = statutoryBasis
        let data = try #require(InvoicePDFGenerator.pdfData(for: invoice, bilingual: bilingual, branding: .classic))
        let text = try #require(PDFDocument(data: data)?.string)
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        #expect(text.contains("art. 113 ust. 1 i 9 ustawy o VAT"))
        #expect(text.contains("VAT exemption basis") == bilingual)
        #expect(text.contains("0%"))
    }
}

// MARK: - Migracja danych

@Suite("Migracja stawki „0” → „0 KR” z bazy i kopii w wersji 14")
struct VATRateMigrationTests {

    /// Pliki zapisane kodem sprzed wprowadzenia słownika FA(3).
    private func fixture(_ name: String) throws -> URL {
        try #require(Bundle.module.url(forResource: "Fixtures/\(name)", withExtension: nil))
    }

    private func checkSale(_ sale: Invoice) {
        let draft = InvoiceDraft(from: sale)
        #expect(draft.lines.map(\.vatRate) == [.zero, .standard, .exempt])
        let xml = FA2XMLGenerator.generateXML(for: draft)
        #expect(xml.contains("<P_12>0 KR</P_12>"))
        #expect(!xml.contains("<P_12>0</P_12>"))
        #expect(xml.contains("<P_13_6_1>100.00</P_13_6_1>"))
        // Stara faktura „zw” nie ma podstawy — aplikacja jej nie zgaduje.
        #expect(sale.exemptionBasis == nil)
        #expect(InvoiceValidator.validate(draft) == [.missingExemptionBasis])
        var november = v7Options
        november.month = 11
        let jpk = JPKV7Generator.generate(invoices: [sale], options: november)
        #expect(jpk.xml.contains("<K_13>100.00</K_13>"))
        #expect(jpk.xml.contains("<K_10>250.00</K_10>"))
        #expect(jpk.warnings.isEmpty)
    }

    private func checkRR(_ rr: Invoice) {
        #expect(rr.sortedLines.map(\.vatRate) == ["7", "6.5"])
        let xml = FA2XMLGenerator.generateXML(for: InvoiceDraft(from: rr))
        #expect(xml.contains("<P_9>7</P_9>"))
        #expect(xml.contains("<P_9>6.5</P_9>"))
    }

    @MainActor
    @Test("Baza z poprzedniej wersji otwiera się i „0” działa jak krajowe 0%")
    func database() throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "ksefiarz-migracja-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = directory.appending(path: "Ksefiarz.store")
        try FileManager.default.copyItem(at: try fixture("baza-v14.store"), to: store)

        let schema = Schema([Invoice.self, PaymentRecord.self, Contractor.self, Product.self,
                             BankAccount.self, InvoiceTemplate.self, RecurringInvoice.self,
                             SyncRun.self, Proforma.self, ProformaLine.self])
        let container = try ModelContainer(
            for: schema, configurations: [ModelConfiguration(schema: schema, url: store)]
        )
        let context = container.mainContext
        let invoices = try context.fetch(FetchDescriptor<Invoice>())
        #expect(invoices.count == 2)
        let sale = try #require(invoices.first { $0.kind == .sales })
        #expect(sale.sortedLines.first?.vatRate == "0") // dane nie są przepisywane
        checkSale(sale)
        checkRR(try #require(invoices.first { $0.isRR }))

        let product = try #require(context.fetch(FetchDescriptor<Product>()).first)
        #expect(product.basePriceVatRate == .zero && product.purchasePriceVatRate == .zero)
        let proforma = try #require(context.fetch(FetchDescriptor<Proforma>()).first)
        #expect(proforma.invoiceDraft().lines.first?.vatRate == .zero)
        let template = try #require(context.fetch(FetchDescriptor<InvoiceTemplate>()).first)
        #expect(try JSONDecoder().decode(InvoicePreset.self, from: template.presetData).draft().lines.first?.vatRate == .zero)

        // Nowe pole daje się zapisać w zmigrowanej bazie.
        sale.exemptionBasis = statutoryBasis
        try context.save()
        #expect(InvoiceValidator.validate(InvoiceDraft(from: sale)).isEmpty)
    }

    @Test("Kopia zapasowa w wersji 14 odtwarza „0” jako krajowe 0%")
    func backup() throws {
        let file = try BackupService.decode(Data(contentsOf: fixture("kopia-v14.json")))
        #expect(file.version == 14)
        for entry in file.invoices {
            let invoice = BackupService.makeInvoice(from: entry)
            invoice.lines = BackupService.makeLines(for: entry)
            if invoice.isRR { checkRR(invoice) } else { checkSale(invoice) }
        }
        let productEntry = try #require(file.products?.first)
        let product = BackupService.makeProduct(from: productEntry)
        #expect(product.basePriceVatRate == .zero)
        let proformaEntry = try #require(file.proformas?.first)
        #expect(BackupService.makeProformaLines(for: proformaEntry).map { VATRate(stored: $0.vatRate) } == [.zero])
        let templateEntry = try #require(file.invoiceTemplates?.first)
        let template = try #require(BackupService.makeTemplate(from: templateEntry))
        #expect(try JSONDecoder().decode(InvoicePreset.self, from: template.presetData).draft().lines.first?.vatRate == .zero)
        #expect(file.recurringInvoices?.compactMap(BackupService.makeSchedule(from:)).count == 1)
    }

    @Test("Kopia w wersji 15 przenosi podstawę zwolnienia i kody stawek")
    func roundTrip() throws {
        let invoice = makeSale([("zw", 100, 0), ("0 WDT", 50, 0)])
        invoice.exemptionBasis = VATExemptionBasis(kind: .other, text: "inna podstawa")
        let file = try BackupService.decode(BackupService.makeBackup(invoices: [invoice], settings: [:]))
        #expect(file.version == 15)
        let entry = try #require(file.invoices.first)
        #expect(BackupService.makeInvoice(from: entry).exemptionBasis == invoice.exemptionBasis)
        #expect(BackupService.makeLines(for: entry).map(\.vatRate) == ["zw", "0 WDT"])
        #expect(BackupService.backedUpSettingsKeys.contains(AppSettingsKeys.exemptionBasisKind))
        #expect(BackupService.backedUpSettingsKeys.contains(AppSettingsKeys.exemptionBasisText))
    }
}

// MARK: - Zgodność z oficjalnymi XSD (opcjonalnie)

/// Walidacja `xmllint` prawdziwych wyników generatorów. Schematów nie ma
/// w repozytorium (importy trzeba przestawić na kopie lokalne), więc każdy
/// test włącza się ścieżką do pliku XSD w zmiennej środowiskowej.
@Suite("Zgodność z XSD — stawki i zwolnienia")
struct VATRateSchemaTests {

    private static let environment = ProcessInfo.processInfo.environment

    private func validate(_ xml: String, variable: String, label: String) throws {
        let schema = try #require(Self.environment[variable])
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).xml")
        try Data(xml.utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xmllint")
        process.arguments = ["--nonet", "--noout", "--schema", schema, file.path]
        let output = Pipe()
        process.standardError = output
        try process.run()
        let message = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        #expect(process.terminationStatus == 0, "\(label): \(message)")
    }

    @Test("FA(3): każdy kod, trzy podstawy zwolnienia, faktura mieszana i korekta",
          .enabled(if: environment["KSEF_XSD_FA3"] != nil))
    func fa3() throws {
        var drafts: [(String, InvoiceDraft)] = VATRate.allCases.filter { $0.fa3Code != nil }.map {
            ($0.rawValue, makeDraft([draftLine($0)], basis: statutoryBasis, correction: $0 == .rr))
        }
        for kind in VATExemptionBasis.Kind.allCases {
            drafts.append(("zw \(kind.elementName)", makeDraft([draftLine(.exempt)], basis: .init(kind: kind, text: "przepis & podstawa"))))
        }
        drafts.append(("23+zw", makeDraft([draftLine(.standard), draftLine(.exempt)], basis: statutoryBasis)))
        drafts.append(("wszystkie", makeDraft(
            VATRate.allCases.filter { $0.fa3Code != nil }.map { draftLine($0) }, basis: statutoryBasis, correction: true
        )))
        drafts.append(("korekta 0 WDT+zw", makeDraft(
            [draftLine(.zeroIntraCommunity, net: -100), draftLine(.exempt, net: -50)], basis: statutoryBasis, correction: true
        )))
        for (label, draft) in drafts {
            #expect(InvoiceValidator.validate(draft).isEmpty, "\(label)")
            try validate(FA2XMLGenerator.generateXML(for: draft), variable: "KSEF_XSD_FA3", label: label)
        }
    }

    /// Ewidencja grudnia z deklaracją — po jednej fakturze na każdy kod.
    private func checkV7(_ variant: JPKV7Variant, year: Int, variable: String) throws {
        let invoices = salesForEveryCode()
        invoices.forEach { $0.issueDate = day("\(year)-12-10") }
        var options = v7Options
        options.variant = variant
        options.year = year
        let result = JPKV7Generator.generate(invoices: invoices, options: options)
        #expect(result.hasDeclaration && result.salesCount == 14)
        try validate(result.xml, variable: variable, label: variable)
    }

    @Test("JPK_V7M(3) z wierszami dla każdego kodu", .enabled(if: environment["KSEF_XSD_V7M"] != nil))
    func v7m() throws { try checkV7(.monthly, year: 2026, variable: "KSEF_XSD_V7M") }

    @Test("JPK_V7K(3) z wierszami dla każdego kodu", .enabled(if: environment["KSEF_XSD_V7K"] != nil))
    func v7k() throws { try checkV7(.quarterly, year: 2026, variable: "KSEF_XSD_V7K") }

    @Test("JPK_V7M(2) dla okresów sprzed lutego 2026", .enabled(if: environment["KSEF_XSD_V7M2"] != nil))
    func v7m2() throws { try checkV7(.monthly, year: 2025, variable: "KSEF_XSD_V7M2") }

    @Test("JPK_V7K(2) dla okresów sprzed lutego 2026", .enabled(if: environment["KSEF_XSD_V7K2"] != nil))
    func v7k2() throws { try checkV7(.quarterly, year: 2025, variable: "KSEF_XSD_V7K2") }

    @Test("JPK_FA(4) z wierszami dla każdego kodu", .enabled(if: environment["KSEF_XSD_JPKFA"] != nil))
    func jpkFA() throws {
        let invoices = salesForEveryCode()
        invoices.forEach { $0.exemptionBasis = $0.hasExemptLines ? statutoryBasis : nil }
        let result = JPKFAGenerator.generate(invoices: invoices, options: jpkFAOptions)
        #expect(result.lineCount == 14 && result.warnings.isEmpty)
        try validate(result.xml, variable: "KSEF_XSD_JPKFA", label: "JPK_FA")
    }
}
