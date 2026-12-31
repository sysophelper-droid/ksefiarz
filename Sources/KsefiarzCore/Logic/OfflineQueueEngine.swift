import Foundation

/// Minimalny kontrakt wysyłki gotowego XML — testy podstawiają atrapę.
public protocol KSeFInvoiceSending: AnyObject {
    func sendInvoiceXML(_ xmlData: Data, offlineMode: Bool) async throws -> KSeFSendResult
}

extension KSeFService: KSeFInvoiceSending {}

/// Kolejka dokumentów offline24: wyszukuje faktury oczekujące na dosłanie
/// do KSeF i wysyła ZAPISANY dokument XML (bajt w bajt — jego skrót widnieje
/// w kodach QR na przekazanym nabywcy egzemplarzu).
@MainActor
public enum OfflineQueueEngine {

    public struct SendSummary: Equatable, Sendable {
        public var sent = 0
        public var accepted = 0
        public var rejected = 0
        public var failures = 0

        public init() {}
    }

    /// Faktury oczekujące w kolejce offline dla bieżącego środowiska.
    public static func pending(in invoices: [Invoice], environmentRaw: String) -> [Invoice] {
        invoices.filter {
            $0.ksefSubmissionStatus == .offlinePending
                && !InvoiceSendEngine.isSending($0)
                && ($0.ksefEnvironmentRaw.isEmpty || $0.ksefEnvironmentRaw == environmentRaw)
                && !($0.rawXmlContent ?? "").isEmpty
        }
    }

    /// Dosyła pojedynczy dokument offline. Aktualizuje pola faktury
    /// (referencje, status, numer KSeF) zgodnie z wynikiem.
    @discardableResult
    public static func send(
        _ invoice: Invoice,
        using service: KSeFInvoiceSending,
        environmentRaw: String? = nil,
        now: Date = .now
    ) async throws -> KSeFInvoiceProcessingResult {
        guard invoice.ksefSubmissionStatus == .offlinePending,
              invoice.ksefId == nil, invoice.ksefSessionReference == nil, invoice.ksefInvoiceReference == nil,
              let xml = invoice.rawXmlContent, !xml.isEmpty else {
            throw KSeFError.invalidResponse
        }
        let data = Data(xml.utf8)
        guard invoice.offlineHashBase64.isEmpty || invoice.offlineHashBase64 == KSeFCrypto.sha256Base64(data) else {
            throw KSeFError.offlineHashMismatch
        }
        return try await InvoiceSendEngine.withReservation([invoice]) {
            if try FA3AttachmentBlock.isPresent(in: data) {
                guard let batch = service as? KSeFBatchSending else { throw KSeFError.attachmentRequiresBatch }
                _ = try await BatchSendEngine.sendSingle(
                    xml: xml, environmentRaw: environmentRaw ?? invoice.ksefEnvironmentRaw,
                    using: batch, offlineMode: true, now: now
                ) { _ in
                    invoice.isOfflineMode = true
                    return invoice
                }
                return KSeFInvoiceProcessingResult(
                    status: invoice.ksefSubmissionStatus, statusCode: invoice.ksefStatusCode,
                    description: invoice.ksefStatusDescription ?? "", ksefNumber: invoice.ksefId,
                    acquisitionDate: invoice.ksefAcceptedAt
                )
            }
            let result = try await service.sendInvoiceXML(data, offlineMode: true)
            InvoiceSendEngine.applyInteractive(result, to: invoice, now: now)
            return result.processingResult
        }
    }

    /// Dosyła wszystkie oczekujące dokumenty. Błąd (np. brak sieci) zostawia
    /// dokument w kolejce — kolejna próba przy następnym przebiegu.
    public static func sendPending(
        _ invoices: [Invoice],
        environmentRaw: String,
        using service: KSeFInvoiceSending,
        now: Date = .now
    ) async -> SendSummary {
        var summary = SendSummary()
        for invoice in pending(in: invoices, environmentRaw: environmentRaw) {
            do {
                let result = try await send(invoice, using: service, environmentRaw: environmentRaw, now: now)
                if result.status == .offlinePending {
                    summary.failures += 1
                    continue
                }
                summary.sent += 1
                if result.status == .accepted { summary.accepted += 1 }
                if result.status == .rejected { summary.rejected += 1 }
            } catch {
                summary.failures += 1
            }
        }
        return summary
    }
}
