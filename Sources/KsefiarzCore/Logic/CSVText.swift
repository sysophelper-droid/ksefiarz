import Foundation

/// Wspólne kodowanie kolumn tekstowych. Kwoty i daty formatują eksportery
/// bezpośrednio z liczb i dat, więc np. ujemna korekta pozostaje liczbą.
enum CSVText {
    private static let delimiters = CharacterSet(charactersIn: ";,\"\t\r\n")
    private static let formulaPrefixes = CharacterSet(charactersIn: "=+-@\t\r\n＝＋－＠")

    static func field(_ value: String) -> String {
        let protect = needsPrefix(value)
        guard protect || value.rangeOfCharacter(from: delimiters) != nil else { return value }
        let escaped = value.replacingOccurrences(of: "\"", with: "\"\"", options: .literal)
        return "\"" + (protect ? "'" : "") + escaped + "\""
    }

    /// Literał „'=…” też otrzymuje dodatkowy apostrof, aby zapis i ponowny
    /// odczyt zachowały apostrof należący do danych.
    private static func needsPrefix(_ value: String) -> Bool {
        for scalar in value.unicodeScalars {
            if formulaPrefixes.contains(scalar) { return true }
            if scalar != "'" && scalar != "\u{FEFF}" && !scalar.properties.isWhitespace { return false }
        }
        return false
    }

    /// Zdejmujemy ochronę tylko z cytowanych pól własnych eksportów CSV.
    static let exportHeaders = [InvoiceCSVExporter.header, KPiRCSVExporter.header, RyczaltCSVExporter.header]
        .map { $0.components(separatedBy: ";") }

    static func decoded(_ value: String) -> String {
        guard value.hasPrefix("'"), needsPrefix(value) else { return value }
        return String(value.dropFirst())
    }
}
