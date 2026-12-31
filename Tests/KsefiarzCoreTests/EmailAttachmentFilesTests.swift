import Foundation
import Testing
@testable import KsefiarzCore

@Suite("Pliki tymczasowe załączników Mail")
struct EmailAttachmentFilesTests {
    private let manager = FileManager.default
    private let week: TimeInterval = 7 * 24 * 60 * 60

    private func temporaryDirectory() throws -> URL {
        let root = manager.temporaryDirectory.appending(component: UUID().uuidString, directoryHint: .isDirectory)
        try manager.createDirectory(at: root, withIntermediateDirectories: false)
        return root
    }

    @Test("Po przekazaniu Mail ma dostęp do PDF i XML, a następny start po tygodniu je usuwa")
    func czasZycia() throws {
        let root = try temporaryDirectory()
        defer { try? manager.removeItem(at: root) }
        let xml = Data("<Faktura/>".utf8)
        let pdf = Data("PDF".utf8)
        var files: [URL] = []
        try EmailAttachmentFiles.withFiles([("Faktura.pdf", pdf), ("Faktura.xml", xml)], in: root) {
            files = $0
        }
        let directory = try #require(files.first?.deletingLastPathComponent())
        let attrs = try manager.attributesOfItem(atPath: directory.path)
        #expect(attrs[.posixPermissions] as? Int == 0o700)
        let modified = try #require(attrs[.modificationDate] as? Date)
        EmailAttachmentFiles.removeExpired(in: root, now: modified.addingTimeInterval(week))
        #expect(try Data(contentsOf: files[0]) == pdf)
        #expect(try Data(contentsOf: files[1]) == xml)
        EmailAttachmentFiles.removeExpired(in: root, now: modified.addingTimeInterval(week + 1))
        #expect(!manager.fileExists(atPath: directory.path))
    }

    @Test("Sprzątanie pomija obce katalogi, pliki, dowiązania i cele dowiązań w starym katalogu")
    func tylkoKatalogiAplikacji() throws {
        let root = try temporaryDirectory()
        defer { try? manager.removeItem(at: root) }
        let other = root.appending(component: "KsefiarzEmail-prywatne")
        let nested = other.appending(component: "KsefiarzEmail-\(UUID())")
        let file = root.appending(component: "KsefiarzEmail-\(UUID())")
        let old = root.appending(component: "KsefiarzEmail-\(UUID())")
        let link = root.appending(component: "KsefiarzEmail-\(UUID())")
        try manager.createDirectory(at: nested, withIntermediateDirectories: true)
        try manager.createDirectory(at: old, withIntermediateDirectories: false)
        try Data("test".utf8).write(to: file)
        try manager.createSymbolicLink(at: link, withDestinationURL: other)
        try manager.createSymbolicLink(at: old.appending(component: "link"), withDestinationURL: other)
        let later = Date.now.addingTimeInterval(week * 2)
        EmailAttachmentFiles.removeExpired(in: link, now: later)
        EmailAttachmentFiles.removeExpired(in: root, now: later)
        #expect(!manager.fileExists(atPath: old.path))
        #expect(manager.fileExists(atPath: nested.path))
        #expect(try Data(contentsOf: file) == Data("test".utf8))
        #expect(try manager.destinationOfSymbolicLink(atPath: link.path) == other.path)
    }

    @Test("Błąd przed przekazaniem do Mail i brak załączników nie zostawiają plików")
    func brakPozostalosci() throws {
        let root = try temporaryDirectory()
        defer { try? manager.removeItem(at: root) }
        #expect(throws: InvoiceEmailError.self) {
            try EmailAttachmentFiles.withFiles([("plik.pdf", Data())], in: root) { _ in
                throw InvoiceEmailError.composeUnavailable
            }
        }
        #expect(throws: CocoaError.self) {
            try EmailAttachmentFiles.withFiles([("../plik.xml", Data())], in: root) { _ in
                Issue.record("Nazwa załącznika nie może być ścieżką.")
            }
        }
        try EmailAttachmentFiles.withFiles([], in: root) { files in #expect(files.isEmpty) }
        #expect(try manager.contentsOfDirectory(atPath: root.path).isEmpty)
    }
}
