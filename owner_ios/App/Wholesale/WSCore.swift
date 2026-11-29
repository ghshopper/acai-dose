import SwiftUI
import UIKit
import WebKit
import Security

// Wholesale (Açaí Distribution): its own server file (api/wholesale.php), its own tables and its own account.
// The token is kept apart from the shops' tokens and sent as X-WS-Token, so nothing here mixes with Açaí Dose or Karak Dose.

enum WSToken {
    private static let account = "token.wholesale"
    static func get() -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: account,
                                kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }
    static func set(_ t: String?) {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: account]
        SecItemDelete(base as CFDictionary)
        guard let t, let d = t.data(using: .utf8) else { return }
        var add = base
        add[kSecValueData as String] = d
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(add as CFDictionary, nil)
    }
}

let kWSErrors: [String: String] = [
    "pick_customer": "اختار الزبون",
    "invalid_items": "أضف صنف واحد على الأقل، والكمية والسعر صح",
    "bad_discount": "الخصم أكبر من المجموع",
    "bad_date": "التاريخ غلط",
    "invoice_void": "الفاتورة ملغية",
    "has_payments": "الفاتورة عليها دفعات، احذفها أول",
    "customer_used": "الزبون عنده فواتير أو دفعات، وقّفه بدل لا تحذفه",
    "bad_number": "الرقم غلط",
    "number_used": "هذا الرقم أو أصغر منه مستخدم في فاتورة",
    "forbidden": "لازم تكون مسجل دخول بحساب صاحب المحل في أساي دوز",
    "bad_batch": "الشحنة ما تناسب الصنف أو ما وصلت",
    "batch_short": "الكمية أكثر من الباقي في الشحنة",
    "batch_used": "الشحنة انباع منها، ما تقدر تحذفها أو تغير صنفها",
    "pick_product": "اختار الصنف",
    "need_reason": "اكتب السبب",
    "not_empty": "فيه بيانات من قبل",
]
func wsErr(_ e: Error) -> String {
    if let a = e as? APIError, let t = kWSErrors[a.code] { return L(t) }
    return L(errText(e))
}

final class WSAPI {
    static let shared = WSAPI()
    private let session: URLSession
    private init() {
        let cfg = URLSessionConfiguration.default
        cfg.httpShouldSetCookies = false
        cfg.httpCookieAcceptPolicy = .never
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.timeoutIntervalForRequest = 25
        session = URLSession(configuration: cfg)
    }

    var signedIn: Bool { WSToken.get() != nil }

    func get(_ action: String, _ query: [String: String] = [:]) async throws -> J {
        try await send(action, body: nil, query: query)
    }

    @discardableResult
    func post(_ action: String, _ body: [String: Any] = [:], asShopOwner: Bool = false) async throws -> J {
        try await send(action, body: body, query: [:], asShopOwner: asShopOwner)
    }

    private func send(_ action: String, body: [String: Any]?, query: [String: String], asShopOwner: Bool = false) async throws -> J {
        var comps = URLComponents(string: "\(SharedStore.site)/api/wholesale.php")!
        comps.queryItems = [URLQueryItem(name: "a", value: action)] + query.map { URLQueryItem(name: $0.key, value: $0.value) }
        var req = URLRequest(url: comps.url!)
        req.setValue("AcaiDoseOwner/2.0 (iOS)", forHTTPHeaderField: "User-Agent")
        if let t = WSToken.get() { req.setValue(t, forHTTPHeaderField: "X-WS-Token") }
        // Creating the wholesale account: the Açaí Dose owner's own sign-in proves who is asking
        if asShopOwner, let t = TokenStore.get(.acai) { req.setValue(t, forHTTPHeaderField: "X-Auth-Token") }
        if let body {
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        }
        let data: Data, resp: URLResponse
        do { (data, resp) = try await session.data(for: req) } catch { throw APIError(code: "network") }
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        let json = J(try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]))
        if status >= 400 {
            let code = json["error"].string
            if status == 401 && code == "login_required" { WSToken.set(nil) }
            throw APIError(code: code.isEmpty ? "http_\(status)" : code)
        }
        return json
    }
}

// MARK: - Labels

func wsStateText(_ s: String) -> String {
    switch s {
    case "paid": return L("مدفوعة")
    case "partial": return L("مدفوعة جزئياً")
    case "void": return L("ملغية")
    default: return L("آجل")
    }
}
func wsStateColor(_ s: String) -> Color {
    switch s {
    case "paid": return .wsGood
    case "void": return .wsSub
    default: return .wsWarn
    }
}
func wsDeliveryText(_ s: String) -> String {
    switch s {
    case "delivered": return L("انوصلت")
    case "out": return L("في الطريق")
    default: return L("ما انوصلت")
    }
}
func wsPurchaseStateText(_ s: String) -> String {
    switch s {
    case "received": return L("وصلت")
    case "transit": return L("في الطريق")
    default: return L("مطلوبة")
    }
}
func wsMethodText(_ m: String) -> String {
    switch m {
    case "bank": return L("تحويل")
    case "cheque": return L("شيك")
    default: return L("كاش")
    }
}

private let wsDayIn: DateFormatter = {
    let f = DateFormatter()
    f.calendar = Calendar(identifier: .gregorian)
    f.locale = Locale(identifier: "en_US_POSIX")
    f.timeZone = TimeZone(identifier: "Asia/Muscat")
    f.dateFormat = "yyyy-MM-dd"
    return f
}()
private let wsDayOut: DateFormatter = {
    let f = DateFormatter()
    f.calendar = Calendar(identifier: .gregorian)
    f.locale = Locale(identifier: "ar_OM")
    f.timeZone = TimeZone(identifier: "Asia/Muscat")
    f.dateFormat = "d MMM yyyy"
    return f
}()
func wsDate(_ s: String) -> Date? { wsDayIn.date(from: s) }
private let wsDayOutEN: DateFormatter = {
    let f = DateFormatter()
    f.calendar = Calendar(identifier: .gregorian)
    f.locale = Locale(identifier: "en_GB")
    f.timeZone = TimeZone(identifier: "Asia/Muscat")
    f.dateFormat = "d MMM yyyy"
    return f
}()
func wsDay(_ s: String) -> String { wsDate(s).map { (WSLang.english ? wsDayOutEN : wsDayOut).string(from: $0) } ?? s }

/// "12.5" typed with Arabic digits or a comma still reads as a number.
func wsNumber(_ s: String) -> Double? {
    let map: [Character: Character] = [L("٠"): "0", L("١"): "1", L("٢"): "2", L("٣"): "3", L("٤"): "4", L("٥"): "5", L("٦"): "6", L("٧"): "7", L("٨"): "8", L("٩"): "9", L("٫"): ".", ",": "."]
    let t = String(s.trimmingCharacters(in: .whitespaces).map { map[$0] ?? $0 })
    return Double(t)
}

// MARK: - PDF

/// Turns the invoice or statement page (HTML from the server) into an A4 PDF file, ready to share.
@MainActor
final class WSPDF: NSObject, WKNavigationDelegate {
    private var web: WKWebView?
    private var done: CheckedContinuation<Void, Never>?

    static func make(html: String, name: String) async -> URL? {
        let maker = WSPDF()
        return await maker.render(html: html, name: name)
    }

    private func render(html: String, name: String) async -> URL? {
        let w = WKWebView(frame: CGRect(x: 0, y: 0, width: 794, height: 1123))
        w.navigationDelegate = self
        web = w
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            done = c
            w.loadHTMLString(html, baseURL: URL(string: SharedStore.site))
            // Never wait forever (a font that doesn't load must not block the PDF)
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(10))
                self.finish()
            }
        }
        // Give the web fonts a moment to arrive
        try? await Task.sleep(for: .milliseconds(700))

        let renderer = UIPrintPageRenderer()
        renderer.addPrintFormatter(w.viewPrintFormatter(), startingAtPageAt: 0)
        let page = CGRect(x: 0, y: 0, width: 595.2, height: 841.8)   // A4 in points
        renderer.setValue(NSValue(cgRect: page), forKey: "paperRect")
        renderer.setValue(NSValue(cgRect: page), forKey: "printableRect")

        let data = NSMutableData()
        UIGraphicsBeginPDFContextToData(data, page, nil)
        renderer.prepare(forDrawingPages: NSRange(location: 0, length: renderer.numberOfPages))
        let bounds = UIGraphicsGetPDFContextBounds()
        for i in 0..<max(renderer.numberOfPages, 1) {
            UIGraphicsBeginPDFPage()
            renderer.drawPage(at: i, in: bounds)
        }
        UIGraphicsEndPDFContext()
        web = nil

        let safe = name.replacingOccurrences(of: "/", with: "-")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(safe).pdf")
        do { try (data as Data).write(to: url, options: .atomic); return url } catch { return nil }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finish() }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { finish() }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { finish() }
    private func finish() {
        done?.resume()
        done = nil
    }
}

/// The iOS share sheet (WhatsApp, Mail, Files, Print…).
struct WSShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}

struct WSShareItem: Identifiable {
    let id = UUID()
    let url: URL
}
