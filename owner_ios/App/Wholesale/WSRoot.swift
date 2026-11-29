import SwiftUI

/// The whole app for a wholesale employee: only wholesale, its own sign-in, and a way back to the shops' sign-in.
struct WholesaleShell: View {
    let onExit: () -> Void
    var body: some View {
        NavigationStack { WholesaleRoot(standalone: true, onExit: onExit) }
    }
}

/// Wholesale entry. From More (the shop owner) it opens straight away as admin; on its own it asks for a wholesale account.
struct WholesaleRoot: View {
    var standalone = false
    var onExit: (() -> Void)? = nil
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
        .navigationTitle("الجملة")
        .navigationBarTitleDisplayMode(.inline)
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
                        .frame(width: 76, height: 76).background(Color.brand, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                    Text("الجملة").font(.title2.bold())
                    Text("حساب الجملة منفصل، وما يشوف مبيعات أساي دوز ولا كرك دوز")
                        .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity).padding(.vertical, 8)
                .listRowBackground(Color.clear)
            }
            Section {
                TextField("اسم المستخدم", text: $user)
                    .textContentType(.username).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .environment(\.layoutDirection, .leftToRight).multilineTextAlignment(.leading)
                SecureField("كلمة السر", text: $pass)
                    .textContentType(.password)
            } header: { Text("دخول الجملة") } footer: {
                Text("اسم المستخدم وكلمة السر يعطيك إياها صاحب المحل.")
            }
            if !err.isEmpty {
                Section { Text(err).foregroundStyle(Color.bad).font(.subheadline.weight(.semibold)) }
            }
            Section {
                Button { Task { await go() } } label: {
                    HStack { Spacer(); if busy { ProgressView() } else { Text("دخول").bold() }; Spacer() }
                }
                .disabled(busy || user.trimmingCharacters(in: .whitespaces).isEmpty || pass.isEmpty)
            }
            if standalone, let onExit {
                Section {
                    Button { onExit() } label: { Label("دخول المحلات (صاحب المحل)", systemImage: "building.2") }
                }
            }
        }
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

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Text("مستحق على الزباين").font(.subheadline.weight(.semibold)).foregroundStyle(Color.heroFG.opacity(0.8))
                        Spacer()
                        if d["overdue"].int > 0 { Tag(text: "\(d["overdue"].int) متأخرة", bg: Color.pop, fg: Color.popFG, icon: "clock.fill") }
                    }
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(money(d["receivable"])).font(.system(size: 40, weight: .bold, design: .rounded)).monospacedDigit()
                        Text("ر.ع").font(.headline).opacity(0.8)
                    }
                    .foregroundStyle(Color.heroFG)
                    HStack(spacing: 8) {
                        heroStat("فواتير الشهر", money(d["month_invoiced"]), "\(d["month_count"].int) فاتورة")
                        heroStat("ربح الشهر", money(d["month_profit"]), "ر.ع")
                        heroStat("تحصيل الشهر", money(d["month_collected"]), "ر.ع")
                    }
                }
                .padding(18)
                .background(Color.heroBG, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)

                Button { newInvoice = true } label: {
                    Label("فاتورة جديدة", systemImage: "plus.circle.fill").font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 50)
                }
                .buttonStyle(.borderedProminent).tint(.accent2).foregroundStyle(Color.brand)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .listRowInsets(EdgeInsets(top: 12, leading: 0, bottom: 0, trailing: 0)).listRowBackground(Color.clear)
            }

            Section {
                NavigationLink { WSInvoicesView() } label: { navRow("doc.text.fill", .brand, "الفواتير", "كل الفواتير، وغير المدفوعة") }
                NavigationLink { WSCustomersView() } label: { navRow("person.2.fill", .accent2, "الزباين", "الرصيد وكشف الحساب والدفعات") }
                NavigationLink { WSInventoryView() } label: { navRow("shippingbox.fill", .good, "المخزون والشحنات", "الكمية الحالية، الشحنات، تعديل المخزون") }
                NavigationLink { WSProductsView() } label: { navRow("tag.fill", .indigo, "الأصناف", "الأسعار والتكلفة وحد إعادة الطلب") }
                NavigationLink { WSSettingsView(isAdmin: d["me"]["role"].string == "admin") } label: { navRow("gearshape.fill", .gray, "الإعدادات", "بيانات الشركة والبنك والترقيم") }
                if d["me"]["role"].string == "admin" {
                    NavigationLink { WSUsersView() } label: { navRow("person.badge.key.fill", .brand, "حسابات الموظفين", "دخول خاص بالجملة، ما يشوف المحلات") }
                }
            }

            if !d["low_stock"].array.isEmpty {
                Section {
                    ForEach(d["low_stock"].array, id: \.self) { p in
                        HStack {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color.accent2)
                            Text(p["name"].string).font(.subheadline.weight(.semibold)).lineLimit(1)
                            Spacer()
                            Text("\(shortNumber(p["stock"].double)) \(p["unit"].string)").monospacedDigit().foregroundStyle(p["stock"].double <= 0 ? Color.bad : Color.accent2).bold()
                        }
                    }
                } header: { Text("قرّب يخلص") } footer: { Text("الكمية وصلت حد إعادة الطلب أو أقل.") }
            }

            if !d["pending"].array.isEmpty {
                Section {
                    ForEach(d["pending"].array, id: \.self) { c in
                        NavigationLink { WSCustomerDetail(customerId: c["customer_id"].int) } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(c["name"].string).font(.body.weight(.semibold)).lineLimit(1)
                                    Text("\(c["count"].int) فاتورة · أقدم وحدة قبل \(c["days"].int) يوم").font(.caption).foregroundStyle(c["days"].int > 30 ? Color.bad : Color.secondary)
                                }
                                Spacer()
                                Text("\(money(c["due"])) ر.ع").monospacedDigit().foregroundStyle(Color.ink).bold()
                            }
                        }
                    }
                } header: { Text("فلوس ما انقبضت") } footer: { Text("الأقدم أول.") }
            }

            Section {
                if loaded && d["recent"].array.isEmpty {
                    EmptyNote(text: "ما فيه فواتير للحين", icon: "doc.text").listRowBackground(Color.clear)
                }
                ForEach(d["recent"].array, id: \.self) { inv in
                    Button { openInvoice = WSInvoiceRef(id: inv["id"].int) } label: { WSInvoiceRow(inv: inv) }.buttonStyle(.plain)
                }
            } header: {
                HStack {
                    Text("آخر الفواتير")
                    Spacer()
                    if !d["next_number"].string.isEmpty { Text("الجاية: \(d["next_number"].string)").environment(\.layoutDirection, .leftToRight) }
                }
            }
        }
        .listStyle(.insetGrouped)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Menu {
                    if !d["me"]["username"].string.isEmpty { Text("داخل باسم \(d["me"]["username"].string)") }
                    if standalone, let onExit { Button { onExit() } label: { Label("دخول المحلات", systemImage: "building.2") } }
                    Button(role: .destructive) { askLogout = true } label: { Label("خروج من حساب الجملة", systemImage: "rectangle.portrait.and.arrow.right") }
                } label: { Image(systemName: "ellipsis.circle") }
            }
        }
        .refreshable { await load() }
        .task { await load() }
        .sheet(isPresented: $newInvoice) {
            WSInvoiceEditor(existing: nil) { id in
                toaster.show("انحفظت الفاتورة")
                Task { @MainActor in await load(); try? await Task.sleep(for: .milliseconds(650)); openInvoice = WSInvoiceRef(id: id) }
            }
        }
        .sheet(item: $openInvoice, onDismiss: { Task { await load() } }) { r in
            NavigationStack { WSInvoiceDetail(invoiceId: r.id) }
        }
        .confirmationDialog("تطلع من حساب الجملة؟", isPresented: $askLogout, titleVisibility: .visible) {
            Button("خروج", role: .destructive) {
                Task {
                    _ = try? await WSAPI.shared.post("logout")
                    WSToken.set(nil)
                    onLogout()
                }
            }
            Button("إلغاء", role: .cancel) {}
        }
    }

    private func load() async {
        do { d = try await WSAPI.shared.get("dashboard"); loaded = true }
        catch {
            if (error as? APIError)?.code == "login_required" { onLogout(); return }
            toaster.show(wsErr(error), ok: false)
        }
    }

    private func heroStat(_ label: String, _ value: String, _ sub: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption.weight(.semibold)).foregroundStyle(Color.heroFG.opacity(0.75))
            Text(value).font(.headline).monospacedDigit().foregroundStyle(Color.heroFG).lineLimit(1).minimumScaleFactor(0.6)
            Text(sub).font(.caption2).foregroundStyle(Color.heroFG.opacity(0.7))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color.heroBG2, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func navRow(_ icon: String, _ tint: Color, _ title: String, _ sub: String) -> some View {
        HStack(spacing: 14) {
            Image(systemName: icon).font(.body.weight(.semibold)).foregroundStyle(.white)
                .frame(width: 32, height: 32).background(tint, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.body.weight(.semibold))
                Text(sub).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }
}

struct WSInvoiceRef: Identifiable { let id: Int }

/// One invoice in a list: number, customer, date, total and whether it's paid.
struct WSInvoiceRow: View {
    let inv: J
    var body: some View {
        let state = inv["state"].string
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(inv["number"].string).font(.headline).environment(\.layoutDirection, .leftToRight)
                    Tag(text: wsStateText(state), bg: wsStateColor(state).opacity(0.16), fg: wsStateColor(state))
                }
                Text(inv["customer"].string).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                Text(wsDay(inv["issue_date"].string)).font(.caption).foregroundStyle(.tertiary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 3) {
                Text(money(inv["total"])).font(.headline).monospacedDigit().strikethrough(state == "void")
                if state == "partial" || state == "unpaid" {
                    Text("باقي \(money(inv["due"]))").font(.caption.weight(.semibold)).foregroundStyle(Color.accent2).monospacedDigit()
                } else {
                    Text("ر.ع").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 3)
        .contentShape(Rectangle())
    }
}
