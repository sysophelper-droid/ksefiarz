import Foundation

/// Mail może otworzyć pliki już po powrocie z NSSharingService.perform.
/// Zostawiamy je na tydzień od ostatniej zmiany katalogu wiadomości.
public enum EmailAttachmentFiles {
    private static let prefix = "KsefiarzEmail-"
    private static let lifetime: TimeInterval = 7 * 24 * 60 * 60

    static func withFiles(
        _ attachments: [(name: String, data: Data)],
        in root: URL,
        perform: ([URL]) throws -> Void
    ) throws {
        guard !attachments.isEmpty else { return try perform([]) }
        let directory = root.appending(component: prefix + UUID().uuidString, directoryHint: .isDirectory)
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: false,
                                    attributes: [.posixPermissions: 0o700])
        do {
            let files = try attachments.map { name, data in
                guard !name.isEmpty, name != ".", name != "..", !name.utf8.contains(0),
                      !name.utf8.contains(UInt8(ascii: "/")) else { throw CocoaError(.fileWriteInvalidFileName) }
                let url = directory.appending(component: name, directoryHint: .notDirectory)
                try data.write(to: url, options: .withoutOverwriting)
                return url
            }
            try perform(files)
        } catch {
            // Wiadomość nie trafiła do Mail, więc pliki nie będą już potrzebne.
            try? manager.removeItem(at: directory)
            throw error
        }
    }

    public static func removeExpired() {
        removeExpired(in: FileManager.default.temporaryDirectory, now: .now)
    }

    static func removeExpired(in root: URL, now: Date) {
        let manager = FileManager.default
        let cutoff = now.addingTimeInterval(-lifetime)
        guard let rootAttrs = try? manager.attributesOfItem(atPath: root.path),
              rootAttrs[.type] as? FileAttributeType == .typeDirectory,
              let names = try? manager.contentsOfDirectory(atPath: root.path) else { return }
        for name in names where name.hasPrefix(prefix) {
            guard UUID(uuidString: String(name.dropFirst(prefix.count))) != nil else { continue }
            // Bez końcowego ukośnika, aby sprawdzić sam wpis, a nie cel dowiązania.
            let url = root.appending(component: name, directoryHint: .notDirectory)
            guard let attrs = try? manager.attributesOfItem(atPath: url.path),
                  attrs[.type] as? FileAttributeType == .typeDirectory,
                  let modified = attrs[.modificationDate] as? Date, modified < cutoff else { continue }
            try? manager.removeItem(at: url)
        }
    }
}
