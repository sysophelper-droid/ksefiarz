import Foundation

/// Numer dokumentu używany w przelewie oraz przy kodzie płatności na wydruku.
enum KSeFPaymentReference {
    static func number(_ value: String?) -> String? {
        guard let number = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !number.isEmpty else { return nil }
        return number.uppercased()
    }

    /// KSeF 2.0. Starszego numeru z dodatkowym myślnikiem nie wolno
    /// skrócić, żeby zmieścił się w 35-znakowym polu Elixir-O.
    static func fitsElixir(_ number: String) -> Bool {
        number.wholeMatch(of: #/[0-9]{10}-[0-9]{8}-[0-9A-F]{12}-[0-9A-F]{2}/#) != nil
    }
}
