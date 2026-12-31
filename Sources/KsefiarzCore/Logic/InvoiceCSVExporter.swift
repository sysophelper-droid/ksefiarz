import Foundation

/// Eksport listy faktur do pliku CSV (separator „;” — zgodny z polskim
/// Excelem/Numbers) — np. do przekazania księgowości.
public enum InvoiceCSVExporter {

    /// Nagłówek pliku CSV.
    static let header = [
        "Numer", "Numer KSeF", "Rodzaj", "Data wystawienia", "Termin płatności",
        "Sprzedawca", "NIP sprzedawcy", "Nabywca", "NIP nabywcy",
        "Netto", "VAT", "Brutto", "Status", "Forma płatności", "Rachunek",
    ].joined(separator: ";")

    /// Generuje zawartość CSV dla podanych faktur.
    public static func csv(for invoices: [Invoice]) -> String {
        var rows = [header]
        for invoice in invoices {
            rows.append([
                CSVText.field(invoice.invoiceNumber),
                CSVText.field(invoice.ksefId ?? ""),
                CSVText.field(invoice.kind.displayName),
                FA2Format.dateFormatter.string(from: invoice.issueDate),
                invoice.paymentDueDate.map(FA2Format.dateFormatter.string(from:)) ?? "",
                CSVText.field(invoice.sellerName),
                CSVText.field(invoice.sellerNIP),
                CSVText.field(invoice.buyerName),
                CSVText.field(invoice.buyerNIP),
                decimal(invoice.netAmount),
                decimal(invoice.vatAmount),
                decimal(invoice.grossAmount),
                invoice.isPaid ? "opłacona" : (invoice.isOverdue ? "zaległa" : "do opłacenia"),
                CSVText.field(invoice.paymentForm?.displayName ?? ""),
                CSVText.field(invoice.paymentBankAccount ?? ""),
            ].joined(separator: ";"))
        }
        return rows.joined(separator: "\n") + "\n"
    }

    /// Kwoty z przecinkiem dziesiętnym (konwencja polskiego arkusza).
    private static func decimal(_ value: Double) -> String {
        String(format: "%.2f", value).replacingOccurrences(of: ".", with: ",")
    }
}
