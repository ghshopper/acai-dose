import SwiftUI

/// The whole app for a wholesale employee: only wholesale, its own sign-in, and a way back to the shops' sign-in.
struct WholesaleShell: View {
    let onExit: () -> Void
    @AppStorage("ws_lang") private var lang = "ar"
    var body: some View {
        NavigationStack { WholesaleRoot(standalone: true, onExit: onExit) }
            .wsLanguage(lang)
    }
}

extension View {
    /// Wholesale in English (left to right) or Arabic (right to left). Changing it rebuilds the screens in the new language.
    func wsLanguage(_ lang: String) -> some View {
        self.environment(\.layoutDirection, lang == "en" ? .leftToRight : .rightToLeft)
            .environment(\.locale, Locale(identifier: lang == "en" ? "en_GB" : "ar_OM"))
            .id(lang)
    }
}

/// العربية | English
struct WSLanguagePicker: View {
    @AppStorage("ws_lang") private var lang = "ar"
    var body: some View {
        WSSegment(options: [("ar", "العربية"), ("en", "English")], selection: $lang)
    }
}

/// Wholesale entry. From More (the shop owner) it opens straight away as admin; on its own it asks for a wholesale account.
struct WholesaleRoot: View {
    var standalone = false
    var onExit: (() -> Void)? = nil
    @AppStorage("ws_lang") private var lang = "ar"
    @State private var signedIn = WSAPI.shared.signedIn
    @State private var tryingOwner = false

    var body: some View {
        Group {
            if signedIn {
                WSHome(standalone: standalone, onExit: onExit) { signedIn = false }
            } else if tryingOwner {
                HStack { Spacer(); ProgressView(); Spacer() }.frame(maxHeight: .infinity)
            } else {
                WSLoginView(standalone: standalone, onExit: onExit) { signedIn = true }
            }
        }
        .navigationTitle(L("الجملة"))
        .navigationBarTitleDisplayMode(.inline)
        .environment(\.layoutDirection, lang == "en" ? .leftToRight : .rightToLeft)
        .environment(\.locale, Locale(identifier: lang == "en" ? "en_GB" : "ar_OM"))
        .id(lang)
        .task {
            // The owner is already signed in to Açaí Dose: no second password needed
            guard !standalone, !signedIn, TokenStore.get(.acai) != nil else { return }
            tryingOwner = true
            if let r = try? await WSAPI.shared.post("owner_enter", ["app": "owner-ios"], asShopOwner: true), !r["token"].string.isEmpty {
                WSToken.set(r["token"].string)
                signedIn = true
            }
            tryingOwner = false
        }
    }
}

/// Sign in with a wholesale account (the owner gives each employee a username and password from Wholesale → Settings → Accounts).
struct WSLoginView: View {
    var standalone = false
    var onExit: (() -> Void)? = nil
    let onLogin: () -> Void
    @State private var user = ""
    @State private var pass = ""
    @State private var busy = false
    @State private var err = ""

    var body: some View {
        Form {
            Section {
                VStack(spacing: 10) {
                    Image(systemName: "shippingbox.and.arrow.backward.fill")
                        .font(.system(size: 34, weight: .semibold)).foregroundStyle(Color.cream)
                        .frame(width: 76, height: 76).background(Color.wsHero, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                    Text(L("الجملة")).font(.title2.bold())
                    Text(L("حساب الجملة منفصل، وما يشوف مبيعات أساي دوز ولا كرك دوز"))
                        .font(.subheadline).foregroundStyle(Color.wsSub).multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity).padding(.vertical, 8)
                .listRowBackground(Color.clear)
                WSLanguagePicker().listRowBackground(Color.clear).listRowSeparator(.hidden).listRowInsets(EdgeInsets()).listRowSeparator(.hidden)
            }
            Section {
                TextField(L("اسم المستخدم"), text: $user)
                    .textContentType(.username).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .environment(\.layoutDirection, .leftToRight).multilineTextAlignment(.leading)
                SecureField(L("كلمة السر"), text: $pass)
                    .textContentType(.password)
            } header: { Text(L("دخول الجملة")) } footer: {
                Text(L("اسم المستخدم وكلمة السر يعطيك إياها صاحب المحل."))
            }
            .wsRows()
            if !err.isEmpty {
                Section { Text(err).foregroundStyle(Color.wsBad).font(.subheadline.weight(.semibold)) }.wsRows()
            }
            Section {
                WSMainButton(title: L("دخول"), busy: busy, enabled: !user.trimmingCharacters(in: .whitespaces).isEmpty && !pass.isEmpty) { Task { await go() } }
                    .listRowBackground(Color.clear).listRowSeparator(.hidden).listRowInsets(EdgeInsets())
            }
            if standalone, let onExit {
                Section {
                    Button { onExit() } label: { Label(L("دخول المحلات (صاحب المحل)"), systemImage: "building.2") }
                }
                .wsRows()
            }
        }
        .wsListStyle()
    }

    private func go() async {
        busy = true; err = ""
        defer { busy = false }
        do {
            let r = try await WSAPI.shared.post("login", ["username": user.trimmingCharacters(in: .whitespaces), "password": pass, "app": "owner-ios"])
            let t = r["token"].string
            guard !t.isEmpty else { err = errText(""); return }
            WSToken.set(t)
            Haptics.notify(.success)
            onLogin()
        } catch {
            err = wsErr(error)
            Haptics.notify(.error)
        }
    }
}

/// Where the home tiles go.
enum WSDest: String, Identifiable { case invoices, customers, stock, suppliers, products, report, settings, users; var id: String { rawValue } }

/// Wholesale home: what customers owe, this month, latest invoices, and the way to everything else.
struct WSHome: View {
    var standalone = false
    var onExit: (() -> Void)? = nil
    let onLogout: () -> Void
    @Environment(Toaster.self) private var toaster
    @State private var d: J = J(nil)
    @State private var loaded = false
    @State private var newInvoice = false
    @State private var openInvoice: WSInvoiceRef?
    @State private var askLogout = false
    @State private var go: WSDest?
    @State private var goCustomer: WSInvoiceRef?

    private var isAdmin: Bool { d["me"]["role"].string == "admin" }

    var body: some View {
        List {
            Section {
                hero.listRowBackground(Color.clear).listRowSeparator(.hidden).listRowInsets(EdgeInsets())
                WSMainButton(title: L("＋  فاتورة جديدة")) { newInvoice = true }
                    .listRowInsets(EdgeInsets(top: 12, leading: 0, bottom: 0, trailing: 0)).listRowBackground(Color.clear).listRowSeparator(.hidden)
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                    tile(.invoices, "doc.text.fill", L("الفواتير"), L("\(d["month_count"].int) هالشهر"))
                    tile(.customers, "person.2.fill", L("الزباين"), d["pending"].array.isEmpty ? L("الرصيد والكشف") : L("\(d["pending"].array.count) عليهم"))
                    tile(.stock, "shippingbox.fill", L("المخزون والشحنات"), d["low_stock"].array.isEmpty ? L("كله تمام") : L("\(d["low_stock"].array.count) قرّب يخلص"), warn: !d["low_stock"].array.isEmpty)
                    tile(.suppliers, "banknote.fill", L("الموردين"), d["supplier_due"].isNull ? L("فاتورة الشهر") : L("عليك \(money(d["supplier_due"]["amount"]))"), warn: !d["supplier_due"].isNull)
                    tile(.products, "tag.fill", L("الأصناف"), L("الأسعار والتكلفة"))
                    tile(.report, "chart.bar.xaxis", L("التقرير الشهري"), L("الأفضل وإكسل"))
                    tile(.settings, "gearshape.fill", L("الإعدادات"), L("الشركة والبنك"))
                    if isAdmin { tile(.users, "person.badge.key.fill", L("حسابات الموظفين"), L("دخول الجملة")) }
                }
                .listRowInsets(EdgeInsets(top: 12, leading: 0, bottom: 0, trailing: 0)).listRowBackground(Color.clear).listRowSeparator(.hidden)
            }

            if !d["supplier_due"].isNull {
                Section {
                    Button { go = .suppliers } label: {
                        HStack(spacing: 12) {
                            let late = d["supplier_due"]["overdue"].bool
                            Image(systemName: "exclamationmark.circle.fill").font(.title3).foregroundStyle(late ? Color.wsBad : Color.wsWarn)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(late ? L("دفعة مورد متأخرة") : L("دفعة مورد قرّب موعدها")).font(.subheadline.weight(.semibold)).foregroundStyle(Color.wsText)
                                Text(L("تستحق \(wsDay(d["supplier_due"]["date"].string))")).font(.caption).foregroundStyle(Color.wsSub)
                            }
                            Spacer()
                            Text(money(d["supplier_due"]["amount"])).font(.subheadline.weight(.bold)).monospacedDigit().foregroundStyle(late ? Color.wsBad : Color.wsWarn)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .wsRows()
            }

            if !d["low_stock"].array.isEmpty {
                Section {
                    ForEach(d["low_stock"].array, id: \.self) { p in
                        HStack(spacing: 10) {
                            Image(systemName: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(Color.wsWarn)
                                .frame(width: 28, height: 28).background(Color.wsWarn.opacity(0.14), in: Circle())
                            Text(p["name"].string).font(.subheadline.weight(.semibold)).lineLimit(1)
                            Spacer()
                            Text("\(shortNumber(p["stock"].double)) \(p["unit"].string)").font(.subheadline.weight(.bold)).monospacedDigit()
                                .foregroundStyle(p["stock"].double <= 0 ? Color.wsBad : Color.wsWarn)
                        }
                    }
                } header: { Text(L("قرّب يخلص")) }
                .wsRows()
            }

            if !d["pending"].array.isEmpty {
                Section {
                    ForEach(d["pending"].array, id: \.self) { c in
                        Button { goCustomer = WSInvoiceRef(id: c["customer_id"].int) } label: {
                            HStack(spacing: 12) {
                                WSAvatar(name: c["name"].string, size: 36)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(c["name"].string).font(.subheadline.weight(.semibold)).lineLimit(1)
                                    Text(L("\(c["count"].int) فاتورة · أقدم وحدة قبل \(c["days"].int) يوم")).font(.caption)
                                        .foregroundStyle(c["days"].int > 30 ? Color.wsBad : Color.wsSub)
                                }
                                Spacer()
                                Text(money(c["due"])).font(.subheadline.weight(.bold)).monospacedDigit().foregroundStyle(Color.wsWarn)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                } header: { Text(L("فلوس ما انقبضت · الأقدم أول")) }
                .wsRows()
            }

            Section {
                if loaded && d["recent"].array.isEmpty {
                    EmptyNote(text: L("ما فيه فواتير للحين"), icon: "doc.text").listRowBackground(Color.clear).listRowSeparator(.hidden)
                }
                ForEach(d["recent"].array, id: \.self) { inv in
                    Button { openInvoice = WSInvoiceRef(id: inv["id"].int) } label: { WSInvoiceRow(inv: inv) }.buttonStyle(.plain)
                }
            } header: {
                HStack {
                    Text(L("آخر الفواتير"))
                    Spacer()
                    if !d["next_number"].string.isEmpty { Text(L("الجاية: \(d["next_number"].string)")).environment(\.layoutDirection, .leftToRight) }
                }
            }
            .wsRows()
        }
        .listStyle(.insetGrouped)
        .wsListStyle()
        .toolbarBackground(Color.wsBG, for: .navigationBar)
        .navigationDestination(item: $go) { dest in
            switch dest {
            case .invoices: WSInvoicesView()
            case .customers: WSCustomersView()
            case .stock: WSInventoryView()
            case .products: WSProductsView()
            case .suppliers: WSSuppliersView(isAdmin: isAdmin)
            case .report: WSReportView()
            case .settings: WSSettingsView(isAdmin: isAdmin)
            case .users: WSUsersView()
            }
        }
        .navigationDestination(item: $goCustomer) { r in WSCustomerDetail(customerId: r.id) }
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Menu {
                    if !d["me"]["username"].string.isEmpty { Text(L("داخل باسم \(d["me"]["username"].string)")) }
                    if standalone, let onExit { Button { onExit() } label: { Label(L("دخول المحلات"), systemImage: "building.2") } }
                    Button(role: .destructive) { askLogout = true } label: { Label(L("خروج من حساب الجملة"), systemImage: "rectangle.portrait.and.arrow.right") }
                } label: { Image(systemName: "ellipsis.circle") }
            }
        }
        .refreshable { await load() }
        .task { await load() }
        .sheet(isPresented: $newInvoice) {
            WSInvoiceEditor(existing: nil) { id, share in
                toaster.show(L("انحفظت الفاتورة"))
                Task { @MainActor in await load(); try? await Task.sleep(for: .milliseconds(650)); openInvoice = WSInvoiceRef(id: id, share: share) }
            }
        }
        .sheet(item: $openInvoice, onDismiss: { Task { await load() } }) { r in
            NavigationStack { WSInvoiceDetail(invoiceId: r.id, autoShare: r.share) }
        }
        .confirmationDialog(L("تطلع من حساب الجملة؟"), isPresented: $askLogout, titleVisibility: .visible) {
            Button(L("خروج"), role: .destructive) {
                Task {
                    _ = try? await WSAPI.shared.post("logout")
                    WSToken.set(nil)
                    onLogout()
                }
            }
            Button(L("إلغاء"), role: .cancel) {}
        }
    }

    private var hero: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(L("مستحق على الزباين")).font(.subheadline.weight(.semibold)).foregroundStyle(Color.wsHeroText.opacity(0.8))
                Spacer()
                if d["overdue"].int > 0 {
                    Label(L("\(d["overdue"].int) متأخرة"), systemImage: "clock.fill").font(.caption.weight(.bold))
                        .padding(.horizontal, 10).padding(.vertical, 4).foregroundStyle(Color.wsOnAcc).background(Color.wsAcc, in: Capsule())
                }
            }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(money(d["receivable"])).font(.system(size: 40, weight: .bold, design: .rounded)).monospacedDigit()
                Text(L("ر.ع")).font(.headline).opacity(0.8)
            }
            .foregroundStyle(Color.wsHeroText)
            HStack(spacing: 8) {
                heroStat(L("فواتير الشهر"), money(d["month_invoiced"]))
                heroStat(L("ربح الشهر"), money(d["month_profit"]))
                heroStat(L("تحصيل الشهر"), money(d["month_collected"]))
            }
        }
        .padding(18)
        .background(
            ZStack(alignment: .topLeading) {
                Color.wsHero
                Circle().fill(Color.wsHero2).frame(width: 190, height: 190).offset(x: -60, y: -80)
            }
            .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        )
    }

    private func load() async {
        do { d = try await WSAPI.shared.get("dashboard"); loaded = true }
        catch {
            if (error as? APIError)?.code == "login_required" { onLogout(); return }
            toaster.show(wsErr(error), ok: false)
        }
    }

    private func heroStat(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.caption2.weight(.semibold)).foregroundStyle(Color.wsHeroText.opacity(0.75))
            Text(value).font(.subheadline.weight(.bold)).monospacedDigit().foregroundStyle(Color.wsHeroText).lineLimit(1).minimumScaleFactor(0.6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(11)
        .background(Color.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 15, style: .continuous))
    }

    private func tile(_ dest: WSDest, _ icon: String, _ title: String, _ sub: String, warn: Bool = false) -> some View {
        Button { go = dest } label: {
            VStack(alignment: .leading, spacing: 10) {
                Image(systemName: icon).font(.body.weight(.semibold)).foregroundStyle(Color.wsPri)
                    .frame(width: 38, height: 38).background(Color.wsPriSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(Color.wsText).lineLimit(1).minimumScaleFactor(0.8)
                    Text(sub).font(.caption).foregroundStyle(warn ? Color.wsWarn : Color.wsSub).lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(Color.wsCard, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
        .buttonStyle(Pressable())
    }
}

struct WSInvoiceRef: Identifiable, Hashable { let id: Int; var share = false }

/// One invoice in a list: number, customer, date, total and whether it's paid.
struct WSInvoiceRow: View {
    let inv: J
    var body: some View {
        let state = inv["state"].string
        HStack(spacing: 12) {
            Image(systemName: state == "paid" ? "checkmark" : (state == "void" ? "xmark" : "doc.text"))
                .font(.subheadline.weight(.bold)).foregroundStyle(wsStateColor(state))
                .frame(width: 38, height: 38).background(wsStateColor(state).opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text(inv["customer"].string).font(.subheadline.weight(.semibold)).foregroundStyle(Color.wsText).lineLimit(1)
                HStack(spacing: 5) {
                    Text(inv["number"].string).environment(\.layoutDirection, .leftToRight)
                    Text("·")
                    Text(wsDay(inv["issue_date"].string))
                }
                .font(.caption).foregroundStyle(Color.wsSub).monospacedDigit()
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 3) {
                Text(money(inv["total"])).font(.subheadline.weight(.bold)).monospacedDigit().strikethrough(state == "void").foregroundStyle(Color.wsText)
                if state == "partial" || state == "unpaid" {
                    Text(L("باقي \(money(inv["due"]))")).font(.caption.weight(.semibold)).foregroundStyle(Color.wsWarn).monospacedDigit()
                } else {
                    Text(wsStateText(state)).font(.caption).foregroundStyle(wsStateColor(state))
                }
            }
        }
        .padding(.vertical, 3)
        .contentShape(Rectangle())
    }
}
