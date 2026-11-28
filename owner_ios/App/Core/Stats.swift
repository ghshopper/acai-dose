import Foundation

/// Delivery apps of the shop on screen (from the server), in order.
var kChannels: [(String, String)] { BizStore.shared.channels }
/// Every delivery app either shop uses, to tell app orders from shop sales.
let kChannelNames: [String: String] = ["talabat": "طلبات", "tmdone": "تم دن", "snoonu": "سنونو", "khedmah": "خدمة"]
var kCats: [String] {
    BizStore.shared.current == .karak
        ? ["مواد خام", "خبز ومعجنات", "أكواب وتغليف", "رواتب", "إيجار", "كهرباء وماء وغاز", "تسويق وإعلانات", "صيانة", "معدات وأجهزة (مرة وحدة)", "أخرى"]
        : ["مواد خام (آساي وفواكه)", "أكواب وتغليف", "رواتب", "إيجار", "كهرباء وماء", "تسويق وإعلانات", "صيانة", "معدات وأجهزة (مرة وحدة)", "أخرى"]
}
let kStatusNames = ["new": "جديد", "preparing": "يتحضر", "ready": "جاهز", "done": "مستلم", "cancelled": "ملغي"]
let kPayNames = ["cash": "نقد", "card": "بطاقة", "talabat": "طلبات", "tmdone": "تم دن", "snoonu": "سنونو", "khedmah": "خدمة"]

struct NameCount: Identifiable { let id: String; let n: Int }
struct DayValue: Identifiable { let id: Date; let v: Double }

struct PayMethod: Identifiable {
    let id: String
    let name: String
    let isApp: Bool
    let gross: Double
    let comm: Double
    let n: Int
    var net: Double { gross - comm }
}

/// Same sums as the web dashboard's summary.
struct Stats {
    var site = 0.0, shop = 0.0, appGross = 0.0, comm = 0.0, exp = 0.0, sales = 0.0, net = 0.0, unpaidTotal = 0.0
    var siteOrders = 0, siteCups = 0, shopOrders = 0, shopCups = 0, unpaidCount = 0, expCount = 0, orderCount = 0
    var methods: [PayMethod] = []
    var products: [NameCount] = []
    var daily: [DayValue] = []

    var avg: Double { orderCount > 0 ? sales / Double(orderCount) : 0 }
    func pct(_ v: Double) -> Int { sales > 0 ? min(100, max(0, Int((v / sales * 100).rounded()))) : 0 }

    /// One pass over the orders: every field is read once, so a month of orders adds up in a blink.
    init(_ data: J, days: [Date]) {
        let apps = data["apps"].array
        let exps = data["exps"].array
        struct M { var gross = 0.0, comm = 0.0, n = 0 }
        var byPay: [String: M] = [:]
        var byDay: [String: Double] = [:]
        var prod: [String: Int] = [:]
        var validTotal = 0.0, validCount = 0

        for o in data["orders"].array {
            if o["status"].string == "cancelled" { continue }
            let total = o["total"].double
            let src = o["source"].string, pay = o["payment"].string
            let nOrd = o["n_orders"].isNull ? 1 : o["n_orders"].int
            let items = o["items"].array
            validTotal += total; validCount += nOrd
            let day = String(o["created_at"].string.prefix(10))
            byDay[day, default: 0] += total
            var cupsN = 0
            for i in items {
                let q = i["qty"].int
                cupsN += q
                let ar = i["name_ar"].string
                let full = ar.isEmpty ? i["name_en"].string : ar
                prod[full.components(separatedBy: " (").first ?? full, default: 0] += q   // built bowls count together
            }
            let isAppPay = kChannelNames[pay] != nil
            if src == "web" {   // car orders taken outside count as shop sales
                site += total; siteOrders += nOrd; siteCups += cupsN
                if pay.isEmpty { unpaidTotal += total; unpaidCount += 1 }
            } else if !isAppPay {
                shop += total; shopOrders += nOrd; shopCups += cupsN
            }
            if pay == "cash" || pay == "card" || (src == "pos" && isAppPay) {
                var m = byPay[pay] ?? M()
                m.gross += total; m.comm += o["commission"].double; m.n += nOrd
                byPay[pay] = m
            }
        }
        var appSales = 0.0, appOrders = 0
        for a in apps {
            let k = a["channel"].string, g = a["gross"].double, n = a["orders_count"].int
            var m = byPay[k] ?? M()
            m.gross += g; m.comm += a["commission"].double; m.n += n
            byPay[k] = m
            appSales += g; appOrders += n
            byDay[a["sale_date"].string, default: 0] += g
        }
        func mk(_ k: String, _ name: String, _ app: Bool) -> PayMethod {
            let m = byPay[k] ?? M()
            return PayMethod(id: k, name: name, isApp: app, gross: m.gross, comm: m.comm, n: m.n)
        }
        methods = [mk("cash", "نقد", false), mk("card", "بطاقة", false)] + kChannels.map { k, name in mk(k, name, true) }
        appGross = methods.filter(\.isApp).reduce(0) { $0 + $1.gross }
        comm = methods.reduce(0) { $0 + $1.comm }
        exp = exps.reduce(0) { $0 + $1["amount"].double }
        expCount = exps.count
        sales = validTotal + appSales
        net = sales - comm - exp
        orderCount = validCount + appOrders
        products = prod.sorted { $0.value > $1.value }.map { NameCount(id: $0.key, n: $0.value) }
        daily = days.map { DayValue(id: $0, v: byDay[ymd($0)] ?? 0) }
    }
}
