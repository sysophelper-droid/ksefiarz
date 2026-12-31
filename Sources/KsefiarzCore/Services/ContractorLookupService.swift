import Foundation

/// Dane kontrahenta pobrane z Wykazu podatników VAT („Biała lista”).
public struct ContractorLookupResult: Equatable, Sendable {
    public var name: String
    public var nip: String
    public var street: String
    public var houseNumber: String
    public var apartmentNumber: String
    public var postalCode: String
    public var city: String
    /// Status VAT podmiotu (np. "Czynny", "Zwolniony").
    public var vatStatus: String
    /// Rachunki bankowe podmiotu zgłoszone do wykazu (białej listy).
    public var accountNumbers: [String]
}

/// Pobieranie danych kontrahenta po NIP z publicznego API Wykazu podatników
/// VAT Ministerstwa Finansów (wykazpodatnikowvat.mf.gov.pl) — bez klucza API.
///
/// Kontrakt sprawdzony w dokumentacji MF 1.6.2 z 05.11.2026: status 200 niesie
/// wynik, a błędy mają postać `{"code":"WL-…","message":"…"}` ze statusem 400,
/// 429 (`WL-191`, dzienny limit) albo 500. Każda awaria kończy się wyjątkiem:
/// `notFound` to odpowiedź wykazu, a `false` z `verifyAccount` to wyłącznie
/// `NIE` wykazu.
public struct ContractorLookupService {

    public enum LookupError: LocalizedError, Equatable {
        case invalidNIP
        /// Numer nie jest 26-cyfrowym polskim NRB (np. zagraniczny IBAN) —
        /// wykaz takich rachunków nie obejmuje, więc nie ma o co pytać.
        case invalidAccount
        /// Wykaz odpowiedział, że nie zna podmiotu (to nie jest awaria).
        case notFound
        /// Wyczerpany dzienny limit zapytań dla adresu IP (HTTP 429 / WL-191).
        case limitExceeded
        /// Usługa nieosiągalna: brak sieci, DNS, przekroczony czas, TLS.
        case connectionFailed(String)
        /// Odpowiedź niezgodna z kontraktem (np. strona HTML zamiast JSON).
        case invalidResponse
        case serviceError(String)

        public var errorDescription: String? {
            switch self {
            case .invalidNIP:
                return "Nieprawidłowy NIP — wymagane 10 cyfr z poprawną sumą kontrolną."
            case .invalidAccount:
                return "Numer nie jest polskim rachunkiem (26 cyfr NRB), a wykaz obejmuje tylko takie rachunki."
            case .notFound:
                return "Nie znaleziono podmiotu o podanym NIP w wykazie podatników VAT."
            case .limitExceeded:
                return "Wyczerpano dzienny limit zapytań do wykazu podatników VAT dla tego adresu IP. "
                    + "Dostęp może być zablokowany do północy — spróbuj ponownie jutro."
            case .connectionFailed(let details):
                return "Brak połączenia z wykazem podatników VAT: \(details)"
            case .invalidResponse:
                return "Wykaz podatników VAT zwrócił nieprawidłową odpowiedź — spróbuj ponownie później."
            case .serviceError(let details):
                return "Błąd usługi wykazu podatników: \(details)"
            }
        }
    }

    /// Oficjalny adres usługi (ścieżki `/api/...` dokłada klient).
    public static let defaultBaseURL = URL(string: "https://wykazpodatnikowvat.mf.gov.pl")!

    private let transport: HTTPTransport
    private let baseURL: URL

    public init(
        transport: HTTPTransport = URLSession.shared,
        baseURL: URL = ContractorLookupService.defaultBaseURL
    ) {
        self.transport = transport
        self.baseURL = baseURL
    }

    /// Pobiera dane podmiotu po NIP (stan na dzisiejszą datę).
    public func lookup(nip: String, date: Date = .now) async throws -> ContractorLookupResult {
        let cleaned = nip.filter(\.isNumber)
        guard InvoiceValidator.isValidNIP(cleaned) else { throw LookupError.invalidNIP }

        let decoded: SearchResponse = try await fetch("/api/search/nip/\(cleaned)", date: date)
        guard let subject = decoded.result.subject else {
            // „Nie ma podmiotu” mówi dopiero jawny `subject: null` albo odpowiedź
            // opatrzona identyfikatorem zapytania. Pusty obiekt to awaria.
            guard decoded.result.isExplicitlyEmpty else { throw LookupError.invalidResponse }
            throw LookupError.notFound
        }

        // Adres: firmy mają workingAddress, JDG często tylko residenceAddress.
        let address = Self.parseAddress(subject.workingAddress ?? subject.residenceAddress ?? "")
        return ContractorLookupResult(
            name: subject.name,
            nip: cleaned,
            street: address.street,
            houseNumber: address.houseNumber,
            apartmentNumber: address.apartmentNumber,
            postalCode: address.postalCode,
            city: address.city,
            vatStatus: subject.statusVat ?? "",
            accountNumbers: subject.accountNumbers ?? []
        )
    }

    /// Sprawdza, czy rachunek figuruje na białej liście podmiotu o danym NIP.
    /// Używa dedykowanego endpointu `check/.../bank-account/...`, bo rozpoznaje
    /// on także RACHUNKI WIRTUALNE (masowe, np. operatorów telekomów), których
    /// nie ma na liście `accountNumbers` podmiotu. Numer jest normalizowany
    /// do 26 cyfr NRB (spacje/myślniki/prefiks PL nie przeszkadzają).
    /// Istotne dla przelewów powyżej 15 000 zł — zapłata na rachunek spoza
    /// wykazu wyklucza koszt podatkowy i grozi solidarną odpowiedzialnością VAT.
    public func verifyAccount(nip: String, account: String, date: Date = .now) async throws -> Bool {
        let cleanedNIP = nip.filter(\.isNumber)
        guard InvoiceValidator.isValidNIP(cleanedNIP) else { throw LookupError.invalidNIP }
        guard let needle = Self.normalizedAccount(account) else { throw LookupError.invalidAccount }

        let decoded: CheckResponse = try await fetch(
            "/api/check/nip/\(cleanedNIP)/bank-account/\(needle)", date: date
        )
        // Kontrakt zna tylko TAK i NIE; cokolwiek innego nie jest werdyktem.
        switch decoded.result.accountAssigned.uppercased() {
        case "TAK": return true
        case "NIE": return false
        default: throw LookupError.invalidResponse
        }
    }

    // MARK: Zapytanie i klasyfikacja błędów

    /// Wspólne zapytanie GET obu metod: status inny niż 200, błąd sieci
    /// i nieczytelna treść zawsze kończą się `LookupError`.
    private func fetch<Response: Decodable>(_ path: String, date: Date) async throws -> Response {
        let day = FA2Format.dateFormatter.string(from: date)
        let url = baseURL.appending(path: path)
            .appending(queryItems: [URLQueryItem(name: "date", value: day)])
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await transport.send(request)
        } catch let error as URLError where error.code != .cancelled {
            throw LookupError.connectionFailed(Self.connectionProblem(error.code))
        } catch KSeFError.invalidResponse {
            // Wspólny transport zgłasza tak odpowiedź inną niż HTTP.
            throw LookupError.invalidResponse
        }

        guard response.statusCode == 200 else {
            let apiError = try? JSONDecoder().decode(APIError.self, from: data)
            if response.statusCode == 429 || apiError?.code == "WL-191" {
                throw LookupError.limitExceeded
            }
            throw LookupError.serviceError(apiError?.message ?? "HTTP \(response.statusCode)")
        }
        do {
            return try JSONDecoder().decode(Response.self, from: data)
        } catch {
            throw LookupError.invalidResponse
        }
    }

    /// Polski opis problemu z siecią — systemowy `localizedDescription` bywa
    /// po angielsku, bo zależy od lokalizacji bundla.
    static func connectionProblem(_ code: URLError.Code) -> String {
        switch code {
        case .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff:
            return "komputer nie ma dostępu do internetu."
        case .timedOut:
            return "usługa nie odpowiedziała na czas — spróbuj ponownie później."
        case .cannotFindHost, .dnsLookupFailed:
            return "nie znaleziono serwera usługi — sprawdź internet lub spróbuj ponownie później."
        case .cannotConnectToHost, .networkConnectionLost:
            return "serwer nie przyjął połączenia lub je przerwał — spróbuj ponownie później."
        case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
             .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot:
            return "nie udało się nawiązać bezpiecznego połączenia (certyfikat serwera)."
        default:
            return "błąd sieci (kod \(code.rawValue)) — spróbuj ponownie później."
        }
    }

    /// Numer rachunku jako 26 cyfr NRB (bez spacji, myślników i prefiksu PL);
    /// `nil`, gdy to nie jest polski numer. Nie obcina dłuższych numerów, bo
    /// końcówka zagranicznego IBAN-u to już inny rachunek.
    static func normalizedAccount(_ account: String) -> String? {
        var cleaned = account.uppercased().filter { $0.isLetter || $0.isNumber }
        if cleaned.hasPrefix("PL") { cleaned.removeFirst(2) }
        guard cleaned.count == 26, cleaned.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return cleaned
    }

    // MARK: Parsowanie adresu

    /// Rozkłada jednolinijkowy adres wykazu („UL. KWIATOWA 12/3, 00-001 WARSZAWA”)
    /// na pola słownika. Format jest niegwarantowany, więc parsowanie jest
    /// defensywne — w razie wątpliwości całość ląduje w polu ulicy.
    static func parseAddress(_ raw: String) -> (
        street: String, houseNumber: String, apartmentNumber: String,
        postalCode: String, city: String
    ) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return ("", "", "", "", "") }

        // Część miejscowa: po ostatnim przecinku, z kodem pocztowym NN-NNN.
        var streetPart = trimmed
        var postalCode = ""
        var city = ""
        if let commaIndex = trimmed.range(of: ",", options: .backwards) {
            let cityPart = trimmed[commaIndex.upperBound...]
                .trimmingCharacters(in: .whitespaces)
            if let match = cityPart.range(of: #"^\d{2}-\d{3}"#, options: .regularExpression) {
                postalCode = String(cityPart[match])
                city = cityPart[match.upperBound...].trimmingCharacters(in: .whitespaces)
                streetPart = String(trimmed[..<commaIndex.lowerBound])
            }
        }

        // Numer domu/lokalu: ostatni człon ulicy zaczynający się cyfrą („12”, „12/3”, „12A/3”).
        var street = streetPart.trimmingCharacters(in: .whitespaces)
        var houseNumber = ""
        var apartmentNumber = ""
        if let spaceIndex = street.range(of: " ", options: .backwards) {
            let lastToken = String(street[spaceIndex.upperBound...])
            if lastToken.first?.isNumber == true {
                street = String(street[..<spaceIndex.lowerBound])
                let parts = lastToken.split(separator: "/", maxSplits: 1)
                houseNumber = String(parts.first ?? "")
                apartmentNumber = parts.count > 1 ? String(parts[1]) : ""
            }
        }
        return (street, houseNumber, apartmentNumber, postalCode, city)
    }

    // MARK: DTO odpowiedzi API

    private struct SearchResponse: Decodable {
        let result: Result
        struct Result: Decodable {
            let subject: Subject?
            /// Brak podmiotu potwierdzony przez usługę, a nie wynikający
            /// z pustej lub obciętej odpowiedzi.
            let isExplicitlyEmpty: Bool

            private enum CodingKeys: String, CodingKey {
                case subject, requestId
            }

            init(from decoder: Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                subject = try container.decodeIfPresent(Subject.self, forKey: .subject)
                let requestId = try container.decodeIfPresent(String.self, forKey: .requestId) ?? ""
                isExplicitlyEmpty = subject == nil
                    && (container.contains(.subject) || !requestId.isEmpty)
            }
        }
    }

    private struct Subject: Decodable {
        let name: String
        let statusVat: String?
        let workingAddress: String?
        let residenceAddress: String?
        let accountNumbers: [String]?
    }

    private struct CheckResponse: Decodable {
        let result: Result
        struct Result: Decodable {
            let accountAssigned: String
        }
    }

    private struct APIError: Decodable {
        let code: String?
        let message: String?
    }
}
