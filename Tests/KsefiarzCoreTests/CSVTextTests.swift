import Foundation
import Testing
@testable import KsefiarzCore

@Suite("Ochrona pól tekstowych CSV przed interpretacją jako formuły")
struct CSVTextTests {
    @Test("Prefiks, cudzysłów, separator i nowa linia pozostają wewnątrz jednego pola",
          arguments: ["=", "+", "-", "@", "\t", "\r", "\n", "\r\n", "＝", "＋", "－", "＠", "  =", "\u{FEFF}+"])
    func polaTekstowe(prefix: String) {
        let value = prefix + "tekst\";=1\nnowy wiersz"
        #expect(CSVText.field(value) == "\"'" + prefix + "tekst\"\";=1\nnowy wiersz\"")
    }

    @Test("Ponowny import CSV faktur usuwa tylko dodany apostrof i zachowuje ujemne kwoty oraz identyfikatory")
    func importFaktury() throws {
        let number = "5260250274-20260716-0123456789AB-CD"
        let invoice = makeTestInvoice(
            number: "-KOR/2", gross: -123, sellerName: "=A1;\"test\"", sellerNIP: "0123456789",
            buyerName: "'+Firma", ksefId: number
        )
        invoice.issueDate = try #require(FA2Format.dateFormatter.date(from: "2026-07-16"))
        invoice.paymentBankAccount = "@konto"
        let csv = InvoiceCSVExporter.csv(for: [invoice])
        #expect(csv.contains("\"'-KOR/2\";\(number);Zakup;2026-07-16;"))
        #expect(csv.contains(";\"'=A1;\"\"test\"\"\";0123456789;\"''+Firma\";"))
        #expect(csv.contains(";-100,00;-23,00;-123,00;"))
        #expect(csv.contains(";\"'@konto\""))
        let sheet = try TabularFileReader.parseCSV(csv)
        let mapping = BulkImportEngine.automaticMapping(entity: .invoices, headers: sheet.headers)
        let plan = BulkImportEngine.plan(sheet: sheet, entity: .invoices, mapping: mapping)
        let imported = try #require(plan.invoices.first)
        #expect(imported.invoiceNumber == invoice.invoiceNumber)
        #expect(imported.sellerName == invoice.sellerName)
        #expect(imported.sellerNIP == invoice.sellerNIP)
        #expect(imported.buyerName == invoice.buyerName)
        #expect(imported.ksefId == number)
        #expect(imported.grossAmount == -123)
        #expect(sheet.dataRows.first?.last == "@konto")
    }

    @Test("KPiR i ryczałt chronią nazwy, opisy, uwagi i numery dokumentów, zachowując kwoty")
    func ewidencje() throws {
        let invoice = makeTestInvoice(number: "@KOR", kind: .sales, gross: -123,
                                      buyerName: "+Firma", buyerNIP: "")
        invoice.issueDate = try #require(FA2Format.dateFormatter.date(from: "2026-07-16"))
        invoice.buyerAddress = "-adres"
        invoice.kpirDescription = "=opis"
        invoice.kpirNotes = "\tuwagi"
        invoice.ryczaltNotes = "\ruwagi"
        let kpir = KPiRCSVExporter.csv(for: KPiREngine.rows(from: [invoice], period: .init(year: 2026)))
        #expect(kpir.contains(";\"'@KOR\";;\"'+Firma\";\"'-adres\";\"'=opis\";-100,00;"))
        #expect(kpir.contains(";\"'\tuwagi\""))
        #expect(try TabularFileReader.parseCSV(kpir).dataRows[0][7] == "=opis")

        let rows = RyczaltEngine.rows(from: [invoice], period: .init(year: 2026), defaultRate: .r8_5)
        let ryczalt = RyczaltCSVExporter.csv(for: rows)
        #expect(ryczalt.contains(";\"'@KOR\";"))
        #expect(ryczalt.contains(";-100,00;\"'\ruwagi\""))
        #expect(try TabularFileReader.parseCSV(ryczalt).dataRows[0][4] == "@KOR")
    }

    @Test("Obcy format CSV zachowuje apostrofy użytkownika")
    func inneCSV() throws {
        let sheet = try TabularFileReader.parseCSV("Nazwa;NIP\n\"'=Firma\";0123456789")
        #expect(sheet.dataRows[0][0] == "'=Firma")
    }
}
