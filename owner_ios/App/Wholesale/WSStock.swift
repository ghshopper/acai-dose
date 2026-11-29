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
                WSSegment(options: [(0, L("المخزون")), (1, L("الشحنات")), (2, L("التعديلات"))], selection: $tab)
                    .listRowBackground(Color.clear).listRowSeparator(.hidden).listRowInsets(EdgeInsets())
            }
            if tab == 0 { stockSection.wsRows() }
            if tab == 1 { purchasesSection.wsRows() }
            if tab == 2 { adjustmentsSection.wsRows() }
        }
        .listStyle(.insetGrouped)
        .wsListStyle()
        .navigationTitle(L("المخزون والشحنات"))
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                NavigationLink { WSSuppliersView() } label: { Label(L("الموردين"), systemImage: "banknote") }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button { newPurchase = true } label: { Label(L("شحنة جديدة"), systemImage: "shippingbox") }
                    Button { adjusting = true } label: { Label(L("تعديل المخزون"), systemImage: "plusminus") }
                } label: { Image(systemName: "plus.circle.fill").font(.title3) }
            }
        }
        .task { await load() }
        .refreshable { await load() }
        .sheet(isPresented: $newPurchase) { WSPurchaseEditor(existing: nil, products: products, suppliers: suppliers) { toaster.show(L("انحفظت الشحنة")); Task { await load() } } }
        .sheet(item: Binding(get: { editPurchase.map { WSJItem(j: $0) } }, set: { editPurchase = $0?.j })) { it in
            WSPurchaseEditor(existing: it.j, products: products, suppliers: suppliers) { toaster.show(L("انحفظت الشحنة")); Task { await load() } }
        }
        .sheet(isPresented: $adjusting) { WSAdjustSheet(products: products) { toaster.show(L("انعدّل المخزون")); Task { await load() } } }
    }

    private var suppliers: [String] {
        var seen = Set<String>()
        return purchases.map { $0["supplier"].string.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    private var stockSection: some View {
        Section {
            ForEach(products.filter { $0["active"].bool }, id: \.self) { p in
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(p["name"].string).font(.subheadline.weight(.semibold)).lineLimit(2)
                        Text(L("حد الطلب \(shortNumber(p["reorder_point"].double)) · التكلفة \(money(p["cost"]))"))
                            .font(.caption).foregroundStyle(Color.wsSub).monospacedDigit()
                        let top = max(p["reorder_point"].double * 3, p["stock"].double, 1)
                        ThinBar(value: max(0, p["stock"].double) / top, color: wsStockColor(p), track: Color.wsField, height: 5)
                    }
                    Spacer(minLength: 14)
                    VStack(alignment: .trailing, spacing: 1) {
                        Text(shortNumber(p["stock"].double)).font(.system(.title3, design: .rounded).weight(.bold)).monospacedDigit()
                            .foregroundStyle(wsStockColor(p))
                        Text(p["unit"].string).font(.caption2).foregroundStyle(Color.wsSub)
                    }
                }
                .padding(.vertical, 4)
            }
        } footer: {
            let value = products.filter { $0["active"].bool }.reduce(0.0) { $0 + max(0, $1["stock"].double) * $1["cost"].double }
            Text(L("قيمة المخزون بالتكلفة: \(money(value)) ر.ع. الكمية = الافتتاحي + الشحنات الواصلة − المباع + التعديلات."))
        }
    }

    private var purchasesSection: some View {
        Section {
            if purchases.isEmpty { EmptyNote(text: L("ما فيه شحنات"), icon: "shippingbox").listRowBackground(Color.clear).listRowSeparator(.hidden) }
            ForEach(purchases, id: \.self) { b in
                Button { editPurchase = b } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(b["number"].string).font(.headline).environment(\.layoutDirection, .leftToRight)
                            Tag(text: wsPurchaseStateText(b["status"].string),
                                bg: (b["status"].string == "received" ? Color.wsGood : Color.wsWarn).opacity(0.16),
                                fg: b["status"].string == "received" ? Color.wsGood : Color.wsWarn)
                            Spacer()
                            Text(wsDay(b["purchase_date"].string)).font(.caption).foregroundStyle(Color.wsSub)
                        }
                        Text(b["product"].string).font(.subheadline).lineLimit(1)
                        HStack {
                            Text(L("\(shortNumber(b["qty"].double)) · باقي \(shortNumber(b["remaining"].double))")).font(.caption.weight(.semibold))
                            Spacer()
                            Text(L("الكلفة \(money(b["landed_cost"])) للحبة · \(money(b["total_cost"])) ر.ع")).font(.caption).foregroundStyle(Color.wsSub).monospacedDigit()
                        }
                        if b["qty"].double > 0 {
                            ThinBar(value: b["sold"].double / b["qty"].double, color: .wsPri, track: Color.wsField)
                        }
                    }
                    .padding(.vertical, 2)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .swipeActions {
                    if b["sold"].double <= 0 {
                        Button(role: .destructive) { Task { await deletePurchase(b["id"].int) } } label: { Label(L("حذف"), systemImage: "trash") }
                    }
                }
            }
        } footer: { Text(L("الشحنة الواصلة تزيد المخزون، وتكلفتها مع الشحن تصير تكلفة الصنف.")) }
    }

    private var adjustmentsSection: some View {
        Section {
            if adjustments.isEmpty { EmptyNote(text: L("ما فيه تعديلات"), icon: "plusminus").listRowBackground(Color.clear).listRowSeparator(.hidden) }
            ForEach(adjustments, id: \.self) { a in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(a["product"].string).font(.subheadline.weight(.semibold)).lineLimit(1)
                        Text("\(a["reason"].string) · \(wsDay(a["adj_date"].string))").font(.caption).foregroundStyle(Color.wsSub)
                    }
                    Spacer()
                    let d = a["qty_change"].double
                    Text((d > 0 ? "+" : "") + shortNumber(d)).font(.headline).monospacedDigit().foregroundStyle(d > 0 ? Color.wsGood : Color.wsBad)
                        .environment(\.layoutDirection, .leftToRight)
                }
                .swipeActions {
                    Button(role: .destructive) { Task { await deleteAdjustment(a["id"].int) } } label: { Label(L("حذف"), systemImage: "trash") }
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
        do { try await WSAPI.shared.post("purchase_delete", ["id": id]); toaster.show(L("انحذفت الشحنة")); await load() }
        catch { toaster.show(wsErr(error), ok: false) }
    }
    private func deleteAdjustment(_ id: Int) async {
        do { try await WSAPI.shared.post("adjust_delete", ["id": id]); toaster.show(L("انحذف التعديل")); await load() }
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
    var suppliers: [String] = []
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

    private var q: Double { wsNumber(qty) ?? 0 }
    private var total: Double { q * (wsNumber(unitCost) ?? 0) + (wsNumber(shipping) ?? 0) }
    private var landed: Double { q > 0 ? total / q : 0 }
    private var product: J? { products.first { $0["id"].int == productId } }
    private let steps = [("pending", L("مطلوبة")), ("transit", L("في الطريق")), ("received", L("وصلت"))]

    var body: some View {
        WSSheetScaffold(title: existing == nil ? L("شحنة جديدة") : L("عدّل الشحنة"), sub: existing?["number"].string ?? "", onCancel: { dismiss() }) { VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 14) {
                    WSCaption(L("الصنف"))
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                        ForEach(products.filter { $0["active"].bool || $0["id"].int == productId }, id: \.self) { p in
                            let on = p["id"].int == productId
                            Button { Haptics.tap(); productId = p["id"].int } label: {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(p["name"].string).font(.subheadline.weight(.semibold)).lineLimit(2).multilineTextAlignment(.leading)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                    HStack(spacing: 4) {
                                        Text(L("عندك")).foregroundStyle(Color.wsSub)
                                        Text(shortNumber(p["stock"].double)).monospacedDigit().fontWeight(.semibold).foregroundStyle(wsStockColor(p))
                                    }
                                    .font(.caption)
                                }
                                .padding(12)
                                .frame(maxWidth: .infinity, minHeight: 74, alignment: .topLeading)
                                .background(on ? Color.wsPriSoft : Color.wsCard, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(on ? Color.wsPri : .clear, lineWidth: 1.5))
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    statusCard

                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                        WSNumberTile(title: L("الكمية"), value: $qty, unit: product?["unit"].string ?? L("حبة"))
                        WSNumberTile(title: L("سعر الحبة"), value: $unitCost, unit: L("ر.ع"))
                    }
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L("تكلفة الشحن (كاملة)")).font(.caption).foregroundStyle(Color.wsSub)
                            Text(L("جمارك، نقل، تخليص")).font(.caption2).foregroundStyle(Color.wsSub)
                        }
                        Spacer()
                        TextField("0", text: $shipping).keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                            .font(.system(size: 22, weight: .bold, design: .rounded)).monospacedDigit()
                    }
                    .wsCard(14, radius: 20)

                    heroCard

                    VStack(alignment: .leading, spacing: 10) {
                        Text(L("المورد")).font(.footnote).foregroundStyle(Color.wsSub)
                        TextField(L("اسم المورد"), text: $supplier).wsWell()
                        let others = suppliers.filter { $0 != supplier }.prefix(4)
                        if !others.isEmpty {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 6) {
                                    Text(L("قبل:")).font(.caption).foregroundStyle(Color.wsSub)
                                    ForEach(Array(others), id: \.self) { name in WSChip(text: name) { supplier = name } }
                                }
                            }
                        }
                        Rectangle().fill(Color.wsLine).frame(height: 1)
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(L("التاريخ")).font(.caption2).foregroundStyle(Color.wsSub)
                                DatePicker("", selection: $date, displayedComponents: .date).labelsHidden()
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(L("مرجع المورد")).font(.caption2).foregroundStyle(Color.wsSub)
                                TextField(L("اختياري"), text: $ref).padding(.horizontal, 10).frame(height: 34)
                                    .background(Color.wsField, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .wsCard()

                    if !err.isEmpty { Text(err).font(.subheadline.weight(.semibold)).foregroundStyle(Color.wsBad) }
                }
                .padding(.horizontal, 16).padding(.top, 6).padding(.bottom, 24)
            }
            .scrollDismissesKeyboard(.interactively)
            WSBottomBar {
                WSMainButton(title: q > 0 ? L("احفظ الشحنة · \(shortNumber(q)) \(product?["unit"].string ?? "حبة")") : L("احفظ الشحنة"),
                             busy: busy, enabled: productId > 0 && q > 0) { Task { await save() } }
            }
        } }
        .background(Color.wsBG.ignoresSafeArea())
        .foregroundStyle(Color.wsText)
        .tint(.wsPri)
        .presentationDragIndicator(.visible)
        .onAppear {
            guard let e = existing else {
                if productId == 0, let first = products.first(where: { $0["active"].bool }) { productId = first["id"].int }
                if supplier.isEmpty, let last = suppliers.first { supplier = last }
                return
            }
            productId = e["product_id"].int; date = wsDate(e["purchase_date"].string) ?? .now
            qty = shortNumber(e["qty"].double); unitCost = shortNumber(e["unit_cost"].double); shipping = shortNumber(e["shipping"].double)
            supplier = e["supplier"].string; ref = e["supplier_ref"].string; status = e["status"].string
        }
    }

    private var statusCard: some View {
        let idx = steps.firstIndex { $0.0 == status } ?? 2
        return VStack(spacing: 10) {
            HStack(spacing: 0) {
                ForEach(steps.indices, id: \.self) { i in
                    if i > 0 {
                        Capsule().fill(i <= idx ? Color.wsPri : Color.wsField).frame(height: 3).padding(.bottom, 22)
                    }
                    Button { Haptics.tap(); withAnimation(.snappy(duration: 0.2)) { status = steps[i].0 } } label: {
                        VStack(spacing: 6) {
                            ZStack {
                                Circle().fill(i == idx ? (i == 2 ? Color.wsAcc : Color.wsPri) : (i < idx ? Color.wsPri : Color.wsField))
                                let icon = i == idx ? (i == 2 ? "shippingbox.fill" : (i == 1 ? "truck.box.fill" : "doc.text.fill")) : (i < idx ? "checkmark" : "")
                                if !icon.isEmpty {
                                    Image(systemName: icon).font(.caption.weight(.bold))
                                        .foregroundStyle(i == idx && i == 2 ? Color.wsOnAcc : Color.wsPriText)
                                }
                            }
                            .frame(width: i == idx ? 34 : 30, height: i == idx ? 34 : 30)
                            Text(steps[i].1).font(.caption.weight(i == idx ? .semibold : .regular)).foregroundStyle(i == idx ? Color.wsText : Color.wsSub)
                        }
                        .frame(width: 70)
                    }
                    .buttonStyle(.plain)
                }
            }
            Text(status == "received" ? L("تنضاف للمخزون، وتكلفتها تصير تكلفة الصنف") : L("ما تنضاف للمخزون إلا لما تختار «وصلت»"))
                .font(.caption).foregroundStyle(Color.wsSub).multilineTextAlignment(.center)
        }
        .wsCard(16)
    }

    private var heroCard: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(L("الكلفة الحقيقية للحبة مع الشحن")).font(.subheadline).opacity(0.8)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(money(landed)).font(.system(size: 34, weight: .bold, design: .rounded)).monospacedDigit()
                Text(L("ر.ع")).font(.subheadline).opacity(0.8)
            }
            HStack(spacing: 10) {
                heroChip(L("مجموع الشحنة"), money(total))
                if let p = product, status == "received", q > 0 {
                    heroChip(L("تكلفة الصنف"), "\(money(p["cost"])) ← \(money(landed))")
                } else {
                    heroChip(L("الشحن للحبة"), q > 0 ? money((wsNumber(shipping) ?? 0) / q) : "—")
                }
            }
            .padding(.top, 8)
        }
        .foregroundStyle(Color.wsHeroText)
        .padding(18).frame(maxWidth: .infinity, alignment: .leading)
        .background(
            ZStack(alignment: .topLeading) {
                Color.wsHero
                Circle().fill(Color.wsHero2).frame(width: 160, height: 160).offset(x: -50, y: -60)
            }
            .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        )
    }

    private func heroChip(_ t: String, _ v: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(t).font(.caption2).opacity(0.75)
            Text(v).font(.subheadline.weight(.bold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 11).padding(.vertical, 9)
        .background(Color.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func save() async {
        busy = true; err = ""
        var body: [String: Any] = ["product_id": productId, "purchase_date": ymd(date), "qty": q, "unit_cost": wsNumber(unitCost) ?? 0,
                                   "shipping": wsNumber(shipping) ?? 0, "supplier": supplier.trimmingCharacters(in: .whitespaces),
                                   "supplier_ref": ref.trimmingCharacters(in: .whitespaces), "status": status]
        if let e = existing { body["id"] = e["id"].int; body["batch_month"] = e["batch_month"].string }
        do { try await WSAPI.shared.post("purchase_save", body); Haptics.notify(.success); onDone(); dismiss() }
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
        WSFormSheet(title: L("تعديل المخزون"), busy: busy, err: err,
                  canSave: productId > 0 && (wsNumber(qty) ?? 0) > 0 && !reason.trimmingCharacters(in: .whitespaces).isEmpty, onSave: { Task { await save() } }) {
            Section {
                Picker(L("الصنف"), selection: $productId) {
                    Text(L("اختار…")).tag(0)
                    ForEach(products.filter { $0["active"].bool }, id: \.self) { p in Text(p["name"].string).tag(p["id"].int) }
                }
                if let p = products.first(where: { $0["id"].int == productId }) {
                    HStack { Text(L("في النظام الحين")).foregroundStyle(.secondary); Spacer(); Text("\(shortNumber(p["stock"].double)) \(p["unit"].string)").monospacedDigit() }
                }
                WSSegment(options: [(false, L("نقص −")), (true, L("زيادة +"))], selection: $add)
                TextField(L("الكمية"), text: $qty).keyboardType(.decimalPad)
                TextField(L("السبب (تالف، جرد، عينة…)"), text: $reason)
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
                                if !p["active"].bool { Tag(text: L("موقف"), bg: Color.gray.opacity(0.2), fg: .gray) }
                            }
                            Text(L("\(p["code"].string) · \(p["unit"].string) · التكلفة \(money(p["cost"]))")).font(.caption).foregroundStyle(Color.wsSub)
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 1) {
                            Text(money(p["price"])).font(.subheadline.weight(.bold)).monospacedDigit().foregroundStyle(Color.wsPri)
                            let margin = p["price"].double - p["cost"].double
                            if p["cost"].double > 0 { Text(L("ربح \(money(margin))")).font(.caption2).monospacedDigit().foregroundStyle(margin >= 0 ? Color.wsGood : Color.wsBad) }
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .wsRows()
        }
        .listStyle(.insetGrouped)
        .wsListStyle()
        .navigationTitle(L("الأصناف"))
        .toolbar { ToolbarItem(placement: .topBarTrailing) { Button { adding = true } label: { Image(systemName: "plus.circle.fill").font(.title3) } } }
        .task { await load() }
        .refreshable { await load() }
        .sheet(isPresented: $adding) { WSProductEditor(existing: nil) { toaster.show(L("انحفظ الصنف")); Task { await load() } } }
        .sheet(item: Binding(get: { edit.map { WSJItem(j: $0) } }, set: { edit = $0?.j })) { it in
            WSProductEditor(existing: it.j) { toaster.show(L("انحفظ الصنف")); Task { await load() } }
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
        WSFormSheet(title: existing == nil ? L("صنف جديد") : L("عدّل الصنف"), busy: busy, err: err, canSave: !name.trimmingCharacters(in: .whitespaces).isEmpty, onSave: { Task { await save() } }) {
            Section {
                TextField(L("اسم الصنف (يطلع في الفاتورة)"), text: $name)
                TextField(L("الكود (مثل AC-001)"), text: $code).textInputAutocapitalization(.characters).environment(\.layoutDirection, .leftToRight)
                TextField(L("الوحدة (مثل 5L Tub)"), text: $unit)
            }
            Section {
                field(L("سعر الجملة"), $price, L("ر.ع"))
                field(L("التكلفة"), $cost, L("ر.ع"))
            } footer: { Text(L("التكلفة تتحدث لحالها لما تسجل شحنة واصلة.")) }
            Section {
                field(L("المخزون الافتتاحي"), $start, unit)
                field(L("حد إعادة الطلب"), $reorder, unit)
                if existing != nil { Toggle(L("صنف شغّال"), isOn: $active) }
            } footer: { Text(L("لما توصل الكمية لحد إعادة الطلب يطلع لك تنبيه.")) }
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
        (L("الشركة (تطلع فوق في الفاتورة)"), [("brand", L("اسم العلامة")), ("company", L("اسم الشركة")), ("address", L("العنوان")), ("cr_no", L("السجل التجاري")), ("phone", L("الهاتف")), ("website", L("الموقع"))]),
        (L("الدفع (يطلع تحت في الفاتورة)"), [("bank_name", L("اسم البنك")), ("bank_account", L("رقم الحساب")), ("transfer_mobile", L("رقم التحويل بالجوال"))]),
        (L("الترقيم"), [("prefix", L("بادئة الرقم")), ("next_no", L("رقم الفاتورة الجاية")), ("due_days", L("أيام الاستحقاق (معلومة)"))]),
        (L("آخر الفاتورة"), [("footer", L("جملة الشكر"))]),
    ]

    var body: some View {
        Form {
            if !loaded {
                Section { HStack { Spacer(); ProgressView(); Spacer() } }
            } else {
                Section { WSLanguagePicker().listRowBackground(Color.clear).listRowInsets(EdgeInsets()) } header: { Text(L("اللغة") + " · Language") }
                ForEach(groups.indices, id: \.self) { gi in
                    let g = groups[gi]
                    Section(g.0) {
                        ForEach(g.1.indices, id: \.self) { fi in
                            let f = g.1[fi]
                            VStack(alignment: .leading, spacing: 2) {
                                Text(f.1).font(.caption).foregroundStyle(Color.wsSub)
                                TextField(f.1, text: Binding(get: { s[f.0] ?? "" }, set: { s[f.0] = $0 }))
                                    .keyboardType(["next_no", "due_days"].contains(f.0) ? .numberPad : .default)
                                    .disabled(!isAdmin)
                            }
                        }
                    }
                    .wsRows()
                }
                if isAdmin {
                    Section {
                        WSMainButton(title: L("احفظ"), busy: busy) { Task { await save() } }
                            .listRowBackground(Color.clear).listRowSeparator(.hidden).listRowInsets(EdgeInsets())
                    } footer: { Text(L("رقم الفاتورة الجاية لازم يكون أكبر من آخر رقم مستخدم.")) }
                } else {
                    Section { Text(L("صاحب المحل بس يقدر يغير الإعدادات.")).foregroundStyle(Color.wsSub) }.wsRows()
                }
            }
        }
        .wsListStyle()
        .wsKeyboardDone()
        .navigationTitle(L("إعدادات الجملة"))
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
            toaster.show(L("انحفظت الإعدادات"))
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
                                .foregroundStyle(u["role"].string == "admin" ? Color.wsAcc : Color.wsPri)
                                .frame(width: 38, height: 38).background(Color.wsPriSoft, in: Circle())
                            VStack(alignment: .leading, spacing: 2) {
                                Text(u["username"].string).font(.body.weight(.semibold)).environment(\.layoutDirection, .leftToRight)
                                Text(u["role"].string == "admin" ? L("صاحب المحل (كل شي)") : L("موظف الجملة")).font(.caption).foregroundStyle(Color.wsSub)
                            }
                            Spacer()
                            if u["id"].int == me { Tag(text: L("أنت")) }
                            if !u["active"].bool { Tag(text: L("موقف"), bg: Color.gray.opacity(0.2), fg: .gray) }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            } footer: {
                Text(L("الموظف يفتح تطبيق أساي دوز، ويختار «الجملة» فوق في صفحة الدخول، ويدخل باسمه وكلمة سره. أو من الموقع order.acaiee.com/wholesale. ما يقدر يشوف مبيعات المحلات ولا يغير الإعدادات."))
            }
            .wsRows()
        }
        .listStyle(.insetGrouped)
        .wsListStyle()
        .navigationTitle(L("حسابات الموظفين"))
        .toolbar { ToolbarItem(placement: .topBarTrailing) { Button { adding = true } label: { Image(systemName: "person.badge.plus") } } }
        .task { await load() }
        .refreshable { await load() }
        .sheet(isPresented: $adding) { WSUserEditor(existing: nil, isMe: false) { toaster.show(L("انضاف الحساب")); Task { await load() } } }
        .sheet(item: Binding(get: { edit.map { WSJItem(j: $0) } }, set: { edit = $0?.j })) { it in
            WSUserEditor(existing: it.j, isMe: it.j["id"].int == me) { toaster.show(L("انحفظ")); Task { await load() } }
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
        WSFormSheet(title: existing == nil ? L("حساب موظف جديد") : L("عدّل الحساب"), busy: busy, err: err, canSave: canSave, onSave: { Task { await save() } }) {
            Section {
                TextField(L("اسم المستخدم (إنجليزي)"), text: $username)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .environment(\.layoutDirection, .leftToRight).multilineTextAlignment(.leading)
                SecureField(existing == nil ? L("كلمة السر (٦ حروف أو أكثر)") : L("كلمة سر جديدة (اتركها فاضية إذا ما تبي تغيرها)"), text: $password)
            } footer: { Text(L("أعطِ الموظف اسم المستخدم وكلمة السر. تغيير كلمة السر يطلّعه من كل الأجهزة.")) }
            if !isMe {
                Section {
                    Toggle(L("صلاحيات صاحب المحل (الإعدادات والحسابات)"), isOn: $admin)
                    if existing != nil { Toggle(L("الحساب شغّال"), isOn: $active) }
                    if existing != nil { Button(L("احذف الحساب"), role: .destructive) { askDelete = true } }
                }
            }
        }
        .onAppear {
            guard let e = existing else { return }
            username = e["username"].string; admin = e["role"].string == "admin"; active = e["active"].bool
        }
        .confirmationDialog(L("تحذف الحساب؟"), isPresented: $askDelete, titleVisibility: .visible) {
            Button(L("احذف"), role: .destructive) { Task { await delete() } }
            Button(L("رجوع"), role: .cancel) {}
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
