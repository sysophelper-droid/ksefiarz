import AppKit
import Foundation

/// Błędy przekazania faktury do wysyłki e-mail.
public enum InvoiceEmailError: LocalizedError {
    case composeUnavailable
    case missingPDF
    case missingXML

    public var errorDescription: String? {
        switch self {
        case .composeUnavailable:
            return "Nie można otworzyć okna nowej wiadomości — sprawdź, czy w aplikacji Mail jest skonfigurowane konto pocztowe."
        case .missingPDF:
            return "Nie udało się wygenerować PDF faktury."
        case .missingXML:
            return "Faktura nie ma zapisanego dokumentu XML."
        }
    }
}

/// Przekazanie faktury do wysyłki e-mail przez systemowe okno tworzenia
/// wiadomości (NSSharingService — aplikacja Mail). Załączniki (PDF/XML)
/// są zapisywane do katalogu tymczasowego pod czytelnymi nazwami.
@MainActor
public enum InvoiceEmailService {

    /// Otwiera okno nowej wiadomości z adresatem, tematem, treścią
    /// i wybranymi załącznikami. Zwraca sterowanie po przekazaniu do Mail —
    /// samą wysyłkę użytkownik zatwierdza w oknie wiadomości.
    public static func compose(
        invoice: Invoice,
        recipient: String,
        subject: String,
        body: String,
        includePDF: Bool,
        includeXML: Bool,
        bilingualPDF: Bool = false
    ) throws {
        var attachments: [(name: String, data: Data)] = []
        let baseName = InvoiceEmailComposer.attachmentBaseName(for: invoice)
        if includePDF {
            guard let pdfData = InvoicePDFGenerator.pdfData(for: invoice, bilingual: bilingualPDF) else {
                throw InvoiceEmailError.missingPDF
            }
            attachments.append(("\(baseName).pdf", pdfData))
        }
        if includeXML {
            guard let xml = invoice.rawXmlContent, !xml.isEmpty else {
                throw InvoiceEmailError.missingXML
            }
            attachments.append(("\(baseName).xml", Data(xml.utf8)))
        }
        try compose(recipient: recipient, subject: subject, body: body, attachments: attachments)
    }

    /// Otwiera okno nowej wiadomości z dowolnym dokumentem (np. wezwaniem
    /// do zapłaty) — załącznik zapisywany do katalogu tymczasowego.
    public static func composeDocument(
        recipient: String,
        subject: String,
        body: String,
        attachmentName: String,
        attachmentData: Data
    ) throws {
        try compose(recipient: recipient, subject: subject, body: body,
                    attachments: [(attachmentName, attachmentData)])
    }

    private static func compose(
        recipient: String, subject: String, body: String, attachments: [(name: String, data: Data)]
    ) throws {
        guard let service = NSSharingService(named: .composeEmail) else {
            throw InvoiceEmailError.composeUnavailable
        }
        try EmailAttachmentFiles.withFiles(attachments, in: FileManager.default.temporaryDirectory) { urls in
            let items: [Any] = [body] + urls
            service.recipients = recipient.isEmpty ? [] : [recipient]
            service.subject = subject
            guard service.canPerform(withItems: items) else {
                throw InvoiceEmailError.composeUnavailable
            }
            service.perform(withItems: items)
        }
    }
}
