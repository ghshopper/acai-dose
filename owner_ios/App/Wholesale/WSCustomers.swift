import SwiftUI

/// Wholesale customers with what each one owes.
struct WSCustomersView: View {
    @Environment(Toaster.self) private var toaster
    @State private var all: [J] = []
    @State private var loaded = false
    @State private var q = ""
    @State private var owingOnly = false
    @State private var adding = false

    private var list: [J] {
        let s = q.trimmingCharacters(in: .whitespaces).lowercased()
        return all.filter { c in
            if owingOnly && c["balance"].double <= 0.0005 { return false }
            if s.isEmpty { return true }
            return c["name"].string.lowercased().contains(s) || c["phone"].string.contains(s)
        }
    }

    var body: some View {
        List {
            Section {
                let owed = all.reduce(0.0) { $0 + max(0, $1["balance"].double) }
                if owed > 0 {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L("المجموع على الزباين")).font(.subheadline).foregroundStyle(Color.wsHeroText.opacity(0.8))
                            Text(L("\(all.filter { $0["balance"].double > 0.0005 }.count) زبون عليهم")).font(.caption).foregroundStyle(Color.wsHeroText.opacity(0.7))
                        }
                        Spacer()
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            Text(money(owed)).font(.system(size: 26, weight: .bold, design: .rounded)).monospacedDigit()
                            Text(L("ر.ع")).font(.caption).opacity(0.8)
                        }
                        .foregroundStyle(Color.wsHeroText)
                    }
                    .padding(16).background(Color.wsHero, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                    .listRowBackground(Color.clear).listRowSeparator(.hidden).listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 10, trailing: 0))
                }
                WSSegment(options: [(false, L("الكل")), (true, L("عليهم فلوس"))], selection: $owingOnly)
                    .listRowBackground(Color.clear).listRowSeparator(.hidden).listRowInsets(EdgeInsets())
            }
            Section {
                if loaded && list.isEmpty { EmptyNote(text: L("ما فيه زباين"), icon: "person.2").listRowBackground(Color.clear).listRowSeparator(.hidden) }
                ForEach(list, id: \.self) { c in
                    NavigationLink { WSCustomerDetail(customerId: c["id"].int) } label: { row(c) }
                }
            }
            .wsRows()
        }
        .listStyle(.insetGrouped)
        .wsListStyle()
        .navigationTitle(L("الزباين"))
        .searchable(text: $q, prompt: L("الاسم أو الرقم"))
        .toolbar { ToolbarItem(placement: .topBarTrailing) { Button { adding = true } label: { Image(systemName: "person.badge.plus") } } }
        .task { await load() }
        .refreshable { await load() }
        .sheet(isPresented: $adding) { WSCustomerEditor(existing: nil) { _ in toaster.show(L("انضاف الزبون")); Task { await load() } } }
    }

    private func load() async {
        do { all = try await WSAPI.shared.get("customers")["customers"].array; loaded = true }
        catch { toaster.show(wsErr(error), ok: false) }
    }

    private func row(_ c: J) -> some View {
        let name = c["name"].string
        return HStack(spacing: 12) {
            WSAvatar(name: name, size: 40)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(name).font(.subheadline.weight(.semibold)).lineLimit(1)
                    if !c["active"].bool { Tag(text: L("موقف"), bg: Color.gray.opacity(0.2), fg: .gray) }
                }
                if !c["phone"].string.isEmpty { Text(c["phone"].string).font(.caption).foregroundStyle(Color.wsSub).environment(\.layoutDirection, .leftToRight) }
            }
            Spacer()
            let b = c["balance"].double
            VStack(alignment: .trailing, spacing: 1) {
                Text(money(abs(b))).font(.subheadline.weight(.bold)).monospacedDigit().foregroundStyle(b > 0.0005 ? Color.wsWarn : (b < -0.0005 ? Color.wsGood : Color.wsSub))
                Text(abs(b) < 0.0005 ? L("صافي") : (b < 0 ? L("له") : L("عليه"))).font(.caption2).foregroundStyle(Color.wsSub)
            }
        }
        .padding(.vertical, 2)
    }
}

/// One customer: balance, statement (invoices and payments with a running balance), and actions.
struct WSCustomerDetail: View {
    let customerId: Int
    @Environment(Toaster.self) private var toaster
    @State private var st: J = J(nil)
    @State private var editing = false
    @State private var paying = false
    @State private var newInvoice = false
    @State private var openInvoice: WSInvoiceRef?
    @State private var share: WSShareItem?
    @State private var making = false
    @State private var limited = false
    @State private var from = Calendar.current.date(byAdding: .month, value: -3, to: .now) ?? .now
    @State private var to = Date.now
    @State private var askDelete = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let c = st["customer"]
        List {
            if st.isNull {
                Section { HStack { Spacer(); ProgressView(); Spacer() } }
            } else {
                Section {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack(spacing: 12) {
                            Text(String(c["name"].string.prefix(1))).font(.title3.bold()).foregroundStyle(Color.wsHero)
                                .frame(width: 46, height: 46).background(Color.wsHeroText, in: Circle())
                            VStack(alignment: .leading, spacing: 2) {
                                Text(c["name"].string).font(.headline)
                                if !c["phone"].string.isEmpty || !c["address"].string.isEmpty {
                                    Text([c["phone"].string, c["address"].string].filter { !$0.isEmpty }.joined(separator: " · "))
                                        .font(.caption).opacity(0.75).lineLimit(1)
                                }
                            }
                        }
                        VStack(alignment: .leading, spacing: 0) {
                            Text(abs(c["balance"].double) < 0.0005 ? L("الحساب صافي") : (c["balance"].double < 0 ? L("له عندك") : L("عليه"))).font(.subheadline).opacity(0.8)
                            HStack(alignment: .firstTextBaseline, spacing: 5) {
                                Text(money(abs(c["balance"].double))).font(.system(size: 36, weight: .bold, design: .rounded)).monospacedDigit()
                                Text(L("ر.ع")).font(.subheadline).opacity(0.8)
                            }
                        }
                    }
                    .foregroundStyle(Color.wsHeroText)
                    .padding(18).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.wsHero, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                    .listRowBackground(Color.clear).listRowSeparator(.hidden).listRowInsets(EdgeInsets())
                    HStack(spacing: 8) {
                        action("doc.badge.plus", L("فاتورة")) { newInvoice = true }
                        action("banknote", L("دفعة")) { paying = true }
                        if !c["phone"].string.isEmpty {
                            action("message.fill", L("واتساب")) {
                                openURL(waLink(c["phone"].string, text: L("السلام عليكم، رصيد حسابكم عندنا: \(money(c["balance"])) ر.ع")))
                            }
                        }
                        action("pencil", L("تعديل")) { editing = true }
                    }
                    .listRowBackground(Color.clear).listRowSeparator(.hidden).listRowInsets(EdgeInsets(top: 10, leading: 0, bottom: 0, trailing: 0))
                }

                Section {
                    Toggle(L("فترة محددة"), isOn: $limited)
                    if limited {
                        DatePicker(L("من"), selection: $from, displayedComponents: .date)
                        DatePicker(L("إلى"), selection: $to, in: from..., displayedComponents: .date)
                    }
                    Button { Task { await shareStatement() } } label: {
                        HStack {
                            Label(L("شارك كشف الحساب PDF"), systemImage: "square.and.arrow.up")
                            Spacer()
                            if making { ProgressView() }
                        }
                    }
                    .disabled(making)
                } header: { Text(L("كشف الحساب")) }
                .wsRows()

                Section {
                    row(L("رصيد سابق"), "", money(st["opening"]), bold: true)
                    ForEach(st["rows"].array, id: \.self) { r in
                        if r["kind"].string == "invoice" {
                            Button { openInvoice = WSInvoiceRef(id: r["invoice_id"].int) } label: {
                                row(L("فاتورة \(r["ref"].string)"), wsDay(r["date"].string), "+ \(money(r["debit"]))", balance: money(r["balance"]))
                            }
                            .buttonStyle(.plain)
                        } else {
                            let refText: String = r["ref"].string.isEmpty ? "" : " (\(r["ref"].string))"
                            row(L("دفعة · \(wsMethodText(r["method"].string))\(refText)"),
                                wsDay(r["date"].string), "− \(money(r["credit"]))", balance: money(r["balance"]), good: true)
                        }
                    }
                    row(L("الرصيد الحين"), "", money(st["closing"]), bold: true)
                } header: {
                    Text(L("الحركات"))
                } footer: {
                    Text(L("المجموع: فواتير \(money(st["debit"])) · دفعات \(money(st["credit"]))"))
                }
                .wsRows()

                if !c["notes"].string.isEmpty { Section(L("ملاحظات")) { Text(c["notes"].string) }.wsRows() }
            }
        }
        .listStyle(.insetGrouped)
        .wsListStyle()
        .toolbarBackground(Color.wsBG, for: .navigationBar)
        .navigationTitle(c["name"].string)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: "\(limited)\(ymd(from))\(ymd(to))") { await load() }
        .refreshable { await load() }
        .sheet(isPresented: $editing) {
            WSCustomerEditor(existing: c, onDeleted: { dismiss() }) { _ in toaster.show(L("انحفظ")); Task { await load() } }
        }
        .sheet(isPresented: $paying) {
            WSPaymentSheet(customerId: customerId) { toaster.show(L("انسجلت الدفعة")); Task { await load() } }
        }
        .sheet(isPresented: $newInvoice) {
            WSInvoiceEditor(existing: nil, presetCustomer: customerId) { id, share in
                toaster.show(L("انحفظت الفاتورة"))
                Task { @MainActor in await load(); try? await Task.sleep(for: .milliseconds(650)); openInvoice = WSInvoiceRef(id: id, share: share) }
            }
        }
        .sheet(item: $openInvoice, onDismiss: { Task { await load() } }) { r in NavigationStack { WSInvoiceDetail(invoiceId: r.id, autoShare: r.share) } }
        .sheet(item: $share) { s in WSShareSheet(items: [s.url]).ignoresSafeArea() }
    }

    private var query: [String: String] {
        var q = ["id": String(customerId)]
        if limited { q["from"] = ymd(from); q["to"] = ymd(to) }
        return q
    }

    private func load() async {
        do { st = try await WSAPI.shared.get("statement", query) }
        catch { toaster.show(wsErr(error), ok: false) }
    }

    private func shareStatement() async {
        making = true
        defer { making = false }
        var q = query; q["format"] = "html"
        do {
            let r = try await WSAPI.shared.get("statement", q)
            let name = "Statement - \(st["customer"]["name"].string)"
            if let url = await WSPDF.make(html: r["html"].string, name: name) { share = WSShareItem(url: url) }
            else { toaster.show(L("ما قدرت أسوي الـ PDF"), ok: false) }
        } catch { toaster.show(wsErr(error), ok: false) }
    }

    private func action(_ icon: String, _ title: String, _ go: @escaping () -> Void) -> some View {
        Button(action: go) {
            VStack(spacing: 4) {
                Image(systemName: icon).font(.title3)
                Text(title).font(.caption.weight(.semibold))
            }
            .frame(maxWidth: .infinity).padding(.vertical, 12)
            .background(Color.wsCard, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .foregroundStyle(Color.wsPri)
        }
        .buttonStyle(Pressable())
    }

    private func row(_ title: String, _ date: String, _ amount: String, balance: String = "", bold: Bool = false, good: Bool = false) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(bold ? .body.weight(.bold) : .subheadline.weight(.semibold))
                if !date.isEmpty { Text(date).font(.caption).foregroundStyle(Color.wsSub) }
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 1) {
                Text(amount).monospacedDigit().font(bold ? .body.weight(.bold) : .subheadline).foregroundStyle(good ? Color.wsGood : Color.wsText)
                if !balance.isEmpty { Text(balance).font(.caption).monospacedDigit().foregroundStyle(Color.wsSub) }
            }
        }
        .contentShape(Rectangle())
    }
}

/// Add or change a wholesale customer (with their balance from before this system).
struct WSCustomerEditor: View {
    let existing: J?
    var onDeleted: (() -> Void)? = nil
    let onSaved: (Int) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(Toaster.self) private var toaster
    @State private var name = ""
    @State private var phone = ""
    @State private var address = ""
    @State private var cr = ""
    @State private var notes = ""
    @State private var opening = ""
    @State private var active = true
    @State private var busy = false
    @State private var err = ""
    @State private var askDelete = false

    var body: some View {
        WSFormSheet(title: existing == nil ? L("زبون جديد") : L("عدّل الزبون"), busy: busy, err: err, canSave: !name.trimmingCharacters(in: .whitespaces).isEmpty, onSave: { Task { await save() } }) {
            Section {
                TextField(L("اسم الزبون أو المحل"), text: $name)
                TextField(L("رقم الجوال"), text: $phone).keyboardType(.phonePad)
                TextField(L("العنوان أو الموقع"), text: $address)
                TextField(L("السجل التجاري (اختياري)"), text: $cr)
            }
            Section {
                HStack {
                    Text(L("رصيد سابق")).foregroundStyle(.secondary)
                    TextField("0", text: $opening).keyboardType(.numbersAndPunctuation).multilineTextAlignment(.trailing)
                    Text(L("ر.ع")).foregroundStyle(.secondary)
                }
                TextField(L("ملاحظات"), text: $notes, axis: .vertical).lineLimit(1...4)
            } footer: { Text(L("الرصيد السابق: اللي عليه من قبل هذا النظام. اكتبه بالسالب (مثل ‎-5‎) إذا هو اللي له عندك.")) }
            if existing != nil {
                Section {
                    Toggle(L("زبون شغّال"), isOn: $active)
                    Button(L("احذف الزبون"), role: .destructive) { askDelete = true }
                } footer: { Text(L("الزبون اللي عنده فواتير ما ينحذف، وقّفه بدال.")) }
            }
        }
        .onAppear {
            guard let e = existing else { return }
            name = e["name"].string; phone = e["phone"].string; address = e["address"].string; cr = e["cr_no"].string
            notes = e["notes"].string; active = e["active"].bool
            opening = abs(e["opening_balance"].double) > 0.0005 ? shortNumber(e["opening_balance"].double) : ""
        }
        .confirmationDialog(L("تحذف الزبون؟"), isPresented: $askDelete, titleVisibility: .visible) {
            Button(L("احذف"), role: .destructive) { Task { await delete() } }
            Button(L("رجوع"), role: .cancel) {}
        }
    }

    private func save() async {
        busy = true; err = ""
        var body: [String: Any] = ["name": name.trimmingCharacters(in: .whitespaces), "phone": phone.trimmingCharacters(in: .whitespaces),
                                   "address": address.trimmingCharacters(in: .whitespaces), "cr_no": cr.trimmingCharacters(in: .whitespaces),
                                   "notes": notes.trimmingCharacters(in: .whitespacesAndNewlines), "opening_balance": wsNumber(opening.replacingOccurrences(of: "−", with: "-")) ?? 0,
                                   "active": active]
        if let e = existing { body["id"] = e["id"].int }
        do {
            let r = try await WSAPI.shared.post("customer_save", body)
            onSaved(r["id"].int)
            dismiss()
        } catch { err = wsErr(error); busy = false }
    }

    private func delete() async {
        guard let e = existing else { return }
        do {
            try await WSAPI.shared.post("customer_delete", ["id": e["id"].int])
            toaster.show(L("انحذف الزبون"))
            dismiss()
            onDeleted?()
        } catch { err = wsErr(error) }
    }
}
