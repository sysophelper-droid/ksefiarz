import Foundation

/// Kontrola prologu przed uruchomieniem parsera. Sam zakaz ładowania zasobów
/// zewnętrznych w Foundation nie wyłącza rozwijania encji wewnętrznych.
struct SafeXML {
    let data: Data

    init(_ data: Data) throws {
        if let reason = Self.rejectionReason(data, allowUTF16: false) {
            throw KSeFError.xmlParsingFailed(reason)
        }
        self.data = data
    }

    func document() throws -> XMLDocument {
        do {
            return try XMLDocument(data: data, options: .nodeLoadExternalEntitiesNever)
        } catch {
            throw KSeFError.xmlParsingFailed("Dokument nie jest poprawnym XML: \(error.localizedDescription)")
        }
    }

    static func parseWorkbookPart(_ data: Data, delegate: XMLParserDelegate, failure: String) throws {
        if let reason = rejectionReason(data, allowUTF16: true) {
            throw TabularFileReaderError.invalidWorkbook(reason)
        }
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        parser.delegate = delegate
        guard parser.parse() else { throw TabularFileReaderError.invalidWorkbook(failure) }
    }

    /// DTD może wystąpić tylko przed elementem głównym. Pomijamy deklarację XML,
    /// komentarze i instrukcje, więc dosłowny tekst w komentarzu lub CDATA jest
    /// nieszkodliwy. Do parserów i obliczeń skrótu trafiają oryginalne bajty.
    private static func rejectionReason(_ data: Data, allowUTF16: Bool) -> String? {
        let encodingError = "Nieobsługiwane kodowanie XML."
        let prologError = "Nieprawidłowy prolog XML."
        let utf16 = data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF])
        var bytes = data
        if utf16 {
            guard let text = String(data: data, encoding: .utf16) else { return encodingError }
            bytes = Data(text.utf8)
        } else if data.starts(with: [0xEF, 0xBB, 0xBF]) {
            bytes = data.dropFirst(3)
        }

        // Składnię sprawdzamy na bajtach ASCII. Deklaracja nie może przełączyć
        // parsera na kodowanie, w którym ten sam prolog miałby inne znaczenie.
        while true {
            bytes = bytes.drop(while: { $0 == 32 || $0 == 9 || $0 == 10 || $0 == 13 })
            guard bytes.first == 0x3C, bytes.dropFirst().first != 0 else { return prologError }
            if bytes.starts(with: "<!DOCTYPE".utf8) {
                return "Deklaracja DOCTYPE jest niedozwolona w dokumencie XML."
            }
            if bytes.starts(with: "<!--".utf8) {
                guard let end = bytes.range(of: Data("-->".utf8)) else { return prologError }
                bytes = bytes[end.upperBound...]
            } else if bytes.starts(with: "<?".utf8) {
                guard let end = bytes.range(of: Data("?>".utf8)) else { return prologError }
                if bytes.starts(with: "<?xml".utf8) {
                    let declaration = String(decoding: bytes[..<end.lowerBound], as: UTF8.self)
                    let invalid = utf16
                        ? #"(?i)encoding\s*=\s*['"](?!utf-16['"])"#
                        : #"(?i)encoding\s*=\s*['"](?!utf-8['"])"#
                    if declaration.range(of: invalid, options: .regularExpression) != nil {
                        return encodingError
                    }
                }
                bytes = bytes[end.upperBound...]
            } else {
                return utf16 && !allowUTF16 ? encodingError : nil
            }
        }
    }
}
