import Foundation

/// Klucze ustawień aplikacji (UserDefaults / @AppStorage).
///
/// Wyjątek: token autoryzacyjny KSeF NIE leży w UserDefaults — żyje w pęku
/// kluczy (patrz `TokenStore`); jego klucz służy tu jako nazwa konta
/// w Keychain i do migracji starych instalacji.
public enum AppSettingsKeys {
    /// Nazwa firmy użytkownika (sprzedawca przy wystawianiu faktur).
    public static let sellerName = "ksef.sellerName"
    /// Adres firmy użytkownika (wymagany przez FA(2) przy wystawianiu).
    public static let sellerAddress = "ksef.sellerAddress"
    /// NIP firmy użytkownika.
    public static let nip = "ksef.nip"
    /// Numer rachunku bankowego do płatności (na wystawianych fakturach).
    public static let bankAccount = "ksef.bankAccount"
    /// Forma opodatkowania podatkiem dochodowym (rawValue `TaxForm`) —
    /// decyduje, czy w pasku bocznym jest KPiR czy ewidencja przychodów
    /// (ryczałt). Nie można prowadzić obu równocześnie.
    public static let taxForm = "ksef.taxForm"
    /// Domyślna stawka ryczałtu (rawValue `RyczaltRate`) — używana dla wpisów
    /// ewidencji bez własnej stawki. Można ją nadpisać na każdym wpisie.
    public static let ryczaltDefaultRate = "ksef.ryczaltDefaultRate"
    /// Metoda zaliczki PIT dla KPiR (skala albo podatek liniowy).
    public static let kpirIncomeTaxMethod = "ksef.kpirIncomeTaxMethod"
    /// Częstotliwość zaliczki PIT/ryczałtu oraz rozliczenia VAT.
    public static let incomeTaxSettlementCycle = "ksef.incomeTaxSettlementCycle"
    public static let vatSettlementCycle = "ksef.vatSettlementCycle"
    /// Czy firma jest czynnym podatnikiem VAT (terminy JPK/VAT i prognoza).
    public static let isActiveVATPayer = "ksef.isActiveVATPayer"
    /// Domyślna podstawa zwolnienia z VAT podstawiana na fakturach z pozycją
    /// „zw”: rodzaj (rawValue `VATExemptionBasis.Kind`) i treść przepisu.
    public static let exemptionBasisKind = "invoice.exemptionBasis.kind"
    public static let exemptionBasisText = "invoice.exemptionBasis.text"
    /// Czy wydruki własnych faktur mają używać brandingu firmy.
    public static let pdfBrandingEnabled = "pdf.branding.enabled"
    /// Logo firmy jako znormalizowany PNG zakodowany Base64.
    public static let pdfBrandingLogo = "pdf.branding.logo"
    /// Kolory brandingu zapisane jako RGB w formacie #RRGGBB.
    public static let pdfBrandingPrimaryColor = "pdf.branding.primaryColor"
    public static let pdfBrandingAccentColor = "pdf.branding.accentColor"
    /// Własna stopka umieszczana na każdej stronie wydruku faktury.
    public static let pdfBrandingFooter = "pdf.branding.footer"
    /// Czy na wydruku własnej faktury drukować kod QR płatności (standard 2D
    /// ZBP) — klient skanuje aplikacją banku i płaci. Domyślnie włączony.
    public static let pdfPaymentQR = "pdf.paymentQR"
    /// Własna, krótka nazwa odbiorcy na kodzie QR płatności (pole ma tylko
    /// 20 znaków). Puste = pełna nazwa firmy (skracana na granicy słowa).
    public static let paymentQRRecipientName = "pdf.paymentQR.recipientName"
    /// Token autoryzacyjny KSeF.
    public static let token = "ksef.token"
    /// Wybrane środowisko KSeF (rawValue `KSeFEnvironment`).
    public static let environment = "ksef.environment"
    /// Tryb zakresu dat dla importu i analiz (rawValue `DateRangeMode`).
    public static let rangeMode = "ksef.rangeMode"
    /// Granice własnego zakresu dat (timeIntervalSince1970).
    public static let rangeFrom = "ksef.rangeFrom"
    public static let rangeTo = "ksef.rangeTo"
    /// Wzorzec automatycznej numeracji faktur VAT (symbole {RRRR},{MM},{DD},{N…}).
    public static let numberPattern = "ksef.numberPattern"
    /// Wzorce numeracji pozostałych rodzajów dokumentów — pusty wzorzec
    /// oznacza dziedziczenie wzorca faktur VAT.
    public static let numberPatternZAL = "ksef.numberPattern.ZAL"
    public static let numberPatternROZ = "ksef.numberPattern.ROZ"
    public static let numberPatternUPR = "ksef.numberPattern.UPR"
    public static let numberPatternKOR = "ksef.numberPattern.KOR"
    public static let numberPatternRR = "ksef.numberPattern.RR"
    /// Wzorzec numeracji samofaktur (samofakturowanie — my jako nabywca
    /// wystawiamy w imieniu dostawcy); pusty dziedziczy wzorzec faktur VAT.
    /// Numerację samofaktur zwykle określa umowa z dostawcą.
    public static let numberPatternSF = "ksef.numberPattern.SF"
    /// Wzorzec numeracji faktur proforma — pusty oznacza domyślny wzorzec
    /// proform (`InvoiceNumberGenerator.defaultProformaPattern`), NIE serię VAT
    /// (proforma to osobny dokument handlowy z własną numeracją).
    public static let numberPatternPRO = "ksef.numberPattern.PRO"
    /// Formy płatności traktowane jako opłacone z góry (kody rozdzielone przecinkami).
    public static let prepaidForms = "ksef.prepaidForms"
    /// Horyzont (w dniach) widgetu „Płatności w najbliższych dniach” na Kokpicie.
    public static let dueSoonDays = "ksef.dueSoonDays"
    /// Automatyczne pobranie faktur (sprzedaż + zakup) przy starcie aplikacji.
    public static let syncOnLaunch = "ksef.syncOnLaunch"
    /// Cykliczne pobieranie faktur, gdy aplikacja jest uruchomiona.
    public static let autoSync = "ksef.autoSync"
    /// Interwał automatycznego pobierania w minutach.
    public static let autoSyncIntervalMinutes = "ksef.autoSyncIntervalMinutes"
    /// Czas ostatniej udanej synchronizacji (timeIntervalSince1970) —
    /// zapisywany przez InvoiceSyncEngine, prezentowany w pasku bocznym.
    public static let lastSyncAt = "ksef.lastSyncAt"
    /// Automatyczna kopia zapasowa przy starcie (domyślnie włączona).
    public static let autoBackup = "backup.auto"
    /// Tryb rotacji kopii (rawValue `AutoBackupService.RotationMode`).
    public static let autoBackupRotationMode = "backup.rotationMode"
    /// Liczba przechowywanych kopii (tryb „liczba kopii”).
    public static let autoBackupKeepCount = "backup.keepCount"
    /// Liczba dni wstecz (tryb „dni wstecz”).
    public static let autoBackupKeepDays = "backup.keepDays"
    /// Powiadomienia systemowe o nowych fakturach zakupowych z synchronizacji.
    public static let notifyNewPurchases = "ksef.notifyNewPurchases"
    /// Powiadomienia o terminach: płatności (dziś/jutro) i dosłań offline.
    public static let notifyDeadlines = "ksef.notifyDeadlines"
    /// Pamięć doręczonych powiadomień o terminach (klucze z datą — dedup).
    public static let deadlineNotifiedKeys = "ksef.deadlineNotifiedKeys"
    /// JPK_V7M, JPK_FA i JPK_EWP: czterocyfrowy kod urzędu skarbowego (KodUrzedu).
    public static let jpkTaxOfficeCode = "jpk.kodUrzedu"
    /// JPK_V7M i JPK_EWP: adres e-mail podatnika (Podmiot1/Email).
    public static let jpkEmail = "jpk.email"
    /// JPK_EWP: rodzaj podatnika (rawValue `JPKEWPOptions.SubjectKind`),
    /// dane osoby fizycznej wymagane przez XSD (data urodzenia jako
    /// RRRR-MM-DD) i znacznik kasowego PIT. Kod urzędu i e-mail są wspólne
    /// z JPK_V7 (`jpk.kodUrzedu`, `jpk.email`).
    public static let jpkEWPSubjectKind = "jpk.ewp.podmiot"
    public static let jpkEWPFirstName = "jpk.ewp.imie"
    public static let jpkEWPLastName = "jpk.ewp.nazwisko"
    public static let jpkEWPBirthDate = "jpk.ewp.dataUrodzenia"
    public static let jpkEWPCashMethod = "jpk.ewp.kasowyPIT"
    /// JPK_FA (na żądanie): adres strukturalny podmiotu (etd:TAdresPolski1) —
    /// XSD wymaga osobnych pól, których nie da się wyprowadzić
    /// z jednolinijkowego adresu z Ustawień.
    public static let jpkFAWojewodztwo = "jpk.fa.wojewodztwo"
    public static let jpkFAPowiat = "jpk.fa.powiat"
    public static let jpkFAGmina = "jpk.fa.gmina"
    public static let jpkFAUlica = "jpk.fa.ulica"
    public static let jpkFANrDomu = "jpk.fa.nrDomu"
    public static let jpkFANrLokalu = "jpk.fa.nrLokalu"
    public static let jpkFAMiejscowosc = "jpk.fa.miejscowosc"
    public static let jpkFAKodPocztowy = "jpk.fa.kodPocztowy"
    /// Wezwania do zapłaty: WŁASNA roczna stopa odsetek (%), np. umowna.
    /// Brak wartości = stawki ustawowe z `StatutoryInterestRates`; nie wolno
    /// zapisywać tu wartości domyślnej, bo wyłączyłaby tryb automatyczny.
    public static let demandInterestRate = "demand.interestRate"
    /// Wezwania do zapłaty: termin zapłaty z wezwania (dni).
    public static let demandPaymentDays = "demand.paymentDays"
    /// Automatyczne przypomnienia e-mail o płatnościach (przed/po terminie).
    public static let reminderEmailsEnabled = "reminder.emails.enabled"
    /// Ile dni przed terminem wysłać uprzedzające przypomnienie.
    public static let reminderDaysBefore = "reminder.emails.daysBefore"
    /// Co ile dni ponawiać miękkie ponaglenie po terminie.
    public static let reminderRepeatDays = "reminder.emails.repeatDays"
    /// Tryb dostarczania przypomnień (rawValue `MailAutomationService
    /// .DeliveryMode`): szkice w Mail albo automatyczna wysyłka.
    public static let reminderDeliveryMode = "reminder.emails.deliveryMode"
    /// Dzień ostatniego powiadomienia o błędzie automatyzacji Mail
    /// (dedup — jedno powiadomienie o problemie dziennie).
    public static let reminderErrorNotifiedDay = "reminder.emails.errorNotifiedDay"
    /// Dzień ostatniego powiadomienia o fakturach pominiętych z powodu
    /// braku adresu e-mail (dedup — jedno podsumowanie dziennie).
    public static let reminderOmissionsNotifiedDay = "reminder.emails.omissionsNotifiedDay"
    /// Cykliczny raport e-mail — podsumowanie zamkniętego miesiąca
    /// (sprzedaż/VAT/należności) wysyłane na początku kolejnego miesiąca.
    public static let monthlyReportEnabled = "report.monthly.enabled"
    /// Adresat raportu miesięcznego; pusty = adres e-mail podatnika
    /// z ustawień JPK (`jpk.email`).
    public static let monthlyReportRecipient = "report.monthly.recipient"
    /// Tryb dostarczania raportu (rawValue `MailAutomationService
    /// .DeliveryMode`): szkic w Mail albo automatyczna wysyłka.
    public static let monthlyReportDeliveryMode = "report.monthly.deliveryMode"
    /// Pamięć zaraportowanych okresów („RRRR-MM”) — dedup, jeden raport
    /// na miesiąc.
    public static let monthlyReportSentPeriods = "report.monthly.sentPeriods"
    /// Dzień ostatniego powiadomienia o błędzie wysyłki raportu (dedup).
    public static let monthlyReportErrorNotifiedDay = "report.monthly.errorNotifiedDay"
    // Konfigurowalne szablony e-mail (temat/treść, PL/EN): klucze
    // `email.template.*` per rodzaj wiadomości buduje
    // `EmailTemplate.storageKey`; pusta wartość = wbudowany szablon
    // domyślny. Celowo bez stałych — pełna lista w
    // `EmailTemplate.allStorageKeys`.

    /// Ikona Ksefiarza w pasku menu (status synchronizacji i dosłań).
    public static let menuBarExtra = "ksef.menuBarExtra"
    /// Automatyczne odnawianie certyfikatów KSeF przed wygaśnięciem
    /// (wniosek o nowy typ 1/typ 2 i podmiana w pęku kluczy).
    public static let autoRenewCertificates = "ksef.autoRenewCertificates"
    /// Pamięć podjętych prób odnowienia certyfikatu (klucze z datą — dedup,
    /// jedna próba na certyfikat na dobę).
    public static let certificateRenewalAttemptedKeys = "ksef.certificateRenewalAttemptedKeys"
}
