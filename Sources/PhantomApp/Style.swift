import SwiftUI

/// The iPad app's colours, shared so both apps look alike. The Mac main window is always dark.
enum UI {
    static let bg = Color(red: 0.06, green: 0.06, blue: 0.08)
    static let card = Color(white: 1, opacity: 0.06)
    static let line = Color(white: 1, opacity: 0.10)
    static let accent = Color(red: 0.25, green: 0.65, blue: 1)
    static let rec = Color(red: 0.95, green: 0.18, blue: 0.2)
    static let start = Color(red: 0.2, green: 0.85, blue: 0.4)
    static let saved = Color(red: 0.2, green: 0.7, blue: 0.35)

    /// Readouts: 17 pt and up, monospaced digits.
    static func readout(_ size: CGFloat = 20) -> Font { .system(size: size, weight: .semibold, design: .monospaced) }
}

extension View {
    /// A rounded panel on the window background.
    func card(padding: CGFloat = 10) -> some View {
        self.padding(padding).background(UI.card, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

/// A settings tile in the camera band: label, big value, sub line. Fixed height.
struct BandTile: View {
    let label: String
    let value: String
    let sub: String
    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label).font(.body).foregroundStyle(.secondary).lineLimit(1)
            Text(value).font(UI.readout(22)).lineLimit(1).minimumScaleFactor(0.6)
            Text(sub).font(.body.weight(.medium)).foregroundStyle(UI.accent).lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: 64)
        .padding(.horizontal, 10)
        .background(UI.line, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .contentShape(Rectangle())
    }
}

/// A pop-up list for a band tile (a macOS Menu would flatten the tile to its first line).
enum PopItem: Identifiable {
    case header(String)
    case item(String, enabled: Bool = true, () -> Void)
    case divider
    var id: String {
        switch self {
        case .header(let t): return "h:" + t
        case .item(let t, _, _): return "i:" + t
        case .divider: return "d:\(UUID())"
        }
    }
}

/// A type-in value at the top of a tile's pop-up.
struct TileField {
    let prompt: String
    let initial: () -> String
    let commit: (String) -> Void
}

struct TileMenu<Label: View>: View {
    var field: TileField? = nil
    let items: () -> [PopItem]
    @ViewBuilder let label: () -> Label
    @State private var open = false
    @State private var text = ""
    var body: some View {
        Button { text = field?.initial() ?? ""; open = true } label: { label() }
            .buttonStyle(.plain)
            .popover(isPresented: $open, arrowEdge: .leading) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        if let f = field {
                            Text(f.prompt).foregroundStyle(.secondary).padding(.horizontal, 8)
                            HStack {
                                TextField(f.prompt, text: $text).textFieldStyle(.roundedBorder).font(UI.readout(17))
                                    .onSubmit { f.commit(text); open = false }
                                Button("Set") { f.commit(text); open = false }.keyboardShortcut(.defaultAction)
                            }
                            .padding(.horizontal, 8)
                            Divider().padding(.vertical, 4)
                        }
                        ForEach(items()) { it in
                            switch it {
                            case .header(let t):
                                Text(t).foregroundStyle(.secondary).padding(.top, 6).padding(.horizontal, 8)
                            case .divider:
                                Divider().padding(.vertical, 4)
                            case .item(let t, let enabled, let act):
                                Button { open = false; act() } label: {
                                    Text(t).frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(.horizontal, 8).frame(height: 26).contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .disabled(!enabled)
                                .opacity(enabled ? 1 : 0.4)
                            }
                        }
                    }
                    .padding(8)
                }
                .frame(width: 300)
                .frame(maxHeight: 520)
                .fixedSize(horizontal: false, vertical: true)
            }
    }
}
