import Foundation
import Testing
@testable import KsefiarzCore

@Suite("Bezpieczny odczyt XML faktur i arkuszy")
struct SafeXMLTests {
    private let rejection = KSeFError.xmlParsingFailed("Deklaracja DOCTYPE jest niedozwolona w dokumencie XML.")

    private func invoice(prolog: String, name: String) -> String {
        """
        <?xml version='1.0' encoding='utf-8'?>
        <!-- komentarz przed dokumentem -->
        \(prolog)
        <f:Faktura xmlns:f="urn:faktura">
          <f:Podmiot1><f:Nazwa>\(name)</f:Nazwa></f:Podmiot1>
          <f:Podmiot2><f:Nazwa>A &amp; B</f:Nazwa></f:Podmiot2>
          <f:Fa><f:P_1>2026-07-16</f:P_1><f:P_2>FV/1</f:P_2><f:P_15>123.00</f:P_15>
            <f:P_19A>\(name)</f:P_19A>
          </f:Fa>
          <f:Zalacznik/>
        </f:Faktura>
        """
    }

    @Test("Prolog, komentarze, CDATA i prefiksy nie zmieniają danych ani oryginalnych bajtów")
    func poprawnaFaktura() throws {
        let name = "Łódź & Spółka <!DOCTYPE napis> 🛶"
        let xml = invoice(prolog: "<!-- <!DOCTYPE również tylko w komentarzu> -->",
                          name: "<![CDATA[\(name)]]>").replacingOccurrences(of: "\n", with: "\r\n")
        let data = Data(xml.utf8)
        let parsed = try FA2XMLParser.parse(data: data)
        #expect(parsed.sellerName == name)
        #expect(parsed.buyerName == "A & B")
        #expect(parsed.grossAmount == 123)
        #expect(FA2XMLParser.exemptionBasis(inXML: xml)?.text == name)
        #expect(try FA3AttachmentBlock.isPresent(in: data))
        #expect(Data(parsed.rawXML.utf8) == data)
    }

    @Test("Encje plikowe i HTTP są odrzucane już przy kontroli prologu, przed parsowaniem")
    func zasobyZewnetrzne() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try Data("Dane z pliku testowego".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        for uri in [file.absoluteString, "http://127.0.0.1:0/test.xml"] {
            let xml = invoice(prolog: "<!DOCTYPE f:Faktura [<!ENTITY z SYSTEM \"\(uri)\">]>", name: "&z;")
            let data = Data(xml.utf8)
            #expect(throws: rejection) { try SafeXML(data) }
            #expect(throws: rejection) { try FA2XMLParser.parse(data: data) }
            #expect(throws: rejection) { try FA3AttachmentBlock.isPresent(in: data) }
            #expect(FA2XMLParser.exemptionBasis(inXML: xml) == nil)
        }
        let include = "<xi:include xmlns:xi='http://www.w3.org/2001/XInclude' href='\(file.absoluteString)' parse='text'/>"
        let parsed = try FA2XMLParser.parse(xml: invoice(prolog: "", name: "Firma\(include)"))
        #expect(parsed.sellerName == "Firma")
    }

    @Test("Odrzucamy także puste DTD, zewnętrzne DTD oraz wielopoziomowe encje wewnętrzne")
    func dtd() throws {
        let chain = (1...80).map { "<!ENTITY e\($0) '&e\($0 - 1);'>" }.joined()
        for dtd in ["<!DOCTYPE f:Faktura>", "<!DOCTYPE f:Faktura SYSTEM 'http://127.0.0.1:0/test.dtd'>",
                    "<!DOCTYPE f:Faktura [<!ENTITY e0 'tekst'>\(chain)]>"] {
            let xml = invoice(prolog: dtd, name: "&e80;")
            #expect(throws: rejection) { try FA2XMLParser.parse(xml: "\u{FEFF}" + xml) }
        }
        let utf16 = try #require("<!DOCTYPE Faktura><Faktura/>".data(using: .utf16))
        #expect(throws: rejection) { try FA2XMLParser.parse(data: utf16) }
        let other = "<?xml version='1.0' encoding = 'UTF-7'?><Faktura/>"
        #expect(throws: KSeFError.self) { try SafeXML(Data(other.utf8)) }
    }

    @Test("XLSX nie ignoruje DTD nawet w opcjonalnej tabeli tekstów UTF-16")
    func arkusz() throws {
        var writer = ZipWriter()
        writer.addFile(path: "xl/workbook.xml", data: Data("<workbook><sheet name='Dane' id='s'/></workbook>".utf8))
        writer.addFile(path: "xl/_rels/workbook.xml.rels", data: Data("""
        <Relationships><Relationship Id="s" Target="sheet.xml"/></Relationships>
        """.utf8))
        writer.addFile(path: "xl/sharedStrings.xml", data: try #require("""
        <?xml version="1.0" encoding="UTF-16"?>
        <!DOCTYPE sst [<!ENTITY tekst "Firma">]><sst><si><t>&tekst;</t></si></sst>
        """.data(using: .utf16)))
        writer.addFile(path: "xl/sheet.xml", data: Data("""
        <worksheet><row><c><v>1</v></c></row><row><c><v>2</v></c></row></worksheet>
        """.utf8))
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).xlsx")
        try writer.finalized().write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(throws: TabularFileReaderError.invalidWorkbook("Deklaracja DOCTYPE jest niedozwolona w dokumencie XML.")) {
            try TabularFileReader.read(url: file)
        }
    }

    @Test("Obie drogi wysyłki blokują DTD przed pierwszym żądaniem HTTP")
    func odmowaWysylki() async throws {
        let transport = MockTransport()
        let service = KSeFService(environment: .test, nip: "1111111111", authToken: "test", transport: transport)
        let data = Data(invoice(prolog: "<!DOCTYPE f:Faktura>", name: "Firma").utf8)
        await #expect(throws: rejection) { try await service.sendInvoiceXML(data, offlineMode: true) }
        await #expect(throws: rejection) {
            try await service.sendInvoicesBatch(files: [.init(fileName: "FV.xml", content: data)], schema: .fa3)
        }
        #expect(transport.requests.isEmpty)
    }
}
