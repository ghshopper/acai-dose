import SwiftUI
import UIKit

// Wholesale look: deep cards on near-black in dark mode, white cards on cream in light mode,
// lilac / purple for the chosen thing, orange for the one main action.

extension Color {
    fileprivate static func wsDyn(_ light: Int, _ dark: Int, _ la: CGFloat = 1, _ da: CGFloat = 1) -> Color {
        Color(uiColor: UIColor { t in
            let d = t.userInterfaceStyle == .dark
            let v = d ? dark : light
            return UIColor(red: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255, blue: CGFloat(v & 0xFF) / 255, alpha: d ? da : la)
        })
    }
    static let wsBG = wsDyn(0xFAF3E0, 0x0E0810)
    static let wsCard = wsDyn(0xFFFFFF, 0x1B1219)
    static let wsField = wsDyn(0xF3EADB, 0x2A1E27)
    static let wsLine = wsDyn(0x470D43, 0xFFFFFF, 0.09, 0.08)
    static let wsText = wsDyn(0x2E0828, 0xF7EEF5)
    static let wsSub = wsDyn(0x7A6577, 0xA9939F)
    static let wsPri = wsDyn(0x470D43, 0xD9BCDB)
    static let wsPriText = wsDyn(0xFAF3E0, 0x2E0828)
    static let wsPriSoft = wsDyn(0x470D43, 0xD9BCDB, 0.08, 0.14)
    static let wsAcc = wsDyn(0xE39A2E, 0xE9A43A)
    static let wsOnAcc = wsDyn(0x2E0828, 0x2E0828)
    static let wsGood = wsDyn(0x2F7D4F, 0x5CC98A)
    static let wsWarn = wsDyn(0xB36A0E, 0xE9A43A)
    static let wsBad = wsDyn(0xD2433B, 0xE5615A)
    static let wsHero = wsDyn(0x470D43, 0x3A1238)
    static let wsHero2 = wsDyn(0x5E1A55, 0x4A1A47)
    static let wsHeroText = wsDyn(0xFAF3E0, 0xFAF3E0)
    static let wsBar = wsDyn(0xFFFFFF, 0x140C13, 0.97, 0.97)
}

/// Stock colour: red when none, orange when at the reorder point, green otherwise.
func wsStockColor(_ p: J) -> Color { p["stock"].double <= 0 ? .wsBad : (p["low"].bool ? .wsWarn : .wsGood) }

extension View {
    /// A wholesale card.
    func wsCard(_ padding: CGFloat = 14, radius: CGFloat = 22) -> some View {
        self.padding(padding).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.wsCard, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
    }
    /// A filled input well.
    func wsWell(_ radius: CGFloat = 14) -> some View {
        self.padding(.horizontal, 14).padding(.vertical, 12)
            .background(Color.wsField, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
    }
    /// Lists and forms in the wholesale look.
    func wsListStyle() -> some View {
        self.scrollContentBackground(.hidden).background(Color.wsBG.ignoresSafeArea()).tint(.wsPri)
    }
    /// Rows of a section on wholesale cards.
    func wsRows() -> some View { self.listRowBackground(Color.wsCard).listRowSeparatorTint(Color.wsLine) }
    /// "Done" above the number pad.
    func wsKeyboardDone() -> some View {
        self.toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button(L("تم")) { UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil) }.bold()
            }
        }
    }
}

/// Small grey title above a group.
struct WSCaption: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.footnote.weight(.medium)).foregroundStyle(Color.wsSub).padding(.horizontal, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Capsule choice.
struct WSChip: View {
    let text: String
    var on = false
    var icon: String? = nil
    let action: () -> Void
    var body: some View {
        Button { Haptics.tap(); action() } label: {
            HStack(spacing: 4) {
                if let icon { Image(systemName: icon).font(.caption.weight(.bold)) }
                Text(text).font(.subheadline.weight(on ? .semibold : .regular)).lineLimit(1)
            }
            .padding(.horizontal, 13).padding(.vertical, 8)
            .foregroundStyle(on ? Color.wsPriText : Color.wsText)
            .background(on ? Color.wsPri : Color.wsField, in: Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// Segmented control: the chosen one sits on a lighter pill.
struct WSSegment<T: Hashable>: View {
    let options: [(T, String)]
    @Binding var selection: T
    var body: some View {
        HStack(spacing: 4) {
            ForEach(options.indices, id: \.self) { i in
                let o = options[i]
                let on = o.0 == selection
                Button { Haptics.tap(); withAnimation(.snappy(duration: 0.2)) { selection = o.0 } } label: {
                    Text(o.1).font(.subheadline.weight(on ? .semibold : .regular)).lineLimit(1).minimumScaleFactor(0.8)
                        .frame(maxWidth: .infinity).padding(.vertical, 9)
                        .foregroundStyle(on ? Color.wsPriText : Color.wsSub)
                        .background(on ? Color.wsPri : Color.clear, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .background(Color.wsField, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

/// − qty + for a line.
struct WSStepper: View {
    @Binding var value: String
    var body: some View {
        HStack(spacing: 0) {
            step("minus") { set((wsNumber(value) ?? 0) - 1) }
            TextField("0", text: $value).keyboardType(.decimalPad).multilineTextAlignment(.center)
                .font(.headline).monospacedDigit().frame(width: 48)
            step("plus") { set((wsNumber(value) ?? 0) + 1) }
        }
        .padding(3)
        .background(Color.wsField, in: Capsule())
    }
    private func set(_ v: Double) { value = shortNumber(max(1, (v * 1000).rounded() / 1000)) }
    private func step(_ icon: String, _ go: @escaping () -> Void) -> some View {
        Button { Haptics.tap(); go() } label: {
            Image(systemName: icon).font(.subheadline.weight(.bold)).frame(width: 32, height: 32)
                .foregroundStyle(Color.wsPri).background(Color.wsCard, in: Circle())
        }
        .buttonStyle(.plain)
    }
}

/// Top of a custom sheet: grabber, Cancel, title and number.
struct WSSheetHeader<Trailing: View>: View {
    let title: String
    var sub = ""
    let onCancel: () -> Void
    @ViewBuilder var trailing: () -> Trailing
    var body: some View {
        HStack {
            Button(L("إلغاء"), action: onCancel)
                .font(.subheadline).foregroundStyle(Color.wsText)
                .padding(.horizontal, 15).padding(.vertical, 8)
                .background(Color.wsField, in: Capsule())
            Spacer()
            VStack(spacing: 1) {
                Text(title).font(.headline)
                if !sub.isEmpty { Text(sub).font(.caption).foregroundStyle(Color.wsSub).monospacedDigit().environment(\.layoutDirection, .leftToRight) }
            }
            Spacer()
            trailing().frame(minWidth: 70, alignment: .trailing)
        }
        .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 8)
        .background(Color.wsBG)
    }
}

extension WSSheetHeader where Trailing == Color {
    init(title: String, sub: String = "", onCancel: @escaping () -> Void) {
        self.title = title; self.sub = sub; self.onCancel = onCancel; self.trailing = { Color.clear }
    }
}

/// The orange main button.
struct WSMainButton: View {
    let title: String
    var busy = false
    var enabled = true
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            ZStack {
                if busy { ProgressView().tint(Color.wsOnAcc) } else { Text(title).font(.headline).lineLimit(1).minimumScaleFactor(0.8) }
            }
            .frame(maxWidth: .infinity, minHeight: 52)
            .foregroundStyle(Color.wsOnAcc)
            .background(Color.wsAcc.opacity(enabled ? 1 : 0.4), in: RoundedRectangle(cornerRadius: 17, style: .continuous))
        }
        .buttonStyle(Pressable())
        .disabled(!enabled || busy)
    }
}

/// Bar pinned to the bottom of a sheet.
struct WSBottomBar<Content: View>: View {
    @ViewBuilder var content: () -> Content
    var body: some View {
        VStack(spacing: 0) {
            Rectangle().fill(Color.wsLine).frame(height: 1)
            content().padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 8)
        }
        .background(Color.wsBar.ignoresSafeArea(edges: .bottom))
    }
}

/// A number in a card: label, big editable value, unit under it.
struct WSNumberTile: View {
    let title: String
    @Binding var value: String
    var unit = ""
    var note = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption).foregroundStyle(Color.wsSub)
            TextField("0", text: $value).keyboardType(.decimalPad)
                .font(.system(size: 24, weight: .bold, design: .rounded)).monospacedDigit()
            if !unit.isEmpty || !note.isEmpty {
                Text(note.isEmpty ? unit : note).font(.caption2).foregroundStyle(Color.wsSub).lineLimit(1)
            }
        }
        .wsCard(14, radius: 20)
    }
}

/// Letter avatar.
struct WSAvatar: View {
    let name: String
    var size: CGFloat = 44
    var body: some View {
        Text(String(name.trimmingCharacters(in: .whitespaces).prefix(1)))
            .font(.system(size: size * 0.42, weight: .bold)).foregroundStyle(Color.wsPriText)
            .frame(width: size, height: size).background(Color.wsPri, in: Circle())
    }
}

/// One line of label · value.
struct WSRow: View {
    let title: String
    let value: String
    var strong = false
    var color: Color = .wsText
    var body: some View {
        HStack {
            Text(title).font(strong ? .headline : .subheadline).foregroundStyle(strong ? Color.wsText : Color.wsSub)
            Spacer()
            Text(value).font(strong ? .headline : .subheadline.weight(.medium)).monospacedDigit().foregroundStyle(color)
        }
    }
}

/// Sheet with a Form in the wholesale look: Cancel and title on top, orange Save at the bottom.
struct WSFormSheet<Content: View>: View {
    let title: String
    var saveText = L("احفظ")
    let busy: Bool
    let err: String
    let canSave: Bool
    let onSave: () -> Void
    @ViewBuilder let content: () -> Content
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Group { content() }.wsRows()
                if !err.isEmpty { Section { Text(err).foregroundStyle(Color.wsBad).font(.subheadline.weight(.semibold)) }.wsRows() }
            }
            .wsListStyle()
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Color.wsBG, for: .navigationBar)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(L("إلغاء")) { dismiss() } } }
            .wsKeyboardDone()
            .safeAreaInset(edge: .bottom) {
                WSBottomBar { WSMainButton(title: saveText, busy: busy, enabled: canSave, action: onSave) }
            }
        }
        .presentationDragIndicator(.visible)
    }
}

/// A custom sheet inside a navigation bar (Cancel + title), so it sits at the top and the number pad gets "Done".
struct WSSheetScaffold<Content: View>: View {
    let title: String
    var sub = ""
    let onCancel: () -> Void
    @ViewBuilder let content: () -> Content
    var body: some View {
        NavigationStack {
            content()
                .background(Color.wsBG.ignoresSafeArea())
                .navigationBarTitleDisplayMode(.inline)
                .toolbarBackground(Color.wsBG, for: .navigationBar)
                .toolbarBackground(.visible, for: .navigationBar)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button(L("إلغاء"), action: onCancel) }
                    ToolbarItem(placement: .principal) {
                        VStack(spacing: 1) {
                            Text(title).font(.headline).foregroundStyle(Color.wsText)
                            if !sub.isEmpty { Text(sub).font(.caption).foregroundStyle(Color.wsSub).monospacedDigit().environment(\.layoutDirection, .leftToRight) }
                        }
                    }
                }
                .wsKeyboardDone()
        }
        .tint(.wsPri)
    }
}
