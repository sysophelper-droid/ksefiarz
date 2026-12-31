import Foundation
import Testing
@testable import KsefiarzCore

@Suite("Znaki w nowych dokumentach XML")
struct XMLGenerationSafetyTests {
    private let input = "Łódź\u{B}🚜\u{7F}i\u{85}Spółka\(Unicode.Scalar(0xFDD0)!)<?test dane?> & \"A\""
    private let expected = "Łódź 🚜 i Spółka <?test dane?> & \"A\""

    @Test("Znaki sterujące i nieznaki wszystkich płaszczyzn Unicode są zamieniane na spacje")
    func niedozwoloneZnaki() {
        var codes = (0...31).filter { ![9, 10, 13].contains($0) }
        codes += Array(0x7F...0x9F)
        codes += Array(0xFDD0...0xFDEF)
        for plane in 0...16 {
            codes += [plane * 0x10000 + 0xFFFE, plane * 0x10000 + 0xFFFF]
        }
        let text = codes.compactMap(Unicode.Scalar.init).map(String.init).joined()
        #expect(FA2XMLGenerator.escape(text) == String(repeating: " ", count: codes.count))
    }

    @Test("Zostają tabulatory, końce wiersza, litery polskie, emoji i znaki graniczne")
    func dozwoloneZnaki() {
        let text = "Łąka 🧑‍🌾\t\r\n!~\u{A0}\u{FDCF}\u{FDF0}\u{FFFD}\u{10000}\u{10FFFD}"
        #expect(FA2XMLGenerator.escape(text) == text)
        #expect(FA2XMLGenerator.escape("<>&\"'") == "&lt;&gt;&amp;&quot;&apos;")
    }

    @Test("FA(3) i FA_RR(1) oczyszczają pola i zapisują instrukcję jako zwykły tekst", arguments: ["VAT", "VAT_RR"])
    func faktury(type: String) throws {
        let draft = InvoiceDraft(
            invoiceNumber: "FV/1", issueDate: .now, sellerName: input, sellerNIP: "5260250274",
            sellerAddress: "Kraków 1", buyerName: "Nabywca", buyerNIP: "1111111111", buyerAddress: "Łódź 2",
            lines: [.init(name: input, unitNetPrice: 100, vatRate: type == "VAT_RR" ? .rr : .standard, rrQuality: "A")],
            notes: "Raz\tDwa\nTrzy", invoiceType: type
        )
        let xml = FA2XMLGenerator.generateXML(for: draft)
        let parsed = try FA2XMLParser.parse(xml: xml)
        #expect(parsed.sellerName == expected)
        #expect(parsed.lines.first?.name == expected)
        #expect(parsed.notes == draft.notes)
        #expect(parsed.documentType == type)
        #expect(xml.hasPrefix("<?xml version=\"1.0\" encoding=\"UTF-8\"?>"))
        #expect(!xml.contains("<?test"))
        #expect(draft.sellerName == input)
        #expect(Data(parsed.rawXML.utf8) == Data(xml.utf8))
    }

    @Test("JPK_FA, JPK_V7M, JPK_V7K i VAT-UE stosują ten sam filtr do danych podatnika")
    func deklaracje() throws {
        let nip = "5260250274"
        let fa = JPKFAGenerator.generate(invoices: [], options: .init(
            dateFrom: .now, dateTo: .now, sellerNIP: nip, sellerName: input, taxOfficeCode: "1219",
            wojewodztwo: "małopolskie", powiat: "Kraków", gmina: "Kraków",
            nrDomu: "1", miejscowosc: "Kraków", kodPocztowy: "30-001"
        ))
        let ue = VATUEGenerator.generate(invoices: [], options: .init(
            year: 2026, month: 6, sellerNIP: nip, sellerName: input, taxOfficeCode: "1219"
        ))
        let v7 = JPKV7Variant.allCases.map { variant in
            JPKV7Generator.generate(invoices: [], options: .init(
                variant: variant, year: 2026, month: 6, sellerNIP: nip, sellerName: input,
                email: "firma@example.com", taxOfficeCode: "1219"
            )).xml
        }
        for xml in [fa.xml, ue.xml] + v7 {
            let document = try SafeXML(Data(xml.utf8)).document()
            #expect(document.rootElement()?.stringValue?.contains(expected) == true)
            #expect(!xml.contains("<?test"))
        }
    }
}
