import SwiftUI

/// What's on hand of each product, the shipments bought, and stock corrections.
struct WSInventoryView: View {
    @Environment(Toaster.self) private var toaster
    @State private var tab = 0
    @State private var products: [J] = []
    @State private var purchases: [J] = []
    @State private var adjustments: [J] = []
    @State private var newPurchase = false
    @State private var editPurchase: J?
    @State private var adjusting = false

    var body: some View {
        List {
            Section {
                Picker("", selection: $tab) {
                    Text("المخزون").tag(0)
                    Text("الشحنات").tag(1)
                    Text("التعديلات").tag(2)
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear).listRowInsets(EdgeInsets())
            }
            if tab == 0 { stockSection }
            if tab == 1 { purchasesSection }
            if tab == 2 { adjustmentsSection }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("المخزون والشحنات")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button { newPurchase = true } label: { Label("شحنة جديدة", systemImage: "shippingbox") }
                    Button { adjusting = true } label: { Label("تعديل المخزون", systemImage: "plusminus") }
                } label: { Image(systemName: "plus") }
            }
        }
        .task { await load() }
        .refreshable { await load() }
        .sheet(isPresented: $newPurchase) { WSPurchaseEditor(existing: nil, products: products) { toaster.show("انحفظت الشحنة"); Task { await load() } } }
        .sheet(item: Binding(get: { editPurchase.map { WSJItem(j: $0) } }, set: { editPurchase = $0?.j })) { it in
            WSPurchaseEditor(existing: it.j, products: products) { toaster.show("انحفظت الشحنة"); Task { await load() } }
        }
        .sheet(isPresented: $adjusting) { WSAdjustSheet(products: products) { toaster.show("انعدّل المخزون"); Task { await load() } } }
    }

    private var stockSection: some View {
        Section {
            ForEach(products.filter { $0["active"].bool }, id: \.self) { p in
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(p["name"].string).font(.subheadline.weight(.semibold)).lineLimit(2)
                        Text("\(p["code"].string) · حد الطلب \(shortNumber(p["reorder_point"].double)) · التكلفة \(money(p["cost"]))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 1) {
                        Text(shortNumber(p["stock"].double)).font(.title3.bold()).monospacedDigit()
                            .foregroundStyle(p["stock"].double <= 0 ? Color.bad : (p["low"].bool ? Color.accent2 : Color.good))
                        Text(p["unit"].string).font(.caption2).foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 2)
            }
        } footer: {
            let value = products.filter { $0["active"].bool }.reduce(0.0) { $0 + max(0, $1["stock"].double) * $1["cost"].double }
            Text("قيمة المخزون بالتكلفة: \(money(value)) ر.ع. الكمية = الافتتاحي + الشحنات الواصلة − المباع + التعديلات.")
        }
    }

    private var purchasesSection: some View {
        Section {
            if purchases.isEmpty { EmptyNote(text: "ما فيه شحنات", icon: "shippingbox").listRowBackground(Color.clear) }
            ForEach(purchases, id: \.self) { b in
                Button { editPurchase = b } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(b["number"].string).font(.headline).environment(\.layoutDirection, .leftToRight)
                            Tag(text: wsPurchaseStateText(b["status"].string),
                                bg: (b["status"].string == "received" ? Color.good : Color.accent2).opacity(0.16),
                                fg: b["status"].string == "received" ? Color.good : Color.accent2)
                            Spacer()
                            Text(wsDay(b["purchase_date"].string)).font(.caption).foregroundStyle(.secondary)
                        }
                        Text(b["product"].string).font(.subheadline).lineLimit(1)
                        HStack {
                            Text("\(shortNumber(b["qty"].double)) · باقي \(shortNumber(b["remaining"].double))").font(.caption.weight(.semibold))
                            Spacer()
                            Text("الكلفة \(money(b["landed_cost"])) للحبة · \(money(b["total_cost"])) ر.ع").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                        }
                        if b["qty"].double > 0 {
                            ThinBar(value: b["sold"].double / b["qty"].double, color: .brand)
                        }
                    }
                    .padding(.vertical, 2)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .swipeActions {
                    if b["sold"].double <= 0 {
                        Button(role: .destructive) { Task { await deletePurchase(b["id"].int) } } label: { Label("حذف", systemImage: "trash") }
                    }
                }
            }
        } footer: { Text("الشحنة الواصلة تزيد المخزون، وتكلفتها مع الشحن تصير تكلفة الصنف.") }
    }

    private var adjustmentsSection: some View {
        Section {
            if adjustments.isEmpty { EmptyNote(text: "ما فيه تعديلات", icon: "plusminus").listRowBackground(Color.clear) }
            ForEach(adjustments, id: \.self) { a in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(a["product"].string).font(.subheadline.weight(.semibold)).lineLimit(1)
                        Text("\(a["reason"].string) · \(wsDay(a["adj_date"].string))").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    let d = a["qty_change"].double
                    Text((d > 0 ? "+" : "") + shortNumber(d)).font(.headline).monospacedDigit().foregroundStyle(d > 0 ? Color.good : Color.bad)
                        .environment(\.layoutDirection, .leftToRight)
                }
                .swipeActions {
                    Button(role: .destructive) { Task { await deleteAdjustment(a["id"].int) } } label: { Label("حذف", systemImage: "trash") }
                }
            }
        }
    }

    private func load() async {
        do {
            async let p = WSAPI.shared.get("products")
            async let b = WSAPI.shared.get("purchases")
            async let a = WSAPI.shared.get("adjustments")
            products = try await p["products"].array
            purchases = try await b["purchases"].array
            adjustments = try await a["adjustments"].array
        } catch { toaster.show(wsErr(error), ok: false) }
    }

    private func deletePurchase(_ id: Int) async {
        do { try await WSAPI.shared.post("purchase_delete", ["id": id]); toaster.show("انحذفت الشحنة"); await load() }
        catch { toaster.show(wsErr(error), ok: false) }
    }
    private func deleteAdjustment(_ id: Int) async {
        do { try await WSAPI.shared.post("adjust_delete", ["id": id]); toaster.show("انحذف التعديل"); await load() }
        catch { toaster.show(wsErr(error), ok: false) }
    }
}

struct WSJItem: Identifiable {
    let j: J
    var id: Int { j["id"].int }
}

/// A shipment bought: product, quantity, unit cost, shipping, supplier, status.
struct WSPurchaseEditor: View {
    let existing: J?
    let products: [J]
    let onDone: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var productId = 0
    @State private var date = Date.now
    @State private var qty = ""
    @State private var unitCost = ""
    @State private var shipping = ""
    @State private var supplier = ""
    @State private var ref = ""
    @State private var status = "received"
    @State private var busy = false
    @State private var err = ""

    private var total: Double { (wsNumber(qty) ?? 0) * (wsNumber(unitCost) ?? 0) + (wsNumber(shipping) ?? 0) }

    var body: some View {
        FormSheet(title: existing == nil ? "شحنة جديدة" : "عدّل \(existing?["number"].string ?? "")", busy: busy, err: err,
                  canSave: productId > 0 && (wsNumber(qty) ?? 0) > 0, onSave: { Task { await save() } }) {
            Section {
                Picker("الصنف", selection: $productId) {
                    Text("اختار…").tag(0)
                    ForEach(products, id: \.self) { p in Text(p["name"].string).tag(p["id"].int) }
                }
                DatePicker("التاريخ", selection: $date, displayedComponents: .date)
                Picker("الحالة", selection: $status) {
                    Text("مطلوبة").tag("pending"); Text("في الطريق").tag("transit"); Text("وصلت").tag("received")
                }
                .pickerStyle(.segmented)
            }
            Section {
                field("الكمية", $qty, "")
                field("سعر الحبة", $unitCost, "ر.ع")
                field("تكلفة الشحن (كاملة)", $shipping, "ر.ع")
                HStack {
                    Text("المجموع").font(.headline)
                    Spacer()
                    Text("\(money(total)) ر.ع").monospacedDigit().bold()
                }
                if (wsNumber(qty) ?? 0) > 0 {
                    HStack {
                        Text("الكلفة للحبة مع الشحن").foregroundStyle(.secondary)
                        Spacer()
                        Text(money(total / (wsNumber(qty) ?? 1))).monospacedDigit()
                    }
                }
            }
            Section {
                TextField("المورد", text: $supplier)
                TextField("رقم مرجع المورد (اختياري)", text: $ref)
            }
        }
        .onAppear {
            guard let e = existing else { return }
            productId = e["product_id"].int; date = wsDate(e["purchase_date"].string) ?? .now
            qty = shortNumber(e["qty"].double); unitCost = shortNumber(e["unit_cost"].double); shipping = shortNumber(e["shipping"].double)
            supplier = e["supplier"].string; ref = e["supplier_ref"].string; status = e["status"].string
        }
    }

    private func field(_ title: String, _ value: Binding<String>, _ unit: String) -> some View {
        HStack {
            Text(title).foregroundStyle(.secondary)
            TextField("0", text: value).keyboardType(.decimalPad).multilineTextAlignment(.trailing)
            if !unit.isEmpty { Text(unit).foregroundStyle(.secondary) }
        }
    }

    private func save() async {
        busy = true; err = ""
        var body: [String: Any] = ["product_id": productId, "purchase_date": ymd(date), "qty": wsNumber(qty) ?? 0, "unit_cost": wsNumber(unitCost) ?? 0,
                                   "shipping": wsNumber(shipping) ?? 0, "supplier": supplier.trimmingCharacters(in: .whitespaces),
                                   "supplier_ref": ref.trimmingCharacters(in: .whitespaces), "status": status]
        if let e = existing { body["id"] = e["id"].int; body["batch_month"] = e["batch_month"].string }
        do { try await WSAPI.shared.post("purchase_save", body); onDone(); dismiss() }
        catch { err = wsErr(error); busy = false }
    }
}

/// Stock correction: counted more or less than the system says, damaged, sample…
struct WSAdjustSheet: View {
    let products: [J]
    let onDone: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var productId = 0
    @State private var add = false
    @State private var qty = ""
    @State private var reason = ""
    @State private var busy = false
    @State private var err = ""

    var body: some View {
        FormSheet(title: "تعديل المخزون", busy: busy, err: err,
                  canSave: productId > 0 && (wsNumber(qty) ?? 0) > 0 && !reason.trimmingCharacters(in: .whitespaces).isEmpty, onSave: { Task { await save() } }) {
            Section {
                Picker("الصنف", selection: $productId) {
                    Text("اختار…").tag(0)
                    ForEach(products.filter { $0["active"].bool }, id: \.self) { p in Text(p["name"].string).tag(p["id"].int) }
                }
                if let p = products.first(where: { $0["id"].int == productId }) {
                    HStack { Text("في النظام الحين").foregroundStyle(.secondary); Spacer(); Text("\(shortNumber(p["stock"].double)) \(p["unit"].string)").monospacedDigit() }
                }
                Picker("", selection: $add) {
                    Text("نقص").tag(false)
                    Text("زيادة").tag(true)
                }
                .pickerStyle(.segmented)
                TextField("الكمية", text: $qty).keyboardType(.decimalPad)
                TextField("السبب (تالف، جرد، عينة…)", text: $reason)
            }
        }
    }

    private func save() async {
        guard let q = wsNumber(qty), q > 0 else { return }
        busy = true; err = ""
        do {
            try await WSAPI.shared.post("adjust_add", ["product_id": productId, "qty_change": add ? q : -q, "reason": reason.trimmingCharacters(in: .whitespaces)])
            onDone(); dismiss()
        } catch { err = wsErr(error); busy = false }
    }
}

/// Products with their wholesale price, cost and reorder point.
struct WSProductsView: View {
    @Environment(Toaster.self) private var toaster
    @State private var all: [J] = []
    @State private var edit: J?
    @State private var adding = false

    var body: some View {
        List {
            ForEach(all, id: \.self) { p in
                Button { edit = p } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(p["name"].string).font(.body.weight(.semibold)).lineLimit(2)
                                if !p["active"].bool { Tag(text: "موقف", bg: Color.gray.opacity(0.2), fg: .gray) }
                            }
                            Text("\(p["code"].string) · \(p["unit"].string) · التكلفة \(money(p["cost"]))").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(money(p["price"])).font(.headline).monospacedDigit().foregroundStyle(Color.ink)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("الأصناف")
        .toolbar { ToolbarItem(placement: .topBarTrailing) { Button { adding = true } label: { Image(systemName: "plus") } } }
        .task { await load() }
        .refreshable { await load() }
        .sheet(isPresented: $adding) { WSProductEditor(existing: nil) { toaster.show("انحفظ الصنف"); Task { await load() } } }
        .sheet(item: Binding(get: { edit.map { WSJItem(j: $0) } }, set: { edit = $0?.j })) { it in
            WSProductEditor(existing: it.j) { toaster.show("انحفظ الصنف"); Task { await load() } }
        }
    }

    private func load() async {
        do { all = try await WSAPI.shared.get("products")["products"].array }
        catch { toaster.show(wsErr(error), ok: false) }
    }
}

struct WSProductEditor: View {
    let existing: J?
    let onDone: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var code = ""
    @State private var name = ""
    @State private var unit = ""
    @State private var price = ""
    @State private var cost = ""
    @State private var start = ""
    @State private var reorder = ""
    @State private var active = true
    @State private var busy = false
    @State private var err = ""

    var body: some View {
        FormSheet(title: existing == nil ? "صنف جديد" : "عدّل الصنف", busy: busy, err: err, canSave: !name.trimmingCharacters(in: .whitespaces).isEmpty, onSave: { Task { await save() } }) {
            Section {
                TextField("اسم الصنف (يطلع في الفاتورة)", text: $name)
                TextField("الكود (مثل AC-001)", text: $code).textInputAutocapitalization(.characters).environment(\.layoutDirection, .leftToRight)
                TextField("الوحدة (مثل 5L Tub)", text: $unit)
            }
            Section {
                field("سعر الجملة", $price, "ر.ع")
                field("التكلفة", $cost, "ر.ع")
            } footer: { Text("التكلفة تتحدث لحالها لما تسجل شحنة واصلة.") }
            Section {
                field("المخزون الافتتاحي", $start, unit)
                field("حد إعادة الطلب", $reorder, unit)
                if existing != nil { Toggle("صنف شغّال", isOn: $active) }
            } footer: { Text("لما توصل الكمية لحد إعادة الطلب يطلع لك تنبيه.") }
        }
        .onAppear {
            guard let e = existing else { return }
            code = e["code"].string; name = e["name"].string; unit = e["unit"].string
            price = shortNumber(e["price"].double); cost = shortNumber(e["cost"].double)
            start = shortNumber(e["start_stock"].double); reorder = shortNumber(e["reorder_point"].double); active = e["active"].bool
        }
    }

    private func field(_ title: String, _ value: Binding<String>, _ unit: String) -> some View {
        HStack {
            Text(title).foregroundStyle(.secondary)
            TextField("0", text: value).keyboardType(.decimalPad).multilineTextAlignment(.trailing)
            if !unit.isEmpty { Text(unit).foregroundStyle(.secondary).lineLimit(1) }
        }
    }

    private func save() async {
        busy = true; err = ""
        var body: [String: Any] = ["code": code.trimmingCharacters(in: .whitespaces), "name": name.trimmingCharacters(in: .whitespaces), "unit": unit.trimmingCharacters(in: .whitespaces),
                                   "price": wsNumber(price) ?? 0, "cost": wsNumber(cost) ?? 0, "start_stock": wsNumber(start) ?? 0,
                                   "reorder_point": wsNumber(reorder) ?? 0, "active": active]
        if let e = existing { body["id"] = e["id"].int }
        do { try await WSAPI.shared.post("product_save", body); onDone(); dismiss() }
        catch { err = wsErr(error); busy = false }
    }
}

/// Company details printed on invoices, bank details, and numbering.
struct WSSettingsView: View {
    var isAdmin = true
    @Environment(Toaster.self) private var toaster
    @State private var s: [String: String] = [:]
    @State private var loaded = false
    @State private var busy = false

    private let groups: [(String, [(String, String)])] = [
        ("الشركة (تطلع فوق في الفاتورة)", [("brand", "اسم العلامة"), ("company", "اسم الشركة"), ("address", "العنوان"), ("cr_no", "السجل التجاري"), ("phone", "الهاتف"), ("website", "الموقع")]),
        ("الدفع (يطلع تحت في الفاتورة)", [("bank_name", "اسم البنك"), ("bank_account", "رقم الحساب"), ("transfer_mobile", "رقم التحويل بالجوال")]),
        ("الترقيم", [("prefix", "بادئة الرقم"), ("next_no", "رقم الفاتورة الجاية"), ("due_days", "أيام الاستحقاق (معلومة)")]),
        ("آخر الفاتورة", [("footer", "جملة الشكر")]),
    ]

    var body: some View {
        Form {
            if !loaded {
                Section { HStack { Spacer(); ProgressView(); Spacer() } }
            } else {
                ForEach(groups.indices, id: \.self) { gi in
                    let g = groups[gi]
                    Section(g.0) {
                        ForEach(g.1.indices, id: \.self) { fi in
                            let f = g.1[fi]
                            VStack(alignment: .leading, spacing: 2) {
                                Text(f.1).font(.caption).foregroundStyle(.secondary)
                                TextField(f.1, text: Binding(get: { s[f.0] ?? "" }, set: { s[f.0] = $0 }))
                                    .keyboardType(["next_no", "due_days"].contains(f.0) ? .numberPad : .default)
                                    .disabled(!isAdmin)
                            }
                        }
                    }
                }
                if isAdmin {
                    Section {
                        Button { Task { await save() } } label: {
                            HStack { Spacer(); if busy { ProgressView() } else { Text("احفظ").bold() }; Spacer() }
                        }
                        .disabled(busy)
                    } footer: { Text("رقم الفاتورة الجاية لازم يكون أكبر من آخر رقم مستخدم.") }
                } else {
                    Section { Text("صاحب المحل بس يقدر يغير الإعدادات.").foregroundStyle(.secondary) }
                }
            }
        }
        .navigationTitle("إعدادات الجملة")
        .task { await load() }
    }

    private func load() async {
        do {
            let r = try await WSAPI.shared.get("settings")
            var m: [String: String] = [:]
            for (k, v) in r.dict { m[k] = v.string }
            s = m; loaded = true
        } catch { toaster.show(wsErr(error), ok: false) }
    }

    private func save() async {
        busy = true
        defer { busy = false }
        do {
            _ = try await WSAPI.shared.post("settings_save", s)
            toaster.show("انحفظت الإعدادات")
            await load()
        } catch { toaster.show(wsErr(error), ok: false) }
    }
}


/// Admin: wholesale accounts. An employee signs in with these and sees only wholesale, never the shops.
struct WSUsersView: View {
    @Environment(Toaster.self) private var toaster
    @State private var users: [J] = []
    @State private var me = 0
    @State private var edit: J?
    @State private var adding = false

    var body: some View {
        List {
            Section {
                ForEach(users, id: \.self) { u in
                    Button { edit = u } label: {
                        HStack {
                            Image(systemName: u["role"].string == "admin" ? "crown.fill" : "person.fill")
                                .foregroundStyle(u["role"].string == "admin" ? Color.accent2 : Color.ink)
                                .frame(width: 28)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(u["username"].string).font(.body.weight(.semibold)).environment(\.layoutDirection, .leftToRight)
                                Text(u["role"].string == "admin" ? "صاحب المحل (كل شي)" : "موظف الجملة").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if u["id"].int == me { Tag(text: "أنت") }
                            if !u["active"].bool { Tag(text: "موقف", bg: Color.gray.opacity(0.2), fg: .gray) }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            } footer: {
                Text("الموظف يفتح تطبيق أساي دوز، ويختار «الجملة» فوق في صفحة الدخول، ويدخل باسمه وكلمة سره. أو من الموقع order.acaiee.com/wholesale. ما يقدر يشوف مبيعات المحلات ولا يغير الإعدادات.")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("حسابات الموظفين")
        .toolbar { ToolbarItem(placement: .topBarTrailing) { Button { adding = true } label: { Image(systemName: "person.badge.plus") } } }
        .task { await load() }
        .refreshable { await load() }
        .sheet(isPresented: $adding) { WSUserEditor(existing: nil, isMe: false) { toaster.show("انضاف الحساب"); Task { await load() } } }
        .sheet(item: Binding(get: { edit.map { WSJItem(j: $0) } }, set: { edit = $0?.j })) { it in
            WSUserEditor(existing: it.j, isMe: it.j["id"].int == me) { toaster.show("انحفظ"); Task { await load() } }
        }
    }

    private func load() async {
        do {
            let r = try await WSAPI.shared.get("users")
            users = r["users"].array; me = r["me"].int
        } catch { toaster.show(wsErr(error), ok: false) }
    }
}

struct WSUserEditor: View {
    let existing: J?
    let isMe: Bool
    let onDone: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var username = ""
    @State private var password = ""
    @State private var admin = false
    @State private var active = true
    @State private var busy = false
    @State private var err = ""
    @State private var askDelete = false

    private var canSave: Bool {
        let u = username.trimmingCharacters(in: .whitespaces)
        return u.count >= 3 && (existing != nil || password.count >= 6)
    }

    var body: some View {
        FormSheet(title: existing == nil ? "حساب موظف جديد" : "عدّل الحساب", busy: busy, err: err, canSave: canSave, onSave: { Task { await save() } }) {
            Section {
                TextField("اسم المستخدم (إنجليزي)", text: $username)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .environment(\.layoutDirection, .leftToRight).multilineTextAlignment(.leading)
                SecureField(existing == nil ? "كلمة السر (٦ حروف أو أكثر)" : "كلمة سر جديدة (اتركها فاضية إذا ما تبي تغيرها)", text: $password)
            } footer: { Text("أعطِ الموظف اسم المستخدم وكلمة السر. تغيير كلمة السر يطلّعه من كل الأجهزة.") }
            if !isMe {
                Section {
                    Toggle("صلاحيات صاحب المحل (الإعدادات والحسابات)", isOn: $admin)
                    if existing != nil { Toggle("الحساب شغّال", isOn: $active) }
                    if existing != nil { Button("احذف الحساب", role: .destructive) { askDelete = true } }
                }
            }
        }
        .onAppear {
            guard let e = existing else { return }
            username = e["username"].string; admin = e["role"].string == "admin"; active = e["active"].bool
        }
        .confirmationDialog("تحذف الحساب؟", isPresented: $askDelete, titleVisibility: .visible) {
            Button("احذف", role: .destructive) { Task { await delete() } }
            Button("رجوع", role: .cancel) {}
        }
    }

    private func save() async {
        busy = true; err = ""
        var body: [String: Any] = ["username": username.trimmingCharacters(in: .whitespaces), "role": (admin || isMe) ? "admin" : "staff", "active": isMe ? true : active]
        if !password.isEmpty { body["password"] = password }
        if let e = existing { body["id"] = e["id"].int }
        do { try await WSAPI.shared.post("user_save", body); onDone(); dismiss() }
        catch { err = wsErr(error); busy = false }
    }

    private func delete() async {
        guard let e = existing else { return }
        do { try await WSAPI.shared.post("user_delete", ["id": e["id"].int]); onDone(); dismiss() }
        catch { err = wsErr(error) }
    }
}
