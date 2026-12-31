import Foundation

/// Wspólna ścieżka przycisków wysyłki formularza i szczegółów faktury.
@MainActor
enum InvoiceSendEngine {
    // Automat, szczegóły i arkusz wsadowy mogą rozpocząć pracę z tym samym
    // dokumentem, zanim pierwsza operacja sieciowa otrzyma numer sesji.
    private static var inFlight = Set<UUID>()

    /// Dwa formularze nowej faktury nie mają jeszcze identyfikatora SwiftData.
    private struct DraftKey: Hashable {
        let sellerNIP: String
        let number: String
        let documentType: String
    }
    private static var newDrafts = Set<DraftKey>()

    static func isSending(_ invoice: Invoice) -> Bool {
        inFlight.contains(invoice.id)
    }

    static func withReservation<T>(
        _ invoices: [Invoice], perform: () async throws -> T
    ) async throws -> T {
        let ids = Set(invoices.map(\.id))
        guard ids.count == invoices.count, inFlight.isDisjoint(with: ids) else {
            throw KSeFError.invoiceAlreadySubmitted
        }
        inFlight.formUnion(ids)
        defer { inFlight.subtract(ids) }
        return try await perform()
    }

    /// Formularz utrwala migawkę szkicu dopiero po przekazaniu dokumentu.
    /// W szczegółach ten sam zapis trafia do istniejącej faktury.
    static func send(
        _ draft: InvoiceDraft,
        existing: Invoice?,
        using service: KSeFService,
        invoiceForXML: @escaping @MainActor (String) -> Invoice
    ) async throws -> Invoice {
        if let existing, !existing.isLocalOnly || existing.ksefSessionReference != nil {
            throw KSeFError.invoiceAlreadySubmitted
        }
        let key = DraftKey(
            sellerNIP: draft.sellerNIP, number: InvoiceValidator.normalizedNumber(draft.invoiceNumber),
            documentType: draft.documentType
        )
        if existing == nil, !newDrafts.insert(key).inserted {
            throw KSeFError.invoiceAlreadySubmitted
        }
        defer { if existing == nil { newDrafts.remove(key) } }
        return try await withReservation(existing.map { [$0] } ?? []) {
            if !draft.attachments.isEmpty {
                let errors = InvoiceValidator.validate(draft)
                guard errors.isEmpty else { throw KSeFError.validationFailed(errors) }
                let xml = FA2XMLGenerator.generateXML(for: draft)
                return try await BatchSendEngine.sendSingle(
                    xml: xml, environmentRaw: service.environment.rawValue, using: service,
                    offlineMode: false, invoiceForXML: invoiceForXML
                )
            }

            let result = try await service.sendInvoice(draft)
            let invoice = invoiceForXML(result.xml)
            invoice.rawXmlContent = result.xml
            invoice.ksefEnvironmentRaw = service.environment.rawValue
            applyInteractive(result, to: invoice, now: .now)
            return invoice
        }
    }

    static func applyInteractive(_ result: KSeFSendResult, to invoice: Invoice, now: Date) {
        invoice.ksefSessionReference = result.sessionReferenceNumber
        invoice.ksefInvoiceReference = result.invoiceReferenceNumber
        invoice.ksefSubmissionStatus = result.processingResult.status
        invoice.ksefStatusCode = result.processingResult.statusCode
        invoice.ksefStatusDescription = result.processingResult.description
        invoice.ksefLastCheckedAt = now
        if let ksefNumber = result.ksefNumber {
            invoice.ksefId = ksefNumber
            invoice.ksefAcceptedAt = result.processingResult.acquisitionDate ?? now
        }
    }
}

extension FA3AttachmentBlock {
    /// O trasie dosłania decyduje dokument źródłowy, także po odtworzeniu
    /// kopii bez attachmentJSON. Nie serializujemy ponownie drzewa XML.
    static func isPresent(in xml: Data) throws -> Bool {
        guard let root = try? XMLDocument(data: xml, options: .nodeLoadExternalEntitiesNever).rootElement() else {
            throw KSeFError.xmlParsingFailed("Nie można rozpoznać dokumentu faktury.")
        }
        return root.children?.contains { $0.kind == .element && $0.localName == "Zalacznik" } == true
    }
}
