import AppKit
import Foundation
import PDFKit
import Vision

/// Błędy rozpoznawania tekstu ze skanu/PDF faktury.
public enum InvoiceOCRError: LocalizedError {
    case unreadableFile
    case emptyDocument
    case noTextRecognized
    case recognitionFailed

    public var errorDescription: String? {
        switch self {
        case .unreadableFile:
            return "Nie udało się odczytać pliku — obsługiwane są PDF oraz obrazy (PNG, JPEG, TIFF, HEIC)."
        case .emptyDocument:
            return "Dokument nie zawiera żadnej strony."
        case .noTextRecognized:
            return "Nie rozpoznano tekstu w dokumencie — sprawdź jakość skanu."
        case .recognitionFailed:
            return "Nie udało się dokończyć rozpoznawania tekstu. Spróbuj ponownie za chwilę lub uzupełnij dane ręcznie."
        }
    }
}

/// Rozpoznawanie tekstu faktury kosztowej ze skanu/PDF — natywnie przez
/// macOS Vision (bez zależności zewnętrznych). PDF z warstwą tekstową
/// czytany jest wprost przez PDFKit (szybciej i bez błędów OCR); skan
/// (obraz albo PDF bez tekstu) przechodzi przez `VNRecognizeTextRequest`.
public enum InvoiceOCRService {

    /// Limit stron PDF — faktury są krótkie, a OCR dużych dokumentów
    /// jest kosztowny; istotne pola i tak są na początku.
    public static let maxPages = 4

    /// Minimalna liczba znaków warstwy tekstowej strony PDF, przy której
    /// ufamy jej zamiast OCR (skan zapisany jako PDF ma pustą warstwę).
    static let minTextLayerCharacters = 32

    /// Docelowa gęstość renderowania strony PDF do OCR.
    private static let renderDPI: CGFloat = 300
    private static let maxRenderDimension: CGFloat = 4000

    /// Odczyt do formularza zachowuje również konkurencyjne wyniki Vision.
    public static func extract(at url: URL, ownNIP: String? = nil) async throws -> InvoiceOCRExtraction {
        try await Task.detached(priority: .userInitiated) {
            let lines = try await recognizeLines(at: url)
            return InvoiceOCRParser.parse(recognizedLines: lines, ownNIP: ownNIP)
        }.value
    }

    /// Surowy tekst w kolejności czytania, bez informacji o rozbieżnościach.
    /// Do wypełnienia pól faktury używaj metody extract(at:ownNIP:).
    public static func recognizeTextLines(at url: URL) async throws -> [String] {
        try await Task.detached(priority: .userInitiated) {
            try await recognizeLines(at: url).map(\.text)
        }.value
    }

    private static func recognizeLines(at url: URL) async throws -> [InvoiceOCRLine] {
        if let pdf = PDFDocument(url: url) {
            return try await recognizeLines(pdf: pdf)
        }
        if let image = loadCGImage(from: url) {
            let lines = try await ocrLines(cgImage: image)
            guard !lines.isEmpty else { throw InvoiceOCRError.noTextRecognized }
            return lines
        }
        throw InvoiceOCRError.unreadableFile
    }

    // MARK: - PDF

    private static func recognizeLines(pdf: PDFDocument) async throws -> [InvoiceOCRLine] {
        guard pdf.pageCount > 0 else { throw InvoiceOCRError.emptyDocument }
        var lines: [InvoiceOCRLine] = []
        for pageIndex in 0..<min(pdf.pageCount, maxPages) {
            guard let page = pdf.page(at: pageIndex) else { continue }
            let textLayer = page.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if textLayer.filter({ !$0.isWhitespace }).count >= minTextLayerCharacters {
                lines.append(contentsOf: textLayer.components(separatedBy: .newlines).map { InvoiceOCRLine(text: $0) })
            } else if let image = render(page: page) {
                lines.append(contentsOf: try await ocrLines(cgImage: image))
            }
        }
        guard lines.contains(where: { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }) else {
            throw InvoiceOCRError.noTextRecognized
        }
        return lines
    }

    /// Renderuje stronę PDF do bitmapy o gęstości OCR (skan bez warstwy
    /// tekstowej), z limitem wymiaru chroniącym pamięć.
    private static func render(page: PDFPage) -> CGImage? {
        let bounds = page.bounds(for: .mediaBox)
        guard bounds.width > 0, bounds.height > 0 else { return nil }
        var scale = renderDPI / 72
        let maxSide = max(bounds.width, bounds.height) * scale
        if maxSide > maxRenderDimension {
            scale *= maxRenderDimension / maxSide
        }
        let size = CGSize(width: bounds.width * scale, height: bounds.height * scale)
        let image = page.thumbnail(of: size, for: .mediaBox)
        var rect = CGRect(origin: .zero, size: image.size)
        return image.cgImage(forProposedRect: &rect, context: nil, hints: nil)
    }

    // MARK: - Obrazy

    /// Wczytuje obraz w rozmiarze odpowiednim dla Vision. ImageIO stosuje
    /// orientację EXIF (typową dla zdjęć z telefonu) i ogranicza dłuższy bok,
    /// aby duży plik nie był dekodowany do pełnej, wielusetmegabajtowej bitmapy.
    static func loadCGImage(from url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              CGImageSourceGetCount(source) > 0 else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: Int(maxRenderDimension),
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    // MARK: - Vision

    private static func textRequest(level: VNRequestTextRecognitionLevel) -> VNRecognizeTextRequest {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = level
        request.usesLanguageCorrection = true
        // Polski + angielski, ale tylko w formie faktycznie wspieranej przez
        // Vision na tym systemie (żądanie niewspieranego języka kończy się
        // błędem `perform`); bez trafień zostaje domyślna lista systemowa.
        let wantedPrefixes = ["pl", "en"]
        if let supported = try? request.supportedRecognitionLanguages() {
            let available = wantedPrefixes.compactMap { prefix in
                supported.first { $0.hasPrefix(prefix) }
            }
            if !available.isEmpty { request.recognitionLanguages = available }
        }
        return request
    }

    /// Ograniczamy ponowienia do wykonania żądania na już odczytanej
    /// bitmapie. Nie czytamy pliku ponownie ani nie powtarzamy innych stron.
    static func withVisionRetry<T>(_ perform: () throws -> T) async throws -> T {
        for attempt in 0..<3 {
            if attempt > 0 { try await Task.sleep(for: .milliseconds(150 * attempt)) }
            do {
                return try perform()
            } catch {
                guard isEngineFailure(error) else { throw error }
            }
        }
        throw InvoiceOCRError.recognitionFailed
    }

    private static func isEngineFailure(_ error: Error) -> Bool {
        // Ogólny błąd wykonania może opakowywać np. błąd odczytu pliku.
        let cause = (error as NSError).userInfo[NSUnderlyingErrorKey] as? Error ?? error
        let ns = cause as NSError
        if [NSCocoaErrorDomain, NSPOSIXErrorDomain, NSURLErrorDomain].contains(ns.domain) { return false }
        if ns.domain == VNErrorDomain {
            switch VNErrorCode(rawValue: ns.code) {
            case .operationFailed, .internalError, .timeout: return true
            case .unknownError: break
            default: return false
            }
        }
        // macOS 27 potrafi zwrócić bezpośrednio błąd silnika bez publicznego
        // kodu Vision. Rozpoznajemy konkretną awarię kończenia obliczeń.
        let signature = "e5rt_stream_completion_handler call failed"
        return String(describing: cause).contains(signature) || ns.localizedDescription.contains(signature)
    }

    private static func recognize(_ image: CGImage, level: VNRequestTextRecognitionLevel) async throws -> [VNRecognizedTextObservation] {
        try await withVisionRetry {
            let request = textRequest(level: level)
            let handler = VNImageRequestHandler(cgImage: image, options: [:])
            try handler.perform([request])
            return request.results ?? []
        }
    }

    /// Rozpoznaje tekst na obrazie i zwraca linie w kolejności czytania
    /// (z góry na dół, w wierszu od lewej).
    private static func ocrLines(cgImage: CGImage) async throws -> [InvoiceOCRLine] {
        let observations = try await recognize(cgImage, level: .accurate)
        guard !observations.isEmpty else { return [] }

        // Nawet wszystkie propozycje .accurate potrafią gubić tę samą cyfrę.
        // Drugi tryb czyta tę samą bitmapę. Brak potwierdzenia kwoty
        // traktujemy jak niepewny odczyt.
        let checks = try await recognize(cgImage, level: .fast)
            .sorted { $0.boundingBox.minX < $1.boundingBox.minX }

        // Vision zwraca współrzędne znormalizowane z początkiem w lewym
        // dolnym rogu — sortowanie od góry, w obrębie wiersza od lewej.
        // Wiersz to skwantyzowane midY (klucz, nie komparator z tolerancją —
        // ten nie byłby przechodni, a `sorted` wymaga spójnego porządku).
        let rowHeight: CGFloat = 0.012
        let sorted = observations.sorted { lhs, rhs in
            let lhsRow = ((1 - lhs.boundingBox.midY) / rowHeight).rounded(.down)
            let rhsRow = ((1 - rhs.boundingBox.midY) / rowHeight).rounded(.down)
            if lhsRow != rhsRow { return lhsRow < rhsRow }
            return lhs.boundingBox.minX < rhs.boundingBox.minX
        }
        return sorted.compactMap { observation in
            let candidates = observation.topCandidates(2)
            guard let text = candidates.first?.string else { return nil }
            var line = InvoiceOCRLine(text: text)
            guard candidates.contains(where: { !InvoiceOCRParser.amounts(in: $0.string).isEmpty }) else { return line }
            line.alternatives = candidates.dropFirst().map(\.string)
            // Oba tryby mogą inaczej dzielić wiersz na fragmenty. Porównujemy
            // ten sam obszar strony, a nie numery obserwacji.
            let box = observation.boundingBox
            let check = checks.filter {
                box.contains(CGPoint(x: $0.boundingBox.midX, y: $0.boundingBox.midY))
            }.compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
            line.alternatives.append(check)
            return line
        }
    }
}
