import Foundation
import Security

// MARK: - Środowiska KSeF 2.0

/// Środowisko API Krajowego Systemu e-Faktur (KSeF 2.0).
public enum KSeFEnvironment: String, CaseIterable, Identifiable, Sendable {
    case test
    case demo
    case production

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .test: return "Testowe"
        case .demo: return "Demo (przedprodukcyjne)"
        case .production: return "Produkcyjne"
        }
    }

    /// Bazowy adres API 2.0 dla danego środowiska.
    public var baseURL: URL {
        switch self {
        case .test: return URL(string: "https://api-test.ksef.mf.gov.pl/api/v2")!
        case .demo: return URL(string: "https://api-demo.ksef.mf.gov.pl/api/v2")!
        case .production: return URL(string: "https://api.ksef.mf.gov.pl/api/v2")!
        }
    }
}

// MARK: - Błędy

/// Błędy zgłaszane przez warstwę usługową KSeF.
public enum KSeFError: LocalizedError, Equatable {
    case missingCredentials
    case notAuthorized
    case badStatus(code: Int, message: String)
    case invalidResponse
    case xmlParsingFailed(String)
    case validationFailed([InvoiceValidationError])
    case encryptionFailed(String)
    case noPublicKey
    case publicKeyRejected
    case authenticationFailed(String)
    case authenticationTimeout
    case invoiceRejected(String)
    case attachmentRequiresBatch
    case invoiceAlreadySubmitted
    case offlineHashMismatch
    case certificateEnrollmentFailed(String)
    case permissionOperationFailed(String)
    case batchPackageFailed(String)

    public var errorDescription: String? {
        switch self {
        case .missingCredentials:
            return "Brak danych uwierzytelniających — uzupełnij NIP oraz certyfikat lub token KSeF w Ustawieniach."
        case .notAuthorized:
            return "Brak aktywnej autoryzacji w KSeF."
        case .badStatus(let code, let message):
            return "Serwer KSeF zwrócił błąd (HTTP \(code)). \(message)"
        case .invalidResponse:
            return "Nieprawidłowa odpowiedź serwera KSeF."
        case .xmlParsingFailed(let details):
            return "Błąd parsowania dokumentu e-Faktury: \(details)"
        case .validationFailed(let errors):
            let list = errors.compactMap(\.errorDescription).joined(separator: " ")
            return "Faktura zawiera błędy: \(list)"
        case .encryptionFailed(let details):
            return "Błąd kryptograficzny: \(details)"
        case .noPublicKey:
            return "KSeF nie udostępnił ważnego certyfikatu klucza publicznego do szyfrowania. Sprawdź datę i godzinę na komputerze."
        case .publicKeyRejected:
            return "KSeF odrzucił klucz szyfrujący MF (21470). Spróbuj ponownie później."
        case .authenticationFailed(let details):
            return "Uwierzytelnienie w KSeF nie powiodło się: \(details)"
        case .authenticationTimeout:
            return "Przekroczono czas oczekiwania na uwierzytelnienie w KSeF."
        case .invoiceRejected(let details):
            return "KSeF odrzucił fakturę: \(details)"
        case .attachmentRequiresBatch:
            return "Fakturę z załącznikiem trzeba wysłać do KSeF w sesji wsadowej."
        case .invoiceAlreadySubmitted:
            return "Wysyłka tej faktury już trwa lub została zakończona. Sprawdź jej status w KSeF."
        case .offlineHashMismatch:
            return "Zapisany XML nie zgadza się ze skrótem z faktury offline. Wysyłka została wstrzymana."
        case .certificateEnrollmentFailed(let details):
            return "Wniosek o certyfikat KSeF nie powiódł się: \(details)"
        case .permissionOperationFailed(let details):
            return "Operacja na uprawnieniach KSeF nie powiodła się: \(details)"
        case .batchPackageFailed(let details):
            return "Paczka wysyłki wsadowej nie powstała: \(details)"
        }
    }
}

// MARK: - Transport HTTP

/// Abstrakcja warstwy transportowej HTTP — pozwala podmienić `URLSession`
/// na atrapę w testach jednostkowych.
public protocol HTTPTransport {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

extension URLSession: HTTPTransport {
    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw KSeFError.invalidResponse
        }
        return (data, http)
    }
}

// MARK: - Modele żądań/odpowiedzi API 2.0

struct AuthChallengeResponse: Decodable {
    let challenge: String
    let timestampMs: Int64
}

struct PublicKeyCertificateDTO: Decodable {
    let certificate: String
    let publicKeyId: String
    let validFrom: String
    let validTo: String
    let usage: [String]
}

struct InitTokenAuthRequest: Encodable {
    struct ContextIdentifier: Encodable {
        let type: String
        let value: String
    }
    let challenge: String
    let contextIdentifier: ContextIdentifier
    let encryptedToken: String
    let publicKeyId: String
}

struct TokenInfoDTO: Decodable {
    let token: String
}

struct AuthInitResponse: Decodable {
    let referenceNumber: String
    let authenticationToken: TokenInfoDTO
}

struct StatusInfoDTO: Decodable {
    let code: Int
    let description: String
    let details: [String]?
}

struct AuthStatusResponse: Decodable {
    let status: StatusInfoDTO
}

struct AuthTokensResponse: Decodable {
    let accessToken: TokenInfoDTO
}

struct InvoiceQueryRequestDTO: Encodable {
    struct DateRange: Encodable {
        let dateType: String
        let from: String
        let to: String
    }
    let subjectType: String
    let dateRange: DateRange
}

/// Metadane faktury zwracane przez zapytanie o listę faktur.
public struct KSeFInvoiceMetadata: Decodable, Sendable {
    struct Seller: Decodable {
        let nip: String?
        let name: String?
    }
    struct BuyerIdentifier: Decodable {
        let type: String?
        let value: String?
    }
    struct Buyer: Decodable {
        let identifier: BuyerIdentifier?
        let name: String?
    }

    public let ksefNumber: String
    let invoiceNumber: String?
    let issueDate: String?
    let seller: Seller?
    let buyer: Buyer?
    let netAmount: Double?
    let vatAmount: Double?
    let grossAmount: Double?
    /// Samofakturowanie (P_17 = 1) — flaga wprost z metadanych KSeF,
    /// dostępna zanim pobierzemy pełny dokument XML.
    let isSelfInvoicing: Bool?
}

struct InvoiceQueryResponseDTO: Decodable {
    let hasMore: Bool?
    let invoices: [KSeFInvoiceMetadata]
}

struct FormCodeDTO: Encodable {
    let systemCode: String
    let schemaVersion: String
    let value: String
}

struct EncryptionInfoDTO: Encodable {
    let encryptedSymmetricKey: String
    let initializationVector: String
    let publicKeyId: String
}

struct OpenOnlineSessionRequestDTO: Encodable {
    let formCode: FormCodeDTO
    let encryption: EncryptionInfoDTO
}

struct OpenOnlineSessionResponseDTO: Decodable {
    let referenceNumber: String
}

struct SendInvoicePayloadDTO: Encodable {
    let invoiceHash: String
    let invoiceSize: Int
    let encryptedInvoiceHash: String
    let encryptedInvoiceSize: Int
    let encryptedInvoiceContent: String
    /// Faktura wystawiona w trybie offline (offline24/awaria) — dosyłana
    /// po terminie wystawienia; data wystawienia pozostaje z pola P_1.
    let offlineMode: Bool
}

struct SendInvoiceResponseDTO: Decodable {
    let referenceNumber: String
}

struct SessionInvoiceStatusDTO: Decodable {
    let ksefNumber: String?
    let status: StatusInfoDTO?
    let acquisitionDate: String?
}

/// Błędy w obu formatach API (ExceptionResponse i Problem Details).
private struct APIErrorResponseDTO: Decodable {
    struct Exception: Decodable {
        struct Detail: Decodable { let exceptionCode: Int? }
        let exceptionDetailList: [Detail]?
    }
    struct Problem: Decodable {
        let code: Int?
        let description: String?
    }
    let exception: Exception?
    let errors: [Problem]?
    let title: String?
    let detail: String?

    var rejectsPublicKey: Bool {
        exception?.exceptionDetailList?.contains { $0.exceptionCode == 21470 } == true
            || errors?.contains { $0.code == 21470 } == true
    }
}

/// Wynik wysyłki faktury do KSeF.
public struct KSeFSendResult: Sendable {
    /// Referencja faktury w sesji — dostępna od razu po przesłaniu.
    public let invoiceReferenceNumber: String
    /// Docelowy numer KSeF; nil oznacza, że dokument nadal jest przetwarzany.
    public let ksefNumber: String?
    /// Numer referencyjny sesji interaktywnej — potrzebny do pobrania UPO.
    public let sessionReferenceNumber: String
    /// Wygenerowany i wysłany dokument XML.
    public let xml: String
    /// Stan zwrócony po końcowym odpytywaniu w ramach wysyłki.
    public let processingResult: KSeFInvoiceProcessingResult

    /// Zgodność źródłowa ze starszym kodem. Nowy kod nie powinien używać
    /// tej wartości jako numeru KSeF, bo może to być tylko referencja.
    public var elementReferenceNumber: String {
        ksefNumber ?? invoiceReferenceNumber
    }
}

/// Wynik pojedynczego sprawdzenia statusu faktury wysłanej do KSeF.
public struct KSeFInvoiceProcessingResult: Equatable, Sendable {
    public let status: KSeFSubmissionStatus
    public let statusCode: Int?
    public let description: String
    public let ksefNumber: String?
    public let acquisitionDate: Date?

    public init(
        status: KSeFSubmissionStatus,
        statusCode: Int?,
        description: String,
        ksefNumber: String? = nil,
        acquisitionDate: Date? = nil
    ) {
        self.status = status
        self.statusCode = statusCode
        self.description = description
        self.ksefNumber = ksefNumber
        self.acquisitionDate = acquisitionDate
    }
}

// MARK: - Usługa KSeF 2.0

/// Warstwa usługowa integracji z Krajowym Systemem e-Faktur (API 2.0).
///
/// Przepływ uwierzytelnienia tokenem KSeF:
/// 1. `POST /auth/challenge` — pobranie wyzwania i znacznika czasu,
/// 2. zaszyfrowanie ciągu `token|timestampMs` RSA-OAEP (SHA-256) kluczem publicznym MF,
/// 3. `POST /auth/ksef-token` — rozpoczęcie operacji uwierzytelnienia,
/// 4. `GET /auth/rev2/{referenceNumber}` — odpytywanie o status do kodu 200,
/// 5. `POST /auth/token/redeem` — wymiana na właściwy `accessToken` (JWT).
///
/// Sesje interaktywne i wsadowe wymagają szyfrowania AES-256-CBC.
/// Faktury z załącznikiem obsługuje sesja wsadowa.
public final class KSeFService {

    /// Resolver klucza publicznego z certyfikatu DER — podmieniany w testach,
    /// aby nie zależeć od prawdziwych certyfikatów Ministerstwa Finansów.
    public typealias PublicKeyResolver = (Data) throws -> SecKey

    public let environment: KSeFEnvironment
    private let nip: String
    private let authToken: String
    /// Certyfikat KSeF (typ 1) — preferowana metoda uwierzytelnienia;
    /// przy braku lub niepowodzeniu następuje powrót do tokenu KSeF.
    private let certificate: KSeFCertificate?
    /// Wewnętrzny — sesja wsadowa (KSeFBatchService) wysyła części paczki
    /// bezpośrednio pod adresy magazynu zwrócone przez API (poza `perform`).
    let transport: HTTPTransport
    private let publicKeyResolver: PublicKeyResolver

    /// Odstęp między kolejnymi odpytaniami o status (testy ustawiają 0).
    var pollInterval: TimeInterval = 1.0
    /// Maksymalna liczba odpytań o status operacji.
    var maxPollAttempts = 30
    /// Odczekanie po odpowiedzi HTTP 429 (limit KSeF: 8 żądań/s) przed ponowieniem.
    var rateLimitRetryDelay: TimeInterval = 1.2
    /// Maksymalna liczba ponowień po HTTP 429.
    var rateLimitMaxRetries = 5

    /// Token dostępowy (JWT) aktywnej autoryzacji.
    public private(set) var accessToken: String?

    /// Metoda, którą uzyskano bieżący token dostępowy.
    public enum AuthenticationMethod: String, Sendable {
        case certificate = "certyfikat"
        case token = "token"
    }
    public private(set) var lastAuthenticationMethod: AuthenticationMethod?

    public init(
        environment: KSeFEnvironment = .test,
        nip: String,
        authToken: String,
        certificate: KSeFCertificate? = nil,
        transport: HTTPTransport = URLSession.shared,
        publicKeyResolver: @escaping PublicKeyResolver = KSeFCrypto.publicKey(fromDERCertificate:)
    ) {
        self.environment = environment
        self.nip = nip
        self.authToken = authToken
        self.certificate = certificate
        self.transport = transport
        self.publicKeyResolver = publicKeyResolver
    }

    // MARK: Uwierzytelnienie

    /// Przeprowadza pełne uwierzytelnienie i zwraca token dostępowy.
    /// Preferuje certyfikat KSeF (podpis XAdES); gdy certyfikatu brak albo
    /// uwierzytelnienie nim się nie powiedzie, wraca do tokenu KSeF.
    @discardableResult
    public func authenticate() async throws -> String {
        guard !nip.isEmpty else { throw KSeFError.missingCredentials }

        if let certificate, certificate.info?.isValid() == true {
            do {
                return try await authenticateWithCertificate(certificate)
            } catch {
                // Fail-back do tokenu tylko, gdy w ogóle jest skonfigurowany.
                guard !authToken.isEmpty else { throw error }
            }
        }
        guard !authToken.isEmpty else { throw KSeFError.missingCredentials }
        return try await authenticateWithToken()
    }

    /// Uwierzytelnienie podpisem XAdES wykonanym certyfikatem KSeF:
    /// challenge → podpisany AuthTokenRequest → /auth/xades-signature →
    /// polling → redeem.
    @discardableResult
    public func authenticateWithCertificate(_ certificate: KSeFCertificate) async throws -> String {
        let challengeData = try await perform(path: "auth/challenge", method: "POST", body: nil, bearer: nil)
        let challenge: AuthChallengeResponse = try decode(challengeData)

        let signedXML = try XAdESSigner.signAuthTokenRequest(
            challenge: challenge.challenge,
            nip: nip,
            certificate: certificate
        )
        let initData = try await perform(
            path: "auth/xades-signature",
            method: "POST",
            body: Data(signedXML.utf8),
            bearer: nil,
            contentType: "application/xml"
        )
        let initResponse: AuthInitResponse = try decode(initData)
        let operationToken = initResponse.authenticationToken.token

        try await waitForAuthentication(
            referenceNumber: initResponse.referenceNumber,
            operationToken: operationToken
        )

        let redeemData = try await perform(path: "auth/token/redeem", method: "POST", body: nil, bearer: operationToken)
        let tokens: AuthTokensResponse = try decode(redeemData)
        accessToken = tokens.accessToken.token
        lastAuthenticationMethod = .certificate
        return tokens.accessToken.token
    }

    /// Uwierzytelnienie tokenem KSeF (RSA-OAEP na "token|timestampMs").
    @discardableResult
    func authenticateWithToken() async throws -> String {
        // 1. Wyzwanie autoryzacyjne.
        let challengeData = try await perform(path: "auth/challenge", method: "POST", body: nil, bearer: nil)
        let challenge: AuthChallengeResponse = try decode(challengeData)

        // 2–3. Szyfrowanie „token|timestampMs” i rozpoczęcie uwierzytelnienia.
        let initData = try await postEncrypted(
            path: "auth/ksef-token",
            usage: "KsefTokenEncryption",
            plaintext: Data("\(authToken)|\(challenge.timestampMs)".utf8),
            bearer: nil
        ) { encryptedToken, publicKeyId in
            InitTokenAuthRequest(
                challenge: challenge.challenge,
                contextIdentifier: .init(type: "Nip", value: nip),
                encryptedToken: encryptedToken,
                publicKeyId: publicKeyId
            )
        }
        let initResponse: AuthInitResponse = try decode(initData)
        let operationToken = initResponse.authenticationToken.token

        // 4. Oczekiwanie na zakończenie uwierzytelnienia (status 200).
        try await waitForAuthentication(
            referenceNumber: initResponse.referenceNumber,
            operationToken: operationToken
        )

        // 5. Wymiana tokenu operacji na właściwy token dostępowy.
        let redeemData = try await perform(path: "auth/token/redeem", method: "POST", body: nil, bearer: operationToken)
        let tokens: AuthTokensResponse = try decode(redeemData)
        accessToken = tokens.accessToken.token
        lastAuthenticationMethod = .token
        return tokens.accessToken.token
    }

    /// Odpytuje o status operacji uwierzytelnienia do skutku (kod 200) lub błędu.
    private func waitForAuthentication(referenceNumber: String, operationToken: String) async throws {
        for attempt in 0..<maxPollAttempts {
            let statusData = try await perform(
                path: "auth/rev2/\(referenceNumber)",
                method: "GET",
                body: nil,
                bearer: operationToken
            )
            let response: AuthStatusResponse = try decode(statusData)

            switch response.status.code {
            case 200:
                return
            case 400...:
                let details = ([response.status.description] + (response.status.details ?? []))
                    .joined(separator: " ")
                throw KSeFError.authenticationFailed(details)
            default:
                // Uwierzytelnianie w toku — czekamy i ponawiamy.
                if attempt < maxPollAttempts - 1, pollInterval > 0 {
                    try await Task.sleep(nanoseconds: UInt64(pollInterval * 1_000_000_000))
                }
            }
        }
        throw KSeFError.authenticationTimeout
    }

    /// Uwierzytelnia, jeśli nie ma jeszcze ważnego tokenu dostępowego.
    func ensureAuthenticated() async throws {
        if accessToken == nil {
            try await authenticate()
        }
    }

    /// Przy rotacji MF publikuje z wyprzedzeniem także przyszłe certyfikaty.
    /// Spośród ważnych wybieramy najnowszy, pomijając odrzucony klucz.
    private func fetchEncryptionKey(
        usage: String, excluding rejectedId: String?
    ) async throws -> (key: SecKey, id: String) {
        let data = try await perform(path: "security/public-key-certificates", method: "GET", body: nil, bearer: nil)
        let certificates: [PublicKeyCertificateDTO] = try decode(data)
        let now = Date.now
        let valid = certificates.compactMap { cert -> (cert: PublicKeyCertificateDTO, from: Date)? in
            guard cert.usage.contains(usage), !cert.publicKeyId.isEmpty, cert.publicKeyId != rejectedId,
                  let from = Self.parseKSeFTimestamp(cert.validFrom), from <= now,
                  let to = Self.parseKSeFTimestamp(cert.validTo), now <= to else { return nil }
            return (cert, from)
        }
        guard let match = valid.max(by: { $0.from < $1.from })?.cert,
              let der = Data(base64Encoded: match.certificate) else {
            throw KSeFError.noPublicKey
        }
        return (try publicKeyResolver(der), match.publicKeyId)
    }

    /// Tylko odrzucenie selektora klucza (HTTP 400, kod 21470) pozwala
    /// ponowić POST. Ponowienie nie obejmuje wysyłki faktury ani części ZIP.
    private func postEncrypted<Request: Encodable>(
        path: String, usage: String, plaintext: Data, bearer: String?,
        request: (_ ciphertext: String, _ publicKeyId: String) -> Request
    ) async throws -> Data {
        var rejectedId: String?
        while true {
            let (key, id) = try await fetchEncryptionKey(usage: usage, excluding: rejectedId)
            let encrypted = try KSeFCrypto.rsaEncryptOAEPSHA256(plaintext, publicKey: key)
            let body = try JSONEncoder().encode(request(encrypted.base64EncodedString(), id))
            do {
                return try await perform(path: path, method: "POST", body: body, bearer: bearer)
            } catch KSeFError.publicKeyRejected where rejectedId == nil {
                rejectedId = id
            }
        }
    }

    /// W obu rodzajach sesji selektor to część obiektu „encryption”.
    func openSession<Request: Encodable>(
        path: String, aesKey: Data, iv: Data, request: (EncryptionInfoDTO) -> Request
    ) async throws -> Data {
        try await postEncrypted(
            path: path, usage: "SymmetricKeyEncryption", plaintext: aesKey, bearer: try requireAccessToken()
        ) { encryptedKey, publicKeyId in
            request(EncryptionInfoDTO(
                encryptedSymmetricKey: encryptedKey,
                initializationVector: iv.base64EncodedString(),
                publicKeyId: publicKeyId
            ))
        }
    }

    // MARK: Pobieranie faktur (inbound)

    /// Rola, w jakiej występujemy na pobieranych fakturach.
    public enum InvoiceRole: String, Sendable {
        /// Sprzedawca (Podmiot1) — nasze faktury sprzedażowe wystawione w KSeF.
        case seller = "Subject1"
        /// Nabywca (Podmiot2) — faktury zakupowe wystawione na nasz NIP.
        case buyer = "Subject2"
    }

    /// Pobiera faktury zakupowe (wystawione na nasz NIP — Subject2) z podanego
    /// zakresu dat. Dla każdej faktury pobierany jest oryginalny dokument XML.
    public func fetchPurchaseInvoices(from: Date, to: Date) async throws -> [FA2InvoiceData] {
        try await fetchInvoices(role: .buyer, from: from, to: to)
    }

    /// Pobiera faktury sprzedażowe (wystawione przez nas — Subject1) z podanego
    /// zakresu dat.
    public func fetchSalesInvoices(from: Date, to: Date) async throws -> [FA2InvoiceData] {
        try await fetchInvoices(role: .seller, from: from, to: to)
    }

    /// Pobiera faktury, w których występujemy we wskazanej roli.
    /// - Parameter skipDocumentsFor: numery KSeF, dla których NIE pobieramy
    ///   dokumentu XML (mamy już komplet danych lokalnie) — oszczędza
    ///   limit API pobrań faktur (16/min).
    public func fetchInvoices(
        role: InvoiceRole,
        from: Date,
        to: Date,
        skipDocumentsFor: Set<String> = []
    ) async throws -> [FA2InvoiceData] {
        try await ensureAuthenticated()

        var invoices: [FA2InvoiceData] = []
        var pageOffset = 0

        // Stronicowanie — maks. 10 stron po 100 faktur na jedno odświeżenie.
        while pageOffset < 10 {
            let page = try await queryInvoiceMetadata(role: role, from: from, to: to, pageOffset: pageOffset)

            for metadata in page.invoices {
                let skipDocument = skipDocumentsFor.contains(metadata.ksefNumber)
                invoices.append(try await buildInvoice(from: metadata, skipDocument: skipDocument))
            }

            guard page.hasMore == true else { break }
            pageOffset += 1
        }
        return invoices
    }

    /// Zapytanie o metadane faktur dla wskazanej roli podmiotu.
    private func queryInvoiceMetadata(role: InvoiceRole, from: Date, to: Date, pageOffset: Int) async throws -> InvoiceQueryResponseDTO {
        let formatter = FA2Format.timestampFormatter
        let body = InvoiceQueryRequestDTO(
            subjectType: role.rawValue,
            dateRange: .init(
                dateType: "Issue",
                from: formatter.string(from: from),
                to: formatter.string(from: to)
            )
        )
        let data = try await perform(
            path: "invoices/query/metadata?pageOffset=\(pageOffset)&pageSize=100",
            method: "POST",
            body: try JSONEncoder().encode(body),
            bearer: try requireAccessToken()
        )
        return try decode(data)
    }

    /// Buduje dane faktury: preferuje sparsowany dokument XML,
    /// a przy niepowodzeniu pobrania/parsowania korzysta z metadanych.
    private func buildInvoice(from metadata: KSeFInvoiceMetadata, skipDocument: Bool = false) async throws -> FA2InvoiceData {
        var rawXML = ""
        var parsed: FA2InvoiceData?

        if !skipDocument, let xmlData = try? await downloadInvoice(ksefNumber: metadata.ksefNumber) {
            // Nie zapisuj odrzuconego dokumentu przez awaryjną ścieżkę metadanych.
            let source = try SafeXML(xmlData)
            rawXML = String(data: xmlData, encoding: .utf8) ?? ""
            parsed = try? FA2XMLParser.parse(source)
        }

        if var invoice = parsed {
            invoice.ksefId = metadata.ksefNumber
            return invoice
        }

        // Awaryjnie: dane z metadanych (bez szczegółów dostępnych tylko w XML).
        let issueDate = metadata.issueDate.flatMap { FA2Format.dateFormatter.date(from: $0) } ?? .now
        return FA2InvoiceData(
            ksefId: metadata.ksefNumber,
            invoiceNumber: metadata.invoiceNumber ?? metadata.ksefNumber,
            issueDate: issueDate,
            sellerName: metadata.seller?.name ?? "",
            sellerNIP: metadata.seller?.nip ?? "",
            buyerName: metadata.buyer?.name ?? "",
            buyerNIP: metadata.buyer?.identifier?.value ?? "",
            netAmount: metadata.netAmount ?? 0,
            vatAmount: metadata.vatAmount ?? 0,
            grossAmount: metadata.grossAmount ?? 0,
            paymentDueDate: nil,
            isSelfInvoicing: metadata.isSelfInvoicing ?? false,
            rawXML: rawXML
        )
    }

    /// Pobiera oryginalny dokument XML faktury po numerze KSeF.
    func downloadInvoice(ksefNumber: String) async throws -> Data {
        try await perform(
            path: "invoices/ksef/\(ksefNumber)",
            method: "GET",
            body: nil,
            bearer: try requireAccessToken()
        )
    }

    // MARK: Wystawianie faktur (outbound)

    /// Waliduje dane, generuje XML FA(3) lub FA_RR(1) i wysyła go w sesji
    /// interaktywnej
    /// (z obowiązkowym szyfrowaniem AES-256-CBC). Zwraca numer KSeF faktury
    /// lub numer referencyjny przesyłki, jeśli numer nie został jeszcze nadany.
    public func sendInvoice(_ draft: InvoiceDraft) async throws -> KSeFSendResult {
        // Walidacja przed jakąkolwiek komunikacją sieciową.
        guard draft.attachments.isEmpty else { throw KSeFError.attachmentRequiresBatch }
        let errors = InvoiceValidator.validate(draft)
        guard errors.isEmpty else {
            throw KSeFError.validationFailed(errors)
        }
        let xml = FA2XMLGenerator.generateXML(for: draft)
        return try await sendInvoiceXML(Data(xml.utf8), offlineMode: false)
    }

    /// Wysyła gotowy dokument XML — bez ponownego generowania. Ścieżka
    /// dosyłania dokumentów offline24: wysłane bajty muszą być identyczne
    /// z tymi, z których policzono skrót do kodów QR na wydruku.
    public func sendInvoiceXML(_ xmlData: Data, offlineMode: Bool) async throws -> KSeFSendResult {
        // Samo offlineMode nie oznacza korekty technicznej. Ta operacja
        // nie przesyła hashOfCorrectedInvoice, więc nie podlega wyjątkowi MF.
        guard try !FA3AttachmentBlock.isPresent(in: xmlData) else {
            throw KSeFError.attachmentRequiresBatch
        }
        try await ensureAuthenticated()
        let xml = String(decoding: xmlData, as: UTF8.self)

        // 1. Klucz symetryczny sesji, zaszyfrowany kluczem publicznym MF.
        let aesKey = try KSeFCrypto.randomBytes(32)
        let iv = try KSeFCrypto.randomBytes(16)

        // 2. Otwarcie sesji dla schemy wskazanej przez dokument. FA_RR(1)
        // ma osobny formCode; rozpoznanie z XML obsługuje też kolejkę offline.
        let schema = KSeFInvoiceSchema.detect(in: xmlData)
        let sessionData = try await openSession(path: "sessions/online", aesKey: aesKey, iv: iv) { encryption in
            OpenOnlineSessionRequestDTO(
                formCode: FormCodeDTO(
                    systemCode: schema.systemCode,
                    schemaVersion: schema.schemaVersion,
                    value: schema.value
                ),
                encryption: encryption
            )
        }
        let session: OpenOnlineSessionResponseDTO = try decode(sessionData)

        // 3. Wysyłka zaszyfrowanej faktury wraz ze skrótami SHA-256.
        let encryptedInvoice = try KSeFCrypto.aesEncryptCBC(xmlData, key: aesKey, iv: iv)
        let payload = SendInvoicePayloadDTO(
            invoiceHash: KSeFCrypto.sha256Base64(xmlData),
            invoiceSize: xmlData.count,
            encryptedInvoiceHash: KSeFCrypto.sha256Base64(encryptedInvoice),
            encryptedInvoiceSize: encryptedInvoice.count,
            encryptedInvoiceContent: encryptedInvoice.base64EncodedString(),
            offlineMode: offlineMode
        )
        let sendData = try await perform(
            path: "sessions/online/\(session.referenceNumber)/invoices",
            method: "POST",
            body: try JSONEncoder().encode(payload),
            bearer: try requireAccessToken()
        )
        let sendResponse: SendInvoiceResponseDTO = try decode(sendData)

        // 4. Zamknięcie sesji (uruchamia generowanie UPO po stronie KSeF).
        _ = try await perform(
            path: "sessions/online/\(session.referenceNumber)/close",
            method: "POST",
            body: nil,
            bearer: try requireAccessToken()
        )

        // 5. Odpytanie o nadany numer KSeF (best effort — przetwarzanie bywa asynchroniczne).
        let processingResult = try await waitForInvoiceResult(
            sessionReference: session.referenceNumber,
            invoiceReference: sendResponse.referenceNumber
        )

        return KSeFSendResult(
            invoiceReferenceNumber: sendResponse.referenceNumber,
            ksefNumber: processingResult.ksefNumber,
            sessionReferenceNumber: session.referenceNumber,
            xml: xml,
            processingResult: processingResult
        )
    }

    // MARK: UPO

    /// Pobiera Urzędowe Poświadczenie Odbioru (UPO) faktury — dokument XML
    /// potwierdzający przyjęcie faktury przez KSeF.
    /// Wymaga numeru referencyjnego sesji, w której faktura została wysłana.
    public func downloadUPO(sessionReference: String, ksefNumber: String) async throws -> Data {
        try await ensureAuthenticated()
        return try await perform(
            path: "sessions/\(sessionReference)/invoices/ksef/\(ksefNumber)/upo",
            method: "GET",
            body: nil,
            bearer: try requireAccessToken()
        )
    }

    /// Pobiera aktualny status faktury w sesji. Odrzucenie jest zwracane jako
    /// stan domenowy, dzięki czemu aplikacja może je trwale pokazać zamiast
    /// gubić informację w jednorazowym komunikacie błędu.
    public func fetchInvoiceStatus(
        sessionReference: String,
        invoiceReference: String
    ) async throws -> KSeFInvoiceProcessingResult {
        try await ensureAuthenticated()
        let data = try await perform(
            path: "sessions/\(sessionReference)/invoices/\(invoiceReference)",
            method: "GET",
            body: nil,
            bearer: try requireAccessToken()
        )
        return processingResult(from: try decode(data))
    }

    /// Czeka na nadanie numeru KSeF wysłanej fakturze.
    /// Zwraca `nil`, jeśli numer nie został nadany w wyznaczonym czasie
    /// (faktura nadal może zostać przyjęta — przetwarzanie jest asynchroniczne).
    private func waitForInvoiceResult(
        sessionReference: String,
        invoiceReference: String
    ) async throws -> KSeFInvoiceProcessingResult {
        var lastResult = KSeFInvoiceProcessingResult(
            status: .processing,
            statusCode: nil,
            description: "Faktura oczekuje na przetworzenie przez KSeF."
        )
        for attempt in 0..<maxPollAttempts {
            let data = try await perform(
                path: "sessions/\(sessionReference)/invoices/\(invoiceReference)",
                method: "GET",
                body: nil,
                bearer: try requireAccessToken()
            )
            let result = processingResult(from: try decode(data))
            lastResult = result
            if result.status == .accepted || result.status == .rejected { return result }
            if attempt < maxPollAttempts - 1, pollInterval > 0 {
                try await Task.sleep(nanoseconds: UInt64(pollInterval * 1_000_000_000))
            }
        }
        return lastResult
    }

    private func processingResult(
        from response: SessionInvoiceStatusDTO
    ) -> KSeFInvoiceProcessingResult {
        let code = response.status?.code
        let details = ([response.status?.description] + (response.status?.details ?? []))
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        let description = details.isEmpty
            ? "Faktura oczekuje na przetworzenie przez KSeF."
            : details
        let acquisitionDate = response.acquisitionDate.flatMap {
            ISO8601DateFormatter().date(from: $0)
        }

        if let number = response.ksefNumber {
            return KSeFInvoiceProcessingResult(
                status: .accepted,
                statusCode: code,
                description: description,
                ksefNumber: number,
                acquisitionDate: acquisitionDate
            )
        }
        if let code, code >= 400 {
            return KSeFInvoiceProcessingResult(
                status: .rejected,
                statusCode: code,
                description: description
            )
        }
        return KSeFInvoiceProcessingResult(
            status: .processing,
            statusCode: code,
            description: description
        )
    }

    // MARK: Pomocnicze

    func requireAccessToken() throws -> String {
        guard let token = accessToken else { throw KSeFError.notAuthorized }
        return token
    }

    /// Buduje i wykonuje żądanie HTTP, weryfikując kod odpowiedzi.
    /// Treść błędów `application/problem+json` jest tłumaczona na czytelny komunikat.
    func perform(
        path: String,
        method: String,
        body: Data?,
        bearer: String?,
        contentType: String = "application/json",
        extraHeaders: [String: String] = [:]
    ) async throws -> Data {
        guard let url = URL(string: environment.baseURL.absoluteString + "/" + path) else {
            throw KSeFError.invalidResponse
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpBody = body
        request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let bearer {
            request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")
        }
        for (header, value) in extraHeaders {
            request.setValue(value, forHTTPHeaderField: header)
        }

        // KSeF limituje liczbę żądań (8/s) — odpowiedź 429 ponawiamy
        // po odczekaniu, zamiast gubić dane.
        var attempt = 0
        while true {
            let (data, response) = try await transport.send(request)

            if response.statusCode == 429, attempt < rateLimitMaxRetries {
                attempt += 1
                if rateLimitRetryDelay > 0 {
                    // Wykładniczy backoff (limit minutowy potrzebuje dłuższych
                    // przerw niż sekundowy), z górnym ograniczeniem 15 s.
                    let delay = min(rateLimitRetryDelay * pow(2, Double(attempt - 1)), 15)
                    try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                }
                continue
            }
            guard (200...299).contains(response.statusCode) else {
                throw apiError(statusCode: response.statusCode, data: data)
            }
            return data
        }
    }

    /// Kod rotacji rozpoznajemy wyłącznie w polach liczbowych błędu HTTP 400.
    private func apiError(statusCode: Int, data: Data) -> KSeFError {
        if let problem = try? JSONDecoder().decode(APIErrorResponseDTO.self, from: data) {
            if statusCode == 400, problem.rejectsPublicKey { return .publicKeyRejected }
            let errorList = (problem.errors ?? []).compactMap(\.description)
            let parts = [problem.detail ?? problem.title].compactMap { $0 } + errorList
            if !parts.isEmpty {
                return .badStatus(code: statusCode, message: parts.joined(separator: " "))
            }
        }
        let raw = String(data: data, encoding: .utf8) ?? ""
        return .badStatus(code: statusCode, message: String(raw.prefix(300)))
    }

    /// Dekoduje odpowiedź JSON, mapując błędy na `KSeFError.invalidResponse`.
    func decode<T: Decodable>(_ data: Data) throws -> T {
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw KSeFError.invalidResponse
        }
    }
}
