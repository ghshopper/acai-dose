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
                WSSegment(options: [(false, L("الكل")), (true, L("غير مدفوعة"))], selection: $openOnly)
                    .listRowBackground(Color.clear).listRowSeparator(.hidden).listRowInsets(EdgeInsets())
                if openOnly && !list.isEmpty {
                    HStack {
                        Text(L("الباقي على الزباين")).font(.subheadline).foregroundStyle(Color.wsHeroText.opacity(0.8))
                        Spacer()
                        Text(L("\(money(list.reduce(0.0) { $0 + $1["due"].double })) ر.ع")).font(.headline).monospacedDigit().foregroundStyle(Color.wsHeroText)
                    }
                    .padding(16).background(Color.wsHero, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .listRowBackground(Color.clear).listRowSeparator(.hidden).listRowInsets(EdgeInsets(top: 10, leading: 0, bottom: 0, trailing: 0))
                }
            }
            Section {
                if loaded && list.isEmpty { EmptyNote(text: openOnly ? L("كل الفواتير مدفوعة") : L("ما فيه فواتير"), icon: "doc.text").listRowBackground(Color.clear).listRowSeparator(.hidden) }
                ForEach(list, id: \.self) { inv in
                    Button { openInvoice = WSInvoiceRef(id: inv["id"].int) } label: { WSInvoiceRow(inv: inv) }.buttonStyle(.plain)
                }
            }
            .wsRows()
        }
        .listStyle(.insetGrouped)
        .wsListStyle()
        .navigationTitle(L("الفواتير"))
        .searchable(text: $q, prompt: L("رقم الفاتورة أو الزبون"))
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { Button { newInvoice = true } label: { Image(systemName: "plus.circle.fill").font(.title3) } }
        }
        .task(id: openOnly) { await load() }
        .refreshable { await load() }
        .sheet(isPresented: $newInvoice) {
            WSInvoiceEditor(existing: nil) { id, share in
                toaster.show(L("انحفظت الفاتورة"))
                Task { @MainActor in await load(); try? await Task.sleep(for: .milliseconds(650)); openInvoice = WSInvoiceRef(id: id, share: share) }
            }
        }
        .sheet(item: $openInvoice, onDismiss: { Task { await load() } }) { r in
            NavigationStack { WSInvoiceDetail(invoiceId: r.id, autoShare: r.share) }
        }
    }

    private func load() async {
        do {
            let r = try await WSAPI.shared.get("invoices", openOnly ? ["state": "open"] : [:])
            all = r["invoices"].array; loaded = true
        } catch { toaster.show(wsErr(error), ok: false) }
    }
}

/// One invoice: the total on top, quick actions, lines, payments, delivery, and the rest.
struct WSInvoiceDetail: View {
    let invoiceId: Int
    var autoShare = false
    @Environment(Toaster.self) private var toaster
    @Environment(\.dismiss) private var dismiss
    @State private var inv: J = J(nil)
    @State private var editing = false
    @State private var paying = false
    @State private var share: WSShareItem?
    @State private var making = false
    @State private var askVoid = false
    @State private var shared = false

    var body: some View {
        let state = inv["state"].string
        List {
            if inv.isNull {
                Section { HStack { Spacer(); ProgressView(); Spacer() } }.listRowBackground(Color.clear).listRowSeparator(.hidden)
            } else {
                Section {
                    hero(state).listRowBackground(Color.clear).listRowSeparator(.hidden).listRowInsets(EdgeInsets())
                    HStack(spacing: 8) {
                        quick(making ? "hourglass" : "doc.richtext", "PDF") { Task { await sharePDF() } }
                        let phone = inv["customer_info"]["phone"].string
                        if !phone.isEmpty {
                            quick("message.fill", L("واتساب")) { openURL(waLink(phone, text: L("فاتورة \(inv["number"].string) · \(money(inv["total"])) ر.ع\n\(viewLink)"))) }
                        }
                        if state == "partial" || state == "unpaid" { quick("banknote.fill", L("دفعة")) { paying = true } }
                        if state != "void" { quick("pencil", L("تعديل")) { editing = true } }
                    }
                    .listRowBackground(Color.clear).listRowSeparator(.hidden).listRowInsets(EdgeInsets(top: 10, leading: 0, bottom: 0, trailing: 0))
                }

                if state != "void" {
                    Section {
                        WSSegment(options: [("pending", L("ما انوصلت")), ("out", L("في الطريق")), ("delivered", L("انوصلت"))],
                                  selection: Binding(get: { inv["delivery_status"].string.isEmpty ? "pending" : inv["delivery_status"].string },
                                                     set: { k in Task { await setDelivery(k) } }))
                    } header: { Text(L("التوصيل")) }
                    .wsRows()
                }

                Section {
                    ForEach(inv["items"].array, id: \.self) { x in
                        HStack(alignment: .top) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(x["name"].string).font(.subheadline.weight(.semibold))
                                Text("\(shortNumber(x["qty"].double)) \(x["unit"].string) × \(money(x["price"]))")
                                    .font(.caption).foregroundStyle(Color.wsSub).monospacedDigit()
                            }
                            Spacer()
                            Text(money(x["line_total"])).monospacedDigit().font(.subheadline.weight(.bold))
                        }
                    }
                    VStack(spacing: 8) {
                        if inv["discount"].double > 0 || (inv["charge_delivery"].bool && inv["delivery_fee"].double > 0) {
                            WSRow(title: L("المجموع"), value: money(inv["subtotal"]))
                        }
                        if inv["discount"].double > 0 { WSRow(title: L("الخصم"), value: "− " + money(inv["discount"]), color: .wsGood) }
                        if inv["charge_delivery"].bool && inv["delivery_fee"].double > 0 { WSRow(title: L("التوصيل"), value: money(inv["delivery_fee"])) }
                        WSRow(title: L("الإجمالي"), value: L("\(money(inv["total"])) ر.ع"), strong: true)
                        if state == "partial" || state == "unpaid" {
                            WSRow(title: L("المدفوع"), value: money(inv["paid"]))
                            WSRow(title: L("الباقي"), value: L("\(money(inv["due"])) ر.ع"), strong: true, color: .wsWarn)
                        }
                    }
                    .padding(.vertical, 4)
                } header: { Text(L("الأصناف")) }
                .wsRows()

                Section {
                    if inv["payments"].array.isEmpty {
                        Text(L("ما فيه دفعات")).font(.subheadline).foregroundStyle(Color.wsSub)
                    }
                    ForEach(inv["payments"].array, id: \.self) { p in
                        HStack(spacing: 12) {
                            Image(systemName: "checkmark").font(.caption.weight(.bold)).foregroundStyle(Color.wsGood)
                                .frame(width: 30, height: 30).background(Color.wsGood.opacity(0.14), in: Circle())
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(wsMethodText(p["method"].string)) · \(wsDay(p["pay_date"].string))").font(.subheadline.weight(.semibold))
                                if !p["note"].string.isEmpty { Text(p["note"].string).font(.caption).foregroundStyle(Color.wsSub) }
                            }
                            Spacer()
                            Text(money(p["amount"])).monospacedDigit().foregroundStyle(Color.wsGood).bold()
                        }
                        .swipeActions {
                            Button(role: .destructive) { Task { await deletePayment(p["id"].int) } } label: { Label(L("حذف"), systemImage: "trash") }
                        }
                    }
                } header: { Text(L("الدفعات")) } footer: {
                    if !inv["payments"].array.isEmpty { Text(L("اسحب الدفعة لليسار عشان تحذفها")) }
                }
                .wsRows()

                if !inv["notes"].string.isEmpty {
                    Section(L("ملاحظات")) { Text(inv["notes"].string).font(.subheadline) }.wsRows()
                }

                if state != "void" {
                    Section {
                        WSRow(title: L("التكلفة"), value: money(inv["cost"]))
                        WSRow(title: L("الربح"), value: L("\(money(inv["profit"])) ر.ع"), strong: true, color: inv["profit"].double >= 0 ? .wsGood : .wsBad)
                    } header: { Label(L("لك بس"), systemImage: "eye.slash") } footer: {
                        Text(inv["delivery_fee"].double > 0 && !inv["charge_delivery"].bool ? L("التكلفة فيها رسوم التوصيل \(money(inv["delivery_fee"])) اللي ما انحسبت على الزبون. ما يطلع في الفاتورة.") : L("ما يطلع في الفاتورة اللي توصل للزبون."))
                    }
                    .wsRows()
                }

                Section {
                    Button { UIPasteboard.general.string = viewLink; toaster.show(L("انسخ الرابط")) } label: { Label(L("انسخ رابط الفاتورة"), systemImage: "link") }
                    if state != "void" {
                        Button(role: .destructive) { askVoid = true } label: { Label(L("ألغِ الفاتورة"), systemImage: "xmark.circle") }.foregroundStyle(Color.wsBad)
                    }
                } footer: { if state != "void" { Text(L("الفاتورة الملغية تبقى برقمها ومكتوب عليها VOID، وما تنحسب على الزبون.")) } }
                .wsRows()
            }
        }
        .listStyle(.insetGrouped)
        .wsListStyle()
        .navigationTitle(inv["number"].string)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Color.wsBG, for: .navigationBar)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button(L("تم")) { dismiss() } } }
        .task {
            await load()
            if autoShare && !shared && !inv.isNull { shared = true; await sharePDF() }
        }
        .refreshable { await load() }
        .sheet(isPresented: $editing) {
            WSInvoiceEditor(existing: inv) { _, share in toaster.show(L("انحفظ التعديل")); Task { await load(); if share { await sharePDF() } } }
        }
        .sheet(isPresented: $paying) {
            WSPaymentSheet(customerId: inv["customer_id"].int, invoiceId: invoiceId, suggested: inv["due"].double) {
                toaster.show(L("انسجلت الدفعة")); Task { await load() }
            }
        }
        .sheet(item: $share) { s in WSShareSheet(items: [s.url]).ignoresSafeArea() }
        .confirmationDialog(L("تلغي الفاتورة \(inv["number"].string)؟"), isPresented: $askVoid, titleVisibility: .visible) {
            Button(L("ألغها"), role: .destructive) { Task { await voidIt() } }
            Button(L("رجوع"), role: .cancel) {}
        }
    }

    private var viewLink: String { "\(SharedStore.site)/api/wholesale.php?a=view&t=\(inv["token"].string)" }

    private func hero(_ state: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(inv["number"].string).font(.subheadline.weight(.semibold)).monospacedDigit().environment(\.layoutDirection, .leftToRight)
                    .foregroundStyle(Color.wsHeroText.opacity(0.8))
                Spacer()
                Text(wsStateText(state)).font(.caption.weight(.bold)).padding(.horizontal, 10).padding(.vertical, 4)
                    .foregroundStyle(state == "paid" ? Color.wsOnAcc : Color.wsHeroText)
                    .background(state == "paid" ? Color.wsGood : (state == "void" ? Color.white.opacity(0.15) : Color.wsAcc.opacity(0.9)), in: Capsule())
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(inv["customer"].string).font(.headline).foregroundStyle(Color.wsHeroText)
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(money(state == "partial" || state == "unpaid" ? inv["due"] : inv["total"]))
                        .font(.system(size: 36, weight: .bold, design: .rounded)).monospacedDigit().strikethrough(state == "void")
                    Text(state == "partial" || state == "unpaid" ? L("ر.ع باقي") : L("ر.ع")).font(.subheadline).opacity(0.8)
                }
                .foregroundStyle(Color.wsHeroText)
            }
            HStack(spacing: 8) {
                chip(L("التاريخ"), wsDay(inv["issue_date"].string))
                chip(L("الاستحقاق"), inv["due_date"].isNull ? L("عند الاستلام") : wsDay(inv["due_date"].string))
                if state == "partial" || state == "unpaid" { chip(L("الإجمالي"), money(inv["total"])) }
            }
        }
        .padding(18)
        .background(Color.wsHero, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }

    private func chip(_ t: String, _ v: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(t).font(.caption2).foregroundStyle(Color.wsHeroText.opacity(0.7))
            Text(v).font(.caption.weight(.semibold)).monospacedDigit().foregroundStyle(Color.wsHeroText).lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(Color.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func quick(_ icon: String, _ title: String, _ go: @escaping () -> Void) -> some View {
        Button(action: go) {
            VStack(spacing: 5) {
                Image(systemName: icon).font(.headline)
                Text(title).font(.caption.weight(.semibold))
            }
            .frame(maxWidth: .infinity).padding(.vertical, 12)
            .foregroundStyle(Color.wsPri)
            .background(Color.wsCard, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(Pressable())
        .disabled(making && title == "PDF")
    }

    private func load() async {
        do { inv = try await WSAPI.shared.get("invoice", ["id": String(invoiceId)]) }
        catch { toaster.show(wsErr(error), ok: false) }
    }

    private func sharePDF() async {
        guard !making else { return }
        making = true
        defer { making = false }
        do {
            let r = try await WSAPI.shared.get("invoice", ["id": String(invoiceId), "format": "html"])
            if let url = await WSPDF.make(html: r["html"].string, name: r["number"].string) { share = WSShareItem(url: url) }
            else { toaster.show(L("ما قدرت أسوي الـ PDF"), ok: false) }
        } catch { toaster.show(wsErr(error), ok: false) }
    }

    private func deletePayment(_ id: Int) async {
        do { try await WSAPI.shared.post("payment_delete", ["id": id]); toaster.show(L("انحذفت الدفعة")); await load() }
        catch { toaster.show(wsErr(error), ok: false) }
    }

    private func setDelivery(_ k: String) async {
        do { inv = try await WSAPI.shared.post("delivery_set", ["id": invoiceId, "delivery_status": k]); Haptics.tap() }
        catch { toaster.show(wsErr(error), ok: false) }
    }

    private func voidIt() async {
        do { inv = try await WSAPI.shared.post("invoice_void", ["id": invoiceId]); toaster.show(L("انلغت الفاتورة")) }
        catch { toaster.show(wsErr(error), ok: false) }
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
        WSSheetScaffold(title: invoiceId == nil ? L("دفعة على الحساب") : L("سجّل دفعة"), onCancel: { dismiss() }) { VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 14) {
                    VStack(spacing: 6) {
                        Text(L("المبلغ")).font(.caption).foregroundStyle(Color.wsHeroText.opacity(0.75))
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            TextField("0.000", text: $amount).keyboardType(.decimalPad)
                                .font(.system(size: 40, weight: .bold, design: .rounded)).monospacedDigit()
                                .multilineTextAlignment(.center).fixedSize()
                            Text(L("ر.ع")).font(.headline).opacity(0.8)
                        }
                        .foregroundStyle(Color.wsHeroText)
                        if suggested > 0.0005 {
                            Button { amount = String(format: "%.3f", suggested) } label: {
                                Text(L("كل الباقي · \(money(suggested))")).font(.caption.weight(.semibold)).monospacedDigit()
                                    .padding(.horizontal, 12).padding(.vertical, 6)
                                    .foregroundStyle(Color.wsOnAcc).background(Color.wsAcc, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .frame(maxWidth: .infinity).padding(.vertical, 22)
                    .background(Color.wsHero, in: RoundedRectangle(cornerRadius: 24, style: .continuous))

                    VStack(alignment: .leading, spacing: 12) {
                        WSSegment(options: [("cash", L("كاش")), ("bank", L("تحويل")), ("cheque", L("شيك"))], selection: $method)
                        HStack {
                            Label(L("التاريخ"), systemImage: "calendar").font(.subheadline).foregroundStyle(Color.wsSub)
                            Spacer()
                            DatePicker("", selection: $date, in: ...Date.now, displayedComponents: .date).labelsHidden()
                        }
                        TextField(L("ملاحظة (اختياري)"), text: $note).wsWell()
                    }
                    .wsCard()
                    if !err.isEmpty { Text(err).font(.subheadline.weight(.semibold)).foregroundStyle(Color.wsBad) }
                }
                .padding(.horizontal, 16).padding(.top, 6)
            }
            .scrollDismissesKeyboard(.interactively)
            WSBottomBar { WSMainButton(title: L("سجّل الدفعة"), busy: busy, enabled: (wsNumber(amount) ?? 0) > 0) { Task { await save() } } }
        } }
        .background(Color.wsBG.ignoresSafeArea())
        .foregroundStyle(Color.wsText)
        .tint(.wsPri)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func save() async {
        guard let a = wsNumber(amount), a > 0 else { err = L("اكتب المبلغ"); return }
        busy = true; err = ""
        var body: [String: Any] = ["customer_id": customerId, "amount": a, "pay_date": ymd(date), "method": method, "note": note.trimmingCharacters(in: .whitespaces)]
        if let i = invoiceId { body["invoice_id"] = i }
        do { try await WSAPI.shared.post("payment_add", body); Haptics.notify(.success); onDone(); dismiss() }
        catch { err = wsErr(error); busy = false }
    }
}
