import Foundation

/// Numer dokumentu używany w przelewie oraz przy kodzie płatności na wydruku.
enum KSeFPaymentReference {
    /// NIP, data albo „IZ” z miesiącem, część techniczna i suma kontrolna.
    /// Dodatkowy myślnik po 6 cyfrach HEX występował w KSeF 1.0.
    static let identifierPattern = #/[0-9]{10}-(IZ[0-9]{6}|[0-9]{8})-[0-9A-F]{6}-?[0-9A-F]{6}-[0-9A-F]{2}/#

    static func number(_ value: String?) -> String? {
        guard let number = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !number.isEmpty else { return nil }
        return number.uppercased()
    }

    /// KSeF 2.0. Starszego numeru z dodatkowym myślnikiem nie wolno
    /// skrócić, żeby zmieścił się w 35-znakowym polu Elixir-O.
    static func fitsElixir(_ number: String) -> Bool {
        guard number.count == 35, let match = number.wholeMatch(of: identifierPattern) else { return false }
        return !match.1.hasPrefix("IZ")
    }
}
