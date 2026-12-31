import Foundation
import PDFKit
import SwiftUI
import Testing
@testable import KsefiarzCore

private func day(_ text: String) -> Date {
    FA2Format.dateFormatter.date(from: text)!
}

@Suite("Odsetki ustawowe za opóźnienie w transakcjach handlowych — stawki i półrocza")
struct StatutoryInterestTests {

    private func periods(
        _ due: String, _ asOf: String, _ debtor: CommercialDebtorKind = .standard
    ) -> [InterestPeriod] {
        PaymentDemandEngine.interestPeriods(
            from: day(due), to: day(asOf), mode: .statutory(debtor)
        )
    }

    private func interest(
        _ amount: Double, _ due: String, _ asOf: String, _ debtor: CommercialDebtorKind
    ) -> Double {
        PaymentDemandEngine.interest(
            amount: amount, from: day(due), to: day(asOf), mode: .statutory(debtor)
        )
    }

    // MARK: Tabela stawek

    @Test("Tabela obejmuje kolejne półrocza bez luk, od 2016 do I połowy 2027")
    func tableIsContiguous() {
        let table = StatutoryInterestRates.table
        #expect(table.first?.year == 2016 && table.first?.half == 1)
        #expect(table.last?.year == 2027 && table.last?.half == 1)
        for (previous, next) in zip(table, table.dropFirst()) {
            #expect(next.year * 2 + next.half == previous.year * 2 + previous.half + 1)
        }
        // Każde półrocze ma własne obwieszczenie.
        #expect(Set(table.map(\.source)).count == table.count)
        for row in table {
            #expect(row.source.hasPrefix("M.P. 20") && row.source.contains(" poz. "))
        }
    }

    @Test("Stawki to stopa referencyjna NBP + 10 p.p., a dla publicznej lecznicy + 8 p.p.")
    func ratesFollowReferenceRate() {
        // Stopa referencyjna NBP obowiązująca 1 stycznia i 1 lipca, od 2020 r.
        let reference = [
            1.5, 0.1, 0.1, 0.1, 1.75, 6, 6.75, 6.75, 5.75, 5.75, 5.75, 5.25, 4, 3.75, 3.75,
        ]
        let since2020 = StatutoryInterestRates.table.filter { $0.year >= 2020 }
        #expect(since2020.count == reference.count)
        for (row, nbp) in zip(since2020, reference) {
            #expect(abs(row.percent(for: .standard) - (nbp + 10)) < 0.0001, "\(row.source)")
            #expect(abs(row.percent(for: .publicHealthcare) - (nbp + 8)) < 0.0001, "\(row.source)")
        }
        // Do końca 2019 r. jedna stawka dla wszystkich: 1,5% + 8 p.p.
        for row in StatutoryInterestRates.table where row.year < 2020 {
            #expect(row.standardPercent == 9.5 && row.publicHealthcarePercent == 9.5)
        }
    }

    // MARK: Wyliczenia policzone ręcznie

    @Test("Dwa półrocza: 10 000 zł, termin 31.05.2026, na dzień 31.08.2026")
    func twoHalfYears() {
        let result = periods("2026-05-31", "2026-08-31")
        #expect(result.map(\.days) == [30, 62])
        #expect(result.map(\.ratePercent) == [14, 13.75])
        #expect(result.map(\.source) == ["M.P. 2025 poz. 1257", "M.P. 2026 poz. 642"])
        #expect(result.map(\.basis) == [.announced, .announced])
        // 30 × 14 + 62 × 13,75 = 1272,5 → 10 000 × 1272,5 / 36 500 = 348,630…
        #expect(interest(10_000, "2026-05-31", "2026-08-31", .standard) == 348.63)
        // 30 × 12 + 62 × 11,75 = 1088,5 → 298,219…
        #expect(interest(10_000, "2026-05-31", "2026-08-31", .publicHealthcare) == 298.22)
    }

    @Test("Trzy półrocza: 5 000 zł, termin 15.12.2025, na dzień 10.07.2026")
    func threeHalfYears() {
        let result = periods("2025-12-15", "2026-07-10")
        #expect(result.map(\.days) == [16, 181, 10])
        #expect(result.map(\.ratePercent) == [15.25, 14, 13.75])
        #expect(periods("2025-12-15", "2026-07-10", .publicHealthcare).map(\.ratePercent)
            == [13.25, 12, 11.75])
        // 16 × 15,25 + 181 × 14 + 10 × 13,75 = 2915,5 → 399,383…
        #expect(interest(5_000, "2025-12-15", "2026-07-10", .standard) == 399.38)
        // 16 × 13,25 + 181 × 12 + 10 × 11,75 = 2501,5 → 342,671…
        #expect(interest(5_000, "2025-12-15", "2026-07-10", .publicHealthcare) == 342.67)
    }

    @Test("Zaokrąglenie raz na końcu, nie osobno dla każdego półrocza")
    func roundsOnce() {
        // 30 × 2915,5 / 36 500 = 2,3963… → 2,40; po półroczach wyszłoby
        // 0,20 + 2,08 + 0,11 = 2,39.
        #expect(interest(30, "2025-12-15", "2026-07-10", .standard) == 2.40)
    }

    @Test("Dokładne pół grosza zaokrągla się w górę mimo stopy 10,1%")
    func exactHalfCent() {
        // 184 + 181 = 365 dni po 10,1%: 15 zł × 10,1% = 1,515 zł.
        let result = periods("2020-06-30", "2021-06-30")
        #expect(result.map(\.days) == [184, 181])
        #expect(interest(15, "2020-06-30", "2021-06-30", .standard) == 1.52)
    }

    // MARK: Granice okresów

    @Test("Granica półrocza: 30 czerwca i 1 lipca trafiają do różnych stawek")
    func halfYearBoundary() {
        // Termin 29.06: pierwszy dzień opóźnienia to 30.06 (stara stawka).
        let across = periods("2026-06-29", "2026-07-01")
        #expect(across.map(\.days) == [1, 1])
        #expect(across.map(\.ratePercent) == [14, 13.75])
        #expect(across.map(\.start) == [day("2026-06-30"), day("2026-07-01")])
        #expect(across.map(\.end) == [day("2026-06-30"), day("2026-07-01")])
        // Termin 30.06: całe opóźnienie w drugim półroczu.
        let after = periods("2026-06-30", "2026-07-15")
        #expect(after.map(\.days) == [15])
        #expect(after.map(\.ratePercent) == [13.75])
        // Termin 31.12: od 1 stycznia stawka nowego roku.
        #expect(periods("2025-12-31", "2026-01-01").map(\.ratePercent) == [14])
        // W dniu terminu i przed nim nie ma opóźnienia.
        #expect(periods("2026-06-30", "2026-06-30").isEmpty)
        #expect(periods("2026-06-30", "2026-06-01").isEmpty)
    }

    @Test("Rok przestępny: 29 lutego jest dniem opóźnienia, mianownik zostaje 365")
    func leapYear() {
        #expect(periods("2023-12-31", "2024-06-30").map(\.days) == [182])
        #expect(periods("2024-02-28", "2024-03-01").map(\.days) == [2])
        // 1000 × 182 × 15,75 / 36 500 = 78,534…
        #expect(interest(1_000, "2023-12-31", "2024-06-30", .standard) == 78.53)
        // Cały 2024 r. to 366 dni: 1000 × 366 × 15,75 / 36 500 = 157,931…
        #expect(interest(1_000, "2023-12-31", "2024-12-31", .standard) == 157.93)
    }

    @Test("Suma dni okresów równa się dniom opóźnienia, a okresy stykają się bez luk")
    func periodDaysAddUp() {
        let calendar = Calendar.current
        for offset in stride(from: 0, through: 5_600, by: 97) {
            let due = calendar.date(byAdding: .day, value: offset, to: day("2014-03-01"))!
            for asOf in ["2016-01-01", "2020-06-30", "2024-02-29", "2026-12-31", "2027-06-30", "2029-05-05"] {
                // Godzina w ciągu dnia nie może dodać ani zgubić dnia.
                let end = day(asOf).addingTimeInterval(23 * 3600)
                for mode in [InterestRateMode.statutory(.standard), .manual(20)] {
                    let result = PaymentDemandEngine.interestPeriods(from: due, to: end, mode: mode)
                    #expect(result.reduce(0) { $0 + $1.days }
                        == PaymentDemandEngine.daysOverdue(dueDate: due, asOf: end))
                    for (previous, next) in zip(result, result.dropFirst()) {
                        #expect(calendar.date(byAdding: .day, value: 1, to: previous.end) == next.start)
                    }
                }
            }
        }
    }

    // MARK: Okresy spoza tabeli

    private func item(_ due: String, _ asOf: String, amount: Double = 1_000) -> PaymentDemandItem {
        let result = periods(due, asOf)
        return PaymentDemandItem(
            invoiceNumber: "FV/1", issueDate: day(due), dueDate: day(due), outstanding: amount,
            daysOverdue: result.reduce(0) { $0 + $1.days },
            interest: PaymentDemandEngine.interest(amount: amount, periods: result),
            currency: "PLN", interestPeriods: result
        )
    }

    @Test("Po ostatnim obwieszczeniu: ostatnia znana stopa i jawne ostrzeżenie")
    func afterLastAnnouncement() {
        let item = item("2027-06-20", "2027-07-10")
        #expect(item.interestPeriods.map(\.days) == [10, 10])
        #expect(item.interestPeriods.map(\.ratePercent) == [13.75, 13.75])
        #expect(item.interestPeriods.map(\.basis) == [.announced, .afterLastAnnouncement])
        let warnings = PaymentDemandEngine.interestWarnings(mode: .statutory(.standard), items: [item], buyerTaxID: "5260250274")
        #expect(warnings.count == 1)
        #expect(warnings.first?.contains("01.07.2027–10.07.2027") == true)
        #expect(warnings.first?.contains("13,75%") == true)
        #expect(warnings.first?.contains("sprawdź nowe obwieszczenie") == true)
        // Ostatni dzień znanej stawki jeszcze nie ostrzega.
        #expect(PaymentDemandEngine.interestWarnings(
            mode: .statutory(.standard), items: [self.item("2027-06-20", "2027-06-30")],
            buyerTaxID: "5260250274"
        ).isEmpty)
    }

    @Test("Dłużnik bez NIP: ostrzeżenie o konsumencie tylko przy stawkach ustawowych")
    func buyerWithoutTaxID() {
        let item = item("2026-07-10", "2026-08-10")
        for taxID in ["", " - "] {
            let warnings = PaymentDemandEngine.interestWarnings(
                mode: .statutory(.standard), items: [item], buyerTaxID: taxID
            )
            #expect(warnings.count == 1)
            #expect(warnings.first?.contains("art. 481 Kodeksu cywilnego") == true)
        }
        #expect(PaymentDemandEngine.interestWarnings(mode: .manual(9.25), items: [item], buyerTaxID: "").isEmpty)
    }

    @Test("Przed początkiem tabeli: najstarsza stopa i ostrzeżenie zamiast cichego zera")
    func beforeFirstAnnouncement() {
        let item = item("2015-12-21", "2016-01-10")
        #expect(item.interestPeriods.map(\.days) == [10, 10])
        #expect(item.interestPeriods.map(\.basis) == [.beforeFirstAnnouncement, .announced])
        #expect(item.interest == 5.21) // 1000 × 20 × 9,5 / 36 500
        let warnings = PaymentDemandEngine.interestWarnings(mode: .statutory(.standard), items: [item], buyerTaxID: "5260250274")
        #expect(warnings.count == 1)
        #expect(warnings.first?.contains("22.12.2015–31.12.2015") == true)
        // Opóźnienie w całości sprzed tabeli też jest policzone.
        #expect(self.item("2015-01-01", "2015-02-01").interest > 0)
    }

    @Test("Zastosowane stopy scalają te same półrocza różnych faktur")
    func appliedRatesMerge() {
        let applied = PaymentDemandEngine.appliedRates(in: [
            item("2026-06-10", "2026-07-15"), item("2026-05-31", "2026-07-15"),
        ])
        #expect(applied.map(\.start) == [day("2026-06-01"), day("2026-07-01")])
        #expect(applied.map(\.ratePercent) == [14, 13.75])
    }

    // MARK: Tryb ręczny i klucz ustawień

    @Test("Własna stopa: jeden okres za całe opóźnienie, bez podziału na półrocza")
    func manualMode() {
        let mode = InterestRateMode.manual(20)
        let result = PaymentDemandEngine.interestPeriods(
            from: day("2025-12-15"), to: day("2026-07-10"), mode: mode
        )
        #expect(result.map(\.days) == [207])
        #expect(result.map(\.ratePercent) == [20])
        #expect(result.map(\.basis) == [.manual])
        #expect(result.first?.source == nil)
        // 5000 × 207 × 20 / 36 500 = 567,123…
        #expect(PaymentDemandEngine.interest(amount: 5_000, periods: result) == 567.12)
        #expect(PaymentDemandEngine.interestWarnings(mode: mode, items: [], buyerTaxID: "5260250274").isEmpty)
    }

    @Test("Własna stopa 0% nie nalicza odsetek, ale ostrzega")
    func manualZeroWarns() {
        #expect(PaymentDemandEngine.interest(
            amount: 100, from: day("2026-01-01"), to: day("2026-02-01"), mode: .manual(0)
        ) == 0)
        #expect(PaymentDemandEngine.interestWarnings(mode: .manual(0), items: [], buyerTaxID: "5260250274").count == 1)
    }

    @Test("Klucz demand.interestRate: brak wartości = automat, zapisana wartość = własna stopa")
    func storedRateMigration() throws {
        let suiteName = "ksefiarz.tests.interest.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        // Ta sama deklaracja, której używa PaymentDemandView.
        let stored = AppStorage<Double?>(AppSettingsKeys.demandInterestRate, store: defaults)
        func mode() -> InterestRateMode {
            InterestRateMode(storedManualRate: stored.wrappedValue, debtor: .standard)
        }

        #expect(mode() == .statutory(.standard))
        // Sam odczyt nie zapisuje wartości domyślnej.
        #expect(defaults.object(forKey: AppSettingsKeys.demandInterestRate) == nil)

        // Zapis starszej wersji — także dawna wartość domyślna — zostaje bez zmian.
        for old in [13.0, 11.25, 0] {
            defaults.set(old, forKey: AppSettingsKeys.demandInterestRate)
            #expect(mode() == .manual(old))
            #expect(defaults.double(forKey: AppSettingsKeys.demandInterestRate) == old)
        }

        // Powrót do stawek ustawowych usuwa klucz, więc nie trafi on do kopii.
        stored.wrappedValue = nil
        #expect(defaults.object(forKey: AppSettingsKeys.demandInterestRate) == nil)
    }

    @Test("Kopia zapasowa przywraca własną stopę, a bez niej zostaje tryb automatyczny")
    func backupRestoresManualRateOnly() throws {
        let suiteName = "ksefiarz.tests.interest.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let key = AppSettingsKeys.demandInterestRate
        func restore(_ settings: [String: String]) throws {
            let backup = try BackupService.decode(
                try BackupService.makeBackup(invoices: [], settings: settings)
            )
            for (key, value) in backup.settings {
                BackupService.applySetting(key: key, value: value, defaults: defaults)
            }
        }
        let stored = AppStorage<Double?>(key, store: defaults)

        try restore([AppSettingsKeys.demandPaymentDays: "14"])
        #expect(defaults.object(forKey: key) == nil)
        #expect(stored.wrappedValue == nil)

        try restore([key: "15.5"])
        #expect(stored.wrappedValue == 15.5)
        // Eksport czyta ustawienie jako tekst — z powrotem ta sama liczba.
        #expect(defaults.string(forKey: key) == "15.5")
    }
}

@Suite("PDF wezwania i noty — wyliczenie odsetek")
@MainActor
struct PaymentDemandInterestPDFTests {

    private func document(
        kind: PaymentDemandKind = .demand,
        mode: InterestRateMode = .statutory(.standard),
        dueDates: [String],
        asOf: String = "2026-07-10"
    ) -> PaymentDemandDocument {
        let items = dueDates.enumerated().map { index, due in
            let periods = kind.includesInterest
                ? PaymentDemandEngine.interestPeriods(from: day(due), to: day(asOf), mode: mode) : []
            return PaymentDemandItem(
                invoiceNumber: "FV/\(index + 1)/2025", issueDate: day("2023-01-01"), dueDate: day(due),
                outstanding: 5_000,
                daysOverdue: PaymentDemandEngine.daysOverdue(dueDate: day(due), asOf: day(asOf)),
                interest: PaymentDemandEngine.interest(amount: 5_000, periods: periods),
                currency: index % 2 == 0 ? "PLN" : "EUR", interestPeriods: periods
            )
        }
        return PaymentDemandDocument(
            kind: kind, number: "WZ/1/2026", date: day(asOf),
            sellerName: "ACME Sp. z o.o.", sellerAddress: "ul. Przykładowa 1, 00-001 Warszawa",
            sellerNIP: "5260250274", bankAccount: "11222233334444555566667777",
            buyerName: "Kontrahent S.A.", buyerNIP: "1111111111",
            buyerAddress: "ul. Długa 100, 00-002 Warszawa",
            items: items, interestMode: mode, paymentDays: 7
        )
    }

    private func text(_ document: PaymentDemandDocument) throws -> String {
        let data = try #require(PaymentDemandPDFGenerator.pdfData(for: document))
        return try #require(PDFDocument(data: data)?.string)
    }

    @Test("Wydruk zawiera okresy, dni, stopy i obwieszczenia")
    func pdfShowsCalculation() throws {
        for kind in [PaymentDemandKind.demand, .interestNote] {
            let text = try text(document(kind: kind, dueDates: ["2025-12-15"]))
            for expected in [
                "16.12.2025–31.12.2025", "01.01.2026–30.06.2026", "01.07.2026–10.07.2026",
                "181", "15,25%", "14%", "13,75%",
                "M.P. 2025 poz. 602", "M.P. 2025 poz. 1257", "M.P. 2026 poz. 642",
            ] {
                #expect(text.contains(expected), "\(kind.rawValue): \(expected)")
            }
        }
    }

    @Test("Własna stopa na wydruku: jedna stopa, bez tabeli półroczy")
    func pdfManualRate() throws {
        let document = document(mode: .manual(20.5), dueDates: ["2025-12-15"])
        #expect(PaymentDemandPDFGenerator.pages(for: document).flatMap(\.calculation).isEmpty)
        let text = try text(document)
        #expect(text.contains("20,5%"))
        #expect(!text.contains("M.P."))
    }

    @Test("Przypomnienie pozostaje bez odsetek i stóp")
    func pdfReminderWithoutRates() throws {
        let text = try text(document(kind: .reminder, dueDates: ["2025-12-15"]))
        #expect(!text.lowercased().contains("odset"))
        #expect(!text.contains("%"))
    }

    @Test("Wyliczenie: krótkie na stronie z podpisem, długie w załączniku — bez utraty wierszy")
    func calculationPagination() {
        let short = PaymentDemandPDFGenerator.pages(for: document(dueDates: ["2025-12-15"]))
        #expect(short.count == 1)
        #expect(short[0].calculation.count == 3)

        // 20 faktur zaległych od 2023 r. po 7 półroczy = 140 wierszy.
        let long = document(dueDates: Array(repeating: "2023-07-15", count: 20))
        let pages = PaymentDemandPDFGenerator.pages(for: long)
        #expect(pages.flatMap(\.items) == long.items)
        #expect(pages.filter(\.isClosing).count == 1)
        #expect(pages.flatMap(\.calculation).map(\.period) == long.items.flatMap(\.interestPeriods))
        #expect(pages.map(\.firstItemNumber).prefix(2) == [1, 17])
    }

    @Test("Żadna strona nie wychodzi poza A4", arguments: [1, 2, 5, 6, 7, 13, 16, 17, 20, 40])
    func pagesFitA4(count: Int) {
        for due in ["2026-07-01", "2025-12-15", "2023-07-15"] {
            for mode in [InterestRateMode.statutory(.publicHealthcare), .manual(13.75)] {
                let document = document(mode: mode, dueDates: Array(repeating: due, count: count))
                for renderer in PaymentDemandPDFGenerator.pageRenderers(for: document) {
                    renderer.render { size, _ in
                        #expect(size.height <= PaymentDemandPDFGenerator.pageSize.height,
                                "\(count) faktur, termin \(due)")
                    }
                }
            }
        }
    }
}
