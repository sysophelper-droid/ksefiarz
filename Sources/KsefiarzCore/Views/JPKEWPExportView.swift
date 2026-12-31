import SwiftUI
import SwiftData

/// Eksport JPK_EWP(4) — rocznej ewidencji przychodów (ryczałt) dla urzędu
/// skarbowego: rok i cel złożenia, dane podatnika wymagane przez strukturę,
/// sumy kontrolne, lista braków blokujących zapis i uwag do sprawdzenia.
/// Aplikacja tylko zapisuje plik XML, niczego nie wysyła.
public struct JPKEWPExportView: View {

    @Query private var invoices: [Invoice]
    @Query private var contractors: [Contractor]
    @Environment(\.dismiss) private var dismiss

    @AppStorage(AppSettingsKeys.sellerName) private var sellerName = ""
    @AppStorage(AppSettingsKeys.nip) private var sellerNIP = ""
    @AppStorage(AppSettingsKeys.ryczaltDefaultRate) private var defaultRateRaw = RyczaltRate.r8_5.rawValue
    @AppStorage(AppSettingsKeys.vatSettlementCycle) private var vatCycleRaw = TaxSettlementCycle.monthly.rawValue
    @AppStorage(AppSettingsKeys.isActiveVATPayer) private var isActiveVATPayer = true
    @AppStorage(AppSettingsKeys.jpkTaxOfficeCode) private var taxOfficeCode = ""
    @AppStorage(AppSettingsKeys.jpkEmail) private var email = ""
    @AppStorage(AppSettingsKeys.jpkEWPSubjectKind) private var subjectKind = JPKEWPOptions.SubjectKind.naturalPerson
    @AppStorage(AppSettingsKeys.jpkEWPFirstName) private var firstName = ""
    @AppStorage(AppSettingsKeys.jpkEWPLastName) private var lastName = ""
    @AppStorage(AppSettingsKeys.jpkEWPBirthDate) private var birthDate = ""
    @AppStorage(AppSettingsKeys.jpkEWPCashMethod) private var usesCashMethod = false

    @State private var year: Int
    @State private var purpose: JPKEWPOptions.Purpose = .first
    @State private var startsDuringYear = false
    @State private var endsDuringYear = false
    @State private var startDate: Date
    @State private var endDate: Date

    private static let firstYear = JPKEWPSchema.years.lowerBound

    /// - Parameter year: rok wybrany w widoku ewidencji.
    public init(year: Int) {
        let year = max(year, Self.firstYear)
        let bounds = Self.bounds(of: year)
        _year = State(initialValue: year)
        _startDate = State(initialValue: bounds.lowerBound)
        _endDate = State(initialValue: bounds.upperBound)
    }

    private static func bounds(of year: Int) -> ClosedRange<Date> {
        let calendar = Calendar.current
        let start = calendar.date(from: DateComponents(year: year, month: 1, day: 1)) ?? .now
        let end = calendar.date(from: DateComponents(year: year, month: 12, day: 31)) ?? start
        return start...max(start, end)
    }

    private var availableYears: ClosedRange<Int> {
        Self.firstYear...max(year, Calendar.current.component(.year, from: .now), Self.firstYear)
    }

    private var options: JPKEWPOptions {
        JPKEWPOptions(
            year: year,
            startDate: startsDuringYear ? startDate : nil,
            endDate: endsDuringYear ? endDate : nil,
            purpose: purpose,
            taxOfficeCode: taxOfficeCode,
            subjectKind: subjectKind,
            nip: sellerNIP,
            companyName: sellerName,
            firstName: firstName,
            lastName: lastName,
            birthDate: birthDate,
            email: email,
            usesCashMethod: usesCashMethod
        )
    }

    private var result: JPKEWPResult {
        JPKEWPGenerator.generate(
            invoices: invoices,
            options: options,
            defaultRate: RyczaltEngine.defaultRate(fromSetting: defaultRateRaw),
            contractorCountries: JPKEWPGenerator.contractorCountries(from: contractors)
        )
    }

    /// Pierwszy rok z obowiązkiem według ustawień VAT w aplikacji.
    private var firstObligatoryYear: Int {
        JPKEWPObligation.firstYear(
            isActiveVATPayer: isActiveVATPayer,
            vatCycle: TaxSettlementCycle.resolve(vatCycleRaw)
        )
    }

    public var body: some View {
        let result = self.result
        VStack(spacing: 0) {
            Form {
                Section("Rok i cel złożenia") {
                    Picker("Rok podatkowy", selection: $year) {
                        ForEach(availableYears, id: \.self) { Text(String($0)).tag($0) }
                    }
                    Picker("Cel złożenia", selection: $purpose) {
                        ForEach(JPKEWPOptions.Purpose.allCases) { Text($0.displayName).tag($0) }
                    }
                    if purpose == .correction {
                        Text("Korekta zawiera całą ewidencję za rok, nie tylko zmienione wpisy.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Toggle("Ewidencja rozpoczęta w trakcie roku", isOn: $startsDuringYear)
                    if startsDuringYear {
                        DatePicker("Pierwszy dzień", selection: $startDate, in: Self.bounds(of: year), displayedComponents: .date)
                    }
                    Toggle("Ewidencja zakończona w trakcie roku", isOn: $endsDuringYear)
                    if endsDuringYear {
                        DatePicker("Ostatni dzień", selection: $endDate, in: Self.bounds(of: year), displayedComponents: .date)
                    }
                }
                Section("Podatnik") {
                    Picker("Rodzaj podatnika", selection: $subjectKind) {
                        ForEach(JPKEWPOptions.SubjectKind.allCases) { Text($0.displayName).tag($0) }
                    }
                    LabeledContent("NIP", value: sellerNIP.isEmpty ? "uzupełnij w Ustawieniach" : sellerNIP)
                    switch subjectKind {
                    case .naturalPerson:
                        TextField("Imię", text: $firstName)
                        TextField("Nazwisko", text: $lastName)
                        TextField("Data urodzenia", text: $birthDate, prompt: Text("RRRR-MM-DD"))
                    case .organization:
                        LabeledContent("Nazwa", value: sellerName.isEmpty ? "uzupełnij w Ustawieniach" : sellerName)
                    }
                    TextField("Kod urzędu skarbowego", text: $taxOfficeCode, prompt: Text("np. 1219"))
                        .help("Czterocyfrowy kod urzędu skarbowego (KodUrzedu) — wspólny z eksportem JPK_V7 i JPK_FA")
                    TextField("E-mail (opcjonalnie)", text: $email, prompt: Text(verbatim: "adres@firma.pl"))
                    Toggle("Rozliczam podatek metodą kasową (kasowy PIT)", isOn: $usesCashMethod)
                }
                Section("Podsumowanie") {
                    LabeledContent("Wpisy", value: "\(result.rowCount)")
                    LabeledContent("Suma przychodów") {
                        Text(result.totalRevenue, format: .currency(code: "PLN")).monospacedDigit()
                    }
                }
                if !result.problems.isEmpty {
                    messages("Uzupełnij przed zapisem", result.problems, icon: "xmark.octagon", color: .red)
                }
                if !result.warnings.isEmpty {
                    messages("Do sprawdzenia", result.warnings, icon: "exclamationmark.triangle", color: .orange)
                }
                Section("Kogo dotyczy obowiązek") {
                    Group {
                        Text(JPKEWPObligation.summary)
                        if year < firstObligatoryYear {
                            Text("Według ustawień VAT w aplikacji obowiązek obejmie Cię od ewidencji za \(String(firstObligatoryYear)) r.")
                        }
                        Text("Plik obejmuje tylko faktury sprzedaży z aplikacji. Przychody z kasy fiskalnej i bez faktur trzeba dopisać poza nią.")
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            .onChange(of: year) { _, newYear in
                let bounds = Self.bounds(of: newYear)
                startsDuringYear = false
                endsDuringYear = false
                startDate = bounds.lowerBound
                endDate = bounds.upperBound
            }

            Divider()
            HStack {
                Text("Aplikacja tylko zapisuje plik. Przed wysłaniem do urzędu powinna go sprawdzić księgowość.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Anuluj") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button {
                    save(result)
                } label: {
                    Label("Zapisz JPK_EWP", systemImage: "square.and.arrow.down")
                }
                .keyboardShortcut(.defaultAction)
                .disabled(result.xml == nil)
                .help(result.xml == nil
                    ? "Usuń najpierw braki z listy „Uzupełnij przed zapisem”"
                    : "Zapisuje plik XML JPK_EWP(4)")
            }
            .padding()
        }
        .frame(minWidth: 620, minHeight: 620)
        .navigationTitle("Eksport JPK_EWP")
    }

    private func messages(_ title: String, _ items: [String], icon: String, color: Color) -> some View {
        Section("\(title) (\(items.count))") {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                Label(item, systemImage: icon)
                    .font(.caption)
                    .foregroundStyle(color)
            }
        }
    }

    private func save(_ result: JPKEWPResult) {
        guard let xml = result.xml else { return }
        let suffix = purpose == .correction ? "_korekta" : ""
        if FileExportService.exportData(
            Data(xml.utf8), suggestedName: "JPK_EWP_\(year)\(suffix).xml", contentType: .xml
        ) {
            dismiss()
        }
    }
}
