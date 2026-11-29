import SwiftUI

/// One month: sales, profit, what came in, best customers and products. Share it as an Excel (CSV) file.
struct WSReportView: View {
    @Environment(Toaster.self) private var toaster
    @State private var month = Calendar.current.date(from: Calendar.current.dateComponents([.year, .month], from: .now)) ?? .now
    @State private var r: J = J(nil)
    @State private var share: WSShareItem?
    @State private var making = false
    @State private var goCustomer: WSInvoiceRef?

    private var from: String { ymd(month) }
    private var to: String { ymd(Calendar.current.date(byAdding: DateComponents(month: 1, day: -1), to: month) ?? month) }
    private var isNow: Bool { Calendar.current.isDate(month, equalTo: .now, toGranularity: .month) }
    private var monthName: String {
        let f = DateFormatter(); f.locale = Locale(identifier: WSLang.english ? "en_GB" : "ar"); f.dateFormat = "MMMM yyyy"; return f.string(from: month)
    }

    var body: some View {
        let t = r["totals"]
        List {
            Section {
                HStack {
                    step("chevron.right") { shift(-1) }
                    Spacer()
                    Text(monthName).font(.headline)
                    Spacer()
                    step("chevron.left") { shift(1) }.disabled(isNow).opacity(isNow ? 0.3 : 1)
                }
                .padding(6)
                .background(Color.wsCard, in: Capsule())
                .listRowBackground(Color.clear).listRowSeparator(.hidden).listRowInsets(EdgeInsets())

                VStack(alignment: .leading, spacing: 12) {
                    Text(L("مبيعات الشهر")).font(.subheadline.weight(.semibold)).foregroundStyle(Color.wsHeroText.opacity(0.8))
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Text(money(t["invoiced"])).font(.system(size: 36, weight: .bold, design: .rounded)).monospacedDigit()
                        Text(L("ر.ع")).font(.subheadline).opacity(0.8)
                    }
                    .foregroundStyle(Color.wsHeroText)
                    HStack(spacing: 8) {
                        chip(L("الربح"), money(t["profit"]))
                        chip(L("الهامش"), "\(shortNumber(t["margin"].double))%")
                        chip(L("التحصيل"), money(t["collected"]))
                    }
                    Text(L("\(t["count"].int) فاتورة · التكلفة \(money(t["cost"]))\(t["discount"].double > 0 ? " · خصم \(money(t["discount"]))" : "")"))
                        .font(.caption).foregroundStyle(Color.wsHeroText.opacity(0.7)).monospacedDigit()
                }
                .padding(18)
                .background(Color.wsHero, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                .listRowBackground(Color.clear).listRowSeparator(.hidden).listRowInsets(EdgeInsets(top: 12, leading: 0, bottom: 0, trailing: 0))
            }

            let custs = r["customers"].array
            let maxC = max(1, custs.map { $0["sales"].double }.max() ?? 1)
            Section {
                if !r.isNull && custs.isEmpty { Text(L("ما فيه فواتير هالشهر")).font(.subheadline).foregroundStyle(Color.wsSub) }
                ForEach(Array(custs.enumerated()), id: \.offset) { i, c in
                    Button { goCustomer = WSInvoiceRef(id: c["id"].int) } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 10) {
                                Text("\(i + 1)").font(.caption.weight(.bold)).monospacedDigit().foregroundStyle(Color.wsSub).frame(width: 18)
                                Text(c["name"].string).font(.subheadline.weight(.semibold)).foregroundStyle(Color.wsText).lineLimit(1)
                                Spacer()
                                Text(money(c["sales"])).font(.subheadline.weight(.bold)).monospacedDigit().foregroundStyle(Color.wsText)
                            }
                            HStack(spacing: 4) {
                                Text(L("\(c["count"].int) فاتورة · \(shortNumber(c["qty"].double)) حبة · ربح"))
                                Text(money(c["profit"])).foregroundStyle(Color.wsGood)
                                if c["balance"].double > 0.0005 { Text(L("· عليه")); Text(money(c["balance"])).foregroundStyle(Color.wsWarn) }
                            }
                            .font(.caption).foregroundStyle(Color.wsSub).monospacedDigit().padding(.leading, 28)
                            ThinBar(value: c["sales"].double / maxC, color: .wsPri, track: Color.wsField, height: 5).padding(.leading, 28)
                        }
                        .padding(.vertical, 3)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            } header: { Text(L("الزباين · الأكثر شراء أول")) }
            .wsRows()

            let prods = r["products"].array
            let maxP = max(1, prods.map { $0["sales"].double }.max() ?? 1)
            if !prods.isEmpty {
                Section {
                    ForEach(Array(prods.enumerated()), id: \.offset) { _, x in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(x["name"].string).font(.subheadline.weight(.semibold)).lineLimit(2)
                                Spacer()
                                Text(money(x["sales"])).font(.subheadline.weight(.bold)).monospacedDigit()
                            }
                            HStack(spacing: 4) {
                                Text(L("\(shortNumber(x["qty"].double)) \(x["unit"].string) · تكلفة \(money(x["cost"])) · ربح"))
                                Text(money(x["profit"])).foregroundStyle(x["profit"].double >= 0 ? Color.wsGood : Color.wsBad)
                                if x["sales"].double > 0 { Text("· \(Int((x["profit"].double / x["sales"].double * 100).rounded()))%") }
                            }
                            .font(.caption).foregroundStyle(Color.wsSub).monospacedDigit()
                            ThinBar(value: x["sales"].double / maxP, color: .wsAcc, track: Color.wsField, height: 5)
                        }
                        .padding(.vertical, 3)
                    }
                } header: { Text(L("الأصناف")) } footer: { Text(L("مبيعات الأصناف قبل الخصم والتوصيل.")) }
                .wsRows()
            }
        }
        .listStyle(.insetGrouped)
        .wsListStyle()
        .navigationTitle(L("التقرير"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Color.wsBG, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { Task { await shareCSV() } } label: {
                    if making { ProgressView() } else { Label(L("إكسل"), systemImage: "square.and.arrow.up") }
                }
                .disabled(making)
            }
        }
        .task(id: from) { await load() }
        .refreshable { await load() }
        .sheet(item: $share) { s in WSShareSheet(items: [s.url]).ignoresSafeArea() }
        .navigationDestination(item: $goCustomer) { c in WSCustomerDetail(customerId: c.id) }
    }

    private func shift(_ n: Int) {
        Haptics.tap()
        if let d = Calendar.current.date(byAdding: .month, value: n, to: month) { month = d }
    }

    private func step(_ icon: String, _ go: @escaping () -> Void) -> some View {
        Button(action: go) {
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
        do { r = try await WSAPI.shared.get("report", ["from": from, "to": to]) }
        catch { toaster.show(wsErr(error), ok: false) }
    }

    /// The month as a CSV file Excel opens (Arabic names stay right).
    private func shareCSV() async {
        making = true
        defer { making = false }
        do {
            let x = try await WSAPI.shared.get("report", ["from": from, "to": to, "format": "csv"])
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(x["filename"].string.isEmpty ? "wholesale-report.csv" : x["filename"].string)
            try x["csv"].string.write(to: url, atomically: true, encoding: .utf8)
            share = WSShareItem(url: url)
        } catch { toaster.show(wsErr(error), ok: false) }
    }
}
