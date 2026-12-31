import Foundation
import Testing
@testable import KsefiarzCore

// Biała lista (Wykaz podatników VAT): oficjalny adres usługi oraz rozróżnienie
// awarii od werdyktu „nie ma w wykazie”. Wszystko na atrapie transportu —
// usługa ma dzienny limit zapytań, więc testy nigdy jej nie odpytują.

private typealias LookupError = ContractorLookupService.LookupError

private let nip = "5260250274"
private let account = "PL26 1090 2402 0000 0006 1234 5678"

private func day(_ iso: String) throws -> Date {
    try #require(FA2Format.dateFormatter.date(from: iso))
}

/// Awaria usługi: odpowiedź HTTP albo błąd sieci i oczekiwany błąd klienta.
private struct Outage: CustomTestStringConvertible, Sendable {
    enum Reply: Sendable {
        case http(Int, String)
        case network(URLError.Code)
    }

    let testDescription: String
    let reply: Reply
    let expected: ContractorLookupService.LookupError

    func service() -> ContractorLookupService {
        let transport = MockTransport()
        transport.route("/api/") { _ in
            switch reply {
            case .http(let status, let body): return (status, Data(body.utf8))
            case .network(let code): throw URLError(code)
            }
        }
        return ContractorLookupService(transport: transport)
    }

    static let all: [Outage] = [
        .init(testDescription: "limit dzienny WL-191",
              reply: .http(429, #"{"code":"WL-191","message":"Limit żądań dla tego adresu IP został na dziś wyczerpany."}"#),
              expected: .limitExceeded),
        .init(testDescription: "limit 429 bez treści JSON",
              reply: .http(429, "<html>Too Many Requests</html>"),
              expected: .limitExceeded),
        .init(testDescription: "kod WL-191 z innym statusem",
              reply: .http(400, #"{"code":"WL-191","message":"Limit"}"#),
              expected: .limitExceeded),
        .init(testDescription: "aktualizacja bazy WL-196",
              reply: .http(400, #"{"code":"WL-196","message":"Trwa aktualizacja bazy danych. Spróbuj ponownie później."}"#),
              expected: .serviceError("Trwa aktualizacja bazy danych. Spróbuj ponownie później.")),
        .init(testDescription: "błąd serwera bez treści",
              reply: .http(503, ""),
              expected: .serviceError("HTTP 503")),
        .init(testDescription: "strona HTML ze statusem 200",
              reply: .http(200, "<html>Przerwa techniczna</html>"),
              expected: .invalidResponse),
        .init(testDescription: "pusty wynik ze statusem 200",
              reply: .http(200, #"{"result":{}}"#),
              expected: .invalidResponse),
        .init(testDescription: "brak internetu",
              reply: .network(.notConnectedToInternet),
              expected: .connectionFailed("komputer nie ma dostępu do internetu.")),
        .init(testDescription: "nieistniejący host (NXDOMAIN)",
              reply: .network(.cannotFindHost),
              expected: .connectionFailed("nie znaleziono serwera usługi — sprawdź internet lub spróbuj ponownie później.")),
        .init(testDescription: "przekroczony czas",
              reply: .network(.timedOut),
              expected: .connectionFailed("usługa nie odpowiedziała na czas — spróbuj ponownie później.")),
    ]
}

@Suite("Biała lista — adres usługi i ścieżki zapytań")
struct WhiteListEndpointTests {

    @Test("Domyślny klient pyta o podmiot pod oficjalnym adresem MF")
    func adresWyszukiwania() async throws {
        let transport = MockTransport()
        transport.routeOK("/api/search/nip/", data: Data(#"{"result":{"subject":{"name":"MF"}}}"#.utf8))

        _ = try await ContractorLookupService(transport: transport)
            .lookup(nip: "526-025-02-74", date: day("2026-12-31"))

        #expect(transport.requests.map { $0.url?.absoluteString } == [
            "https://wykazpodatnikowvat.mf.gov.pl/api/search/nip/5260250274?date=2026-12-31",
        ])
    }

    @Test("Domyślny klient sprawdza rachunek pod oficjalnym adresem MF")
    func adresSprawdzeniaRachunku() async throws {
        let transport = MockTransport()
        transport.routeOK("/api/check/nip/", data: Data(#"{"result":{"accountAssigned":"TAK"}}"#.utf8))

        _ = try await ContractorLookupService(transport: transport)
            .verifyAccount(nip: nip, account: account, date: day("2026-12-31"))

        #expect(transport.requests.map { $0.url?.absoluteString } == [
            "https://wykazpodatnikowvat.mf.gov.pl/api/check/nip/5260250274/bank-account/26109024020000000612345678?date=2026-12-31",
        ])
    }
}

@Suite("Biała lista — awaria usługi to nie werdykt")
struct WhiteListOutageTests {

    @Test("Numer inny niż polski NRB nie jest „spoza listy” i nie wywołuje zapytania", arguments: [
        "DE89 3704 0044 0532 0130 00",
        "FR14 2004 1010 0505 0001 3M02 606",
        "MT84MALT011000012345MTLCAST001S",
        "1234",
        "",
    ])
    func numerInnyNizNRB(_ foreign: String) async {
        let transport = MockTransport()
        await #expect(throws: ContractorLookupService.LookupError.invalidAccount) {
            _ = try await ContractorLookupService(transport: transport).verifyAccount(nip: nip, account: foreign)
        }
        #expect(transport.requests.isEmpty)
    }

    @Test("Polski rachunek z prefiksem PL, spacjami lub myślnikami jest sprowadzany do 26 cyfr", arguments: [
        "PL26 1090 2402 0000 0006 1234 5678",
        "pl26109024020000000612345678",
        "26-1090-2402-0000-0006-1234-5678",
    ])
    func normalizacjaNRB(_ raw: String) {
        #expect(ContractorLookupService.normalizedAccount(raw) == "26109024020000000612345678")
    }

    @Test("Pobieranie danych po NIP zgłasza awarię, a nie brak podmiotu", arguments: Outage.all)
    fileprivate func awariaWyszukiwania(_ outage: Outage) async {
        await #expect(throws: outage.expected) {
            _ = try await outage.service().lookup(nip: nip)
        }
    }

    @Test("Sprawdzenie rachunku zgłasza awarię, a nie rachunek spoza wykazu", arguments: Outage.all)
    fileprivate func awariaSprawdzeniaRachunku(_ outage: Outage) async {
        await #expect(throws: outage.expected) {
            _ = try await outage.service().verifyAccount(nip: nip, account: account)
        }
    }

    @Test("Karta kontrahenta przy awarii: status nieustalony z przyczyną", arguments: Outage.all)
    fileprivate func awariaNaKarcieKontrahenta(_ outage: Outage) async {
        let result = await ContractorVerificationService(whiteList: outage.service(), ksef: nil)
            .verify(nip: nip)

        #expect(result.vatStatus == .unknown)
        #expect(result.whiteListError == outage.expected.errorDescription)
        #expect(result.headline == "Nie udało się w pełni zweryfikować")
    }

    @Test("Nieznana wartość accountAssigned nie jest werdyktem NIE")
    func nieznanaWartoscPrzypisania() async {
        let transport = MockTransport()
        transport.routeOK("/api/check/", data: Data(#"{"result":{"accountAssigned":""}}"#.utf8))
        await #expect(throws: LookupError.invalidResponse) {
            _ = try await ContractorLookupService(transport: transport).verifyAccount(nip: nip, account: account)
        }
    }

    @Test("Brak podmiotu rozpoznany także, gdy usługa pomija puste pole subject")
    func brakPodmiotuBezPola() async {
        let transport = MockTransport()
        transport.routeOK("/api/search/", data: Data(#"{"result":{"requestDateTime":"31-12-2026 14:58:49","requestId":"d2n10-84df1a1"}}"#.utf8))
        await #expect(throws: LookupError.notFound) {
            _ = try await ContractorLookupService(transport: transport).lookup(nip: nip)
        }
    }

    @Test("Anulowane zapytanie nie jest zgłaszane jako brak połączenia")
    func anulowanie() async {
        let transport = MockTransport()
        transport.route("/api/") { _ in throw URLError(.cancelled) }
        await #expect(throws: URLError.self) {
            _ = try await ContractorLookupService(transport: transport).lookup(nip: nip)
        }
    }
}

@Suite("Biała lista — komunikaty dla użytkownika")
struct WhiteListMessageTests {

    @Test("Komunikat limitu mówi, co się stało i kiedy ponowić")
    func komunikatLimitu() throws {
        let message = try #require(LookupError.limitExceeded.errorDescription)
        #expect(message.contains("dzienny limit"))
        #expect(message.contains("do północy"))
    }

    @Test("Każdy kod błędu sieci dostaje polski opis", arguments: [
        URLError.Code.notConnectedToInternet, .timedOut, .cannotFindHost,
        .networkConnectionLost, .serverCertificateUntrusted, .badServerResponse,
    ])
    func komunikatySieci(_ code: URLError.Code) throws {
        let details = ContractorLookupService.connectionProblem(code)
        #expect(!details.isEmpty)
        let message = try #require(LookupError.connectionFailed(details).errorDescription)
        #expect(message == "Brak połączenia z wykazem podatników VAT: \(details)")
    }

    @Test("Werdykt rachunku: awaria ma inną wagę i treść niż rachunek spoza wykazu")
    func werdyktRachunku() throws {
        let outage = WhiteListAccountVerdict.unverified(try #require(LookupError.limitExceeded.errorDescription))

        #expect(WhiteListAccountVerdict.listed.severity == .ok)
        #expect(WhiteListAccountVerdict.notListed.severity == .critical)
        #expect(outage.severity == .warning)
        #expect(WhiteListAccountVerdict.listed.message.contains("na białej liście"))
        #expect(WhiteListAccountVerdict.notListed.message.contains("BRAK"))
        #expect(outage.message.hasPrefix("Nie sprawdzono rachunku."))
        #expect(outage.message.contains("dzienny limit"))
        #expect(!outage.message.contains("BRAK"))
    }
}
