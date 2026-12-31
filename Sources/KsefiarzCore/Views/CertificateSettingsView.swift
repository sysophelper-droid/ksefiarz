import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// Sekcja Ustawień: certyfikaty KSeF (uwierzytelniający typ 1 i offline typ 2).
/// Certyfikaty można uzyskać wprost z KSeF (wniosek CSR — wymaga zalogowania
/// podpisem: na środowisku testowym wystarcza self-signed, na produkcji
/// istniejący certyfikat KSeF) albo zaimportować z pliku (.p12 / PEM).
struct CertificateSettingsSection: View {

    @ObservedObject private var certificateStore = KSeFCertificateStore.shared
    @AppStorage(AppSettingsKeys.nip) private var nip = ""
    @AppStorage(AppSettingsKeys.environment) private var environmentRaw = KSeFEnvironment.test.rawValue
    @AppStorage(AppSettingsKeys.autoRenewCertificates) private var autoRenew = true

    @State private var isBusy = false
    @State private var statusMessage: String?
    @State private var statusIsError = false

    private var environment: KSeFEnvironment {
        KSeFEnvironment(rawValue: environmentRaw) ?? .test
    }

    /// Czy da się złożyć wniosek do KSeF: na teście zawsze (bootstrap
    /// self-signed), gdzie indziej tylko z ważnym certyfikatem typu 1.
    private var canRequestFromKSeF: Bool {
        environment == .test
            || certificateStore.authenticationCertificate?.info?.isValid() == true
    }

    var body: some View {
        Section {
            certificateRow(
                type: .authentication,
                certificate: certificateStore.authenticationCertificate
            )
            certificateRow(
                type: .offline,
                certificate: certificateStore.offlineCertificate
            )

            HStack(spacing: 12) {
                Menu {
                    Button("Certyfikat uwierzytelniający (typ 1)") {
                        Task { await requestFromKSeF(type: .authentication) }
                    }
                    Button("Certyfikat offline (typ 2)") {
                        Task { await requestFromKSeF(type: .offline) }
                    }
                } label: {
                    Label("Uzyskaj z KSeF", systemImage: "checkmark.seal")
                }
                .fixedSize()
                .disabled(isBusy || !canRequestFromKSeF || nip.isEmpty)
                .help(canRequestFromKSeF
                    ? "Składa wniosek certyfikacyjny — klucz prywatny powstaje na tym komputerze."
                    : "Wniosek wymaga zalogowania podpisem — najpierw zaimportuj certyfikat z Aplikacji Podatnika.")

                Menu {
                    Button("Jako uwierzytelniający (typ 1)") {
                        Task { await importFromFile(type: .authentication) }
                    }
                    Button("Jako offline (typ 2)") {
                        Task { await importFromFile(type: .offline) }
                    }
                } label: {
                    Label("Importuj z pliku…", systemImage: "square.and.arrow.down")
                }
                .fixedSize()
                .disabled(isBusy)

                if isBusy {
                    ProgressView().controlSize(.small)
                }
            }

            if let statusMessage {
                Label(statusMessage, systemImage: statusIsError ? "exclamationmark.triangle.fill" : "checkmark.circle")
                    .font(.callout)
                    .foregroundStyle(statusIsError ? .red : .green)
            }

            Toggle("Automatycznie odnawiaj certyfikaty przed wygaśnięciem", isOn: $autoRenew)
                .help("Na ok. 30 dni przed końcem ważności aplikacja sama złoży wniosek o nowy certyfikat (typ 1 i typ 2) i podmieni go w pęku kluczy. Wymaga ważnego certyfikatu typu 1 do zalogowania — po jego wygaśnięciu odnowienie trzeba wykonać ręcznie (import z pliku).")
        } header: {
            Text("Certyfikaty KSeF")
        } footer: {
            Text("""
            Aplikacja najpierw próbuje zalogować się certyfikatem uwierzytelniającym (typ 1). Jeśli to się nie uda, używa skonfigurowanego tokenu KSeF.

            Tokeny utworzone przed 1.01.2027 są ważne do 30.11.2027. Tokeny utworzone dotychczasową metodą od 1.01 do 30.09.2027 są ważne przez 90 dni od utworzenia. Nowe tokeny KSeF mogą być ważne do 365 dni (domyślnie 90 dni).

            Certyfikat offline (typ 2) służy wyłącznie do podpisywania kodu QR „CERTYFIKAT” na dokumentach trybu offline24. Na produkcji pierwszy certyfikat uzyskasz w Aplikacji Podatnika KSeF 2.0 za pomocą podpisu kwalifikowanego lub Profilu Zaufanego. Zaimportuj go z pliku, a kolejne aplikacja odnowi sama.

            Wskaż plik .crt oraz osobny, zaszyfrowany klucz prywatny. Aplikacja poprosi o hasło do klucza. Obsługuje też pliki .p12/.pfx oraz PEM z kluczem jawnym. Certyfikaty i klucze prywatne pozostają w pęku kluczy, osobno dla każdego środowiska. Kopie zapasowe ich nie zawierają.
            """)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: Wiersz certyfikatu

    @ViewBuilder
    private func certificateRow(type: KSeFCertificateType, certificate: KSeFCertificate?) -> some View {
        LabeledContent(type.displayName) {
            HStack(spacing: 8) {
                if let certificate, let info = certificate.info {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(info.subjectSummary)
                        Text("nr \(certificate.serialNumberHex) · ważny do \(info.validTo.formatted(date: .abbreviated, time: .omitted))")
                            .foregroundStyle(expiryColor(info))
                    }
                    .font(.callout)
                    Button {
                        certificateStore.delete(type: type)
                        showStatus("Usunięto certyfikat: \(type.displayName).", isError: false)
                    } label: {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(.borderless)
                    .help("Usuń certyfikat z pęku kluczy")
                } else {
                    Text("brak")
                        .foregroundStyle(.secondary)
                }
            }
        }
        if let info = certificate?.info {
            if !info.isValid() {
                Label("Certyfikat wygasł — uzyskaj nowy albo zaimportuj aktualny.", systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.red)
            } else if info.daysToExpiry() <= 30 {
                Label("Certyfikat wygasa za \(info.daysToExpiry()) dni — odnów go zawczasu.", systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.orange)
            }
        }
    }

    private func expiryColor(_ info: KSeFCertificate.CertificateInfo) -> Color {
        if !info.isValid() { return .red }
        if info.daysToExpiry() <= 30 { return .orange }
        return .secondary
    }

    // MARK: Wniosek do KSeF

    /// Składa wniosek o certyfikat: loguje się istniejącym certyfikatem
    /// typu 1, a na środowisku testowym — jednorazowym self-signed.
    @MainActor
    private func requestFromKSeF(type: KSeFCertificateType) async {
        guard !nip.isEmpty else {
            showStatus("Uzupełnij NIP w zakładce Firma.", isError: true)
            return
        }
        isBusy = true
        defer { isBusy = false }

        do {
            let bootstrap: KSeFCertificate
            if let existing = certificateStore.authenticationCertificate,
               existing.info?.isValid() == true {
                bootstrap = existing
            } else if environment == .test {
                let key = try X509Builder.generateRSAKeyPair()
                let der = try X509Builder.makeSelfSignedCertificate(
                    subject: [
                        .countryName("PL"),
                        .organizationName("Ksefiarz \(nip)"),
                        .commonName("Ksefiarz \(nip)"),
                        .organizationIdentifier("VATPL-\(nip)"),
                    ],
                    privateKey: key
                )
                bootstrap = KSeFCertificate(
                    certificateDER: der,
                    privateKeyDER: try X509Builder.exportPrivateKey(key)
                )
            } else {
                showStatus("Na tym środowisku wniosek wymaga ważnego certyfikatu typu 1 — zaimportuj go z pliku.", isError: true)
                return
            }

            let service = KSeFService(
                environment: environment,
                nip: nip,
                authToken: "",
                certificate: bootstrap
            )
            let issued = try await service.requestCertificate(
                name: KSeFService.certificateName(for: type),
                type: type
            )
            certificateStore.save(issued, type: type)
            let expiry = issued.info?.validTo.formatted(date: .abbreviated, time: .omitted) ?? "?"
            showStatus("Wystawiono certyfikat (\(type.displayName)), ważny do \(expiry).", isError: false)
        } catch {
            showStatus(error.localizedDescription, isError: true)
        }
    }

    // MARK: Import z pliku

    /// Importuje certyfikat z pliku .p12/.pfx (z hasłem) albo PEM
    /// (certyfikat + klucz — w jednym lub dwóch plikach).
    /// Sygnał anulowania importu przez użytkownika — nie pokazujemy błędu.
    private struct ImportCancelled: Error {}

    @MainActor
    private func importFromFile(type: KSeFCertificateType) async {
        let panel = NSOpenPanel()
        panel.message = "Wybierz plik certyfikatu (.crt/.pem albo .p12/.pfx)"
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url,
              let data = try? Data(contentsOf: url) else { return }

        do {
            let certificate: KSeFCertificate
            if let text = String(data: data, encoding: .utf8), text.contains("-----BEGIN") {
                certificate = try importPEM(text)
            } else {
                guard let password = askPassword(
                    title: "Hasło pliku \(url.lastPathComponent)",
                    info: "Podaj hasło zabezpieczające plik PKCS#12."
                ) else { return }
                certificate = try KSeFCertificateImporter.importPKCS12(data: data, password: password)
            }
            guard let info = certificate.info else {
                showStatus("Nie udało się odczytać pól certyfikatu.", isError: true)
                return
            }
            certificateStore.save(certificate, type: type)
            showStatus(
                "Zaimportowano: \(info.subjectSummary), ważny do \(info.validTo.formatted(date: .abbreviated, time: .omitted)).",
                isError: false
            )
        } catch is ImportCancelled {
            // Użytkownik anulował podanie hasła lub wybór pliku — bez komunikatu.
        } catch {
            showStatus(error.localizedDescription, isError: true)
        }
    }

    /// Import PEM — gdy w pliku brak klucza prywatnego, prosi o drugi plik
    /// (typowo certyfikat `.crt` + osobny plik klucza z KSeF). Zaszyfrowany
    /// klucz (`ENCRYPTED PRIVATE KEY`) wymaga hasła — pytamy o nie.
    @MainActor
    private func importPEM(_ text: String) throws -> KSeFCertificate {
        if text.contains("PRIVATE KEY-----") {
            let password = try passwordIfEncrypted(text, fileName: "certyfikat")
            return try KSeFCertificateImporter.importPEM(
                certificatePEM: text, privateKeyPEM: text, password: password
            )
        }
        let panel = NSOpenPanel()
        panel.message = "Wybierz plik klucza prywatnego (.key/.pem)"
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url,
              let keyText = try? String(contentsOf: url, encoding: .utf8) else {
            throw ImportCancelled()
        }
        let password = try passwordIfEncrypted(keyText, fileName: url.lastPathComponent)
        return try KSeFCertificateImporter.importPEM(
            certificatePEM: text, privateKeyPEM: keyText, password: password
        )
    }

    /// Jeśli klucz PEM jest zaszyfrowany, pyta o hasło; `nil` = klucz jawny.
    /// Anulowanie okna hasła zgłasza `ImportCancelled`.
    @MainActor
    private func passwordIfEncrypted(_ keyPEM: String, fileName: String) throws -> String? {
        guard keyPEM.contains("ENCRYPTED PRIVATE KEY-----") else { return nil }
        guard let password = askPassword(
            title: "Hasło klucza prywatnego",
            info: "Klucz prywatny (\(fileName)) jest zaszyfrowany. Podaj hasło, którym go zabezpieczono."
        ) else {
            throw ImportCancelled()
        }
        return password
    }

    /// Modalne pytanie o hasło (PKCS#12 albo zaszyfrowany klucz PEM).
    @MainActor
    private func askPassword(title: String, info: String) -> String? {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = info
        alert.addButton(withTitle: "Importuj")
        alert.addButton(withTitle: "Anuluj")
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        return field.stringValue
    }

    private func showStatus(_ message: String, isError: Bool) {
        statusMessage = message
        statusIsError = isError
    }
}
