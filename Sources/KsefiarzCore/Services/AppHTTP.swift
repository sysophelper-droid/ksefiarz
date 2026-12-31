import Foundation

/// Wspólny transport usług aplikacji. Bramka anonimowa tworzy własną sesję
/// efemeryczną, bo potrzebuje ciasteczka między żądaniami jednego formularza.
public enum AppHTTP {
    public static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.urlCredentialStorage = nil
        // Domyślne proxy i limity czasu systemu, z możliwością nadpisania w żądaniu.
        return URLSession(configuration: config)
    }()

    /// Migracja dotyczy tylko wspólnego cache HTTP starego bundla. Znacznik
    /// jest w tym samym katalogu, poza preferencjami i kopiami zapasowymi.
    public static func clearLegacyCacheIfNeeded() {
        clearLegacyCacheIfNeeded(in: .cachesDirectory, bundleID: Bundle.main.bundleIdentifier,
                                 cache: URLCache.shared)
    }

    static func clearLegacyCacheIfNeeded(
        in cachesDirectory: URL, bundleID: String?, cache: @autoclosure () -> URLCache
    ) {
        guard let bundleID, bundleID == "pl.itkrak.ksefiarz" else { return }
        let directory = cachesDirectory.appending(component: bundleID, directoryHint: .notDirectory)
        let manager = FileManager.default
        guard let attributes = try? manager.attributesOfItem(atPath: directory.path),
              attributes[.type] as? FileAttributeType == .typeDirectory else { return }
        let marker = directory.appending(component: ".http-cache-cleared-v1")
        guard !manager.fileExists(atPath: marker.path) else { return }

        cache().removeAllCachedResponses()
        // Przy braku uprawnień do zapisu znacznika ponowimy operację przy starcie.
        try? Data().write(to: marker, options: .withoutOverwriting)
    }
}
