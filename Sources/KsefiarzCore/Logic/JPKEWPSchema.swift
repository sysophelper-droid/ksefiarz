import Foundation

/// Słowniki i ograniczenia typów ze schemy JPK_EWP(4) v1-0, potrzebne do
/// sprawdzenia danych PRZED zapisem pliku. Źródła: `Schemat_JPK_EWP(4)_v1-0.xsd`
/// oraz importowane przez niego KodyUrzedowSkarbowych_v8-0E i KodyKrajow_v10-0E.
/// Zgodność słowników z XSD sprawdza test uruchamiany ze zmienną
/// `JPK_EWP_XSD` (ARCHITECTURE.md, sekcja „JPK_EWP(4)").
enum JPKEWPSchema {
    static let namespace = "http://jpk.mf.gov.pl/wzor/2024/10/30/10301/"
    /// Typy etd: — w tej przestrzeni leżą pola osoby fizycznej w Podmiot1.
    static let typesNamespace = "http://crd.gov.pl/xml/schematy/dziedzinowe/mf/2022/01/05/eD/DefinicjeTypy/"

    /// Lata, dla których plik ma sens: struktura obowiązuje od 1.01.2026,
    /// a typ etd:TData kończy się na 2050-12-31.
    static let years = 2026...2050

    /// Słownik urzędów (kus:TKodUS). Kody są ciągłe w ramach województwa,
    /// osobno dochodzą urzędy wyspecjalizowane (7x) i luka 3024.
    static let taxOfficeCodes: Set<String> = {
        let regions: [(prefix: Int, last: Int, specialized: ClosedRange<Int>)] = [
            (2, 34, 71...71), (4, 23, 71...71), (6, 22, 71...71), (8, 14, 71...71),
            (10, 29, 71...71), (12, 28, 71...71), (14, 49, 71...73), (16, 13, 71...71),
            (18, 23, 71...71), (20, 15, 71...71), (22, 21, 71...71), (24, 36, 71...72),
            (26, 15, 71...71), (28, 16, 71...71), (30, 39, 71...72), (32, 20, 71...71),
        ]
        var codes: Set<String> = []
        for region in regions {
            for number in Array(2...region.last) + Array(region.specialized) {
                codes.insert(String(format: "%02d%02d", region.prefix, number))
            }
        }
        codes.remove("3024")
        return codes
    }()

    /// Słownik krajów (etd:TKodKraju). Grecja występuje wyłącznie jako GR,
    /// choć jej numery VAT zaczynają się od EL.
    static let countryCodes = Set("""
        AD AE AF AG AI AL AM AN AO AQ AR AS AT AU AW AX AZ BA BB BD BE BF BG BH \
        BI BJ BL BM BN BO BQ BR BS BT BV BW BY BZ CA CC CD CF CG CH CI CK CL CM \
        CN CO CR CU CV CW CX CY CZ DE DJ DK DM DO DZ EC EE EG EH ER ES ET FI FJ \
        FK FM FO FR GA GB GD GE GF GG GH GI GL GM GN GP GQ GR GS GT GU GW GY HK \
        HM HN HR HT HU ID IE IL IM IN IO IQ IR IS IT JE JM JO JP KE KG KH KI KM \
        KN KP KR KW KY KZ LA LB LC LI LK LR LS LT LU LV LY MA MC MD ME MF MG MH \
        MK ML MM MN MO MP MQ MR MS MT MU MV MW MX MY MZ NA NC NE NF NG NI NL NO \
        NP NR NU NZ OM PA PE PF PG PH PK PL PM PN PR PS PT PW PY QA RE RO RS RU \
        RW SA SB SC SD SE SG SH SI SJ SK SL SM SN SO SR SS ST SV SX SY SZ TC TD \
        TF TG TH TJ TK TL TM TN TO TR TT TV TW TZ UA UG UM US UY UZ VA VC VE VG \
        VI VN VU WF WS XC XI XK XL YE YT ZA ZM ZW
        """.split(separator: " ").map(String.init))

    /// Prefiksy numerów VAT, po których kraj nadania jest pewny (UE, Irlandia
    /// Płn. i Wielka Brytania). Innych liter na początku numeru nie zgadujemy:
    /// „NIP…” czy „REGON…” też zaczynają się od kodów istniejących krajów.
    static let vatPrefixes = VATUEGenerator.goodsCountries.union(["PL", "GB", "GR"])

    /// tns:TNumerKSeF.
    static func isKSeFNumber(_ value: String) -> Bool {
        matches(
            value,
            "([1-9](([0-9][1-9])|([1-9][0-9]))[0-9]{7}|M[0-9]{9}|[A-Z]{3}[0-9]{7})"
                + "-(20[2-9][0-9]|2[1-9][0-9]{2}|[3-9][0-9]{3})(0[1-9]|1[0-2])(0[1-9]|[1-2][0-9]|3[0-1])"
                + "-[0-9A-F]{6}-?[0-9A-F]{6}-[0-9A-F]{2}"
        )
    }

    /// etd:TNrNIP — zwraca NIP jako same cyfry albo nil, gdy numer ma złą
    /// sumę kontrolną lub nie mieści się we wzorcu schemy.
    static func nip(_ value: String) -> String? {
        let digits = value.filter { $0 != "-" && !$0.isWhitespace }
        guard InvoiceValidator.isValidNIP(digits),
              matches(digits, "[1-9](([0-9][1-9])|([1-9][0-9]))[0-9]{7}") else { return nil }
        return digits
    }

    /// tns:TAdresEmail.
    static func isEmail(_ value: String) -> Bool {
        (3...255).contains(length(value)) && matches(value, ".+@.+")
    }

    /// xsd:token: bez białych znaków na brzegach, pojedyncze spacje wewnątrz.
    static func token(_ value: String) -> String {
        value.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Długość liczona jak w XSD, czyli w punktach kodowych, nie w znakach
    /// Swifta (rozłożone „ó” to dwa punkty).
    static func length(_ value: String) -> Int { value.unicodeScalars.count }

    private static func matches(_ value: String, _ pattern: String) -> Bool {
        value.range(of: "\\A(?:\(pattern))\\z", options: .regularExpression) != nil
    }
}
