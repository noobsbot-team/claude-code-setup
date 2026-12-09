// (glass branch: iOS-style frosted look.) The dropdown panel, a SwiftUI copy of linux/claude-tray's menu: account cards in the middle,
// Today / Best account / Running sessions / actions on the right, and — when you hover a card — that
// account's actions (or Settings) in a column on the left. Same tones, badges and wording as Linux.
// main.swift builds a Snapshot from its data every tick; this file only draws it and reports clicks.
import AppKit
import SwiftUI
import Combine

// MARK: Colours (linux/claude-tray TONES and TEXT_ON_DARK/LIGHT)

enum Tone: String { case green, amber, red, grey, blue, purple }

extension Tone {
    var base: Color {
        switch self {
        case .green: return Color(hex: 0x3fb950); case .amber: return Color(hex: 0xd29922)
        case .red: return Color(hex: 0xf85149); case .grey: return Color(hex: 0x8b949e)
        case .blue: return Color(hex: 0x4c8bf5); case .purple: return Color(hex: 0xa371f7)
        }
    }
    // Text on the pill/background: lighter in dark mode, darker in light mode.
    var text: Color {
        let (dark, light): (UInt32, UInt32)
        switch self {
        case .green: (dark, light) = (0x56d364, 0x1a7f37); case .amber: (dark, light) = (0xe3b341, 0x9a6700)
        case .red: (dark, light) = (0xff7b72, 0xcf222e); case .grey: (dark, light) = (0xb1bac4, 0x57606a)
        case .blue: (dark, light) = (0x79a8ff, 0x0969da); case .purple: (dark, light) = (0xc4a5ff, 0x8250df)
        }
        return Color(nsColor: NSColor(name: nil) { a in
            a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(hex: dark) : NSColor(hex: light)
        })
    }
    var ns: NSColor { NSColor(base) }
}

extension NSColor {
    convenience init(hex: UInt32) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255,
                  blue: CGFloat(hex & 0xff) / 255, alpha: 1)
    }
}
extension Color { init(hex: UInt32) { self.init(nsColor: NSColor(hex: hex)) } }

func toneFor(_ pct: Int) -> Tone { pct >= 90 ? .red : pct >= 70 ? .amber : .green }
func planTone(_ plan: String) -> Tone { ["max", "team", "enterprise"].contains(plan.lowercased()) ? .purple : plan.lowercased() == "pro" ? .blue : .grey }

// MARK: Snapshot (built by main.swift)

struct MeterVM: Hashable {
    let caption: String, pct: Int, dim: Bool, resets: String, pace: Double?, badge: Badge?
}
struct Badge: Hashable { let text: String, tone: Tone }
struct CardVM: Identifiable {
    var id: String { name }
    let name: String, tone: Tone, plan: String?, email: String?, status: Badge?, used: String?
    let meters: [MeterVM], empty: String?, apiNote: String?, loggedIn: Bool
}
struct TodayVM { let cost: Double, prompts: Int, active: String, lines: Int, models: [String: Int], replies: String }
struct BestVM { let name: String, tone: Tone, usage: String, left: Int, folder: String? }
struct RecentSessionVM: Identifiable { let id: String, title: String, cwd: String, ago: String, path: String, open: Bool }
struct SessionVM: Identifiable { let id = UUID(); let title: String, cwd: String, busy: Bool, account: String }

struct Snapshot {
    var cards: [CardVM] = []
    var today: TodayVM?
    var best: BestVM?
    var sessions: [SessionVM] = []
    var busyCount = 0
    var note: (text: String, bad: Bool)?
    var loginName: String?
    var folders: [String] = []            // recent folders, newest first
    var recent: [RecentSessionVM] = []    // recent conversations, newest first
    var current: String?                  // the menu bar's account: selected when nothing else is
}

enum PanelAction {
    case continueLast(String), chooseFolder(String), openFolder(String, String), copyCommand(String)
    case login(String), loginTerminal(String), remove(String), resume(String, String, String), deleteSession(String, String)   // account, session id, folder; file, title
    case add, refresh, usagePage, quit, cancelLogin, settings
}

struct PanelSettings {
    var label = "session"                // session | both | none
    var labelAccount = true, labelReset = false, labelCost = false
    var alerts = true, hideEmails = true, api = true
    var openBy = "sessions"              // sessions | folders: what the left column lists
}

final class PanelModel: ObservableObject {
    @Published var snap = Snapshot()
    @Published var settings = PanelSettings()
    @Published var side: String?          // account name shown in the left column
    var perform: (PanelAction) -> Void = { _ in }
    var changeSettings: (PanelSettings) -> Void = { _ in }
    var onSize: (CGSize) -> Void = { _ in }
    // Always three columns: the hovered account, Settings, or else the menu bar's account.
    var shownSide: String? {
        if let n = side, snap.cards.contains(where: { $0.name == n }) { return n }
        return snap.current.flatMap { n in snap.cards.contains(where: { $0.name == n }) ? n : nil } ?? snap.cards.first?.name
    }
}

// MARK: Glass (iOS-style frosted platter: material, light rim, soft shadow)

struct Glass: ViewModifier {
    var radius: CGFloat = 20
    var shadow = true
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .background(shape.fill(.ultraThinMaterial))
            .background(shape.fill(Color.white.opacity(0.05)))
            .overlay(shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.32), .white.opacity(0.06), .white.opacity(0.12)],
                                                       startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1))
            .clipShape(shape)
            .shadow(color: .black.opacity(shadow ? 0.2 : 0), radius: 12, y: 6)
    }
}
extension View { func glass(_ radius: CGFloat = 20, shadow: Bool = true) -> some View { modifier(Glass(radius: radius, shadow: shadow)) } }

// A glass card holding one group of rows, with an optional caption on top.
struct GlassSection<Content: View>: View {
    var title: String? = nil
    @ViewBuilder let content: () -> Content
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let t = title { Caption(text: t).padding(.horizontal, 10).padding(.top, 4).padding(.bottom, 2) }
            content()
        }
        .padding(8).frame(maxWidth: .infinity, alignment: .leading).glass(18)
    }
}

// MARK: Small pieces

// True inside the selected (blue) account card: badges and tracks switch to white so they stay readable.
struct OnAccentKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var onAccent: Bool { get { self[OnAccentKey.self] } set { self[OnAccentKey.self] = newValue } }
}

struct Pill: View {
    let text: String, tone: Tone
    var solid = false
    @Environment(\.onAccent) private var onAccent
    var body: some View {
        Text(text).font(.system(size: 11, weight: .semibold))
            .foregroundStyle(solid || onAccent ? Color.white : tone.text)
            .padding(.horizontal, 9).padding(.vertical, 3)
            .background(Capsule().fill(solid ? tone.base : onAccent ? Color.white.opacity(0.22) : tone.base.opacity(0.18)))
            .overlay(Capsule().strokeBorder(Color.white.opacity(solid || onAccent ? 0.25 : 0), lineWidth: 0.5))
    }
}

struct Dot: View {
    let tone: Tone
    var body: some View { Circle().fill(tone.base).frame(width: 10, height: 10) }
}

struct Caption: View {
    let text: String
    var note: String? = nil
    var body: some View {
        HStack {
            Text(text).font(.system(size: 11, weight: .bold)).foregroundStyle(.secondary)
            Spacer()
            if let n = note { Text(n).font(.system(size: 11, weight: .semibold)).foregroundStyle(.tertiary) }
        }
    }
}

struct Meter: View {
    let m: MeterVM
    @Environment(\.onAccent) private var onAccent
    var title: String { m.caption == "5-HOUR" ? "Session" : m.caption == "WEEKLY" ? "Weekly" : m.caption.capitalized }
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).font(.system(size: 13, weight: .medium))
                Spacer()
                Text(m.resets).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
            }
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(onAccent ? Color.white.opacity(0.28) : Color.primary.opacity(0.12)).frame(height: 6)
                    if m.pct > 0 {
                        let c = m.dim ? Tone.grey.base : toneFor(m.pct).base
                        Capsule().fill(LinearGradient(colors: [c.opacity(0.8), c], startPoint: .leading, endPoint: .trailing))
                            .frame(width: max(6, g.size.width * CGFloat(m.pct) / 100), height: 6)
                    }
                    if let p = m.pace {
                        Capsule().fill(Color.primary.opacity(0.7))
                            .frame(width: 2, height: 10).offset(x: g.size.width * CGFloat(p) / 100 - 1)
                    }
                }.frame(height: 10)
            }.frame(height: 10)
            HStack {
                if let b = m.badge {
                    Text(b.text).font(.system(size: 11, weight: .medium)).foregroundStyle(onAccent ? Color.white.opacity(0.85) : b.tone.text)
                }
                Spacer()
                Text("\(m.pct)%").font(.system(size: 13, weight: .semibold).monospacedDigit())
                    .foregroundStyle(m.dim ? Color.secondary : onAccent ? Color.white : toneFor(m.pct).text)
            }
        }
    }
}

// A hoverable row: icon, title (optionally tinted) and a dim second line, like the Linux menu items.
struct ActionRow: View {
    let icon: String, title: String
    var sub: String? = nil
    var tint: Tone? = nil
    var enabled = true
    var trailing: String? = nil
    let action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            HStack(alignment: .center, spacing: 12) {
                Image(systemName: icon).font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: 26, height: 26)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(LinearGradient(colors: [(tint ?? .grey).base.opacity(0.9), (tint ?? .grey).base.opacity(0.65)], startPoint: .top, endPoint: .bottom)))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 14, weight: .medium)).foregroundStyle(tint?.text ?? Color.primary)
                    if let s = sub {
                        Text(s).font(.system(size: 12)).foregroundStyle(Color.secondary)
                            .lineLimit(2).truncationMode(.middle).fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
                if let t = trailing { Image(systemName: t).font(.system(size: 11, weight: .semibold)).foregroundStyle(Color.secondary) }
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(hover && enabled ? Color.primary.opacity(0.1) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(!enabled).opacity(enabled ? 1 : 0.45)
        .onHover { hover = $0 && enabled }
    }
}

// Small bin next to a row; red on hover.
struct TrashButton: View {
    let action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            Image(systemName: "trash").font(.system(size: 12, weight: .medium))
                .foregroundStyle(hover ? Color.white : Tone.red.text)
                .frame(width: 28, height: 28)
                .background(Circle().fill(hover ? Tone.red.base : Tone.red.base.opacity(0.12)))
        }
        .buttonStyle(.plain).help("Move this session to the Trash").onHover { hover = $0 }
    }
}

// MARK: Account card (middle column)

struct AccountCard: View {
    let c: CardVM
    let selected: Bool
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: c.loggedIn ? "person.crop.circle" : "person.crop.circle.badge.exclamationmark")
                    .font(.system(size: 18)).foregroundStyle(selected ? Color.white : c.tone.text)
                VStack(alignment: .leading, spacing: 1) {
                    Text(c.name).font(.system(size: 15, weight: .semibold))
                    if let e = c.email { Text(e).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1) }
                }
                Spacer()
                if let s = c.status { Pill(text: s.text, tone: s.tone) }
                else if let u = c.used { Text(u).font(.system(size: 11)).foregroundStyle(.secondary) }
                if let p = c.plan { Pill(text: p, tone: p.lowercased() == "max" ? .amber : planTone(p), solid: true) }
            }
            ForEach(c.meters, id: \.self) { Meter(m: $0) }
            if let e = c.empty { Text(e).font(.system(size: 12)).foregroundStyle(.secondary) }
            if let n = c.apiNote { Text(n).font(.system(size: 12)).foregroundStyle(Tone.amber.text).fixedSize(horizontal: false, vertical: true) }
        }
        .padding(16)
        .frame(width: 380, alignment: .leading)
        .background {
            if selected {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(LinearGradient(colors: [Color(hex: 0x5b9bff).opacity(0.85), Color(hex: 0x2563eb).opacity(0.85)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
            }
        }
        .glass(18, shadow: !selected)
        .shadow(color: Color(hex: 0x2563eb).opacity(selected ? 0.4 : 0), radius: 12, y: 5)
        .environment(\.colorScheme, selected ? .dark : scheme)   // white text on the blue highlight
        .environment(\.onAccent, selected)
        .contentShape(Rectangle())
    }
}

// MARK: Left column: one account's actions, or Settings

struct AccountActions: View {
    @ObservedObject var model: PanelModel
    let c: CardVM
    @State private var copied = false
    var body: some View {
        let s = model.snap
        let busy = s.loginName != nil
        let cmd = c.name == "main" ? "claude" : "claude-\(c.name)"
        VStack(alignment: .leading, spacing: 12) {
            GlassSection {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Dot(tone: c.tone)
                        Text(c.name).font(.system(size: 17, weight: .bold))
                        if let p = c.plan { Pill(text: p, tone: planTone(p)) }
                    }
                    if let e = c.email ?? (c.loggedIn ? nil : "not logged in") {
                        Text(e).font(.system(size: 12)).foregroundStyle(.secondary).padding(.leading, 18)
                    }
                    Button { model.perform(.copyCommand(c.name)); copied = true } label: {
                        HStack(spacing: 8) {
                            Text(cmd).font(.system(size: 12, design: .monospaced))
                                .padding(.horizontal, 7).padding(.vertical, 3)
                                .background(Capsule().fill(Color.primary.opacity(0.1)))
                            Text(copied ? "copied" : "click to copy").font(.system(size: 12)).foregroundStyle(.secondary)
                        }
                    }.buttonStyle(.plain).padding(.leading, 18).padding(.top, 4)
                }.padding(.horizontal, 10).padding(.vertical, 6)
            }
            if model.settings.openBy == "sessions" {
                if !s.recent.isEmpty {
                    GlassSection(title: "RECENT SESSIONS") {
                        ForEach(s.recent) { r in
                            HStack(spacing: 4) {
                                ActionRow(icon: "bubble.left.and.text.bubble.right", title: r.title, sub: "\(r.cwd == homeDir ? "~" : URL(fileURLWithPath: r.cwd).lastPathComponent) · \(r.ago)",
                                          tint: r.id == s.recent.first?.id ? .green : nil) { model.perform(.resume(c.name, r.id, r.cwd)) }
                                if r.open { Pill(text: "open", tone: .green).padding(.trailing, 8) }
                                else { TrashButton { model.perform(.deleteSession(r.path, r.title)) } }
                            }
                        }
                    }
                }
                GlassSection(title: "NEW SESSION") {
                    ActionRow(icon: "folder", title: "Choose a folder…", sub: "Pick any project") { model.perform(.chooseFolder(c.name)) }
                }
            } else {
                GlassSection(title: "OPEN CLAUDE") {
                    if let f = s.folders.first {
                        ActionRow(icon: "play.circle", title: "Continue last session", sub: "in \(shortPath(f))", tint: .green) { model.perform(.continueLast(c.name)) }
                    }
                    ActionRow(icon: "folder", title: "Choose a folder…", sub: "Pick any project") { model.perform(.chooseFolder(c.name)) }
                }
                let recent = s.folders.filter { $0 != homeDir }.prefix(3)
                if !recent.isEmpty {
                    GlassSection(title: "RECENT FOLDERS") {
                        ForEach(Array(recent), id: \.self) { p in
                            ActionRow(icon: "folder", title: URL(fileURLWithPath: p).lastPathComponent,
                                      sub: shortPath((p as NSString).deletingLastPathComponent)) { model.perform(.openFolder(c.name, p)) }
                        }
                    }
                }
            }
            GlassSection(title: "ACCOUNT") {
                ActionRow(icon: "lock", title: c.loggedIn ? "Log in again…" : "Log in…",
                          tint: c.loggedIn ? nil : .amber, enabled: !busy) { model.perform(.login(c.name)) }
                ActionRow(icon: "terminal", title: "Log in in a terminal…") { model.perform(.loginTerminal(c.name)) }
                if c.name != "main" || c.loggedIn {   // main can only be logged out, so hide it once it is
                    ActionRow(icon: "trash", title: "Remove account…", tint: .red, enabled: !busy) { model.perform(.remove(c.name)) }
                }
            }
        }
        .frame(width: 330, alignment: .topLeading)
    }
}

// MARK: Settings window (a normal window, like other apps' Settings)

struct SettingsView: View {
    @ObservedObject var model: PanelModel
    func set(_ f: (inout PanelSettings) -> Void) { var s = model.settings; f(&s); model.changeSettings(s) }
    func toggle(_ title: String, _ sub: String, _ key: WritableKeyPath<PanelSettings, Bool>) -> some View {
        Toggle(isOn: Binding(get: { model.settings[keyPath: key] }, set: { v in set { $0[keyPath: key] = v } })) {
            Text(title); Text(sub)
        }
    }
    var body: some View {
        Form {
            Section("Menu bar") {
                Picker("Shows", selection: Binding(get: { model.settings.label }, set: { v in set { $0.label = v } })) {
                    Text("5-hour %").tag("session")
                    Text("5-hour and weekly %").tag("both")
                    Text("Ring only").tag("none")
                }
                toggle("Account name", "When you have several accounts", \.labelAccount)
                toggle("Reset countdown", "Time until the 5-hour limit resets", \.labelReset)
                toggle("Today's cost", "API-equivalent, all accounts", \.labelCost)
            }
            Section("Panel") {
                Picker(selection: Binding(get: { model.settings.openBy }, set: { v in set { $0.openBy = v } })) {
                    Text("Recent sessions").tag("sessions")
                    Text("Recent folders").tag("folders")
                } label: {
                    Text("Open Claude from"); Text("Sessions resume a conversation on any account; folders start a new one")
                }
            }
            Section("Notifications") {
                toggle("Usage alerts", "At 80% and 95%, and when a full limit resets", \.alerts)
            }
            Section("Privacy and data") {
                toggle("Hide emails", "Show dev*@*.com instead of the address", \.hideEmails)
                toggle("Check usage via API when idle", "Every few minutes while Claude Code isn't running", \.api)
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
    }
}

final class SettingsWindow {
    var window: NSWindow?
    func show(model: PanelModel) {
        if window == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: SettingsView(model: model)))
            w.title = "Claude Usage Settings"
            w.styleMask = [.titled, .closable]
            w.isReleasedWhenClosed = false
            w.center()
            window = w
        }
        NSApp.activate(ignoringOtherApps: true)   // menu bar apps must activate to bring a window to the front
        window?.makeKeyAndOrderFront(nil)
    }
}

// MARK: Right column

struct TodayCard: View {
    let t: TodayVM
    func stat(_ value: String, _ icon: String, _ label: String) -> some View {
        VStack(spacing: 3) {
            Text(value).font(.system(size: 16, weight: .bold).monospacedDigit())
            Label(label, systemImage: icon).font(.system(size: 12)).foregroundStyle(.secondary).labelStyle(.titleAndIcon)
        }.frame(maxWidth: .infinity)
    }
    func model(_ name: String, _ tone: Tone) -> some View {
        let n = t.models[name] ?? 0
        return VStack(spacing: 3) {
            Text("\(n)").font(.system(size: 16, weight: .bold).monospacedDigit())
            HStack(spacing: 5) { Circle().fill(tone.base).frame(width: 7, height: 7); Text(name).font(.system(size: 12)) }
                .foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity).opacity(n == 0 ? 0.4 : 1)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Image(systemName: "waveform.path.ecg").font(.system(size: 14, weight: .semibold)).foregroundStyle(Tone.red.text)
                Text("Today's Activity").font(.system(size: 15, weight: .semibold))
                Spacer()
                Text(String(format: "$%.2f", t.cost)).font(.system(size: 20, weight: .bold).monospacedDigit()).foregroundStyle(Tone.green.text)
                    .help("API-equivalent cost, all accounts")
            }
            HStack(spacing: 0) {
                stat("\(t.prompts)", "bubble.left.and.bubble.right", "Turns")
                stat(t.active, "clock", "Active")
                stat("\(t.lines)", "doc.text", "Lines")
            }
            HStack(spacing: 0) {
                model("Opus", .amber); model("Sonnet", .blue); model("Haiku", .green)
                if (t.models["Fable"] ?? 0) > 0 { model("Fable", .purple) }
            }
        }
        .padding(14)
        .glass(18)
    }
}

struct BestCard: View {
    let b: BestVM
    let go: () -> Void
    @State private var hover = false
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Caption(text: "BEST ACCOUNT NOW")
            HStack(spacing: 10) {
                Dot(tone: b.tone)
                Text(b.name).font(.system(size: 14, weight: .bold))
                Text(b.usage).font(.system(size: 12)).foregroundStyle(.secondary)
                Spacer()
                Pill(text: "\(b.left)% left", tone: b.tone)
            }
            Button(action: go) {
                Text(b.folder.map { "▶  Continue last session in \(URL(fileURLWithPath: $0).lastPathComponent)" } ?? "▶  Open in a folder…")
                    .font(.system(size: 12)).foregroundStyle(Tone.green.text).underline(hover)
                    .lineLimit(1).truncationMode(.middle)
            }.buttonStyle(.plain).padding(.leading, 20).onHover { hover = $0 }
        }
    }
}

struct SessionsCard: View {
    let s: [SessionVM], busy: Int
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Caption(text: "RUNNING SESSIONS", note: s.isEmpty ? "none open" : nil)   // green dot = working
            ForEach(s.prefix(3)) { x in
                HStack(spacing: 10) {
                    Dot(tone: x.busy ? .green : .grey)
                    Text(x.title).font(.system(size: 12)).lineLimit(1).help(shortPath(x.cwd))
                    Spacer()
                    Pill(text: x.account, tone: .blue)
                }
            }
            if s.count > 3 { Text("+ \(s.count - 3) more").font(.system(size: 11, weight: .semibold)).foregroundStyle(.tertiary) }
        }
    }
}

struct RightColumn: View {
    @ObservedObject var model: PanelModel
    var body: some View {
        let s = model.snap
        // Each part is its own glass card; no box around the whole column.
        VStack(alignment: .leading, spacing: 12) {
            if let t = s.today { TodayCard(t: t) }
            if let b = s.best { BestCard(b: b) { model.perform(.continueLast(b.name)) }.padding(14).frame(maxWidth: .infinity, alignment: .leading).glass(18) }
            SessionsCard(s: s.sessions, busy: s.busyCount).padding(14).frame(maxWidth: .infinity, alignment: .leading).glass(18)
            VStack(alignment: .leading, spacing: 2) {
                if let n = s.loginName {
                    Text("Waiting for browser login: \(n)…").font(.system(size: 12)).foregroundStyle(Tone.blue.text).padding(.horizontal, 10).padding(.vertical, 4)
                    ActionRow(icon: "xmark.circle", title: "Cancel login") { model.perform(.cancelLogin) }
                } else if let n = s.note {
                    Text(n.text).font(.system(size: 12)).foregroundStyle(n.bad ? Tone.amber.text : Tone.green.text)
                        .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 10).padding(.vertical, 4)
                }
                ActionRow(icon: "plus", title: "Add account…", enabled: s.loginName == nil) { model.perform(.add) }
                ActionRow(icon: "arrow.clockwise", title: "Refresh now") { model.perform(.refresh) }
                ActionRow(icon: "safari", title: "Open usage page…") { model.perform(.usagePage) }
                ActionRow(icon: "gearshape", title: "Settings", trailing: "chevron.right") {
                    model.perform(.settings)
                }
                ActionRow(icon: "power", title: "Quit", tint: .red) { model.perform(.quit) }
            }.padding(8).glass(18)
        }
        .frame(width: 400, alignment: .topLeading)
    }
}

// MARK: Whole panel

struct SizeKey: PreferenceKey {
    static var defaultValue = CGSize.zero
    static func reduce(value: inout CGSize, nextValue: () -> CGSize) { value = nextValue() }
}

struct PanelView: View {
    @ObservedObject var model: PanelModel
    let maxHeight: CGFloat
    var body: some View {
        let s = model.snap
        HStack(alignment: .top, spacing: 12) {
            if let n = model.shownSide, let c = s.cards.first(where: { $0.name == n }) {
                AccountActions(model: model, c: c).id(n)
            }
            accounts
            RightColumn(model: model)
        }
        .padding(14)
        .fontDesign(.rounded)
        .fixedSize()
        .background(GeometryReader { g in Color.clear.preference(key: SizeKey.self, value: g.size) })
        .onPreferenceChange(SizeKey.self) { model.onSize($0) }
    }

    var cardList: some View {
        VStack(spacing: 12) {
            ForEach(model.snap.cards) { c in
                AccountCard(c: c, selected: model.shownSide == c.name)
                    .onHover { if $0 { model.side = c.name } }
                    .onTapGesture { model.side = c.name }
            }
        }
    }

    // Scroll only when the cards wouldn't fit on the screen (rough height per card: header + 68 per bar).
    var listHeight: CGFloat {
        model.snap.cards.reduce(0) { h, c in h + 60 + CGFloat(c.meters.count) * 68 + (c.empty != nil || c.apiNote != nil ? 24 : 0) + 12 }
    }
    @ViewBuilder var accounts: some View {
        if listHeight > maxHeight - 28 {
            ScrollView { cardList.padding(.vertical, 2) }.frame(width: 388, height: maxHeight - 28)
        } else {
            cardList.frame(width: 388)
        }
    }
}

// MARK: The window

final class MenuPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    var onEscape: () -> Void = {}
    override func cancelOperation(_ sender: Any?) { onEscape() }
}

// Shows PanelView under the status item; closes on Escape or a click anywhere else.
final class PanelController {
    let model = PanelModel()
    var panel: MenuPanel?
    var monitor: Any?
    var measurer: NSHostingView<PanelView>?   // off-window copy of the panel, used only to measure it
    var watch: AnyCancellable?
    weak var button: NSStatusBarButton?
    var anchorRight: CGFloat = 0
    var isShown: Bool { panel?.isVisible == true }

    func toggle() { isShown ? close() : show() }

    func show() {
        guard let button = button, let bw = button.window, let own = bw.screen ?? NSScreen.main else { return }
        // With several displays every menu bar shows the ring; open under the one that was clicked (mouse's screen).
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? own
        let maxH = screen.visibleFrame.height - 20
        let host = NSHostingView(rootView: PanelView(model: model, maxHeight: maxH))
        let effect = NSVisualEffectView()
        effect.material = .hudWindow; effect.blendingMode = .behindWindow; effect.state = .active
        // Round with a mask image (not layer corners) so the window's shadow follows the curve; no square outline.
        let r: CGFloat = 26
        let mask = NSImage(size: NSSize(width: 2 * r + 1, height: 2 * r + 1), flipped: false) { rect in
            NSBezierPath(roundedRect: rect, xRadius: r, yRadius: r).fill(); return true }
        mask.capInsets = NSEdgeInsets(top: r, left: r, bottom: r, right: r); mask.resizingMode = .stretch
        effect.maskImage = mask
        effect.addSubview(host)
        host.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([host.leadingAnchor.constraint(equalTo: effect.leadingAnchor),
                                     host.trailingAnchor.constraint(equalTo: effect.trailingAnchor),
                                     host.topAnchor.constraint(equalTo: effect.topAnchor),
                                     host.bottomAnchor.constraint(equalTo: effect.bottomAnchor)])
        let p = MenuPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = true
        p.level = .popUpMenu; p.collectionBehavior = [.canJoinAllSpaces, .transient]
        p.contentView = effect
        p.onEscape = { [weak self] in self?.close() }
        panel = p
        // Anchor: left edge under the status item, but never past the screen's right edge.
        let b = bw.convertToScreen(button.convert(button.bounds, to: nil))
            .offsetBy(dx: screen.frame.minX - own.frame.minX, dy: screen.frame.maxY - own.frame.maxY)
        let size = host.fittingSize
        host.sizingOptions = []   // we size the window ourselves (else it grows rightwards off screen)
        measurer = NSHostingView(rootView: PanelView(model: model, maxHeight: maxH))
        let right = min(b.minX + size.width, screen.visibleFrame.maxX - 8)
        anchorRight = right
        place(size, top: b.minY - 4, screen: screen)
        // After any change (hover opens a side column, new numbers), re-measure and resize on the next turn.
        watch = model.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async { self?.remeasure() }
        }
        p.makeKeyAndOrderFront(nil)
        monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in self?.close() }
    }

    func place(_ size: CGSize, top: CGFloat, screen: NSScreen) {
        guard let p = panel else { return }
        let x = max(screen.visibleFrame.minX + 8, anchorRight - size.width)
        let r = NSRect(x: x, y: top - size.height, width: size.width, height: size.height)
        if p.frame.integral != r.integral { p.setFrame(r, display: true); p.invalidateShadow() }
    }

    func remeasure() {
        guard let m = measurer else { return }
        m.layoutSubtreeIfNeeded()
        resize(m.fittingSize)
    }

    // Columns appearing on the left grow the panel leftwards, keeping its right edge put.
    func resize(_ size: CGSize) {
        guard let p = panel, size.width > 0, let screen = p.screen ?? NSScreen.main else { return }
        place(size, top: p.frame.maxY, screen: screen)
    }

    func close() {
        if let m = monitor { NSEvent.removeMonitor(m); monitor = nil }
        watch = nil; measurer = nil
        panel?.orderOut(nil); panel = nil
        model.side = nil
    }
}

// MARK: Menu bar ring (linux/claude-tray icon_path)

func ringImage(pct: Int?, dim: Bool) -> NSImage {
    let img = NSImage(size: NSSize(width: 16, height: 16), flipped: false) { r in
        let rect = r.insetBy(dx: 2, dy: 2)
        let track = NSBezierPath(ovalIn: rect)
        track.lineWidth = 3
        NSColor.labelColor.withAlphaComponent(0.25).setStroke()
        track.stroke()
        if let p = pct, p > 0 {
            let c = NSPoint(x: rect.midX, y: rect.midY), radius = rect.width / 2
            let arc = NSBezierPath()
            arc.appendArc(withCenter: c, radius: radius, startAngle: 90, endAngle: 90 - 360 * CGFloat(min(p, 100)) / 100, clockwise: true)
            arc.lineWidth = 3; arc.lineCapStyle = .round
            (dim ? Tone.grey.ns : toneFor(p).ns).setStroke()
            arc.stroke()
        }
        return true
    }
    return img
}
