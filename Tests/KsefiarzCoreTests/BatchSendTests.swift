import Foundation
import SwiftData
import Testing
@testable import KsefiarzCore

// MARK: - Pomocnicze

/// Poprawny, walidowalny dokument lokalny (sprzedaż VAT).
@MainActor
private func makeLocalSalesInvoice(
    number: String = "FV/2026/07/001",
    isSelfInvoicing: Bool = false,
    kind: Invoice.Kind = .sales
) -> Invoice {
    Invoice(
        invoiceNumber: number,
        issueDate: FA2Format.dateFormatter.date(from: "2026-07-01")!,
        sellerName: "ACME Sp. z o.o.",
        sellerNIP: "5260250274",
        sellerAddress: "ul. Przykładowa 1, 00-001 Warszawa",
        buyerName: "Kontrahent S.A.",
        buyerNIP: "1111111111",
        buyerAddress: "ul. Testowa 2, 30-001 Kraków",
        netAmount: 100,
        vatAmount: 23,
        grossAmount: 123,
        isSelfInvoicing: isSelfInvoicing,
        kind: kind
    )
}

/// Lokalna faktura VAT RR (dokument zakupowy wystawiany przez nas jako
/// nabywcę) — struktura FA_RR(1), osobny formCode sesji.
@MainActor
private func makeLocalRRInvoice(number: String = "RR/2026/07/001") -> Invoice {
    Invoice(
        invoiceNumber: number,
        issueDate: FA2Format.dateFormatter.date(from: "2026-07-01")!,
        sellerName: "Rolnik Ryczałtowy",
        sellerNIP: "1111111111",
        sellerAddress: "Wieś 1, 00-002 Pole",
        buyerName: "ACME Sp. z o.o.",
        buyerNIP: "5260250274",
        buyerAddress: "ul. Przykładowa 1, 00-001 Warszawa",
        netAmount: 100,
        vatAmount: 7,
        grossAmount: 107,
        documentType: "VAT_RR",
        kind: .purchase
    )
}

/// Skrót dokumentu tak, jak liczy go korelacja wyników (SHA-256 zapisanego XML).
@MainActor
private func storedHash(of invoice: Invoice) -> String {
    KSeFCrypto.sha256Base64(Data((invoice.rawXmlContent ?? "").utf8))
}

private func acceptedOutcome(
    hash: String,
    ksefNumber: String = "5260250274-20260701-ABCDEF-ABCDEF-AB",
    reference: String = "20260701-EE-AAA-BBB-01"
) -> KSeFBatchInvoiceOutcome {
    KSeFBatchInvoiceOutcome(
        referenceNumber: reference,
        invoiceNumber: nil,
        invoiceHash: hash,
        invoiceFileName: nil,
        result: KSeFInvoiceProcessingResult(
            status: .accepted,
            statusCode: 200,
            description: "Sukces",
            ksefNumber: ksefNumber,
            acquisitionDate: Date(timeIntervalSince1970: 1_790_000_000)
        )
    )
}

private func rejectedOutcome(hash: String) -> KSeFBatchInvoiceOutcome {
    KSeFBatchInvoiceOutcome(
        referenceNumber: "20260701-EE-AAA-BBB-02",
        invoiceNumber: nil,
        invoiceHash: hash,
        invoiceFileName: nil,
        result: KSeFInvoiceProcessingResult(
            status: .rejected,
            statusCode: 440,
            description: "Duplikat faktury"
        )
    )
}

private let processedStatus = KSeFBatchSessionStatus(
    code: 200, description: "Sesja wsadowa przetworzona pomyślnie",
    invoiceCount: nil, successfulInvoiceCount: nil, failedInvoiceCount: nil
)
private let inProgressStatus = KSeFBatchSessionStatus(
    code: 150, description: "Trwa przetwarzanie",
    invoiceCount: nil, successfulInvoiceCount: nil, failedInvoiceCount: nil
)
private let failedStatus = KSeFBatchSessionStatus(
    code: 435, description: "Błąd odszyfrowania zaszyfrowanych części archiwum",
    invoiceCount: nil, successfulInvoiceCount: nil, failedInvoiceCount: nil
)

// MARK: - Paczka ZIP

@Suite("Paczka wsadowa — ZIP i podział na części")
struct KSeFBatchPackageTests {

    private let files = [
        KSeFBatchFile(fileName: "faktura_00001.xml", content: Data("<Faktura>1</Faktura>".utf8)),
        KSeFBatchFile(fileName: "faktura_00002.xml", content: Data("<Faktura>2</Faktura>".utf8)),
    ]

    @Test("Mała paczka: jedna część, skrót liczony z surowego ZIP")
    func malaPaczka() throws {
        let package = try KSeFBatchPackage.build(files: files)
        #expect(package.parts.count == 1)
        #expect(package.parts.first == package.zipData)
        #expect(package.zipHashBase64 == KSeFCrypto.sha256Base64(package.zipData))
        // Archiwum zawiera nagłówki lokalne obu plików.
        #expect(package.zipData.count > files.reduce(0) { $0 + $1.content.count })
    }

    @Test("Pusta lista plików jest odrzucana")
    func pustaLista() {
        #expect(throws: KSeFError.self) {
            try KSeFBatchPackage.build(files: [])
        }
    }

    @Test("Przekroczenie liczby części zatrzymuje budowę paczki")
    func limitCzesci() {
        // Wymuszenie wielu części małym limitem rozmiaru.
        #expect(throws: KSeFError.self) {
            try KSeFBatchPackage.build(files: files, maxPartSize: 16, maxPartCount: 2)
        }
    }

    @Test("Podział binarny: dane mniejsze niż limit pozostają jedną częścią")
    func podzialJednaCzesc() {
        let data = Data((0..<100).map { UInt8($0) })
        #expect(KSeFBatchPackage.splitParts(data, maxPartSize: 100) == [data])
        #expect(KSeFBatchPackage.splitParts(Data(), maxPartSize: 100).isEmpty)
    }

    @Test("Podział binarny: części są wyrównane, mieszczą się w limicie i składają w oryginał")
    func podzialWieleCzesci() {
        // 250 bajtów przy limicie 100 → 3 części po ⌈250/3⌉ = 84, 84, 82.
        let data = Data((0..<250).map { UInt8($0 % 251) })
        let parts = KSeFBatchPackage.splitParts(data, maxPartSize: 100)
        #expect(parts.count == 3)
        #expect(parts.map(\.count) == [84, 84, 82])
        #expect(parts.allSatisfy { $0.count <= 100 })
        #expect(parts.reduce(Data(), +) == data)
    }

    @Test("Podział binarny: wielokrotność limitu daje równe części")
    func podzialRownyLimit() {
        let data = Data(repeating: 0xAB, count: 200)
        let parts = KSeFBatchPackage.splitParts(data, maxPartSize: 100)
        #expect(parts.map(\.count) == [100, 100])
        #expect(parts.reduce(Data(), +) == data)
    }
}

// MARK: - Silnik wysyłki wsadowej

/// Atrapa stanu sesji wsadowej do testów domykania.
private final class MockBatchStatusService: KSeFBatchStatusProviding {
    var statusBySession: [String: KSeFBatchSessionStatus] = [:]
    var outcomesBySession: [String: [KSeFBatchInvoiceOutcome]] = [:]
    var statusError: Error?
    var invoicesError: Error?
    private(set) var statusCalls: [String] = []

    func fetchBatchSessionStatus(
        referenceNumber: String
    ) async throws -> KSeFBatchSessionStatus {
        statusCalls.append(referenceNumber)
        if let statusError { throw statusError }
        guard let status = statusBySession[referenceNumber] else {
            throw KSeFError.invalidResponse
        }
        return status
    }

    func fetchBatchSessionInvoices(
        referenceNumber: String
    ) async throws -> [KSeFBatchInvoiceOutcome] {
        if let invoicesError { throw invoicesError }
        return outcomesBySession[referenceNumber] ?? []
    }
}

@Suite("Silnik wysyłki wsadowej — plan, wyniki i domykanie")
@MainActor
struct BatchSendEngineTests {

    // MARK: Kwalifikacja i plan

    @Test("Kwalifikują się wyłącznie lokalne dokumenty z cyklem wysyłki KSeF")
    func kwalifikacja() throws {
        let local = makeLocalSalesInvoice()
        let rr = makeLocalRRInvoice()

        let sent = makeLocalSalesInvoice(number: "FV/2")
        sent.ksefId = "5260250274-20260701-AAAAAA-AAAAAA-AA"
        let hidden = makeLocalSalesInvoice(number: "FV/3")
        hidden.isArchivedOrHidden = true
        let offline = makeLocalSalesInvoice(number: "FV/4")
        offline.ksefSubmissionStatus = .offlinePending
        // Sprzedaż z P_17 wystawił klient w naszym imieniu — nie wysyłamy jej.
        let selfInvoicedSales = makeLocalSalesInvoice(number: "FV/5", isSelfInvoicing: true)
        // Zwykły zakup pobrany z KSeF/ręczny nie ma cyklu wysyłki.
        let purchase = makeLocalSalesInvoice(number: "FV/6", kind: .purchase)

        let eligible = BatchSendEngine.eligible(
            in: [local, rr, sent, hidden, offline, selfInvoicedSales, purchase]
        )
        #expect(eligible.map(\.invoiceNumber) == [local.invoiceNumber, rr.invoiceNumber])
    }

    @Test("Plan grupuje dokumenty per schema i wyklucza błędy walidacji")
    func planGrupyIWykluczenia() throws {
        let vat = makeLocalSalesInvoice()
        let rr = makeLocalRRInvoice()
        let invalid = makeLocalSalesInvoice(number: "FV/BAD")
        invalid.buyerNIP = "1234567890" // błędna suma kontrolna

        let plan = BatchSendEngine.plan(for: [vat, rr, invalid])

        #expect(plan.groups.count == 2)
        #expect(plan.groups.first?.schema == .fa3)
        #expect(plan.groups.last?.schema == .faRR)
        #expect(plan.groups.allSatisfy { $0.candidates.count == 1 })

        // Nazwy plików numerowane w obrębie grupy, XML i skrót spójne.
        let candidate = try #require(plan.groups.first?.candidates.first)
        #expect(candidate.file.fileName == "faktura_00001.xml")
        #expect(candidate.hashBase64 == KSeFCrypto.sha256Base64(candidate.file.content))
        let xml = String(decoding: candidate.file.content, as: UTF8.self)
        #expect(xml.contains("FV/2026/07/001"))

        #expect(plan.excluded.count == 1)
        #expect(plan.excluded.first?.invoice.invoiceNumber == "FV/BAD")
        #expect(plan.excluded.first?.reason.contains("NIP nabywcy") == true)
    }

    // MARK: Oznaczenie wysłania i naniesienie wyników

    @Test("Oznaczenie wysłania: stan „w toku” z sesją, bez referencji faktury")
    func oznaczenieWyslania() throws {
        let invoice = makeLocalSalesInvoice()
        let plan = BatchSendEngine.plan(for: [invoice])
        BatchSendEngine.markSent(
            plan.candidates, sessionReference: "SB-1", environmentRaw: "test"
        )

        #expect(invoice.ksefSubmissionStatus == .processing)
        #expect(invoice.ksefSessionReference == "SB-1")
        #expect(invoice.ksefInvoiceReference == nil)
        #expect(invoice.ksefEnvironmentRaw == "test")
        #expect(invoice.isLocalOnly == false)
        // Zapisany XML to dokładnie zawartość pliku z paczki.
        #expect(Data((invoice.rawXmlContent ?? "").utf8) == plan.candidates.first?.file.content)
    }

    @Test("Wynik przyjęcia nadaje numer KSeF, referencję i datę przyjęcia")
    func wynikPrzyjecia() throws {
        let invoice = makeLocalSalesInvoice()
        invoice.isPaid = true // niezmiennik: wysyłka nie dotyka statusu opłacenia
        let plan = BatchSendEngine.plan(for: [invoice])
        BatchSendEngine.markSent(plan.candidates, sessionReference: "SB-1", environmentRaw: "test")

        let summary = BatchSendEngine.apply(
            outcomes: [acceptedOutcome(hash: storedHash(of: invoice))],
            sessionStatus: processedStatus,
            to: [invoice]
        )

        #expect(summary == {
            var expected = BatchSendEngine.ApplySummary()
            expected.accepted = 1
            return expected
        }())
        #expect(invoice.ksefSubmissionStatus == .accepted)
        #expect(invoice.ksefId == "5260250274-20260701-ABCDEF-ABCDEF-AB")
        #expect(invoice.ksefInvoiceReference == "20260701-EE-AAA-BBB-01")
        #expect(invoice.ksefAcceptedAt == Date(timeIntervalSince1970: 1_790_000_000))
        #expect(invoice.isPaid == true)
    }

    @Test("Wynik odrzucenia zapisuje kod i opis błędu")
    func wynikOdrzucenia() throws {
        let invoice = makeLocalSalesInvoice()
        let plan = BatchSendEngine.plan(for: [invoice])
        BatchSendEngine.markSent(plan.candidates, sessionReference: "SB-1", environmentRaw: "test")

        let summary = BatchSendEngine.apply(
            outcomes: [rejectedOutcome(hash: storedHash(of: invoice))],
            sessionStatus: processedStatus,
            to: [invoice]
        )

        #expect(summary.rejected == 1)
        #expect(invoice.ksefSubmissionStatus == .rejected)
        #expect(invoice.ksefStatusCode == 440)
        #expect(invoice.ksefStatusDescription == "Duplikat faktury")
        #expect(invoice.ksefId == nil)
    }

    @Test("Brak wyniku w sesji zakończonej błędem paczki przywraca stan lokalny")
    func bladPaczkiPrzywracaLokalny() throws {
        let invoice = makeLocalSalesInvoice()
        let plan = BatchSendEngine.plan(for: [invoice])
        BatchSendEngine.markSent(plan.candidates, sessionReference: "SB-1", environmentRaw: "test")

        let summary = BatchSendEngine.apply(
            outcomes: [],
            sessionStatus: failedStatus,
            to: [invoice]
        )

        #expect(summary.reverted == 1)
        #expect(invoice.ksefSubmissionStatus == .local)
        #expect(invoice.isLocalOnly == true)
        #expect(invoice.ksefSessionReference == nil)
        #expect(invoice.ksefStatusDescription?.contains("odszyfrowania") == true)
    }

    @Test("Sesja przetworzona z pustą listą wyników NIE cofa dokumentów")
    func pustaListaNieCofa() throws {
        // Pobranie listy mogło się nie udać — cofnięcie dokumentu, który
        // KSeF przyjął, groziłoby duplikatem przy ponownej wysyłce.
        let invoice = makeLocalSalesInvoice()
        let plan = BatchSendEngine.plan(for: [invoice])
        BatchSendEngine.markSent(plan.candidates, sessionReference: "SB-1", environmentRaw: "test")

        let summary = BatchSendEngine.apply(
            outcomes: [],
            sessionStatus: processedStatus,
            to: [invoice]
        )

        #expect(summary.processing == 1)
        #expect(invoice.ksefSubmissionStatus == .processing)
        #expect(invoice.ksefSessionReference == "SB-1")
    }

    @Test("Sesja przetworzona: dokument spoza listy wyników wraca do lokalnego")
    func dokumentSpozaListy() throws {
        let matched = makeLocalSalesInvoice()
        let missing = makeLocalSalesInvoice(number: "FV/2026/07/002")
        let plan = BatchSendEngine.plan(for: [matched, missing])
        BatchSendEngine.markSent(plan.candidates, sessionReference: "SB-1", environmentRaw: "test")

        // Liczniki potwierdzają, że pełna lista sesji zawiera jeden wynik.
        let completeStatus = KSeFBatchSessionStatus(
            code: 200, description: "Sesja wsadowa przetworzona pomyślnie",
            invoiceCount: 1, successfulInvoiceCount: 1, failedInvoiceCount: 0
        )
        let summary = BatchSendEngine.apply(
            outcomes: [acceptedOutcome(hash: storedHash(of: matched))],
            sessionStatus: completeStatus,
            to: [matched, missing]
        )

        #expect(summary.accepted == 1)
        #expect(summary.reverted == 1)
        #expect(matched.ksefSubmissionStatus == .accepted)
        #expect(missing.ksefSubmissionStatus == .local)
    }

    @Test("Sesja przetworzona: częściowa lista wyników NIE cofa brakujących dokumentów")
    func czesciowaListaNieCofa() throws {
        let matched = makeLocalSalesInvoice()
        let missing = makeLocalSalesInvoice(number: "FV/2026/07/002")
        let plan = BatchSendEngine.plan(for: [matched, missing])
        BatchSendEngine.markSent(plan.candidates, sessionReference: "SB-1", environmentRaw: "test")

        // Status zapowiada dwa wyniki, ale pobrano tylko jeden. Dopóki kolejna
        // próba nie pobierze kompletnej listy, brakująca faktura musi pozostać
        // nieedytowalna — mogła już zostać przyjęta przez KSeF.
        let incompleteStatus = KSeFBatchSessionStatus(
            code: 200, description: "Sesja wsadowa przetworzona pomyślnie",
            invoiceCount: 2, successfulInvoiceCount: 2, failedInvoiceCount: 0
        )
        let summary = BatchSendEngine.apply(
            outcomes: [acceptedOutcome(hash: storedHash(of: matched))],
            sessionStatus: incompleteStatus,
            to: [matched, missing]
        )

        #expect(summary.accepted == 1)
        #expect(summary.processing == 1)
        #expect(summary.reverted == 0)
        #expect(matched.ksefSubmissionStatus == .accepted)
        #expect(missing.ksefSubmissionStatus == .processing)
        #expect(missing.ksefSessionReference == "SB-1")
    }

    @Test("Sesja w toku zostawia dokumenty „w toku”")
    func sesjaWTokuBezZmian() throws {
        let invoice = makeLocalSalesInvoice()
        let plan = BatchSendEngine.plan(for: [invoice])
        BatchSendEngine.markSent(plan.candidates, sessionReference: "SB-1", environmentRaw: "test")

        let summary = BatchSendEngine.apply(
            outcomes: [],
            sessionStatus: inProgressStatus,
            to: [invoice]
        )

        #expect(summary.processing == 1)
        #expect(invoice.ksefSubmissionStatus == .processing)
    }

    @Test("Duplikat skrótu: każdy wynik trafia do innego dokumentu")
    func duplikatSkrotu() throws {
        // Dwa identyczne dokumenty (ten sam XML → ten sam skrót).
        let first = makeLocalSalesInvoice()
        let second = makeLocalSalesInvoice()
        let generatedAt = Date(timeIntervalSince1970: 1_780_000_000)
        let plan = BatchSendEngine.plan(for: [first, second], generatedAt: generatedAt)
        BatchSendEngine.markSent(plan.candidates, sessionReference: "SB-1", environmentRaw: "test")
        let hash = storedHash(of: first)
        #expect(hash == storedHash(of: second))

        let summary = BatchSendEngine.apply(
            outcomes: [
                acceptedOutcome(hash: hash, ksefNumber: "NR-1", reference: "REF-1"),
                acceptedOutcome(hash: hash, ksefNumber: "NR-2", reference: "REF-2"),
            ],
            sessionStatus: processedStatus,
            to: [first, second]
        )

        #expect(summary.accepted == 2)
        #expect(Set([first.ksefId, second.ksefId]) == Set(["NR-1", "NR-2"]))
    }

    // MARK: Domykanie sesji

    @Test("Do domknięcia kwalifikuje się tylko dokument wsadowy bez referencji")
    func filtrDomykania() throws {
        let batchPending = makeLocalSalesInvoice()
        batchPending.ksefSubmissionStatus = .processing
        batchPending.ksefSessionReference = "SB-1"
        batchPending.rawXmlContent = "<Faktura/>"
        batchPending.ksefEnvironmentRaw = "test"

        // Wysyłka interaktywna zawsze ma referencję faktury — poza filtrem.
        let interactive = makeLocalSalesInvoice(number: "FV/INT")
        interactive.ksefSubmissionStatus = .processing
        interactive.ksefSessionReference = "SO-1"
        interactive.ksefInvoiceReference = "REF-1"
        interactive.rawXmlContent = "<Faktura/>"
        interactive.ksefEnvironmentRaw = "test"

        let otherEnvironment = makeLocalSalesInvoice(number: "FV/ENV")
        otherEnvironment.ksefSubmissionStatus = .processing
        otherEnvironment.ksefSessionReference = "SB-2"
        otherEnvironment.rawXmlContent = "<Faktura/>"
        otherEnvironment.ksefEnvironmentRaw = "production"

        let pending = BatchSendEngine.pendingReconciliation(
            in: [batchPending, interactive, otherEnvironment],
            environmentRaw: "test"
        )
        #expect(pending.map(\.invoiceNumber) == [batchPending.invoiceNumber])
    }

    @Test("Domykanie nanosi wyniki zakończonej sesji")
    func domykanieZakonczonejSesji() async throws {
        let invoice = makeLocalSalesInvoice()
        let plan = BatchSendEngine.plan(for: [invoice])
        BatchSendEngine.markSent(plan.candidates, sessionReference: "SB-1", environmentRaw: "test")

        let service = MockBatchStatusService()
        service.statusBySession["SB-1"] = processedStatus
        service.outcomesBySession["SB-1"] = [acceptedOutcome(hash: storedHash(of: invoice))]

        let summary = await BatchSendEngine.reconcilePending(
            [invoice], environmentRaw: "test", using: service
        )

        #expect(summary.checked == 1)
        #expect(summary.accepted == 1)
        #expect(invoice.ksefSubmissionStatus == .accepted)
        #expect(invoice.ksefInvoiceReference != nil)
    }

    @Test("Domykanie sesji w toku niczego nie zmienia")
    func domykanieSesjiWToku() async throws {
        let invoice = makeLocalSalesInvoice()
        let plan = BatchSendEngine.plan(for: [invoice])
        BatchSendEngine.markSent(plan.candidates, sessionReference: "SB-1", environmentRaw: "test")

        let service = MockBatchStatusService()
        service.statusBySession["SB-1"] = inProgressStatus

        let summary = await BatchSendEngine.reconcilePending(
            [invoice], environmentRaw: "test", using: service
        )

        #expect(summary == BatchSendEngine.ReconcileSummary())
        #expect(invoice.ksefSubmissionStatus == .processing)
    }

    @Test("Domykanie: błąd paczki przywraca dokumenty mimo błędu listy wyników")
    func domykanieBladPaczki() async throws {
        let invoice = makeLocalSalesInvoice()
        let plan = BatchSendEngine.plan(for: [invoice])
        BatchSendEngine.markSent(plan.candidates, sessionReference: "SB-1", environmentRaw: "test")

        let service = MockBatchStatusService()
        service.statusBySession["SB-1"] = failedStatus
        service.invoicesError = KSeFError.invalidResponse

        let summary = await BatchSendEngine.reconcilePending(
            [invoice], environmentRaw: "test", using: service
        )

        #expect(summary.checked == 1)
        #expect(invoice.ksefSubmissionStatus == .local)
        #expect(invoice.isLocalOnly == true)
    }

    @Test("Domykanie: sesja przetworzona bez listy wyników pozostaje do ponowienia")
    func domykanieBladListyWynikow() async throws {
        let invoice = makeLocalSalesInvoice()
        let plan = BatchSendEngine.plan(for: [invoice])
        BatchSendEngine.markSent(plan.candidates, sessionReference: "SB-1", environmentRaw: "test")

        let service = MockBatchStatusService()
        service.statusBySession["SB-1"] = processedStatus
        service.invoicesError = KSeFError.invalidResponse

        let summary = await BatchSendEngine.reconcilePending(
            [invoice], environmentRaw: "test", using: service
        )

        #expect(summary.failures == 1)
        #expect(invoice.ksefSubmissionStatus == .processing)
        #expect(invoice.ksefSessionReference == "SB-1")
    }

    @Test("Domykanie: błąd statusu sesji liczy się jako niepowodzenie bez zmian")
    func domykanieBladStatusu() async throws {
        let invoice = makeLocalSalesInvoice()
        let plan = BatchSendEngine.plan(for: [invoice])
        BatchSendEngine.markSent(plan.candidates, sessionReference: "SB-1", environmentRaw: "test")

        let service = MockBatchStatusService()
        service.statusError = KSeFError.badStatus(code: 500, message: "awaria")

        let summary = await BatchSendEngine.reconcilePending(
            [invoice], environmentRaw: "test", using: service
        )

        #expect(summary.failures == 1)
        #expect(invoice.ksefSubmissionStatus == .processing)
    }
}

// MARK: - Usługa KSeF: pełny przepływ sesji wsadowej na atrapie transportu

/// Lustro żądania otwarcia sesji wsadowej — do weryfikacji wysłanego JSON.
private struct OpenBatchBody: Decodable {
    struct FormCode: Decodable {
        let systemCode: String
        let schemaVersion: String
        let value: String
    }
    struct Part: Decodable {
        let ordinalNumber: Int
        let fileSize: Int
        let fileHash: String
    }
    struct BatchFile: Decodable {
        let fileSize: Int
        let fileHash: String
        let fileParts: [Part]
    }
    struct Encryption: Decodable {
        let encryptedSymmetricKey: String
        let publicKeyId: String
        let initializationVector: String
    }
    let formCode: FormCode
    let batchFile: BatchFile
    let encryption: Encryption
    let offlineMode: Bool
}

/// Licznik odpytań o status sesji — pierwsza odpowiedź „w toku”, potem sukces.
private final class CallCounter {
    var count = 0
}

@Suite("KSeFService — sesja wsadowa (KSeF 2.0)")
struct KSeFBatchServiceTests {

    private let files = [
        KSeFBatchFile(
            fileName: "faktura_00001.xml",
            content: Data("<Faktura>pierwsza</Faktura>".utf8)
        ),
        KSeFBatchFile(
            fileName: "faktura_00002.xml",
            content: Data("<Faktura>druga</Faktura>".utf8)
        ),
    ]

    private func makeService(
        transport: MockTransport,
        keys: TestRSAKeyPair
    ) -> KSeFService {
        let service = KSeFService(
            environment: .test,
            nip: "1111111111",
            authToken: "tok-abc",
            transport: transport,
            publicKeyResolver: { _ in keys.publicKey }
        )
        service.pollInterval = 0
        return service
    }

    private func routeAuth(_ transport: MockTransport) {
        transport.routeOK("auth/challenge", data: AuthFixtures.challenge)
        transport.routeOK("security/public-key-certificates", data: AuthFixtures.certificates)
        transport.routeOK("auth/ksef-token", data: AuthFixtures.authInit)
        transport.routeOK("auth/token/redeem", data: AuthFixtures.tokens)
        transport.routeOK("auth/rev2/AUTH-REF-1", data: AuthFixtures.authOK)
    }

    /// Trasa otwarcia sesji: jedna część do wysłania pod adres magazynu.
    /// Uwaga na kolejność tras — „close” zawiera w ścieżce „sessions/batch”,
    /// więc rejestruje się PRZED trasą otwarcia (pierwsza pasująca wygrywa).
    private func routeBatchFlow(
        _ transport: MockTransport,
        statusCounter: CallCounter,
        finalStatusCode: Int = 200
    ) {
        transport.route("sessions/batch/BATCH-REF-1/close") { _ in (204, Data()) }
        transport.route("sessions/BATCH-REF-1/invoices") { request in
            if request.value(forHTTPHeaderField: "x-continuation-token") == "TOK-2" {
                return (200, Data("""
                {"continuationToken":null,"invoices":[
                  {"ordinalNumber":2,"referenceNumber":"REF-2","invoiceHash":"HASH-2",
                   "invoicingDate":"2026-07-01T10:00:00+00:00",
                   "status":{"code":440,"description":"Duplikat faktury",
                             "details":["Faktura została już przesłana"]}},
                  {"ordinalNumber":3,"referenceNumber":"REF-3","invoiceHash":"HASH-3",
                   "invoicingDate":"2026-07-01T10:00:00+00:00",
                   "status":{"code":150,"description":"Trwa przetwarzanie"}}
                ]}
                """.utf8))
            }
            return (200, Data("""
            {"continuationToken":"TOK-2","invoices":[
              {"ordinalNumber":1,"invoiceNumber":"FV/1","ksefNumber":"1111111111-20260701-AAAAAA-AAAAAA-AA",
               "referenceNumber":"REF-1","invoiceHash":"HASH-1","invoiceFileName":"faktura_00001.xml",
               "acquisitionDate":"2026-07-01T10:00:16.0154302+00:00",
               "invoicingDate":"2026-07-01T10:00:00+00:00",
               "status":{"code":200,"description":"Sukces"}}
            ]}
            """.utf8))
        }
        transport.route("sessions/batch") { _ in
            (201, Data("""
            {"referenceNumber":"BATCH-REF-1","partUploadRequests":[
              {"ordinalNumber":1,"method":"PUT",
               "url":"https://storage.example.test/storage-part/1?sig=abc",
               "headers":{"x-ms-blob-type":"BlockBlob"}}
            ]}
            """.utf8))
        }
        transport.route("sessions/BATCH-REF-1") { _ in
            statusCounter.count += 1
            if statusCounter.count == 1 {
                return (200, Data(#"{"status":{"code":150,"description":"Trwa przetwarzanie"},"dateCreated":"2026-07-01T10:00:00+00:00","dateUpdated":"2026-07-01T10:00:01+00:00"}"#.utf8))
            }
            return (200, Data("""
            {"status":{"code":\(finalStatusCode),"description":"Sesja wsadowa zakończona"},
             "dateCreated":"2026-07-01T10:00:00+00:00","dateUpdated":"2026-07-01T10:00:05+00:00",
             "invoiceCount":2,"successfulInvoiceCount":1,"failedInvoiceCount":1}
            """.utf8))
        }
        transport.route("storage-part/1") { _ in (201, Data()) }
    }

    @Test("Pełny przepływ: paczka, szyfrowanie części, upload, statusy i wyniki")
    func pelnyPrzeplyw() async throws {
        let transport = MockTransport()
        let keys = TestRSAKeyPair()
        routeAuth(transport)
        routeBatchFlow(transport, statusCounter: CallCounter())
        let service = makeService(transport: transport, keys: keys)

        let result = try await service.sendInvoicesBatch(files: files, schema: .fa3)

        #expect(result.sessionReferenceNumber == "BATCH-REF-1")
        #expect(result.sessionStatus.isProcessed)
        #expect(result.sessionStatus.invoiceCount == 2)
        #expect(result.sessionStatus.successfulInvoiceCount == 1)

        // Deklaracja paczki: schema FA(3) i spójne metadane części.
        let openRequest = try #require(transport.request(matching: "sessions/batch"))
        let body = try JSONDecoder().decode(
            OpenBatchBody.self, from: try #require(openRequest.httpBody)
        )
        #expect(body.formCode.systemCode == "FA (3)")
        #expect(body.formCode.schemaVersion == "1-0E")
        #expect(body.formCode.value == "FA")
        #expect(body.encryption.publicKeyId == "AQ==")
        #expect(body.offlineMode == false)
        #expect(body.batchFile.fileParts.count == 1)
        #expect(body.batchFile.fileParts.first?.ordinalNumber == 1)

        // Upload części: dokładnie wskazana metoda i nagłówki, BEZ tokenu.
        let upload = try #require(transport.request(matching: "storage-part/1"))
        #expect(upload.httpMethod == "PUT")
        #expect(upload.value(forHTTPHeaderField: "x-ms-blob-type") == "BlockBlob")
        #expect(upload.value(forHTTPHeaderField: "Authorization") == nil)

        // Kryptografia: część odszyfrowana kluczem sesji składa się w surowy
        // ZIP o zadeklarowanym skrócie, zawierający oba dokumenty.
        let encryptedPart = try #require(upload.httpBody)
        #expect(body.batchFile.fileParts.first?.fileHash == KSeFCrypto.sha256Base64(encryptedPart))
        #expect(body.batchFile.fileParts.first?.fileSize == encryptedPart.count)
        let encryptedKey = try #require(
            Data(base64Encoded: body.encryption.encryptedSymmetricKey)
        )
        let aesKey = try #require(keys.decryptOAEPSHA256(encryptedKey))
        let iv = try #require(Data(base64Encoded: body.encryption.initializationVector))
        #expect(aesKey.count == 32)
        #expect(iv.count == 16)
        let zip = try KSeFCrypto.aesDecryptCBC(encryptedPart, key: aesKey, iv: iv)
        #expect(body.batchFile.fileHash == KSeFCrypto.sha256Base64(zip))
        #expect(body.batchFile.fileSize == zip.count)
        for file in files {
            #expect(zip.range(of: file.content) != nil)
            #expect(zip.range(of: Data(file.fileName.utf8)) != nil)
        }

        // Wyniki z dwóch stron (kontynuacja przez nagłówek x-continuation-token).
        #expect(result.invoiceOutcomes.count == 3)
        let accepted = result.invoiceOutcomes[0]
        #expect(accepted.result.status == .accepted)
        #expect(accepted.result.ksefNumber == "1111111111-20260701-AAAAAA-AAAAAA-AA")
        #expect(accepted.invoiceFileName == "faktura_00001.xml")
        #expect(accepted.result.acquisitionDate != nil)
        let rejected = result.invoiceOutcomes[1]
        #expect(rejected.result.status == .rejected)
        #expect(rejected.result.description.contains("Duplikat faktury"))
        #expect(rejected.result.description.contains("została już przesłana"))
        #expect(result.invoiceOutcomes[2].result.status == .processing)

        let pagedRequests = transport.requests.filter {
            ($0.url?.path ?? "").contains("BATCH-REF-1/invoices")
        }
        #expect(pagedRequests.count == 2)
        #expect(pagedRequests.last?.value(forHTTPHeaderField: "x-continuation-token") == "TOK-2")
    }

    @Test("Błąd paczki (kod 435) jest zwracany jako końcowy stan sesji")
    func bladPaczki() async throws {
        let transport = MockTransport()
        let keys = TestRSAKeyPair()
        routeAuth(transport)
        let counter = CallCounter()
        counter.count = 1 // od razu odpowiedź końcowa
        routeBatchFlow(transport, statusCounter: counter, finalStatusCode: 435)
        // Sesja z błędem paczki zwraca pustą listę faktur.
        let service = makeService(transport: transport, keys: keys)

        let result = try await service.sendInvoicesBatch(files: files, schema: .fa3)

        #expect(result.sessionStatus.isFailed)
        #expect(result.sessionStatus.code == 435)
    }

    @Test("Powtórzony token stronicowania nie zwraca częściowej listy wyników")
    func powtorzonyTokenStronicowania() async throws {
        let transport = MockTransport()
        let keys = TestRSAKeyPair()
        routeAuth(transport)
        transport.route("sessions/SB-LOOP/invoices") { _ in
            (200, Data("""
            {"continuationToken":"TEN-SAM-TOKEN","invoices":[
              {"referenceNumber":"REF-1","invoiceHash":"HASH-1",
               "invoicingDate":"2026-07-01T10:00:00+00:00",
               "status":{"code":200,"description":"Sukces"}}
            ]}
            """.utf8))
        }
        let service = makeService(transport: transport, keys: keys)

        await #expect(throws: KSeFError.invalidResponse) {
            _ = try await service.fetchBatchSessionInvoices(referenceNumber: "SB-LOOP")
        }

        let requests = transport.requests.filter {
            ($0.url?.path ?? "").contains("SB-LOOP/invoices")
        }
        #expect(requests.count == 2)
    }

    @Test("Wynik bez wymaganego skrótu jest odrzucany zamiast pomijany")
    func wynikBezSkrotu() async throws {
        let transport = MockTransport()
        let keys = TestRSAKeyPair()
        routeAuth(transport)
        transport.route("sessions/SB-BAD/invoices") { _ in
            (200, Data("""
            {"continuationToken":null,"invoices":[
              {"referenceNumber":"REF-1",
               "invoicingDate":"2026-07-01T10:00:00+00:00",
               "status":{"code":200,"description":"Sukces"}}
            ]}
            """.utf8))
        }
        let service = makeService(transport: transport, keys: keys)

        await #expect(throws: KSeFError.invalidResponse) {
            _ = try await service.fetchBatchSessionInvoices(referenceNumber: "SB-BAD")
        }
    }

    @Test("Wynik z pustym skrótem jest odrzucany zamiast cofać dokument")
    func wynikZPustymSkrotem() async throws {
        let transport = MockTransport()
        let keys = TestRSAKeyPair()
        routeAuth(transport)
        transport.route("sessions/SB-EMPTY/invoices") { _ in
            (200, Data("""
            {"continuationToken":null,"invoices":[
              {"referenceNumber":"REF-1","invoiceHash":"",
               "invoicingDate":"2026-07-01T10:00:00+00:00",
               "status":{"code":200,"description":"Sukces"}}
            ]}
            """.utf8))
        }
        let service = makeService(transport: transport, keys: keys)

        await #expect(throws: KSeFError.invalidResponse) {
            _ = try await service.fetchBatchSessionInvoices(referenceNumber: "SB-EMPTY")
        }
    }

    @Test("Odmowa magazynu przy uploadzie części przerywa wysyłkę")
    func bladUploadu() async throws {
        let transport = MockTransport()
        let keys = TestRSAKeyPair()
        routeAuth(transport)
        // Pierwsza pasująca trasa wygrywa — odmowa rejestrowana przed
        // kompletem tras przepływu przesłania trasę poprawnego uploadu.
        transport.route("storage-part/1") { _ in (403, Data("brak uprawnień".utf8)) }
        routeBatchFlow(transport, statusCounter: CallCounter())
        let service = makeService(transport: transport, keys: keys)

        await #expect(throws: KSeFError.badStatus(code: 403, message: "brak uprawnień")) {
            try await service.sendInvoicesBatch(files: files, schema: .fa3)
        }
    }

    @Test("Niezgodna liczba instrukcji uploadu z liczbą części jest błędem")
    func niezgodnaLiczbaCzesci() async throws {
        let transport = MockTransport()
        let keys = TestRSAKeyPair()
        routeAuth(transport)
        transport.route("sessions/batch") { _ in
            (201, Data("""
            {"referenceNumber":"BATCH-REF-1","partUploadRequests":[
              {"ordinalNumber":1,"method":"PUT","url":"https://s/1","headers":{}},
              {"ordinalNumber":2,"method":"PUT","url":"https://s/2","headers":{}}
            ]}
            """.utf8))
        }
        let service = makeService(transport: transport, keys: keys)

        await #expect(throws: KSeFError.invalidResponse) {
            try await service.sendInvoicesBatch(files: files, schema: .fa3)
        }
    }

    @Test("Błąd sieci po zamknięciu sesji nie wywraca wysyłki wyjątkiem")
    func bladPoZamknieciuSesji() async throws {
        // Po zamknięciu sesji paczka jest już w KSeF — wyjątek zgubiłby numer
        // sesji, dokumenty zostałyby „lokalne” i ponowna wysyłka groziłaby
        // duplikatami. Wysyłka ma zwrócić stan nieterminalny do domknięcia
        // przez synchronizację.
        let transport = MockTransport()
        let keys = TestRSAKeyPair()
        routeAuth(transport)
        // Odpytanie o status pada — rejestrowane przed trasami przepływu.
        transport.route("sessions/BATCH-REF-1/invoices") { _ in (500, Data()) }
        transport.route("sessions/BATCH-REF-1") { _ in (500, Data("awaria".utf8)) }
        routeBatchFlow(transport, statusCounter: CallCounter())
        let service = makeService(transport: transport, keys: keys)
        service.maxPollAttempts = 3
        service.rateLimitRetryDelay = 0

        let result = try await service.sendInvoicesBatch(files: files, schema: .fa3)

        #expect(result.sessionReferenceNumber == "BATCH-REF-1")
        #expect(result.sessionStatus.isTerminal == false)
        #expect(result.invoiceOutcomes.isEmpty)
    }

    @Test("Brak potwierdzenia zamknięcia sesji nie gubi jej numeru")
    func brakPotwierdzeniaZamkniecia() async throws {
        // Odpowiedź błędna/utracona na POST /close nie dowodzi, że KSeF nie
        // rozpoczął przetwarzania. Wynik musi zachować numer sesji, aby silnik
        // oznaczył dokumenty „w toku” zamiast dopuścić ponowną wysyłkę.
        let transport = MockTransport()
        let keys = TestRSAKeyPair()
        routeAuth(transport)
        transport.route("sessions/batch/BATCH-REF-1/close") { _ in
            (500, Data("utracono potwierdzenie".utf8))
        }
        routeBatchFlow(transport, statusCounter: CallCounter())
        let service = makeService(transport: transport, keys: keys)
        service.maxPollAttempts = 1
        service.rateLimitRetryDelay = 0

        let result = try await service.sendInvoicesBatch(files: files, schema: .fa3)

        #expect(result.sessionReferenceNumber == "BATCH-REF-1")
        #expect(result.sessionStatus.code == 150)
        #expect(result.invoiceOutcomes.isEmpty)
    }

    @Test("Pusta paczka jest odrzucana przed komunikacją z API")
    func pustaPaczka() async throws {
        let transport = MockTransport()
        let service = makeService(transport: transport, keys: TestRSAKeyPair())
        await #expect(throws: KSeFError.invalidResponse) {
            _ = try await service.sendInvoicesBatch(files: [], schema: .fa3)
        }
        #expect(transport.requests.isEmpty)
    }

    @Test("Znaczniki czasu KSeF: ułamki sekund o dowolnej długości")
    func znacznikiCzasu() {
        // Typowa odpowiedź KSeF ma 7 cyfr ułamka — systemowy parser tego
        // nie akceptuje, więc ułamek jest przycinany do milisekund.
        #expect(KSeFService.parseKSeFTimestamp("2026-07-01T10:00:16.0154302+00:00") != nil)
        #expect(KSeFService.parseKSeFTimestamp("2026-07-01T10:00:16.015+00:00") != nil)
        #expect(KSeFService.parseKSeFTimestamp("2026-07-01T10:00:16+00:00") != nil)
        #expect(KSeFService.parseKSeFTimestamp("2026-07-01T10:00:16.0154302Z") != nil)
        #expect(KSeFService.parseKSeFTimestamp("nie-data") == nil)

        let expected = ISO8601DateFormatter().date(from: "2026-07-01T10:00:16+00:00")!
        let parsed = KSeFService.parseKSeFTimestamp("2026-07-01T10:00:16.0154302+00:00")!
        #expect(abs(parsed.timeIntervalSince(expected)) < 0.1)
    }
}

// MARK: - Pojedyncza faktura z załącznikiem, również offline

@Suite("Załącznik FA(3) — wybór sesji i bezpieczne domykanie wysyłki")
@MainActor
struct AttachmentSendTests {
    private let xml = """
    <?xml version="1.0" encoding="UTF-8"?>
    <fa:Faktura xmlns:fa="http://crd.gov.pl/wzor/2025/06/25/13775/">
      <fa:Zalacznik><fa:BlokDanych>Zażółć &amp; Łódź</fa:BlokDanych></fa:Zalacznik>
    </fa:Faktura>

    """

    private func local() -> Invoice {
        let invoice = makeLocalSalesInvoice()
        invoice.attachmentJSON = [
            FA3AttachmentBlock(metadata: [.init(key: "Nazwa", value: "Zażółć")])
        ].encodedJSON()
        return invoice
    }

    private func offline() -> Invoice {
        let invoice = makeLocalSalesInvoice()
        invoice.rawXmlContent = xml
        invoice.isOfflineMode = true
        invoice.offlineHashBase64 = KSeFCrypto.sha256Base64(Data(xml.utf8))
        invoice.ksefSubmissionStatus = .offlinePending
        invoice.ksefEnvironmentRaw = "test"
        return invoice
    }

    private func service(_ transport: MockTransport, _ keys: TestRSAKeyPair) -> KSeFService {
        transport.routeOK("auth/challenge", data: AuthFixtures.challenge)
        transport.routeOK("security/public-key-certificates", data: AuthFixtures.certificates)
        transport.routeOK("auth/ksef-token", data: AuthFixtures.authInit)
        transport.routeOK("auth/rev2/AUTH-REF-1", data: AuthFixtures.authOK)
        transport.routeOK("auth/token/redeem", data: AuthFixtures.tokens)
        let service = KSeFService(
            environment: .test, nip: "5260250274", authToken: "test", transport: transport,
            publicKeyResolver: { _ in keys.publicKey }
        )
        service.maxPollAttempts = 1
        service.pollInterval = 0
        return service
    }

    private func batchRoutes(
        _ transport: MockTransport,
        statusCode: Int = 200,
        loseCloseResponse: Bool = false,
        outcomes: @escaping () -> Data
    ) {
        transport.route("sessions/batch/SB-1/close") { _ in
            if loseCloseResponse { throw URLError(.networkConnectionLost) }
            return (204, Data())
        }
        transport.routeOK("sessions/batch", data: Data("""
        {"referenceNumber":"SB-1","partUploadRequests":[
          {"ordinalNumber":1,"method":"PUT","url":"https://storage.example.test/upload/1"}]}
        """.utf8))
        transport.routeOK("upload/1", data: Data())
        transport.route("sessions/SB-1/invoices") { _ in (200, outcomes()) }
        transport.routeOK("sessions/SB-1", data: Data("""
        {"status":{"code":\(statusCode),"description":"Stan paczki"},"invoiceCount":1}
        """.utf8))
    }

    private nonisolated static func accepted(hash: String) -> Data {
        Data("""
        {"invoices":[{"referenceNumber":"REF-1","invoiceHash":"\(hash)",
         "ksefNumber":"5260250274-20260701-ABCDEF-ABCDEF-AB","status":{"code":200,"description":"OK"}}]}
        """.utf8)
    }

    /// Sprawdzamy też bajty w zaszyfrowanej paczce, a nie tylko stan modelu.
    private func checkPackage(
        _ transport: MockTransport, keys: TestRSAKeyPair, xml: Data, offlineMode: Bool
    ) throws {
        #expect(transport.request(matching: "sessions/online") == nil)
        #expect(transport.requests.filter { $0.url?.path.hasSuffix("/sessions/batch") == true }.count == 1)
        #expect(transport.requests.filter { $0.url?.path.hasSuffix("/close") == true }.count == 1)
        let open = try #require(transport.request(matching: "sessions/batch")?.httpBody)
        let body = try JSONDecoder().decode(OpenBatchBody.self, from: open)
        #expect(body.offlineMode == offlineMode)
        #expect(body.formCode.systemCode == "FA (3)")
        let encryptedKey = try #require(Data(base64Encoded: body.encryption.encryptedSymmetricKey))
        let key = try #require(keys.decryptOAEPSHA256(encryptedKey))
        let iv = try #require(Data(base64Encoded: body.encryption.initializationVector))
        let part = try #require(transport.request(matching: "upload/1")?.httpBody)
        let zip = try KSeFCrypto.aesDecryptCBC(part, key: key, iv: iv)
        #expect(KSeFCrypto.sha256Base64(zip) == body.batchFile.fileHash)
        #expect(zip.range(of: xml) != nil)
    }

    @Test("Sesja interaktywna odmawia wysłania szkicu i XML z załącznikiem jeszcze przed logowaniem")
    func blokadaInteraktywna() async throws {
        let transport = MockTransport()
        let service = service(transport, TestRSAKeyPair())
        let draft = InvoiceDraft(from: local())
        await #expect(throws: KSeFError.attachmentRequiresBatch) { try await service.sendInvoice(draft) }
        for offlineMode in [false, true] {
            await #expect(throws: KSeFError.attachmentRequiresBatch) {
                try await service.sendInvoiceXML(Data(xml.utf8), offlineMode: offlineMode)
            }
        }
        #expect(transport.requests.isEmpty)
        let comment = Data("<Faktura><!-- <Zalacznik/> --><Fa>&lt;Zalacznik&gt;</Fa></Faktura>".utf8)
        #expect(try !FA3AttachmentBlock.isPresent(in: comment))
    }

    @Test("Formularz i szczegóły kierują jedną fakturę do ZIP i przypisują wynik według skrótu",
          arguments: [false, true])
    func wysylkaPojedyncza(nowa: Bool) async throws {
        let invoice = local()
        let draft = InvoiceDraft(from: invoice)
        let transport = MockTransport()
        let keys = TestRSAKeyPair()
        let service = service(transport, keys)
        var submitted = Data()
        batchRoutes(transport) { Self.accepted(hash: KSeFCrypto.sha256Base64(submitted)) }
        let sent = try await InvoiceSendEngine.send(draft, existing: nowa ? nil : invoice, using: service) { xml in
            submitted = Data(xml.utf8)
            return invoice
        }
        #expect(sent === invoice)
        #expect(invoice.ksefId == "5260250274-20260701-ABCDEF-ABCDEF-AB")
        #expect(invoice.ksefInvoiceReference == "REF-1")
        #expect(invoice.ksefSubmissionStatus == .accepted)
        #expect(invoice.ksefEnvironmentRaw == "test")
        #expect(invoice.rawXmlContent?.contains("<Zalacznik>") == true)
        #expect(submitted == Data((invoice.rawXmlContent ?? "").utf8))
        try checkPackage(transport, keys: keys, xml: submitted, offlineMode: false)
    }

    @Test("Zwykła faktura pozostaje w sesji interaktywnej i otrzymuje referencję od razu")
    func bezZalacznika() async throws {
        let invoice = makeLocalSalesInvoice()
        let transport = MockTransport()
        let service = service(transport, TestRSAKeyPair())
        transport.routeOK("sessions/online/S1/invoices", data: Data(#"{"referenceNumber":"REF"}"#.utf8))
        transport.routeOK("sessions/online/S1/close", data: Data())
        transport.routeOK("sessions/online", data: Data(#"{"referenceNumber":"S1"}"#.utf8))
        transport.routeOK("sessions/S1/invoices/REF", data: Data(#"{"status":{"code":150,"description":"W toku"}}"#.utf8))
        _ = try await InvoiceSendEngine.send(InvoiceDraft(from: invoice), existing: invoice, using: service) { _ in
            invoice
        }
        #expect(invoice.ksefSubmissionStatus == .processing)
        #expect(invoice.ksefInvoiceReference == "REF")
        #expect(invoice.ksefSessionReference == "S1")
        #expect(transport.request(matching: "sessions/batch") == nil)
    }

    @Test("Usługa nie zamyka sesji po błędzie zapisu numeru, a błąd uploadu nie tworzy faktury")
    func bladPrzedZamknieciem() async throws {
        let transport = MockTransport()
        let service = service(transport, TestRSAKeyPair())
        batchRoutes(transport) { Data() }
        await #expect(throws: KSeFError.invalidResponse) {
            try await service.sendInvoicesBatch(
                files: [.init(fileName: "FV.xml", content: Data(xml.utf8))], schema: .fa3,
                beforeClose: { reference in
                    #expect(reference == "SB-1")
                    throw KSeFError.invalidResponse
                }
            )
        }
        #expect(transport.request(matching: "upload/1") != nil)
        #expect(transport.request(matching: "/close") == nil)

        let failed = MockTransport()
        failed.route("upload/1") { _ in throw URLError(.notConnectedToInternet) }
        batchRoutes(failed) { Data() }
        let offlineService = self.service(failed, TestRSAKeyPair())
        let invoice = local()
        await #expect(throws: URLError.self) {
            try await InvoiceSendEngine.send(InvoiceDraft(from: invoice), existing: invoice, using: offlineService) { _ in
                Issue.record("Zapis dokumentu przed zakończeniem uploadu")
                return invoice
            }
        }
        #expect(invoice.isLocalOnly)
        #expect(!InvoiceSendEngine.isSending(invoice))
        #expect(failed.request(matching: "/close") == nil)
    }

    @Test("Paczka z listy stosuje tę samą ochronę, a tymczasowy wynik nie kończy korelacji")
    func sesjaZListy() async throws {
        let invoice = local()
        let group = try #require(BatchSendEngine.plan(for: [invoice]).groups.first)
        let hash = try #require(group.candidates.first?.hashBase64)
        let transport = MockTransport()
        let service = service(transport, TestRSAKeyPair())
        batchRoutes(transport) {
            Data("""
            {"invoices":[{"referenceNumber":"REF","invoiceHash":"\(hash)",
             "status":{"code":150,"description":"W toku"}}]}
            """.utf8)
        }
        let (_, summary) = try await BatchSendEngine.send(group: group, environmentRaw: "test", using: service)
        #expect(summary.processing == 1)
        #expect(invoice.ksefSubmissionStatus == .processing)
        #expect(invoice.ksefSessionReference == "SB-1")
        #expect(invoice.ksefInvoiceReference == nil)
        #expect(storedHash(of: invoice) == hash)
        #expect(BatchSendEngine.pendingReconciliation(in: [invoice], environmentRaw: "test").count == 1)
    }

    @Test("Niepewne zamknięcie i obcy skrót pozostawiają trwałą sesję bez referencji i bez ponowienia")
    func niepewnyWynik() async throws {
        let container = try ModelContainer(
            for: Invoice.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = ModelContext(container)
        let invoice = local()
        context.insert(invoice)
        let draft = InvoiceDraft(from: invoice)
        let transport = MockTransport()
        let service = service(transport, TestRSAKeyPair())
        let stalePlan = try #require(BatchSendEngine.plan(for: [invoice]).groups.first)
        batchRoutes(transport, loseCloseResponse: true) { Self.accepted(hash: "OBCY") }
        _ = try await InvoiceSendEngine.send(draft, existing: invoice, using: service) { _ in invoice }
        #expect(invoice.ksefSubmissionStatus == .processing)
        #expect(invoice.ksefInvoiceReference == nil)
        #expect(invoice.ksefId == nil)
        #expect(!invoice.isLocalOnly)
        let reopened = ModelContext(container)
        let restored = try #require(try reopened.fetch(FetchDescriptor<Invoice>()).first)
        #expect(restored.ksefSessionReference == "SB-1")
        #expect(restored.ksefSubmissionStatus == .processing)
        #expect(restored.rawXmlContent == invoice.rawXmlContent)
        let count = transport.requests.count
        await #expect(throws: KSeFError.invoiceAlreadySubmitted) {
            try await InvoiceSendEngine.send(draft, existing: invoice, using: service) { _ in invoice }
        }
        await #expect(throws: KSeFError.invoiceAlreadySubmitted) {
            try await BatchSendEngine.send(group: stalePlan, environmentRaw: "test", using: service)
        }
        #expect(transport.requests.count == count)

        let hash = storedHash(of: invoice)
        let next = MockTransport()
        batchRoutes(next) { Self.accepted(hash: hash) }
        let completed = await BatchSendEngine.reconcilePending(
            [invoice], environmentRaw: "test", using: self.service(next, TestRSAKeyPair())
        )
        #expect(completed.accepted == 1)
        #expect(invoice.ksefInvoiceReference == "REF-1")
        #expect(next.request(matching: "sessions/batch") == nil)
    }

    @Test("Offline z załącznikiem wysyła oryginalny XML w osobnej sesji i nie ponawia niepewnej wysyłki")
    func doslanieOffline() async throws {
        let invoice = offline()
        let transport = MockTransport()
        let keys = TestRSAKeyPair()
        let service = service(transport, keys)
        batchRoutes(transport, loseCloseResponse: true) { Data(#"{"invoices":[]}"#.utf8) }
        let summary = await OfflineQueueEngine.sendPending([invoice], environmentRaw: "test", using: service)
        #expect(summary.sent == 1)
        #expect(summary.failures == 0)
        #expect(invoice.ksefSubmissionStatus == .processing)
        #expect(invoice.ksefSessionReference == "SB-1")
        #expect(invoice.ksefInvoiceReference == nil)
        #expect(invoice.rawXmlContent == xml)
        #expect(invoice.offlineHashBase64 == storedHash(of: invoice))
        #expect(OfflineQueueEngine.pending(in: [invoice], environmentRaw: "test").isEmpty)
        #expect(BatchSendEngine.pendingReconciliation(in: [invoice], environmentRaw: "test").count == 1)
        _ = await OfflineQueueEngine.sendPending([invoice], environmentRaw: "test", using: service)
        try checkPackage(transport, keys: keys, xml: Data(xml.utf8), offlineMode: true)
    }

    @Test("Po pewnym błędzie paczki faktura offline wraca wyłącznie do kolejki z tym samym skrótem")
    func bladPaczkiOffline() async throws {
        let invoice = offline()
        let transport = MockTransport()
        let service = service(transport, TestRSAKeyPair())
        batchRoutes(transport, statusCode: 435) { Data(#"{"invoices":[]}"#.utf8) }
        let summary = await OfflineQueueEngine.sendPending([invoice], environmentRaw: "test", using: service)
        #expect(summary.failures == 1)
        #expect(invoice.ksefSubmissionStatus == .offlinePending)
        #expect(!invoice.isLocalOnly)
        #expect(invoice.ksefSessionReference == nil)
        #expect(invoice.rawXmlContent == xml)
        #expect(invoice.offlineHashBase64 == storedHash(of: invoice))
    }

    @Test("Zmiana zapisanych bajtów lub trwająca wysyłka blokuje drugie dosłanie przed połączeniem")
    func blokadaDoslania() async throws {
        let invoice = offline()
        let transport = MockTransport()
        let service = service(transport, TestRSAKeyPair())
        _ = try await InvoiceSendEngine.withReservation([invoice]) {
            await #expect(throws: KSeFError.invoiceAlreadySubmitted) {
                try await OfflineQueueEngine.send(invoice, using: service)
            }
        }
        invoice.rawXmlContent = xml + " "
        await #expect(throws: KSeFError.offlineHashMismatch) {
            try await OfflineQueueEngine.send(invoice, using: service)
        }
        #expect(transport.requests.isEmpty)
    }
}
