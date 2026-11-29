import SwiftUI
import UIKit

/// All invoices, newest first; filter to the unpaid ones or search by number or customer.
struct WSInvoicesView: View {
    @Environment(Toaster.self) private var toaster
    @State private var all: [J] = []
    @State private var loaded = false
    @State private var openOnly = false
    @State private var q = ""
    @State private var newInvoice = false
    @State private var openInvoice: WSInvoiceRef?

    private var list: [J] {
        let s = q.trimmingCharacters(in: .whitespaces).lowercased()
        guard !s.isEmpty else { return all }
        return all.filter { $0["number"].string.lowercased().contains(s) || $0["customer"].string.lowercased().contains(s) }
    }

    var body: some View {
        List {
            Section {
                Picker("", selection: $openOnly) {
                    Text("الكل").tag(false)
                    Text("غير مدفوعة").tag(true)
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear).listRowInsets(EdgeInsets())
            }
            Section {
                if loaded && list.isEmpty { EmptyNote(text: openOnly ? "كل الفواتير مدفوعة" : "ما فيه فواتير", icon: "doc.text").listRowBackground(Color.clear) }
                ForEach(list, id: \.self) { inv in
                    Button { openInvoice = WSInvoiceRef(id: inv["id"].int) } label: { WSInvoiceRow(inv: inv) }.buttonStyle(.plain)
                }
            } footer: {
                if openOnly && !list.isEmpty {
                    Text("المجموع الباقي: \(money(list.reduce(0.0) { $0 + $1["due"].double })) ر.ع")
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("الفواتير")
        .searchable(text: $q, prompt: "رقم الفاتورة أو الزبون")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { Button { newInvoice = true } label: { Image(systemName: "plus") } }
        }
        .task(id: openOnly) { await load() }
        .refreshable { await load() }
        .sheet(isPresented: $newInvoice) {
            WSInvoiceEditor(existing: nil) { id in
                toaster.show("انحفظت الفاتورة")
                Task { @MainActor in await load(); try? await Task.sleep(for: .milliseconds(650)); openInvoice = WSInvoiceRef(id: id) }
            }
        }
        .sheet(item: $openInvoice, onDismiss: { Task { await load() } }) { r in
            NavigationStack { WSInvoiceDetail(invoiceId: r.id) }
        }
    }

    private func load() async {
        do {
            let r = try await WSAPI.shared.get("invoices", openOnly ? ["state": "open"] : [:])
            all = r["invoices"].array; loaded = true
        } catch { toaster.show(wsErr(error), ok: false) }
    }
}

/// One invoice: lines, totals, payments, and the actions (PDF, payment, edit, cancel).
struct WSInvoiceDetail: View {
    let invoiceId: Int
    @Environment(Toaster.self) private var toaster
    @Environment(\.dismiss) private var dismiss
    @State private var inv: J = J(nil)
    @State private var editing = false
    @State private var paying = false
    @State private var share: WSShareItem?
    @State private var making = false
    @State private var askVoid = false

    var body: some View {
        let state = inv["state"].string
        List {
            if inv.isNull {
                Section { HStack { Spacer(); ProgressView(); Spacer() } }
            } else {
                Section {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text(inv["number"].string).font(.title2.bold()).environment(\.layoutDirection, .leftToRight)
                            Spacer()
                            Tag(text: wsStateText(state), bg: wsStateColor(state).opacity(0.16), fg: wsStateColor(state))
                        }
                        Text(inv["customer"].string).font(.headline).foregroundStyle(Color.ink)
                        HStack(spacing: 16) {
                            label("التاريخ", wsDay(inv["issue_date"].string))
                            label("الاستحقاق", inv["due_date"].isNull ? "عند الاستلام" : wsDay(inv["due_date"].string))
                        }
                    }
                    .padding(.vertical, 4)
                    if state != "void" {
                        Menu {
                            ForEach(["pending", "out", "delivered"], id: \.self) { k in
                                Button { Task { await setDelivery(k) } } label: {
                                    if inv["delivery_status"].string == k { Label(wsDeliveryText(k), systemImage: "checkmark") } else { Text(wsDeliveryText(k)) }
                                }
                            }
                        } label: {
                            HStack {
                                Label("التوصيل", systemImage: "shippingbox")
                                Spacer()
                                Text(wsDeliveryText(inv["delivery_status"].string)).foregroundStyle(inv["delivery_status"].string == "delivered" ? Color.good : Color.accent2).bold()
                                Image(systemName: "chevron.up.chevron.down").font(.caption).foregroundStyle(.tertiary)
                            }
                        }
                    }
                }

                Section("الأصناف") {
                    ForEach(inv["items"].array, id: \.self) { x in
                        HStack(alignment: .top) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(x["name"].string).font(.body.weight(.semibold))
                                Text("\(shortNumber(x["qty"].double)) \(x["unit"].string) × \(money(x["price"]))")
                                    .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                            }
                            Spacer()
                            Text(money(x["line_total"])).monospacedDigit().bold()
                        }
                    }
                    if inv["discount"].double > 0 || (inv["charge_delivery"].bool && inv["delivery_fee"].double > 0) {
                        row("المجموع", money(inv["subtotal"]))
                    }
                    if inv["discount"].double > 0 { row("الخصم", "− " + money(inv["discount"])) }
                    if inv["charge_delivery"].bool && inv["delivery_fee"].double > 0 { row("التوصيل", money(inv["delivery_fee"])) }
                    HStack {
                        Text("الإجمالي").font(.headline)
                        Spacer()
                        Text("\(money(inv["total"])) ر.ع").font(.title3.bold()).monospacedDigit().foregroundStyle(Color.ink)
                    }
                    if state == "partial" || state == "unpaid" {
                        row("المدفوع", money(inv["paid"]))
                        HStack {
                            Text("الباقي").font(.headline).foregroundStyle(Color.accent2)
                            Spacer()
                            Text("\(money(inv["due"])) ر.ع").font(.headline).monospacedDigit().foregroundStyle(Color.accent2)
                        }
                    }
                }

                if !inv["notes"].string.isEmpty {
                    Section("ملاحظات") { Text(inv["notes"].string) }
                }

                if state != "void" {
                    Section {
                        row("التكلفة", money(inv["cost"]))
                        HStack {
                            Text("الربح").font(.headline)
                            Spacer()
                            Text("\(money(inv["profit"])) ر.ع").font(.headline).monospacedDigit().foregroundStyle(inv["profit"].double >= 0 ? Color.good : Color.bad)
                        }
                    } header: { Text("لك بس") } footer: {
                        Text(inv["delivery_fee"].double > 0 && !inv["charge_delivery"].bool ? "التكلفة فيها رسوم التوصيل \(money(inv["delivery_fee"])) اللي ما انحسبت على الزبون. ما يطلع في الفاتورة." : "ما يطلع في الفاتورة اللي توصل للزبون.")
                    }
                }

                Section {
                    if inv["payments"].array.isEmpty {
                        Text("ما فيه دفعات").foregroundStyle(.secondary)
                    }
                    ForEach(inv["payments"].array, id: \.self) { p in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(wsMethodText(p["method"].string)) · \(wsDay(p["pay_date"].string))").font(.subheadline.weight(.semibold))
                                if !p["note"].string.isEmpty { Text(p["note"].string).font(.caption).foregroundStyle(.secondary) }
                            }
                            Spacer()
                            Text(money(p["amount"])).monospacedDigit().foregroundStyle(Color.good).bold()
                        }
                        .swipeActions {
                            Button(role: .destructive) { Task { await deletePayment(p["id"].int) } } label: { Label("حذف", systemImage: "trash") }
                        }
                    }
                    if state == "partial" || state == "unpaid" {
                        Button { paying = true } label: { Label("سجّل دفعة", systemImage: "plus.circle.fill") }
                    }
                } header: { Text("الدفعات") } footer: {
                    if !inv["payments"].array.isEmpty { Text("اسحب الدفعة لليسار عشان تحذفها") }
                }

                Section {
                    Button { Task { await sharePDF() } } label: {
                        HStack {
                            Label("شارك الفاتورة PDF", systemImage: "square.and.arrow.up")
                            Spacer()
                            if making { ProgressView() }
                        }
                    }
                    .disabled(making)
                    let phone = inv["customer_info"]["phone"].string
                    if !phone.isEmpty {
                        Button {
                            openURL(waLink(phone, text: "فاتورة \(inv["number"].string) · \(money(inv["total"])) ر.ع\n\(viewLink)"))
                        } label: { Label("أرسل رابط الفاتورة واتساب", systemImage: "message.fill") }
                    }
                    Button { UIPasteboard.general.string = viewLink; toaster.show("انسخ الرابط") } label: { Label("انسخ رابط الفاتورة", systemImage: "link") }
                }

                if state != "void" {
                    Section {
                        Button { editing = true } label: { Label("عدّل الفاتورة", systemImage: "pencil") }
                        Button(role: .destructive) { askVoid = true } label: { Label("ألغِ الفاتورة", systemImage: "xmark.circle") }
                    } footer: { Text("الفاتورة الملغية تبقى برقمها ومكتوب عليها VOID، وما تنحسب على الزبون.") }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(inv["number"].string)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("تم") { dismiss() } } }
        .task { await load() }
        .refreshable { await load() }
        .sheet(isPresented: $editing) {
            WSInvoiceEditor(existing: inv) { _ in toaster.show("انحفظ التعديل"); Task { await load() } }
        }
        .sheet(isPresented: $paying) {
            WSPaymentSheet(customerId: inv["customer_id"].int, invoiceId: invoiceId, suggested: inv["due"].double) {
                toaster.show("انسجلت الدفعة"); Task { await load() }
            }
        }
        .sheet(item: $share) { s in WSShareSheet(items: [s.url]).ignoresSafeArea() }
        .confirmationDialog("تلغي الفاتورة \(inv["number"].string)؟", isPresented: $askVoid, titleVisibility: .visible) {
            Button("ألغها", role: .destructive) { Task { await voidIt() } }
            Button("رجوع", role: .cancel) {}
        }
    }

    private var viewLink: String { "\(SharedStore.site)/api/wholesale.php?a=view&t=\(inv["token"].string)" }

    private func label(_ t: String, _ v: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(t).font(.caption).foregroundStyle(.secondary)
            Text(v).font(.subheadline.weight(.semibold))
        }
    }
    private func row(_ t: String, _ v: String) -> some View {
        HStack { Text(t).foregroundStyle(.secondary); Spacer(); Text(v).monospacedDigit() }
    }

    private func load() async {
        do { inv = try await WSAPI.shared.get("invoice", ["id": String(invoiceId)]) }
        catch { toaster.show(wsErr(error), ok: false) }
    }

    private func sharePDF() async {
        making = true
        defer { making = false }
        do {
            let r = try await WSAPI.shared.get("invoice", ["id": String(invoiceId), "format": "html"])
            if let url = await WSPDF.make(html: r["html"].string, name: r["number"].string) { share = WSShareItem(url: url) }
            else { toaster.show("ما قدرت أسوي الـ PDF", ok: false) }
        } catch { toaster.show(wsErr(error), ok: false) }
    }

    private func deletePayment(_ id: Int) async {
        do { try await WSAPI.shared.post("payment_delete", ["id": id]); toaster.show("انحذفت الدفعة"); await load() }
        catch { toaster.show(wsErr(error), ok: false) }
    }

    private func setDelivery(_ k: String) async {
        do { inv = try await WSAPI.shared.post("delivery_set", ["id": invoiceId, "delivery_status": k]); Haptics.tap() }
        catch { toaster.show(wsErr(error), ok: false) }
    }

    private func voidIt() async {
        do { inv = try await WSAPI.shared.post("invoice_void", ["id": invoiceId]); toaster.show("انلغت الفاتورة") }
        catch { toaster.show(wsErr(error), ok: false) }
    }
}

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
    var total: Double { (wsNumber(qty) ?? 0) * (wsNumber(price) ?? 0) }
}

/// New invoice or change one: customer, dates, lines, discount, notes (and, for a new one, what was paid on the spot).
struct WSInvoiceEditor: View {
    let existing: J?
    var presetCustomer: Int = 0
    let onSaved: (Int) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var customers: [J] = []
    @State private var products: [J] = []
    @State private var customerId = 0
    @State private var issue = Date.now
    @State private var hasDue = false
    @State private var due = Date.now
    @State private var lines: [WSLine] = []
    @State private var discount = ""
    @State private var notes = ""
    @State private var paidNow = ""
    @State private var paidMethod = "cash"
    @State private var batches: [J] = []
    @State private var fee = ""
    @State private var chargeFee = false
    @State private var delivery = "pending"
    @State private var movesStock = true
    @State private var addingCustomer = false
    @State private var busy = false
    @State private var err = ""
    @State private var ready = false

    private var subtotal: Double { lines.reduce(0.0) { $0 + $1.total } }
    private var total: Double { max(0, subtotal - (wsNumber(discount) ?? 0)) + (chargeFee ? (wsNumber(fee) ?? 0) : 0) }
    private var canSave: Bool { customerId > 0 && !lines.isEmpty && lines.allSatisfy { !$0.name.trimmingCharacters(in: .whitespaces).isEmpty && (wsNumber($0.qty) ?? 0) > 0 } }

    var body: some View {
        FormSheet(title: existing == nil ? "فاتورة جديدة" : "عدّل \(existing?["number"].string ?? "")", busy: busy, err: err, canSave: canSave, onSave: { Task { await save() } }) {
            Section("الزبون") {
                Picker("الزبون", selection: $customerId) {
                    Text("اختار…").tag(0)
                    ForEach(customers.filter { $0["active"].bool || $0["id"].int == customerId }, id: \.self) { c in
                        Text(c["name"].string).tag(c["id"].int)
                    }
                }
                Button { addingCustomer = true } label: { Label("زبون جديد", systemImage: "person.badge.plus") }
            }
            Section {
                DatePicker("تاريخ الفاتورة", selection: $issue, displayedComponents: .date)
                Toggle("لها تاريخ استحقاق", isOn: $hasDue)
                if hasDue { DatePicker("تستحق في", selection: $due, in: issue..., displayedComponents: .date) }
            }
            ForEach($lines) { $line in
                Section {
                    TextField("اسم الصنف", text: $line.name)
                    HStack {
                        TextField("الكمية", text: $line.qty).keyboardType(.decimalPad)
                        TextField("الوحدة", text: $line.unit).foregroundStyle(.secondary)
                    }
                    HStack {
                        Text("السعر").foregroundStyle(.secondary)
                        TextField("0.000", text: $line.price).keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                        Text("ر.ع").foregroundStyle(.secondary)
                    }
                    HStack {
                        Text("المجموع").foregroundStyle(.secondary)
                        Spacer()
                        Text(money(line.total)).monospacedDigit().bold()
                    }
                    let mine = batches.filter { $0["product_id"].int == (line.productId ?? -1) && ($0["remaining"].double > 0.0005 || $0["id"].int == (line.purchaseId ?? -1)) }
                    if !mine.isEmpty {
                        Picker("من شحنة", selection: Binding(get: { line.purchaseId ?? 0 }, set: { v in $line.wrappedValue.purchaseId = v == 0 ? nil : v; $line.wrappedValue.unitCost = nil })) {
                            Text("بدون").tag(0)
                            ForEach(mine, id: \.self) { b in
                                Text("\(b["number"].string) · باقي \(shortNumber(b["remaining"].double))").tag(b["id"].int)
                            }
                        }
                    }
                    Button(role: .destructive) {
                        let gone = line.id
                        DispatchQueue.main.async { lines.removeAll { $0.id == gone } }
                    } label: { Label("شيل الصنف", systemImage: "minus.circle") }
                } header: { if !line.code.isEmpty { Text(line.code) } }
            }
            Section {
                Menu {
                    ForEach(products.filter { $0["active"].bool }, id: \.self) { p in
                        Button("\(p["name"].string) · \(money(p["price"]))") { add(p) }
                    }
                    Divider()
                    Button("صنف يدوي") { lines.append(WSLine(productId: nil, code: "", name: "", unit: "", qty: "1", price: "")) }
                } label: { Label("أضف صنف", systemImage: "plus.circle.fill").font(.headline) }
            }
            Section {
                HStack {
                    Text("رسوم التوصيل").foregroundStyle(.secondary)
                    TextField("0", text: $fee).keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                    Text("ر.ع").foregroundStyle(.secondary)
                }
                if (wsNumber(fee) ?? 0) > 0 { Toggle("تنضاف على الزبون", isOn: $chargeFee) }
                Picker("التوصيل", selection: $delivery) {
                    Text("ما انوصلت").tag("pending"); Text("في الطريق").tag("out"); Text("انوصلت").tag("delivered")
                }
                .pickerStyle(.segmented)
                Toggle("ينقص من المخزون", isOn: $movesStock)
            } header: { Text("التوصيل والمخزون") } footer: {
                Text("رسوم التوصيل تنحسب من تكلفتك دايماً. إذا شغّلت «تنضاف على الزبون» تطلع في الفاتورة وتزيد المبلغ.")
            }
            Section {
                HStack {
                    Text("الخصم").foregroundStyle(.secondary)
                    TextField("0", text: $discount).keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                    Text("ر.ع").foregroundStyle(.secondary)
                }
                HStack {
                    Text("الإجمالي").font(.headline)
                    Spacer()
                    Text("\(money(total)) ر.ع").font(.title3.bold()).monospacedDigit().foregroundStyle(Color.ink)
                }
                TextField("ملاحظات على الفاتورة (اختياري)", text: $notes, axis: .vertical).lineLimit(1...4)
            }
            if existing == nil {
                Section {
                    HStack {
                        TextField("المدفوع الحين (اختياري)", text: $paidNow).keyboardType(.decimalPad)
                        Button("كامل") { paidNow = String(format: "%.3f", total) }.buttonStyle(.bordered)
                    }
                    if (wsNumber(paidNow) ?? 0) > 0 {
                        Picker("الطريقة", selection: $paidMethod) {
                            Text("كاش").tag("cash"); Text("تحويل").tag("bank"); Text("شيك").tag("cheque")
                        }
                        .pickerStyle(.segmented)
                    }
                } header: { Text("الدفع") } footer: { Text("اتركه فاضي إذا الفاتورة آجل.") }
            }
        }
        .task { await prepare() }
        .sheet(isPresented: $addingCustomer) {
            WSCustomerEditor(existing: nil) { id in
                Task { await loadCustomers(); customerId = id }
            }
        }
    }

    private func add(_ p: J) {
        lines.append(WSLine(productId: p["id"].int, code: p["code"].string, name: p["name"].string, unit: p["unit"].string,
                            qty: "1", price: String(format: "%.3f", p["price"].double)))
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
            if let d = wsDate(e["due_date"].string) { hasDue = true; due = d }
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
        } else {
            if presetCustomer > 0 { customerId = presetCustomer }
            if let first = products.first(where: { $0["active"].bool }) { add(first) }
        }
    }

    private func save() async {
        busy = true; err = ""
        var body: [String: Any] = [
            "customer_id": customerId, "issue_date": ymd(issue), "due_date": hasDue ? ymd(due) : "",
            "discount": wsNumber(discount) ?? 0, "notes": notes.trimmingCharacters(in: .whitespacesAndNewlines),
            "items": lines.map { l -> [String: Any] in
                var m: [String: Any] = ["code": l.code, "name": l.name.trimmingCharacters(in: .whitespaces), "unit": l.unit.trimmingCharacters(in: .whitespaces),
                                        "qty": wsNumber(l.qty) ?? 0, "price": wsNumber(l.price) ?? 0]
                if let p = l.productId { m["product_id"] = p }
                if let b = l.purchaseId { m["purchase_id"] = b }
                if let c = l.unitCost, l.purchaseId == nil { m["unit_cost"] = c }
                return m
            },
            "delivery_fee": wsNumber(fee) ?? 0, "charge_delivery": chargeFee && (wsNumber(fee) ?? 0) > 0,
            "delivery_status": delivery, "affects_stock": movesStock,
        ]
        if let e = existing { body["id"] = e["id"].int }
        else if let p = wsNumber(paidNow), p > 0 { body["paid_now"] = p; body["paid_method"] = paidMethod }
        do {
            let r = try await WSAPI.shared.post("invoice_save", body)
            onSaved(r["id"].int)
            dismiss()
        } catch { err = wsErr(error); busy = false }
    }
}

/// Money received from a customer: for one invoice, or on account.
struct WSPaymentSheet: View {
    let customerId: Int
    var invoiceId: Int? = nil
    var suggested: Double = 0
    let onDone: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var amount = ""
    @State private var date = Date.now
    @State private var method = "cash"
    @State private var note = ""
    @State private var busy = false
    @State private var err = ""

    var body: some View {
        FormSheet(title: invoiceId == nil ? "دفعة على الحساب" : "سجّل دفعة", busy: busy, err: err, canSave: (wsNumber(amount) ?? 0) > 0, onSave: { Task { await save() } }) {
            Section {
                HStack {
                    TextField("المبلغ", text: $amount).keyboardType(.decimalPad).font(.title2.bold())
                    Text("ر.ع").foregroundStyle(.secondary)
                }
                if suggested > 0.0005 {
                    Button("كل الباقي: \(money(suggested)) ر.ع") { amount = String(format: "%.3f", suggested) }
                }
                DatePicker("التاريخ", selection: $date, in: ...Date.now, displayedComponents: .date)
            }
            Section("الطريقة") {
                Picker("الطريقة", selection: $method) {
                    Text("كاش").tag("cash"); Text("تحويل").tag("bank"); Text("شيك").tag("cheque")
                }
                .pickerStyle(.segmented)
                TextField("ملاحظة (اختياري)", text: $note)
            }
        }
    }

    private func save() async {
        guard let a = wsNumber(amount), a > 0 else { err = "اكتب المبلغ"; return }
        busy = true; err = ""
        var body: [String: Any] = ["customer_id": customerId, "amount": a, "pay_date": ymd(date), "method": method, "note": note.trimmingCharacters(in: .whitespaces)]
        if let i = invoiceId { body["invoice_id"] = i }
        do { try await WSAPI.shared.post("payment_add", body); onDone(); dismiss() }
        catch { err = wsErr(error); busy = false }
    }
}
