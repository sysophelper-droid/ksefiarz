import Foundation
import Testing
@testable import KsefiarzCore

/// Odpowiedź dopuszcza zapis na dysku i za każdym razem ma inną treść.
private final class CacheableResponse: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let response = HTTPURLResponse(
            url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
            headerFields: ["Cache-Control": "public, max-age=3600", "Set-Cookie": "test=1"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .allowed)
        client?.urlProtocol(self, didLoad: Data("<Faktura>\(UUID())</Faktura>".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@Suite("Transport bez trwałego cache HTTP")
struct AppHTTPTests {
    private let bundleID = "pl.itkrak.ksefiarz"

    @Test("Żądanie z autoryzacją i odpowiedź dopuszczająca cache nie pozostawiają wpisów")
    func brakCache() async throws {
        let service = KSeFService(environment: .test, nip: "", authToken: "")
        #expect(service.transport as? URLSession === AppHTTP.session)
        let config = AppHTTP.session.configuration
        #expect(config.urlCache == nil)
        #expect(config.httpCookieStorage == nil)
        #expect(config.httpShouldSetCookies == false)
        #expect(config.httpCookieAcceptPolicy == .never)
        #expect(config.urlCredentialStorage == nil)
        #expect(config.requestCachePolicy == .reloadIgnoringLocalCacheData)
        #expect(config.connectionProxyDictionary == nil)
        #expect(config.timeoutIntervalForRequest == URLSessionConfiguration.ephemeral.timeoutIntervalForRequest)
        #expect(config.timeoutIntervalForResource == URLSessionConfiguration.ephemeral.timeoutIntervalForResource)

        config.protocolClasses = [CacheableResponse.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: URL(string: "https://example.invalid/faktura")!)
        request.setValue("Bearer test", forHTTPHeaderField: "Authorization")
        let (first, _) = try await session.send(request)
        let (second, _) = try await session.send(request)
        #expect(first != second)
        #expect(session.configuration.urlCache?.cachedResponse(for: request) == nil)
        #expect(session.configuration.httpCookieStorage?.cookies == nil)
    }

    @Test("Migracja czyści raz tylko cache HTTP aplikacji, pozostawia pozostałe pliki")
    func migracja() throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appending(component: UUID().uuidString)
        let directory = root.appending(component: bundleID)
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: root) }
        let otherFile = directory.appending(component: "inne-dane")
        try Data("test".utf8).write(to: otherFile)

        let cache = URLCache(memoryCapacity: 1_000_000, diskCapacity: 2_000_000, directory: directory)
        let url = URL(string: "https://example.invalid/test")!
        let request = URLRequest(url: url)
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                       headerFields: ["Cache-Control": "public, max-age=3600"])!
        let cached = CachedURLResponse(response: response, data: Data("test".utf8))
        cache.storeCachedResponse(cached, for: request)
        AppHTTP.clearLegacyCacheIfNeeded(in: root, bundleID: "inna.aplikacja", cache: cache)
        #expect(cache.cachedResponse(for: request) != nil)
        AppHTTP.clearLegacyCacheIfNeeded(in: root, bundleID: bundleID, cache: cache)
        #expect(cache.cachedResponse(for: request) == nil)
        #expect(try Data(contentsOf: otherFile) == Data("test".utf8))

        cache.storeCachedResponse(cached, for: request)
        AppHTTP.clearLegacyCacheIfNeeded(in: root, bundleID: bundleID, cache: cache)
        #expect(cache.cachedResponse(for: request) != nil)
    }

    @Test("Migracja pomija brak katalogu i dowiązanie symboliczne")
    func brakKataloguLubDowiazanie() throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appending(component: UUID().uuidString)
        let other = root.appending(component: "inna.aplikacja")
        try manager.createDirectory(at: other, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: root) }
        func nieOtwieraj() -> URLCache {
            Issue.record("Nie należy otwierać cache przy braku własnego katalogu.")
            return URLCache(memoryCapacity: 0, diskCapacity: 0, directory: other)
        }
        AppHTTP.clearLegacyCacheIfNeeded(in: root, bundleID: bundleID, cache: nieOtwieraj())
        try manager.createSymbolicLink(at: root.appending(component: bundleID), withDestinationURL: other)
        AppHTTP.clearLegacyCacheIfNeeded(in: root, bundleID: bundleID, cache: nieOtwieraj())
        #expect(try manager.contentsOfDirectory(atPath: other.path).isEmpty)
    }
}
