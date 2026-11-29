import SwiftUI

/// A line being typed in the invoice editor.
struct WSLine: Identifiable {
    let id = UUID()
    var productId: Int?
    var code: String
    var name: String
    var unit: String
    var qty: String
    var price: String
    var purchaseId: Int? = nil
    /// Cost per unit kept from the saved invoice (nil = today's cost of the product, or the shipment's)
    var unitCost: Double? = nil
    /// Price was filled in for us (the customer's last price or the list price) and nobody has changed it
    var auto = false
    var total: Double { (wsNumber(qty) ?? 0) * (wsNumber(price) ?? 0) }
}

/// New invoice or change one: customer, dates, lines, delivery, payment, discount, notes.
/// `onSaved(id, share)`: share = open the PDF to send straight away.
struct WSInvoiceEditor: View {
    let existing: J?
    var presetCustomer: Int = 0
    let onSaved: (Int, Bool) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var customers: [J] = []
    @State private var products: [J] = []
    @State private var batches: [J] = []
    @State private var customerId = 0
    @State private var issue = Date.now
    @State private var dueDays = 0
    @State private var lines: [WSLine] = []
    @State private var discount = ""
    @State private var notes = ""
    @State private var payMode = "credit"
    @State private var paidPart = ""
    @State private var paidMethod = "cash"
    @State private var fee = ""
    @State private var chargeFee = false
    @State private var delivery = "pending"
    @State private var movesStock = true
    @State private var pickingCustomer = false
    @State private var addingItems = false
    @State private var busy = false
    @State private var err = ""
    @State private var ready = false
    /// What this customer paid last time, by product id
    @State private var lastPrices: [Int: J] = [:]

    private var subtotal: Double { lines.reduce(0.0) { $0 + $1.total } }
    private var feeValue: Double { wsNumber(fee) ?? 0 }
    private var total: Double { max(0, subtotal - (wsNumber(discount) ?? 0)) + (chargeFee ? feeValue : 0) }
    private var paidNow: Double { payMode == "full" ? total : (payMode == "partial" ? min(total, wsNumber(paidPart) ?? 0) : 0) }
    private var canSave: Bool { customerId > 0 && !lines.isEmpty && lines.allSatisfy { !$0.name.trimmingCharacters(in: .whitespaces).isEmpty && (wsNumber($0.qty) ?? 0) > 0 } }
    private var customer: J? { customers.first { $0["id"].int == customerId } }

    private var cost: Double {
        lines.reduce(0.0) { s, l in
            let q = wsNumber(l.qty) ?? 0
            if let b = l.purchaseId, let batch = batches.first(where: { $0["id"].int == b }) { return s + q * batch["landed_cost"].double }
            if let c = l.unitCost { return s + q * c }
            if let p = l.productId, let prod = products.first(where: { $0["id"].int == p }) { return s + q * prod["cost"].double }
            return s
        } + feeValue
    }

    var body: some View {
        WSSheetScaffold(title: existing == nil ? L("فاتورة جديدة") : L("عدّل الفاتورة"), sub: existing?["number"].string ?? "", onCancel: { dismiss() }) { VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 14) {
                    customerCard
                    datesCard
                    VStack(spacing: 10) {
                        WSCaption(L("الأصناف"))
                        ForEach($lines) { $line in lineCard($line) }
                        Button { addingItems = true } label: {
                            Label(L("أضف صنف"), systemImage: "plus").font(.headline).foregroundStyle(Color.wsPri)
                                .frame(maxWidth: .infinity, minHeight: 54)
                                .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Color.wsPri.opacity(0.45), style: StrokeStyle(lineWidth: 1.5, dash: [6, 5])))
                        }
                        .buttonStyle(Pressable())
                    }
                    deliveryCard
                    if existing == nil { paymentCard }
                    extrasCard
                    summaryCard
                    if !err.isEmpty {
                        Text(err).font(.subheadline.weight(.semibold)).foregroundStyle(Color.wsBad).frame(maxWidth: .infinity)
                    }
                }
                .padding(.horizontal, 16).padding(.top, 6).padding(.bottom, 24)
            }
            .scrollDismissesKeyboard(.interactively)
            WSBottomBar {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(L("الإجمالي")).font(.caption).foregroundStyle(Color.wsSub)
                        HStack(alignment: .firstTextBaseline, spacing: 3) {
                            Text(money(total)).font(.system(size: 22, weight: .bold, design: .rounded)).monospacedDigit()
                            Text(L("ر.ع")).font(.caption).foregroundStyle(Color.wsSub)
                        }
                    }
                    .layoutPriority(1)
                    Spacer(minLength: 4)
                    Button { Task { await save(share: true) } } label: {
                        Image(systemName: "square.and.arrow.up").font(.headline).foregroundStyle(Color.wsPri)
                            .frame(width: 52, height: 52).background(Color.wsPriSoft, in: RoundedRectangle(cornerRadius: 17, style: .continuous))
                    }
                    .buttonStyle(Pressable()).disabled(!canSave || busy).opacity(canSave ? 1 : 0.5)
                    .accessibilityLabel(L("احفظ وشارك PDF"))
                    WSMainButton(title: L("احفظ"), busy: busy, enabled: canSave) { Task { await save(share: false) } }
                        .frame(maxWidth: 150)
                }
            }
        } }
        .background(Color.wsBG.ignoresSafeArea())
        .foregroundStyle(Color.wsText)
        .tint(.wsPri)
        .presentationDragIndicator(.visible)
        .task { await prepare() }
        .onChange(of: customerId) { Task { await loadLast() } }
        .sheet(isPresented: $pickingCustomer) {
            WSCustomerPicker(customers: customers, selected: customerId) { id in
                Task { await loadCustomers(); customerId = id }
            }
        }
        .sheet(isPresented: $addingItems) {
            WSAddItemSheet(products: products) { picked in
                for (p, q) in picked { add(p, qty: q) }
            } onManual: {
                lines.append(WSLine(productId: nil, code: "", name: "", unit: "", qty: "1", price: ""))
            }
        }
    }

    // MARK: cards

    private var customerCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let c = customer {
                HStack(spacing: 12) {
                    WSAvatar(name: c["name"].string)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(c["name"].string).font(.headline).lineLimit(1)
                        let b = c["balance"].double
                        if abs(b) > 0.0005 {
                            Text(b > 0 ? L("عليه \(money(b))") : L("له \(money(-b))")).font(.caption.weight(.semibold)).monospacedDigit()
                                .foregroundStyle(b > 0 ? Color.wsWarn : Color.wsGood)
                        } else if !c["phone"].string.isEmpty {
                            Text(c["phone"].string).font(.caption).foregroundStyle(Color.wsSub).environment(\.layoutDirection, .leftToRight)
                        } else {
                            Text(L("حسابه صافي")).font(.caption).foregroundStyle(Color.wsSub)
                        }
                    }
                    Spacer()
                    Button(L("غيّر")) { pickingCustomer = true }.font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 14).padding(.vertical, 7).background(Color.wsPriSoft, in: Capsule()).foregroundStyle(Color.wsPri)
                }
            } else {
                Button { pickingCustomer = true } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "person.crop.circle.badge.plus").font(.title2).foregroundStyle(Color.wsPri)
                            .frame(width: 44, height: 44).background(Color.wsPriSoft, in: Circle())
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L("اختار الزبون")).font(.headline)
                            Text(L("ابحث بالاسم أو الرقم، أو أضف زبون جديد")).font(.caption).foregroundStyle(Color.wsSub)
                        }
                        Spacer()
                        Image(systemName: "chevron.left").font(.subheadline.weight(.semibold)).foregroundStyle(Color.wsSub)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            let quick = customers.filter { $0["active"].bool && $0["id"].int != customerId }.prefix(6)
            if !quick.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(Array(quick), id: \.self) { c in
                            WSChip(text: c["name"].string) { customerId = c["id"].int }
                        }
                    }
                }
            }
        }
        .wsCard()
    }

    private var datesCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(L("التاريخ"), systemImage: "calendar").font(.subheadline).foregroundStyle(Color.wsSub)
                Spacer()
                DatePicker("", selection: $issue, displayedComponents: .date).labelsHidden()
            }
            Rectangle().fill(Color.wsLine).frame(height: 1)
            Text(L("الاستحقاق")).font(.subheadline).foregroundStyle(Color.wsSub)
            let opts = [0, 7, 15, 30] + ([0, 7, 15, 30].contains(dueDays) ? [] : [dueDays])
            HStack(spacing: 6) {
                ForEach(opts, id: \.self) { d in
                    WSChip(text: d == 0 ? L("عند الاستلام") : L("\(d) يوم"), on: dueDays == d) { dueDays = d }
                }
            }
            if dueDays > 0, let d = Calendar.current.date(byAdding: .day, value: dueDays, to: issue) {
                Text(L("تستحق \(wsDay(ymd(d)))")).font(.caption).foregroundStyle(Color.wsSub)
            }
        }
        .wsCard()
    }

    private func lineCard(_ line: Binding<WSLine>) -> some View {
        let l = line.wrappedValue
        let prod = products.first { $0["id"].int == (l.productId ?? -1) }
        let mine = batches.filter { $0["product_id"].int == (l.productId ?? -1) && ($0["remaining"].double > 0.0005 || $0["id"].int == (l.purchaseId ?? -1)) }
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    if l.productId == nil {
                        TextField(L("اسم الصنف"), text: line.name).font(.headline)
                    } else {
                        Text(l.name).font(.headline).lineLimit(2)
                    }
                    HStack(spacing: 6) {
                        if !l.code.isEmpty { Text(l.code).environment(\.layoutDirection, .leftToRight) }
                        if !l.unit.isEmpty { Text("· \(l.unit)") }
                        if l.productId == nil { TextField(L("الوحدة"), text: line.unit).frame(maxWidth: 90) }
                    }
                    .font(.caption).foregroundStyle(Color.wsSub)
                }
                Spacer()
                Button {
                    let gone = l.id
                    withAnimation { lines.removeAll { $0.id == gone } }
                } label: {
                    Image(systemName: "xmark").font(.caption.weight(.bold)).foregroundStyle(Color.wsSub)
                        .frame(width: 28, height: 28).background(Color.wsField, in: Circle())
                }
                .buttonStyle(.plain)
            }
            HStack(spacing: 10) {
                WSStepper(value: line.qty)
                HStack(spacing: 4) {
                    TextField("0.000", text: Binding(get: { line.wrappedValue.price }, set: { line.wrappedValue.price = $0; line.wrappedValue.auto = false }))
                        .keyboardType(.decimalPad).monospacedDigit()
                        .font(.subheadline.weight(.semibold)).multilineTextAlignment(.center)
                    Text(L("ر.ع")).font(.caption2).foregroundStyle(Color.wsSub)
                }
                .padding(.horizontal, 10).frame(height: 38)
                .background(Color.wsField, in: Capsule())
                Spacer(minLength: 0)
                Text(money(l.total)).font(.system(.headline, design: .rounded)).monospacedDigit()
            }
            if let pid = l.productId, let lp = lastPrices[pid] {
                HStack(spacing: 6) {
                    Image(systemName: "clock.arrow.circlepath").font(.caption2)
                    Text(L("آخر سعر لهالزبون \(money(lp["price"])) · \(lp["number"].string)")).monospacedDigit()
                    Spacer()
                    if abs((wsNumber(l.price) ?? 0) - lp["price"].double) > 0.0005 {
                        Button(L("استخدمه")) { line.wrappedValue.price = String(format: "%.3f", lp["price"].double); line.wrappedValue.auto = true }
                            .font(.caption.weight(.semibold)).padding(.horizontal, 10).padding(.vertical, 4)
                            .background(Color.wsPriSoft, in: Capsule()).foregroundStyle(Color.wsPri)
                    }
                }
                .font(.caption).foregroundStyle(Color.wsSub)
            }
            if prod != nil || !mine.isEmpty {
                HStack(spacing: 8) {
                    if let p = prod {
                        let left = p["stock"].double - (wsNumber(l.qty) ?? 0)
                        HStack(spacing: 4) {
                            Circle().fill(wsStockColor(p)).frame(width: 7, height: 7)
                            Text(left < 0 ? L("المخزون \(shortNumber(p["stock"].double)) بس") : (p["low"].bool ? L("قرّب يخلص · \(shortNumber(p["stock"].double))") : L("عندك \(shortNumber(p["stock"].double))")))
                                .monospacedDigit()
                        }
                        .font(.caption).foregroundStyle(left < 0 ? Color.wsBad : Color.wsSub)
                    }
                    Spacer()
                    if !mine.isEmpty {
                        Menu {
                            Button(L("بدون شحنة")) { line.wrappedValue.purchaseId = nil; line.wrappedValue.unitCost = nil }
                            ForEach(mine, id: \.self) { b in
                                Button(L("\(b["number"].string) · باقي \(shortNumber(b["remaining"].double))")) {
                                    line.wrappedValue.purchaseId = b["id"].int; line.wrappedValue.unitCost = nil
                                }
                            }
                        } label: {
                            let chosen = mine.first { $0["id"].int == (l.purchaseId ?? -1) }
                            HStack(spacing: 4) {
                                Image(systemName: "shippingbox").font(.caption2)
                                Text(chosen.map { L("من \($0["number"].string)") } ?? L("اختار الشحنة")).font(.caption.weight(.semibold))
                                Image(systemName: "chevron.down").font(.caption2)
                            }
                            .padding(.horizontal, 10).padding(.vertical, 6)
                            .foregroundStyle(Color.wsPri).background(Color.wsPriSoft, in: Capsule())
                        }
                    }
                }
            }
        }
        .wsCard()
    }

    private var deliveryCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(L("التوصيل"), systemImage: "truck.box").font(.subheadline.weight(.semibold))
            WSSegment(options: [("pending", L("ما انوصلت")), ("out", L("في الطريق")), ("delivered", L("انوصلت"))], selection: $delivery)
            HStack(spacing: 10) {
                HStack(spacing: 4) {
                    Text(L("الرسوم")).font(.subheadline).foregroundStyle(Color.wsSub)
                    TextField("0", text: $fee).keyboardType(.decimalPad).monospacedDigit().multilineTextAlignment(.trailing)
                    Text(L("ر.ع")).font(.caption).foregroundStyle(Color.wsSub)
                }
                .wsWell()
                WSChip(text: L("على الزبون"), on: chargeFee, icon: chargeFee ? "checkmark" : nil) { chargeFee.toggle() }
                    .disabled(feeValue <= 0).opacity(feeValue > 0 ? 1 : 0.5)
            }
            Toggle(isOn: $movesStock) { Text(L("ينقص من المخزون")).font(.subheadline) }
            if feeValue > 0 {
                Text(chargeFee ? L("تطلع في الفاتورة وتزيد المبلغ، وتنحسب من تكلفتك.") : L("ما تطلع في الفاتورة، بس تنحسب من تكلفتك."))
                    .font(.caption).foregroundStyle(Color.wsSub)
            }
        }
        .wsCard()
    }

    private var paymentCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(L("الدفع"), systemImage: "banknote").font(.subheadline.weight(.semibold))
            WSSegment(options: [("credit", L("آجل")), ("full", L("مدفوعة كامل")), ("partial", L("جزئي"))], selection: $payMode)
            if payMode == "partial" {
                HStack(spacing: 4) {
                    Text(L("المدفوع")).font(.subheadline).foregroundStyle(Color.wsSub)
                    TextField("0.000", text: $paidPart).keyboardType(.decimalPad).monospacedDigit().multilineTextAlignment(.trailing)
                        .font(.headline)
                    Text(L("ر.ع")).font(.caption).foregroundStyle(Color.wsSub)
                }
                .wsWell()
            }
            if payMode != "credit" {
                HStack(spacing: 6) {
                    ForEach([("cash", L("كاش")), ("bank", L("تحويل")), ("cheque", L("شيك"))], id: \.0) { m in
                        WSChip(text: m.1, on: paidMethod == m.0) { paidMethod = m.0 }
                    }
                }
            }
            if let c = customer {
                let after = c["balance"].double + total - paidNow
                HStack(spacing: 6) {
                    Image(systemName: "info.circle").font(.caption)
                    Text(abs(after) < 0.0005 ? L("حسابه بيصير صافي") : (after > 0 ? L("رصيده بيصير عليه \(money(after))") : L("بيصير له \(money(-after))")))
                        .monospacedDigit()
                }
                .font(.caption).foregroundStyle(Color.wsSub)
            }
        }
        .wsCard()
    }

    private var extrasCard: some View {
        VStack(spacing: 10) {
            HStack(spacing: 4) {
                Text(L("الخصم")).font(.subheadline).foregroundStyle(Color.wsSub)
                TextField("0", text: $discount).keyboardType(.decimalPad).monospacedDigit().multilineTextAlignment(.trailing)
                Text(L("ر.ع")).font(.caption).foregroundStyle(Color.wsSub)
            }
            .wsWell()
            TextField(L("ملاحظة تطلع في الفاتورة (اختياري)"), text: $notes, axis: .vertical).lineLimit(1...4).wsWell()
        }
        .wsCard()
    }

    private var summaryCard: some View {
        VStack(spacing: 9) {
            WSRow(title: L("المجموع"), value: money(subtotal))
            if (wsNumber(discount) ?? 0) > 0 { WSRow(title: L("الخصم"), value: "− " + money(wsNumber(discount) ?? 0), color: .wsGood) }
            if chargeFee && feeValue > 0 { WSRow(title: L("التوصيل"), value: money(feeValue)) }
            WSRow(title: L("الإجمالي"), value: L("\(money(total)) ر.ع"), strong: true)
            if paidNow > 0 { WSRow(title: L("الباقي بعد الدفع"), value: money(total - paidNow), color: .wsWarn) }
            Rectangle().fill(Color.wsLine).frame(height: 1).padding(.vertical, 2)
            HStack {
                Label(L("ربحك (ما يطلع للزبون)"), systemImage: "eye.slash").font(.caption).foregroundStyle(Color.wsSub)
                Spacer()
                Text(money(total - cost)).font(.subheadline.weight(.bold)).monospacedDigit().foregroundStyle(total - cost >= 0 ? Color.wsGood : Color.wsBad)
            }
        }
        .wsCard(16)
    }

    // MARK: data

    private func add(_ p: J, qty: Double = 1) {
        if let i = lines.firstIndex(where: { $0.productId == p["id"].int }) {
            lines[i].qty = shortNumber((wsNumber(lines[i].qty) ?? 0) + qty)
            return
        }
        let price = lastPrices[p["id"].int]?["price"].double ?? p["price"].double
        var line = WSLine(productId: p["id"].int, code: p["code"].string, name: p["name"].string, unit: p["unit"].string,
                          qty: shortNumber(qty), price: String(format: "%.3f", price))
        line.auto = true
        // Oldest shipment that still has some, so profit uses what it really cost
        let open = batches.filter { $0["product_id"].int == p["id"].int && $0["remaining"].double > 0.0005 }
        if open.count == 1 { line.purchaseId = open[0]["id"].int }
        lines.append(line)
    }

    /// The customer's last prices; lines whose price nobody touched follow them.
    private func loadLast() async {
        guard customerId > 0, let r = try? await WSAPI.shared.get("last_prices", ["customer_id": String(customerId)]) else { lastPrices = [:]; return }
        var m: [Int: J] = [:]
        for (k, v) in r["prices"].dict { if let id = Int(k) { m[id] = v } }
        lastPrices = m
        for i in lines.indices where lines[i].auto {
            guard let pid = lines[i].productId else { continue }
            let list = products.first { $0["id"].int == pid }?["price"].double ?? (wsNumber(lines[i].price) ?? 0)
            lines[i].price = String(format: "%.3f", m[pid]?["price"].double ?? list)
        }
    }

    private func loadCustomers() async {
        if let r = try? await WSAPI.shared.get("customers") { customers = r["customers"].array }
    }

    private func prepare() async {
        guard !ready else { return }
        ready = true
        await loadCustomers()
        if let r = try? await WSAPI.shared.get("products") { products = r["products"].array }
        if let r = try? await WSAPI.shared.get("purchases") { batches = r["purchases"].array.filter { $0["status"].string == "received" } }
        if let e = existing {
            customerId = e["customer_id"].int
            issue = wsDate(e["issue_date"].string) ?? .now
            if let d = wsDate(e["due_date"].string) {
                dueDays = max(0, Calendar.current.dateComponents([.day], from: Calendar.current.startOfDay(for: issue), to: Calendar.current.startOfDay(for: d)).day ?? 0)
            }
            lines = e["items"].array.map { x in
                WSLine(productId: x["product_id"].isNull ? nil : x["product_id"].int, code: x["code"].string, name: x["name"].string,
                       unit: x["unit"].string, qty: shortNumber(x["qty"].double), price: String(format: "%.3f", x["price"].double),
                       purchaseId: x["purchase_id"].isNull ? nil : x["purchase_id"].int, unitCost: x["unit_cost"].double)
            }
            fee = e["delivery_fee"].double > 0 ? shortNumber(e["delivery_fee"].double) : ""
            chargeFee = e["charge_delivery"].bool
            delivery = e["delivery_status"].string.isEmpty ? "pending" : e["delivery_status"].string
            movesStock = e["affects_stock"].isNull ? true : e["affects_stock"].bool
            discount = e["discount"].double > 0 ? shortNumber(e["discount"].double) : ""
            notes = e["notes"].string
        } else if presetCustomer > 0 {
            customerId = presetCustomer
        }
    }

    private func save(share: Bool) async {
        busy = true; err = ""
        let dueDate = dueDays > 0 ? Calendar.current.date(byAdding: .day, value: dueDays, to: issue) : nil
        var body: [String: Any] = [
            "customer_id": customerId, "issue_date": ymd(issue), "due_date": dueDate.map { ymd($0) } ?? "",
            "discount": wsNumber(discount) ?? 0, "notes": notes.trimmingCharacters(in: .whitespacesAndNewlines),
            "items": lines.map { l -> [String: Any] in
                var m: [String: Any] = ["code": l.code, "name": l.name.trimmingCharacters(in: .whitespaces), "unit": l.unit.trimmingCharacters(in: .whitespaces),
                                        "qty": wsNumber(l.qty) ?? 0, "price": wsNumber(l.price) ?? 0]
                if let p = l.productId { m["product_id"] = p }
                if let b = l.purchaseId { m["purchase_id"] = b }
                if let c = l.unitCost, l.purchaseId == nil { m["unit_cost"] = c }
                return m
            },
            "delivery_fee": feeValue, "charge_delivery": chargeFee && feeValue > 0,
            "delivery_status": delivery, "affects_stock": movesStock,
        ]
        if let e = existing { body["id"] = e["id"].int }
        else if paidNow > 0.0005 { body["paid_now"] = (paidNow * 1000).rounded() / 1000; body["paid_method"] = paidMethod }
        do {
            let r = try await WSAPI.shared.post("invoice_save", body)
            Haptics.notify(.success)
            onSaved(r["id"].int, share)
            dismiss()
        } catch { err = wsErr(error); busy = false; Haptics.notify(.error) }
    }
}

/// Bottom sheet to add products: search, each with its price and stock, pick several with a quantity.
struct WSAddItemSheet: View {
    let products: [J]
    let onAdd: ([(J, Double)]) -> Void
    let onManual: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var q = ""
    @State private var picked: [Int: Double] = [:]

    private var list: [J] {
        let s = q.trimmingCharacters(in: .whitespaces).lowercased()
        let act = products.filter { $0["active"].bool }
        return s.isEmpty ? act : act.filter { $0["name"].string.lowercased().contains(s) || $0["code"].string.lowercased().contains(s) }
    }
    private var pickedTotal: Double { picked.reduce(0.0) { s, kv in s + kv.value * (products.first { $0["id"].int == kv.key }?["price"].double ?? 0) } }

    var body: some View {
        WSSheetScaffold(title: L("أضف صنف"), onCancel: { dismiss() }) { VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(Color.wsSub)
                TextField(L("ابحث بالاسم أو الكود"), text: $q)
            }
            .wsWell(16).padding(.horizontal, 16).padding(.bottom, 10)
            ScrollView {
                VStack(spacing: 8) {
                    ForEach(list, id: \.self) { p in row(p) }
                    if list.isEmpty { Text(L("ما لقيت صنف بهذا الاسم")).font(.subheadline).foregroundStyle(Color.wsSub).padding(.top, 30) }
                    Button { dismiss(); onManual() } label: {
                        Label(L("صنف يدوي (مو في القائمة)"), systemImage: "square.and.pencil").font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color.wsPri).frame(maxWidth: .infinity, minHeight: 48)
                            .background(Color.wsPriSoft, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }
                    .buttonStyle(Pressable()).padding(.top, 6)
                }
                .padding(.horizontal, 16).padding(.bottom, 20)
            }
            .scrollDismissesKeyboard(.interactively)
            WSBottomBar {
                WSMainButton(title: picked.isEmpty ? L("اختار صنف") : L("أضف \(picked.count == 1 ? "صنف" : "\(picked.count) أصناف") · \(money(pickedTotal))"),
                             enabled: !picked.isEmpty) {
                    let out = products.compactMap { p -> (J, Double)? in picked[p["id"].int].map { (p, $0) } }
                    onAdd(out); dismiss()
                }
            }
        } }
        .background(Color.wsBG.ignoresSafeArea())
        .foregroundStyle(Color.wsText)
        .presentationDetents([.large, .medium])
        .presentationDragIndicator(.visible)
    }

    private func row(_ p: J) -> some View {
        let id = p["id"].int
        let n = picked[id] ?? 0
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(p["name"].string).font(.subheadline.weight(.semibold)).lineLimit(2)
                HStack(spacing: 6) {
                    Text(L("\(money(p["price"])) ر.ع")).monospacedDigit()
                    Text("·")
                    Circle().fill(wsStockColor(p)).frame(width: 6, height: 6)
                    Text(L("عندك \(shortNumber(p["stock"].double))")).monospacedDigit()
                }
                .font(.caption).foregroundStyle(Color.wsSub)
            }
            Spacer()
            if n > 0 {
                HStack(spacing: 0) {
                    small("minus") { picked[id] = n - 1 <= 0 ? nil : n - 1 }
                    Text(shortNumber(n)).font(.headline).monospacedDigit().frame(minWidth: 34)
                    small("plus") { picked[id] = n + 1 }
                }
                .padding(3).background(Color.wsField, in: Capsule())
            } else {
                small("plus", filled: true) { picked[id] = 1 }
            }
        }
        .padding(12)
        .background(Color.wsCard, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(n > 0 ? Color.wsPri : .clear, lineWidth: 1.5))
        .contentShape(Rectangle())
        .onTapGesture { Haptics.tap(); picked[id] = n + 1 }
    }

    private func small(_ icon: String, filled: Bool = false, _ go: @escaping () -> Void) -> some View {
        Button { Haptics.tap(); go() } label: {
            Image(systemName: icon).font(.subheadline.weight(.bold)).frame(width: 32, height: 32)
                .foregroundStyle(filled ? Color.wsPriText : Color.wsPri)
                .background(filled ? Color.wsPri : Color.wsCard, in: Circle())
        }
        .buttonStyle(.plain)
    }
}

/// Choose the customer for an invoice: search, the ones who owe on top, or add a new one.
struct WSCustomerPicker: View {
    let customers: [J]
    let selected: Int
    let onPick: (Int) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var q = ""
    @State private var adding = false
    @State private var newId = 0

    private var list: [J] {
        let s = q.trimmingCharacters(in: .whitespaces).lowercased()
        return customers.filter { c in
            (c["active"].bool || c["id"].int == selected) && (s.isEmpty || c["name"].string.lowercased().contains(s) || c["phone"].string.contains(s))
        }
    }

    var body: some View {
        WSSheetScaffold(title: L("الزبون"), onCancel: { dismiss() }) { VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(Color.wsSub)
                TextField(L("الاسم أو الرقم"), text: $q)
            }
            .wsWell(16).padding(.horizontal, 16).padding(.bottom, 10)
            ScrollView {
                VStack(spacing: 8) {
                    Button { adding = true } label: {
                        Label(L("زبون جديد"), systemImage: "person.badge.plus").font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color.wsPri).frame(maxWidth: .infinity, minHeight: 48)
                            .background(Color.wsPriSoft, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }
                    .buttonStyle(Pressable())
                    ForEach(list, id: \.self) { c in
                        Button { onPick(c["id"].int); dismiss() } label: {
                            HStack(spacing: 12) {
                                WSAvatar(name: c["name"].string, size: 38)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(c["name"].string).font(.subheadline.weight(.semibold)).lineLimit(1)
                                    if !c["phone"].string.isEmpty { Text(c["phone"].string).font(.caption).foregroundStyle(Color.wsSub).environment(\.layoutDirection, .leftToRight) }
                                }
                                Spacer()
                                let b = c["balance"].double
                                if abs(b) > 0.0005 {
                                    Text(money(abs(b))).font(.subheadline.weight(.bold)).monospacedDigit().foregroundStyle(b > 0 ? Color.wsWarn : Color.wsGood)
                                }
                                if c["id"].int == selected { Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.wsPri) }
                            }
                            .padding(12)
                            .background(Color.wsCard, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16).padding(.bottom, 20)
            }
        } }
        .background(Color.wsBG.ignoresSafeArea())
        .foregroundStyle(Color.wsText)
        .presentationDragIndicator(.visible)
        .sheet(isPresented: $adding, onDismiss: {
            guard newId > 0 else { return }
            onPick(newId); dismiss()
        }) {
            WSCustomerEditor(existing: nil) { id in newId = id }
        }
    }
}
