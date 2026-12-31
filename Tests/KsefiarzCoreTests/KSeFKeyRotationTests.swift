import Foundation
import Testing
@testable import KsefiarzCore

@Suite("Klucze publiczne MF — ważność, selektor i rotacja")
struct KSeFKeyRotationTests {
    private let exception = Data(#"{"exception":{"exceptionDetailList":[{"exceptionCode":21470}]}}"#.utf8)
    private let problem = Data(#"{"errors":[{"code":21470,"description":"Klucz wycofany"}]}"#.utf8)

    /// Resolver rozróżnia certyfikaty po zawartości DER, nie po selektorze.
    private func certificate(
        _ name: String,
        from: String = "2000-01-01T00:00:00Z",
        to: String = "2100-01-01T00:00:00Z",
        usage: String = "KsefTokenEncryption"
    ) -> String {
        let der = Data(name.utf8)
        return """
        {"certificate":"\(der.base64EncodedString())","publicKeyId":"\(KSeFCrypto.sha256Base64(der))",
         "usage":["\(usage)"],"validFrom":"\(from)","validTo":"\(to)"}
        """
    }

    private func service(
        _ transport: MockTransport, old: TestRSAKeyPair, new: TestRSAKeyPair
    ) -> KSeFService {
        transport.routeOK("auth/challenge", data: AuthFixtures.challenge)
        transport.routeOK("auth/rev2/AUTH-REF-1", data: AuthFixtures.authOK)
        transport.routeOK("auth/token/redeem", data: AuthFixtures.tokens)
        let service = KSeFService(
            environment: .test, nip: "9999999999", authToken: "test", transport: transport
        ) { der in
            if der == Data("nowy".utf8) { return new.publicKey }
            if der == Data("stary".utf8) || der == Data("FAKE".utf8) { return old.publicKey }
            Issue.record("Wybrano niewłaściwy certyfikat")
            throw KSeFError.noPublicKey
        }
        service.pollInterval = 0
        service.maxPollAttempts = 1
        return service
    }

    private func decrypt(
        _ request: URLRequest, id: String, keys: TestRSAKeyPair, session: Bool = false
    ) throws -> Data {
        let data = try #require(request.httpBody)
        let body = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let encryption = session ? try #require(body["encryption"] as? [String: Any]) : body
        #expect(encryption["publicKeyId"] as? String == KSeFCrypto.sha256Base64(Data(id.utf8)))
        let field = session ? "encryptedSymmetricKey" : "encryptedToken"
        let base64 = try #require(encryption[field] as? String)
        let ciphertext = try #require(Data(base64Encoded: base64))
        return try #require(keys.decryptOAEPSHA256(ciphertext))
    }

    @Test("Wybiera najnowszy ważny certyfikat właściwego przeznaczenia z datą o 7 cyfrach ułamka")
    func wyborKlucza() async throws {
        let transport = MockTransport()
        let new = TestRSAKeyPair()
        let service = service(transport, old: TestRSAKeyPair(), new: new)
        let list = [
            certificate("wygasły", to: "2001-01-01T00:00:00Z"),
            certificate("przyszły", from: "2099-01-01T00:00:00Z"),
            certificate("stary"),
            certificate("nowy", from: "2015-03-01T10:00:00.0154302+01:00"),
            certificate("inne użycie", from: "2020-01-01T00:00:00Z", usage: "SymmetricKeyEncryption"),
            certificate("wadliwa data", from: "2020-01-01T00:00:00Z", to: "brak")
        ]
        transport.routeOK("security/public-key-certificates", data: Data("[\(list.joined(separator: ","))]".utf8))
        transport.routeOK("auth/ksef-token", data: AuthFixtures.authInit)
        try await service.authenticate()
        let request = try #require(transport.request(matching: "auth/ksef-token"))
        let plaintext = try decrypt(request, id: "nowy", keys: new)
        #expect(plaintext == Data("test|1781202877958".utf8))
    }

    @Test("Brak ważnego certyfikatu przerywa operację przed zaszyfrowaniem tokenu")
    func brakWaznegoKlucza() async {
        let transport = MockTransport()
        let service = service(transport, old: TestRSAKeyPair(), new: TestRSAKeyPair())
        let expired = certificate("wygasły", to: "2001-01-01T00:00:00Z")
        let future = certificate("przyszły", from: "2099-01-01T00:00:00Z")
        transport.routeOK("security/public-key-certificates", data: Data("[\(expired),\(future)]".utf8))
        await #expect(throws: KSeFError.noPublicKey) { try await service.authenticate() }
        #expect(transport.request(matching: "auth/ksef-token") == nil)
    }

    @Test("Po 21470 szyfruje token nowym kluczem tylko raz, także przy powtórnym odrzuceniu",
          arguments: [false, true])
    func ponowienieLogowania(odrzuconyPonownie: Bool) async throws {
        let transport = MockTransport()
        let old = TestRSAKeyPair(), new = TestRSAKeyPair()
        let service = service(transport, old: old, new: new)
        var fetches = 0
        transport.route("security/public-key-certificates") { _ in
            fetches += 1
            let cert = certificate(fetches == 1 ? "stary" : "nowy")
            return (200, Data("[\(cert)]".utf8))
        }
        var posts = 0
        transport.route("auth/ksef-token") { request in
            posts += 1
            let first = posts == 1
            let plain = try decrypt(request, id: first ? "stary" : "nowy", keys: first ? old : new)
            #expect(plain == Data("test|1781202877958".utf8))
            if first { return (400, exception) }
            return odrzuconyPonownie ? (400, problem) : (202, AuthFixtures.authInit)
        }
        if odrzuconyPonownie {
            await #expect(throws: KSeFError.publicKeyRejected) { try await service.authenticate() }
            #expect(transport.request(matching: "auth/token/redeem") == nil)
        } else {
            _ = try await service.authenticate()
            #expect(service.lastAuthenticationMethod == .token)
        }
        #expect(fetches == 2)
        #expect(posts == 2)
    }

    @Test("21470 przy otwieraniu sesji ponawia jedynie otwarcie, bez podwójnego wysłania dokumentu",
          arguments: [false, true])
    func ponowienieSesji(wsadowa: Bool) async throws {
        let transport = MockTransport()
        let old = TestRSAKeyPair(), new = TestRSAKeyPair()
        let service = service(transport, old: old, new: new)
        transport.routeOK("auth/ksef-token", data: AuthFixtures.authInit)
        var fetches = 0
        transport.route("security/public-key-certificates") { _ in
            fetches += 1
            if fetches == 1 { return (200, AuthFixtures.certificates) }
            let cert = certificate(fetches == 2 ? "stary" : "nowy", usage: "SymmetricKeyEncryption")
            return (200, Data("[\(cert)]".utf8))
        }
        let path = wsadowa ? "sessions/batch" : "sessions/online"
        let upload = wsadowa ? "storage/1" : "sessions/online/SESJA/invoices"
        transport.routeOK("\(path)/SESJA/close", data: Data())
        transport.routeOK(upload, data: Data(#"{"referenceNumber":"FAKTURA"}"#.utf8))
        transport.routeOK("sessions/SESJA", data: Data(#"{"status":{"code":150,"description":"W toku"}}"#.utf8))
        var sessionKeys = [Data]()
        transport.route(path) { request in
            let first = sessionKeys.isEmpty
            sessionKeys.append(try decrypt(
                request, id: first ? "stary" : "nowy", keys: first ? old : new, session: true
            ))
            if first { return (400, problem) }
            return (201, Data("""
            {"referenceNumber":"SESJA","partUploadRequests":[
              {"ordinalNumber":1,"method":"PUT","url":"https://example.test/storage/1"}]}
            """.utf8))
        }
        let xml = Data("<Faktura/>".utf8)
        if wsadowa {
            _ = try await service.sendInvoicesBatch(files: [.init(fileName: "FV.xml", content: xml)], schema: .fa3)
        } else {
            _ = try await service.sendInvoiceXML(xml, offlineMode: false)
        }
        #expect(fetches == 3)
        #expect(sessionKeys.count == 2)
        #expect(sessionKeys.first?.count == 32)
        #expect(sessionKeys.first == sessionKeys.last)
        #expect(transport.requests.filter { $0.url?.path.hasSuffix(upload) == true }.count == 1)
        #expect(transport.requests.filter { $0.url?.path.hasSuffix("/close") == true }.count == 1)
    }

    @Test("Numer 21470 w samym opisie innego błędu nie wywołuje ponowienia")
    func innyBlad() async {
        let transport = MockTransport()
        let service = service(transport, old: TestRSAKeyPair(), new: TestRSAKeyPair())
        transport.routeOK("security/public-key-certificates", data: AuthFixtures.certificates)
        transport.route("auth/ksef-token") { _ in
            (400, Data(#"{"errors":[{"code":21405,"description":"Błąd pola 21470"}]}"#.utf8))
        }
        await #expect(throws: KSeFError.badStatus(code: 400, message: "Błąd pola 21470")) {
            try await service.authenticate()
        }
        #expect(transport.requests.count == 3)
    }
}
