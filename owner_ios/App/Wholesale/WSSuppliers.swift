import SwiftUI

/// Supplier bills: everything bought in a batch month from one supplier, due on the 1st of the next month however much has sold.
struct WSSuppliersView: View {
    var isAdmin = true
    @Environment(Toaster.self) private var toaster
    @State private var d: J = J(nil)
    @State private var month = ""
    @State private var paying: WSJBill?
    @State private var renaming: WSJBill?
    @State private var share: WSShareItem?
    @State private var making = ""

    private var months: [String] { d["months"].array.map { $0.string } }
    private var idx: Int { months.firstIndex(of: d["month"].string) ?? 0 }

    var body: some View {
        List {
            if !months.isEmpty {
                Section {
                    HStack {
                        step("chevron.right") { if idx < months.count - 1 { month = months[idx + 1] } }.disabled(idx >= months.count - 1).opacity(idx >= months.count - 1 ? 0.3 : 1)
                        Spacer()
                        Text(wsMonthName(d["month"].string)).font(.headline)
                        Spacer()
                        step("chevron.left") { if idx > 0 { month = months[idx - 1] } }.disabled(idx <= 0).opacity(idx <= 0 ? 0.3 : 1)
                    }
                    .padding(6).background(Color.wsCard, in: Capsule())
                    .listRowBackground(Color.clear).listRowSeparator(.hidden).listRowInsets(EdgeInsets())

                    hero.listRowBackground(Color.clear).listRowSeparator(.hidden).listRowInsets(EdgeInsets(top: 12, leading: 0, bottom: 0, trailing: 0))
                }
            }

            ForEach(Array(d["bills"].array.enumerated()), id: \.offset) { _, b in
                Section { billRows(b) }.wsRows()
            }
            if !d.isNull && d["bills"].array.isEmpty {
                Section { Text(L("ما فيه شحنات هالشهر")).foregroundStyle(Color.wsSub) }.wsRows()
            }

            if !d["open"].array.isEmpty {
                Section {
                    ForEach(Array(d["open"].array.enumerated()), id: \.offset) { _, o in
                        Button { month = o["month"].string } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(o["supplier"].string.isEmpty ? L("بدون اسم مورد") : o["supplier"].string).font(.subheadline.weight(.semibold)).foregroundStyle(Color.wsText)
                                    Text(L("\(wsMonthName(o["month"].string)) · تستحق \(wsDay(o["due_date"].string))")).font(.caption).foregroundStyle(Color.wsSub)
                                }
                                Spacer()
                                VStack(alignment: .trailing, spacing: 1) {
                                    Text(money(o["due"])).font(.subheadline.weight(.bold)).monospacedDigit().foregroundStyle(stateColor(o["state"].string))
                                    Text(stateText(o["state"].string)).font(.caption2).foregroundStyle(stateColor(o["state"].string))
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                } header: {
                    HStack { Text(L("كل اللي عليك للموردين")); Spacer(); Text(money(d["owed"])).monospacedDigit().foregroundStyle(Color.wsWarn) }
                } footer: {
                    Text(L("فاتورة المورد = كل شحنات الشهر (واصلة أو في الطريق)، وتستحق أول الشهر اللي بعده. إذا نفس المورد مكتوب بأكثر من طريقة، اضغط «الاسم» وحط له اسم واحد."))
                }
                .wsRows()
            }
        }
        .listStyle(.insetGrouped)
        .wsListStyle()
        .navigationTitle(L("الموردين"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Color.wsBG, for: .navigationBar)
        .task(id: month) { await load() }
        .refreshable { await load() }
        .sheet(item: $paying) { b in WSSupplierPaySheet(bill: b.j) { toaster.show(L("انسجلت الدفعة")); Task { await load() } } }
        .sheet(item: $renaming) { b in
            WSSupplierRenameSheet(from: b.j["supplier"].string, names: d["suppliers"].array.map { $0.string }) { toaster.show(L("انحفظ")); Task { await load() } }
        }
        .sheet(item: $share) { s in WSShareSheet(items: [s.url]).ignoresSafeArea() }
    }

    private var hero: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L("فاتورة الشهر (كل الموردين)")).font(.subheadline.weight(.semibold)).foregroundStyle(Color.wsHeroText.opacity(0.8))
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(money(d["month_total"])).font(.system(size: 36, weight: .bold, design: .rounded)).monospacedDigit()
                Text(L("ر.ع")).font(.subheadline).opacity(0.8)
            }
            .foregroundStyle(Color.wsHeroText)
            HStack(spacing: 8) {
                chip(L("الشحنات"), "\(d["month_count"].int) · \(shortNumber(d["month_units"].double))")
                chip(L("المدفوع"), money(d["month_paid"]))
                chip(L("الباقي"), money(d["month_due"]))
            }
            Text(L("تستحق \(wsDay(d["due_date"].string))، بغض النظر كم انباع منها")).font(.caption).foregroundStyle(Color.wsHeroText.opacity(0.75))
        }
        .padding(18)
        .background(Color.wsHero, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }

    @ViewBuilder private func billRows(_ b: J) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(b["supplier"].string.isEmpty ? L("بدون اسم مورد") : b["supplier"].string).font(.headline)
                    Text(L("\(b["count"].int) شحنة · \(shortNumber(b["units"].double)) حبة · تستحق \(wsDay(b["due_date"].string))")).font(.caption).foregroundStyle(Color.wsSub)
                }
                Spacer()
                Text(stateText(b["state"].string)).font(.caption.weight(.bold)).padding(.horizontal, 9).padding(.vertical, 3)
                    .foregroundStyle(stateColor(b["state"].string)).background(stateColor(b["state"].string).opacity(0.15), in: Capsule())
            }
            WSRow(title: L("الفاتورة"), value: money(b["total"]))
            if b["paid"].double > 0 { WSRow(title: L("المدفوع"), value: money(b["paid"]), color: .wsGood) }
            WSRow(title: L("الباقي"), value: L("\(money(b["due"])) ر.ع"), strong: true, color: b["due"].double > 0.0005 ? .wsWarn : .wsGood)
            HStack(spacing: 8) {
                if b["due"].double > 0.0005 {
                    Button { paying = WSJBill(j: b) } label: {
                        Text(L("سجّل دفعة")).font(.subheadline.weight(.bold)).frame(maxWidth: .infinity, minHeight: 40)
                            .foregroundStyle(Color.wsOnAcc).background(Color.wsAcc, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(Pressable())
                }
                Button { Task { await shareStatement(b["supplier"].string) } } label: {
                    Group { if making == b["supplier"].string { ProgressView() } else { Text(L("كشف PDF")) } }
                        .font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 40)
                        .foregroundStyle(Color.wsPri).background(Color.wsPriSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(Pressable())
                if isAdmin {
                    Button { renaming = WSJBill(j: b) } label: {
                        Text(L("الاسم")).font(.subheadline.weight(.semibold)).padding(.horizontal, 14).frame(minHeight: 40)
                            .foregroundStyle(Color.wsPri).background(Color.wsPriSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(Pressable())
                }
            }
        }
        .padding(.vertical, 4)
        DisclosureGroup {
            ForEach(Array(b["batches"].array.enumerated()), id: \.offset) { _, x in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(x["number"].string) · \(x["product"].string)").font(.subheadline).lineLimit(1)
                        Text("\(wsDay(x["date"].string)) · \(shortNumber(x["qty"].double)) \(x["unit"].string)").font(.caption).foregroundStyle(Color.wsSub)
                    }
                    Spacer()
                    Text(money(x["total"])).font(.subheadline).monospacedDigit()
                }
            }
            ForEach(Array(b["payments"].array.enumerated()), id: \.offset) { _, p in
                HStack {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.wsGood)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("دفعة · \(wsMethodText(p["method"].string))")).font(.subheadline)
                        Text(wsDay(p["date"].string) + (p["note"].string.isEmpty ? "" : " · \(p["note"].string)")).font(.caption).foregroundStyle(Color.wsSub)
                    }
                    Spacer()
                    Text(money(p["amount"])).font(.subheadline.weight(.semibold)).monospacedDigit().foregroundStyle(Color.wsGood)
                }
                .swipeActions { Button(role: .destructive) { Task { await deletePay(p["id"].int) } } label: { Label(L("حذف"), systemImage: "trash") } }
            }
        } label: {
            Text(L("الشحنات والدفعات")).font(.subheadline).foregroundStyle(Color.wsSub)
        }
    }

    private func stateText(_ s: String) -> String {
        switch s { case "paid": return L("مدفوعة"); case "overdue": return L("متأخرة"); case "soon": return L("قرّب موعدها"); default: return L("مو مستحقة للحين") }
    }
    private func stateColor(_ s: String) -> Color {
        switch s { case "paid": return .wsGood; case "overdue": return .wsBad; case "soon": return .wsWarn; default: return .wsSub }
    }

    private func step(_ icon: String, _ go: @escaping () -> Void) -> some View {
        Button(action: { Haptics.tap(); go() }) {
            Image(systemName: icon).font(.subheadline.weight(.bold)).frame(width: 36, height: 36)
                .foregroundStyle(Color.wsPri).background(Color.wsPriSoft, in: Circle())
        }
        .buttonStyle(.plain)
    }

    private func chip(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.caption2.weight(.semibold)).foregroundStyle(Color.wsHeroText.opacity(0.75))
            Text(value).font(.subheadline.weight(.bold)).monospacedDigit().foregroundStyle(Color.wsHeroText).lineLimit(1).minimumScaleFactor(0.6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(11)
        .background(Color.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 15, style: .continuous))
    }

    private func load() async {
        do { d = try await WSAPI.shared.get("supplier_bills", month.isEmpty ? [:] : ["month": month]) }
        catch { toaster.show(wsErr(error), ok: false) }
    }

    private func deletePay(_ id: Int) async {
        do { try await WSAPI.shared.post("supplier_pay_delete", ["id": id]); toaster.show(L("انحذفت")); await load() }
        catch { toaster.show(wsErr(error), ok: false) }
    }

    private func shareStatement(_ supplier: String) async {
        making = supplier
        defer { making = "" }
        do {
            let r = try await WSAPI.shared.get("supplier_statement", ["supplier": supplier, "format": "html"])
            if let url = await WSPDF.make(html: r["html"].string, name: "Supplier - \(supplier.isEmpty ? "unnamed" : supplier)") { share = WSShareItem(url: url) }
            else { toaster.show(L("ما قدرت أسوي الـ PDF"), ok: false) }
        } catch { toaster.show(wsErr(error), ok: false) }
    }
}

struct WSJBill: Identifiable {
    let j: J
    var id: String { j["key"].string + "|" + j["month"].string }
}

/// "2026-11" → "نوفمبر 2026"
func wsMonthName(_ m: String) -> String {
    let inF = DateFormatter(); inF.dateFormat = "yyyy-MM"; inF.locale = Locale(identifier: "en_US_POSIX")
    guard let d = inF.date(from: m) else { return m }
    let f = DateFormatter(); f.locale = Locale(identifier: WSLang.english ? "en_GB" : "ar"); f.dateFormat = "MMMM yyyy"
    return f.string(from: d)
}

/// Money paid to a supplier for one month's bill.
struct WSSupplierPaySheet: View {
    let bill: J
    let onDone: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var amount = ""
    @State private var date = Date.now
    @State private var method = "bank"
    @State private var note = ""
    @State private var busy = false
    @State private var err = ""

    var body: some View {
        WSSheetScaffold(title: L("دفعة للمورد"), sub: bill["month"].string, onCancel: { dismiss() }) { VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 14) {
                    VStack(spacing: 6) {
                        Text(bill["supplier"].string.isEmpty ? L("بدون اسم مورد") : bill["supplier"].string).font(.caption).foregroundStyle(Color.wsHeroText.opacity(0.75))
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            TextField("0.000", text: $amount).keyboardType(.decimalPad)
                                .font(.system(size: 40, weight: .bold, design: .rounded)).monospacedDigit()
                                .multilineTextAlignment(.center).fixedSize()
                            Text(L("ر.ع")).font(.headline).opacity(0.8)
                        }
                        .foregroundStyle(Color.wsHeroText)
                        Button { amount = String(format: "%.3f", bill["due"].double) } label: {
                            Text(L("كل الباقي · \(money(bill["due"]))")).font(.caption.weight(.semibold)).monospacedDigit()
                                .padding(.horizontal, 12).padding(.vertical, 6)
                                .foregroundStyle(Color.wsOnAcc).background(Color.wsAcc, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                    .frame(maxWidth: .infinity).padding(.vertical, 22)
                    .background(Color.wsHero, in: RoundedRectangle(cornerRadius: 24, style: .continuous))

                    VStack(alignment: .leading, spacing: 12) {
                        WSSegment(options: [("bank", L("تحويل")), ("cash", L("كاش")), ("cheque", L("شيك"))], selection: $method)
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
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func save() async {
        guard let a = wsNumber(amount), a > 0 else { return }
        busy = true; err = ""
        do {
            try await WSAPI.shared.post("supplier_pay", ["supplier": bill["supplier"].string, "month": bill["month"].string, "amount": a,
                                                         "pay_date": ymd(date), "method": method, "note": note.trimmingCharacters(in: .whitespaces)])
            Haptics.notify(.success); onDone(); dismiss()
        } catch { err = wsErr(error); busy = false }
    }
}

/// One name for a supplier written several ways.
struct WSSupplierRenameSheet: View {
    let from: String
    let names: [String]
    let onDone: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var to = ""
    @State private var busy = false
    @State private var err = ""

    var body: some View {
        WSFormSheet(title: L("اسم المورد"), busy: busy, err: err, canSave: !to.trimmingCharacters(in: .whitespaces).isEmpty, onSave: { Task { await save() } }) {
            Section {
                TextField(L("اسم المورد"), text: $to)
            } footer: { Text(L("كل الشحنات والدفعات المكتوبة «\(from.isEmpty ? "بدون اسم" : from)» بتنتقل للاسم الجديد. لو اخترت اسم مورد موجود، ينضمون في فاتورة وحدة.")) }
            let others = names.filter { $0 != from }
            if !others.isEmpty {
                Section(L("موردين موجودين")) {
                    ForEach(others, id: \.self) { n in
                        Button { to = n } label: {
                            HStack { Text(n).foregroundStyle(Color.wsText); Spacer(); if to == n { Image(systemName: "checkmark").foregroundStyle(Color.wsPri) } }
                        }
                    }
                }
            }
        }
        .onAppear { to = from }
    }

    private func save() async {
        busy = true; err = ""
        do { try await WSAPI.shared.post("supplier_rename", ["from": from, "to": to.trimmingCharacters(in: .whitespaces)]); onDone(); dismiss() }
        catch { err = wsErr(error); busy = false }
    }
}
