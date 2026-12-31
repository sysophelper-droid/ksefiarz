import SwiftUI
import AppKit

/// Dane dokumentu windykacyjnego (wezwanie do zapłaty / nota odsetkowa).
public struct PaymentDemandDocument {
    public var kind: PaymentDemandKind
    /// Numer własny dokumentu (opcjonalny, drukowany przy tytule).
    public var number: String
    public var date: Date
    public var sellerName: String
    public var sellerAddress: String
    public var sellerNIP: String
    public var bankAccount: String
    public var buyerName: String
    public var buyerNIP: String
    public var buyerAddress: String
    public var items: [PaymentDemandItem]
    /// Tryb, w jakim naliczono odsetki pozycji (opis podstawy na wydruku).
    public var interestMode: InterestRateMode
    /// Termin zapłaty z wezwania (dni od otrzymania).
    public var paymentDays: Int

    public init(
        kind: PaymentDemandKind,
        number: String = "",
        date: Date = .now,
        sellerName: String,
        sellerAddress: String,
        sellerNIP: String,
        bankAccount: String,
        buyerName: String,
        buyerNIP: String,
        buyerAddress: String,
        items: [PaymentDemandItem],
        interestMode: InterestRateMode,
        paymentDays: Int
    ) {
        self.kind = kind
        self.number = number
        self.date = date
        self.sellerName = sellerName
        self.sellerAddress = sellerAddress
        self.sellerNIP = sellerNIP
        self.bankAccount = bankAccount
        self.buyerName = buyerName
        self.buyerNIP = buyerNIP
        self.buyerAddress = buyerAddress
        self.items = items
        self.interestMode = interestMode
        self.paymentDays = paymentDays
    }
}

/// Wiersz wyliczenia odsetek: jedna faktura w jednym półroczu.
struct PaymentDemandCalculationRow: Equatable {
    /// Lp. faktury z tabeli zaległości.
    let itemNumber: Int
    let invoiceNumber: String
    let period: InterestPeriod
}

/// Zawartość jednej strony dokumentu windykacyjnego.
struct PaymentDemandPage: Equatable {
    var items: [PaymentDemandItem] = []
    var firstItemNumber = 1
    /// Strona zamykająca pismo: sumy, rachunek i podpis.
    var isClosing = false
    var calculation: [PaymentDemandCalculationRow] = []
}

/// Generator PDF wezwania do zapłaty / noty odsetkowej — jedna strona A4
/// (przy większej liczbie pozycji tabela dzielona na kolejne strony).
/// Przy stawkach ustawowych dokument zawiera wyliczenie odsetek: dni i stopy
/// każdej faktury w kolejnych półroczach — na stronie z podpisem, a gdy się
/// tam nie mieści, na stronach załącznika.
@MainActor
public enum PaymentDemandPDFGenerator {

    static let pageSize = CGSize(width: 595, height: 842)
    /// Pozycji tabeli na stronę (zachowawczo — strona mieści też nagłówek i sumy).
    private static let itemsPerPage = 16
    /// Wierszy wyliczenia na stronie załącznika.
    private static let calculationRowsPerPage = 48
    /// Miejsce nagłówka wyliczenia, w wierszach tabeli zaległości.
    private static let calculationHeaderCost = 3

    public static func pdfData(for document: PaymentDemandDocument) -> Data? {
        // Dane do EPU nie są pismem do dłużnika — nie mają wydruku PDF.
        guard document.kind != .epu else { return nil }

        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data as CFMutableData) else { return nil }
        var mediaBox = CGRect(origin: .zero, size: pageSize)
        guard let context = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else { return nil }

        for renderer in pageRenderers(for: document) {
            renderer.render { size, render in
                context.beginPDFPage(nil)
                context.translateBy(x: 0, y: pageSize.height - size.height)
                render(context)
                context.endPDFPage()
            }
        }
        context.closePDF()
        return data as Data
    }

    static func pageRenderers(
        for document: PaymentDemandDocument
    ) -> [ImageRenderer<some View>] {
        let pages = pages(for: document)
        return pages.indices.map { index in
            let page = PaymentDemandPageView(
                document: document,
                page: pages[index],
                pageNumber: index + 1,
                pageCount: pages.count
            )
            .frame(width: pageSize.width - 80)
            .padding(40)
            .background(Color.white)
            .environment(\.colorScheme, .light)

            let renderer = ImageRenderer(content: page)
            renderer.proposedSize = ProposedViewSize(width: pageSize.width, height: nil)
            return renderer
        }
    }

    /// Podział treści na strony.
    static func pages(for document: PaymentDemandDocument) -> [PaymentDemandPage] {
        var pages: [PaymentDemandPage] = []
        var remaining = document.items[...]
        repeat {
            pages.append(PaymentDemandPage(
                items: Array(remaining.prefix(itemsPerPage)),
                firstItemNumber: document.items.count - remaining.count + 1
            ))
            remaining = remaining.dropFirst(itemsPerPage)
        } while !remaining.isEmpty
        pages[pages.count - 1].isClosing = true

        let rows = calculationRows(for: document)
        let freeRows = itemsPerPage - pages[pages.count - 1].items.count - calculationHeaderCost
        if rows.count <= freeRows {
            pages[pages.count - 1].calculation = rows
        } else {
            for start in stride(from: 0, to: rows.count, by: calculationRowsPerPage) {
                pages.append(PaymentDemandPage(
                    calculation: Array(rows[start..<min(start + calculationRowsPerPage, rows.count)])
                ))
            }
        }
        return pages
    }

    /// Stopa ręczna jest jedna dla całego okresu, więc wystarcza kolumna
    /// „Dni zwłoki” — wyliczenie dotyczy tylko stawek ustawowych.
    private static func calculationRows(
        for document: PaymentDemandDocument
    ) -> [PaymentDemandCalculationRow] {
        guard document.kind.includesInterest, !document.interestMode.isManual else { return [] }
        return document.items.enumerated().flatMap { index, item in
            item.interestPeriods.map {
                PaymentDemandCalculationRow(
                    itemNumber: index + 1, invoiceNumber: item.invoiceNumber, period: $0
                )
            }
        }
    }

    /// Opis podstawy naliczenia odsetek i wzoru — razem z tabelą wyliczenia
    /// pozwala odtworzyć każdą kwotę.
    static func interestNote(for document: PaymentDemandDocument) -> String {
        let date = PaymentDemandEngine.dateText(document.date)
        switch document.interestMode {
        case .manual(let percent):
            return "Odsetki naliczono według stopy \(PaymentDemandEngine.percentText(percent)) "
                + "w skali roku, na dzień \(date). Odsetki od faktury = należność × stopa "
                + "× dni zwłoki / 365, zaokrąglone do grosza."
        case .statutory(let debtor):
            let scope = debtor == .publicHealthcare
                ? " dla dłużnika będącego podmiotem publicznym i podmiotem leczniczym" : ""
            return "Naliczono odsetki ustawowe za opóźnienie w transakcjach handlowych na dzień \(date), "
                + "według stóp ogłoszonych w Monitorze Polskim na kolejne półrocza\(scope) (art. 4 pkt 3, "
                + "art. 11b i 11c ustawy z dnia 8 marca 2013 r. o przeciwdziałaniu nadmiernym opóźnieniom "
                + "w transakcjach handlowych). Odsetki od faktury = należność × suma (stopa × dni) / 365, "
                + "zaokrąglone do grosza raz, dla całej faktury; dni i stopy podaje tabela „Wyliczenie odsetek”."
        }
    }
}

// MARK: - Strona dokumentu

private struct PaymentDemandPageView: View {
    let document: PaymentDemandDocument
    let page: PaymentDemandPage
    let pageNumber: Int
    let pageCount: Int

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .long
        formatter.locale = Locale(identifier: "pl_PL")
        return formatter
    }()

    private var title: String {
        let base = document.kind.displayName.uppercased()
        return document.number.isEmpty ? base : "\(base) NR \(document.number)"
    }

    private var introText: String {
        switch document.kind {
        case .reminder:
            return "Uprzejmie przypominamy, że upłynął termin płatności niżej wymienionych "
                + "faktur. Prosimy o uregulowanie należności w najbliższym możliwym terminie. "
                + "Jeżeli płatność została już zrealizowana, prosimy o zignorowanie "
                + "niniejszego pisma."
        case .demand:
            return "Wzywamy do zapłaty niżej wymienionych, przeterminowanych należności "
                + "wraz z odsetkami za opóźnienie, w terminie \(document.paymentDays) dni "
                + "od dnia otrzymania niniejszego wezwania."
        case .interestNote:
            return "Na podstawie art. 481 Kodeksu cywilnego oraz ustawy o przeciwdziałaniu "
                + "nadmiernym opóźnieniom w transakcjach handlowych naliczamy odsetki "
                + "za opóźnienie w zapłacie niżej wymienionych faktur."
        case .epu:
            return ""
        }
    }

    /// Przypomnienie nie nalicza odsetek — kolumna i sumy odsetek znikają.
    private var showsInterest: Bool { document.kind.includesInterest }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if pageNumber == 1 {
                header
                Text(title)
                    .font(.title3.weight(.bold))
                    .frame(maxWidth: .infinity, alignment: .center)
                Text(introText)
                    .font(.system(size: 10))
            } else {
                Text("\(title) — strona \(pageNumber)/\(pageCount)")
                    .font(.caption.weight(.semibold))
            }

            if !page.items.isEmpty {
                itemsTable
            }
            if page.isClosing {
                totals
                footer
            }
            if !page.calculation.isEmpty {
                calculationTable
            }
            if pageCount > 1 {
                Text("Strona \(pageNumber) z \(pageCount)")
                    .font(.system(size: 8))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .foregroundStyle(.black)
    }

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Wierzyciel:").font(.system(size: 9)).foregroundStyle(.secondary)
                Text(document.sellerName).font(.system(size: 10, weight: .semibold))
                if !document.sellerAddress.isEmpty {
                    Text(document.sellerAddress).font(.system(size: 9))
                }
                Text("NIP: \(document.sellerNIP)").font(.system(size: 9))
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text(Self.dateFormatter.string(from: document.date)).font(.system(size: 9))
                Spacer().frame(height: 8)
                Text("Dłużnik:").font(.system(size: 9)).foregroundStyle(.secondary)
                Text(document.buyerName).font(.system(size: 10, weight: .semibold))
                if !document.buyerAddress.isEmpty {
                    Text(document.buyerAddress).font(.system(size: 9))
                }
                if !document.buyerNIP.isEmpty {
                    Text("NIP: \(document.buyerNIP)").font(.system(size: 9))
                }
            }
        }
    }

    private var itemsTable: some View {
        Grid(alignment: .trailing, horizontalSpacing: 10, verticalSpacing: 4) {
            GridRow {
                Text("Lp.")
                Text("Faktura").gridColumnAlignment(.leading)
                Text("Wystawiona")
                Text("Termin")
                Text("Dni zwłoki")
                Text("Należność")
                if showsInterest {
                    Text("Odsetki")
                }
            }
            .font(.system(size: 8, weight: .semibold))
            .foregroundStyle(.secondary)
            Divider()
            ForEach(Array(page.items.enumerated()), id: \.offset) { offset, item in
                GridRow {
                    Text("\(page.firstItemNumber + offset)")
                    Text(item.invoiceNumber).gridColumnAlignment(.leading)
                    Text(item.issueDate, format: .dateTime.day().month().year())
                    Text(item.dueDate, format: .dateTime.day().month().year())
                    Text("\(item.daysOverdue)")
                    Text(item.outstanding, format: .currency(code: item.currency)).monospacedDigit()
                    if showsInterest {
                        Text(item.interest, format: .currency(code: item.currency)).monospacedDigit()
                    }
                }
                .font(.system(size: 9))
            }
        }
    }

    /// Dni i stopy każdej faktury w kolejnych półroczach.
    private var calculationTable: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Wyliczenie odsetek — dni opóźnienia i stopy w półroczach")
                .font(.system(size: 9, weight: .semibold))
            Grid(alignment: .trailing, horizontalSpacing: 12, verticalSpacing: 3) {
                GridRow {
                    Text("Lp.")
                    Text("Faktura").gridColumnAlignment(.leading)
                    Text("Okres opóźnienia")
                    Text("Dni")
                    Text("Stopa roczna")
                    Text("Obwieszczenie").gridColumnAlignment(.leading)
                }
                .font(.system(size: 8, weight: .semibold))
                .foregroundStyle(.secondary)
                ForEach(Array(page.calculation.enumerated()), id: \.offset) { _, row in
                    GridRow {
                        Text("\(row.itemNumber)")
                        Text(row.invoiceNumber).lineLimit(1).truncationMode(.middle)
                        Text("\(PaymentDemandEngine.dateText(row.period.start))–\(PaymentDemandEngine.dateText(row.period.end))")
                        Text("\(row.period.days)")
                        Text(PaymentDemandEngine.percentText(row.period.ratePercent))
                        Text(sourceText(row.period))
                    }
                    .font(.system(size: 8))
                    .monospacedDigit()
                }
            }
        }
    }

    /// Stopa przyjęta spoza ogłoszonego okresu jest oznaczona także na
    /// wydruku — dokument nie może sugerować obwieszczenia, którego nie ma.
    private func sourceText(_ period: InterestPeriod) -> String {
        let source = period.source ?? ""
        switch period.basis {
        case .announced, .manual: return source
        case .afterLastAnnouncement: return "\(source) (ostatnie znane)"
        case .beforeFirstAnnouncement: return "\(source) (najstarsze znane)"
        }
    }

    private var totals: some View {
        VStack(alignment: .trailing, spacing: 3) {
            Divider()
            ForEach(PaymentDemandEngine.totals(of: document.items), id: \.currency) { total in
                let toPay: Double = switch document.kind {
                case .interestNote: total.interest
                case .reminder: total.outstanding
                default: total.outstanding + total.interest
                }
                HStack {
                    Spacer()
                    if document.kind == .demand {
                        Text("Należność główna: ")
                            + Text(total.outstanding, format: .currency(code: total.currency))
                        Text("Odsetki: ")
                            + Text(total.interest, format: .currency(code: total.currency))
                    }
                    (Text("Razem do zapłaty: ")
                        + Text(toPay, format: .currency(code: total.currency)))
                        .fontWeight(.bold)
                }
                .font(.system(size: 10))
                .monospacedDigit()
            }
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if showsInterest {
                Text(PaymentDemandPDFGenerator.interestNote(for: document))
                    .font(.system(size: 8))
                    .foregroundStyle(.secondary)
            }
            if !document.bankAccount.isEmpty {
                Text("Wpłaty prosimy kierować na rachunek: \(document.bankAccount)")
                    .font(.system(size: 9, weight: .semibold))
            }
            if document.kind == .demand {
                Text("W przypadku braku zapłaty w wyznaczonym terminie sprawa może zostać skierowana na drogę postępowania sądowego bez ponownego wezwania.")
                    .font(.system(size: 8))
                    .foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                VStack(spacing: 2) {
                    Spacer().frame(height: 24)
                    Text("………………………………………").font(.system(size: 9))
                    Text("podpis wierzyciela").font(.system(size: 8)).foregroundStyle(.secondary)
                }
            }
        }
    }
}
