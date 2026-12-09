// Claude usage in the macOS menu bar — the Mac counterpart of linux/claude-tray and
// windows/ClaudeUsageTray.ps1, with the same look as the Linux tray.
// Usage per account comes from ~/.claude-accounts/.usage/<account>.json ("main" = plain `claude`),
// written by ~/.claude/statusline.sh from the rate limits Claude Code itself reports. When an
// account's numbers are older than the poll interval, the app asks GET api.anthropic.com/api/oauth/usage
// with that account's own login and saves the answer to the same file (the endpoint 429s if hit
// often, so it backs off). Accounts are made by ~/.local/bin/claude-acc; they can be added, logged
// in, opened in Terminal and removed from the panel.
// Files: data.swift (I/O), panel.swift (the dropdown panel and menu bar ring), stats.swift (today's
// cost), extras.swift (email masking).
import AppKit

let activeSeconds: TimeInterval = 120   // API poll interval while a terminal is frontmost
let idleSeconds: TimeInterval = 300
let terminalBundleIDs: Set<String> = [
    "com.apple.Terminal", "com.microsoft.VSCode", "com.googlecode.iterm2",
    "com.mitchellh.ghostty", "dev.warp.Warp-Stable", "net.kovidgoyal.kitty",
    "org.alacritty", "com.github.wez.wezterm",
]

// Per-account API state.
struct APIState { var blocked = Date.distantPast, strikes = 0, error: String?, busy = false, last = Date.distantPast }

final class App: NSObject, NSApplicationDelegate {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    let panel = PanelController()
    let settingsWindow = SettingsWindow()
    var names = ["main"]
    var feeds: [String: Feed] = [:]
    var api: [String: APIState] = [:]
    var identities: [String: Identity] = [:]     // from `claude auth status`, per account
    var identitiesFor: [String] = [], lastIdentityCheck = Date.distantPast, fetchingIDs = false
    var loginProcess: Process?, loginName: String?
    var note: (text: String, bad: Bool)?         // result of the last add/login/remove
    let stats = StatsReader()                    // today's cost/activity from session logs (stats.swift)
    var today: DayStats?
    var lastStats = Date.distantPast, statsBusy = false
    let alerts = Alerts()
    var timer: Timer?

    // Settings (UserDefaults), same choices as linux/claude-tray's Settings menu.
    var settings: PanelSettings {
        let d = UserDefaults.standard
        func b(_ k: String, _ def: Bool) -> Bool { d.object(forKey: k) as? Bool ?? def }
        return PanelSettings(label: d.string(forKey: "panelLabel") ?? "session",
                             labelAccount: b("labelAccount", true), labelReset: b("labelReset", false),
                             labelCost: b("labelCost", false), alerts: b("usageAlerts", true),
                             hideEmails: b("hideEmails", true), api: b("apiWhenIdle", true),
                             openBy: d.string(forKey: "openBy") ?? "sessions")
    }
    func save(_ s: PanelSettings) {
        let d = UserDefaults.standard
        d.set(s.label, forKey: "panelLabel"); d.set(s.labelAccount, forKey: "labelAccount")
        d.set(s.labelReset, forKey: "labelReset"); d.set(s.labelCost, forKey: "labelCost")
        d.set(s.alerts, forKey: "usageAlerts"); d.set(s.hideEmails, forKey: "hideEmails"); d.set(s.api, forKey: "apiWhenIdle"); d.set(s.openBy, forKey: "openBy")
        render()
    }
    func email(_ e: String?) -> String? { settings.hideEmails ? e?.maskedAsEmailAddress() : e }

    var terminalActive: Bool {
        terminalBundleIDs.contains(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "")
    }
    var pollInterval: TimeInterval { terminalActive ? activeSeconds : idleSeconds }

    func stale(_ n: String) -> Bool { feeds[n].map { Date().timeIntervalSince($0.updated) > staleSeconds } ?? true }

    // A usage window as shown: 0% once it has reset (linux/claude-tray window()).
    func window(_ w: Window?) -> Window? {
        guard let w = w else { return nil }
        if let r = w.resets, r <= Date() { return Window(pct: 0, resets: nil) }
        return w
    }

    // The account on the menu bar: the one Claude Code reported for last, i.e. the one you're using.
    var shown: String {
        names.max { a, b in
            let ta = feeds[a]?.live ?? .distantPast, tb = feeds[b]?.live ?? .distantPast
            return ta != tb ? ta < tb : (a == "main" ? false : b == "main")
        } ?? "main"
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        panel.button = item.button
        panel.model.perform = { [weak self] a in self?.handle(a) }
        panel.model.changeSettings = { [weak self] s in self?.save(s) }
        item.button?.target = self
        item.button?.action = #selector(togglePanel)
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        item.button?.imagePosition = .imageLeft
        tick()
        timer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in self?.tick() }
        timer?.tolerance = 5
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(tick), name: NSWorkspace.didActivateApplicationNotification, object: nil)
    }

    @objc func togglePanel() {
        if !panel.isShown { readAll(); render() }
        panel.toggle()
    }

    func readAll() {
        names = accountNames()
        var f: [String: Feed] = [:]
        for n in names { f[n] = readFeed(n) ?? feeds[n] }   // mid-write: keep what we had
        feeds = f
    }

    // Called every 15 s and whenever the frontmost app changes.
    @objc func tick() {
        readAll()
        let now = Date()
        if (names != identitiesFor || now.timeIntervalSince(lastIdentityCheck) > 1800) && !fetchingIDs { refreshIdentities() }
        if now.timeIntervalSince(lastStats) >= 60 { refreshStats() }
        if settings.api { for n in names { maybeFetch(n) } }
        if settings.alerts { alerts.check(feeds) }
        render()
    }

    func maybeFetch(_ n: String, force: Bool = false) {
        var a = api[n] ?? APIState()
        let now = Date()
        if a.busy || now < a.blocked || identities[n]?.loggedIn == false || keychainService(n) == nil { return }
        let age = now.timeIntervalSince(feeds[n]?.updated ?? .distantPast)
        if !force && (age < pollInterval || now.timeIntervalSince(a.last) < pollInterval) { return }
        a.busy = true; a.last = now; api[n] = a
        DispatchQueue.global().async {
            let r = fetchUsage(n)
            if case .ok(let s, let w) = r { saveAPIFeed(n, s, w) }
            DispatchQueue.main.async {
                var a = self.api[n] ?? APIState()
                a.busy = false
                switch r {
                case .ok: a.strikes = 0; a.error = nil
                case .failed(let msg, let code, let retry):
                    a.error = msg
                    if code == 429 {
                        a.strikes += 1
                        a.blocked = Date().addingTimeInterval(retry ?? min(backoffBase * pow(2, Double(a.strikes - 1)), 3600))
                    }
                }
                self.api[n] = a
                self.readAll(); self.render()
            }
        }
    }

    func refreshNow() {
        refreshIdentities(); refreshStats()
        for n in names where Date().timeIntervalSince(feeds[n]?.updated ?? .distantPast) >= 60 { maybeFetch(n, force: true) }
        render()
    }

    func refreshStats() {
        guard !statsBusy else { return }
        statsBusy = true; lastStats = Date()
        DispatchQueue.global(qos: .utility).async {
            let d = self.stats.update()
            DispatchQueue.main.async { self.today = d; self.statsBusy = false; self.render() }
        }
    }

    func refreshIdentities() {
        lastIdentityCheck = Date(); fetchingIDs = true
        let ns = names
        DispatchQueue.global().async {
            var found: [String: Identity] = [:]
            for n in ns { found[n] = identity(n) }
            DispatchQueue.main.async {
                self.identities = found; self.identitiesFor = ns; self.fetchingIDs = false
                self.render()
            }
        }
    }

    // MARK: Rendering

    func render() {
        renderTitle()
        panel.model.settings = settings
        panel.model.snap = snapshot()
    }

    // Ring + label, like the Linux panel: "main 92%" / "main 92% · 43%" / ring only, plus optional
    // reset countdown and today's cost.
    func renderTitle() {
        let n = shown, f = feeds[n], st = settings, dim = stale(n)
        let s = window(f?.session), w = window(f?.weekly)
        item.button?.image = ringImage(pct: s?.pct, dim: dim)
        var parts: [String] = []
        if st.labelAccount && names.count > 1 { parts.append(n) }
        if let s = s, st.label != "none" {
            parts.append("\(s.pct)%" + (st.label == "both" ? (w.map { " · \($0.pct)%" } ?? "") : ""))
        }
        if st.labelReset, let r = s?.resets { parts.append("↻\(duration(Int(r.timeIntervalSinceNow)))") }
        if st.labelCost, let t = today { parts.append(String(format: "$%.2f", t.cost)) }
        let text = parts.isEmpty ? "" : " " + parts.joined(separator: "  ")
        item.button?.attributedTitle = NSAttributedString(string: text, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .medium),
            .foregroundColor: dim ? NSColor.secondaryLabelColor : NSColor.labelColor])
        item.button?.toolTip = "Claude\n" + names.map { n in
            guard let s = window(feeds[n]?.session), let w = window(feeds[n]?.weekly) else { return "\(n): no usage yet" }
            return "\(n): 5h \(s.pct)% · 7d \(w.pct)%"
        }.joined(separator: "\n")
    }

    func snapshot() -> Snapshot {
        var snap = Snapshot()
        snap.folders = recentFolders()
        snap.loginName = loginName
        snap.current = shown
        snap.note = note
        snap.cards = names.map(card)
        if let t = today {
            let a = t.activeMinutes
            snap.today = TodayVM(cost: t.cost, prompts: t.turns, active: a >= 60 ? "\(a / 60)h \(String(format: "%02d", a % 60))m" : "\(a)m",
                                 lines: t.lines,
                                 models: t.replies,
                                 replies: t.replies.sorted { $0.value > $1.value }.map { "\($0.key) \($0.value)" }.joined(separator: " · "))
        }
        if let b = bestAccount() {
            let s = window(feeds[b]?.session), w = window(feeds[b]?.weekly)
            let used = max(s?.pct ?? 0, w?.pct ?? 0)
            snap.best = BestVM(name: b, tone: toneFor(used),
                               usage: [s.map { "5h \($0.pct)%" } ?? "5h unused", w.map { "7d \($0.pct)%" } ?? "7d unused"].joined(separator: " · "),
                               left: 100 - used, folder: snap.folders.first)
        }
        let running = runningSessions(names)
        if settings.openBy == "sessions" {
            let open = Set(running.map(\.id))
            snap.recent = recentSessions().map { RecentSessionVM(id: $0.id, title: $0.title, cwd: $0.cwd, ago: ago($0.at),
                                                                 path: $0.path, open: open.contains($0.id)) }
        }
        snap.sessions = running.map {
            SessionVM(title: $0.name.isEmpty ? (URL(fileURLWithPath: $0.cwd).lastPathComponent.isEmpty ? "session" : URL(fileURLWithPath: $0.cwd).lastPathComponent) : $0.name,
                      cwd: $0.cwd, busy: $0.busy, account: $0.account)
        }
        snap.busyCount = running.filter(\.busy).count
        return snap
    }

    // linux/claude-tray AccountCard + Meter.
    func card(_ n: String) -> CardVM {
        let now = Date()
        let f = feeds[n], id = identities[n]
        let dim = f == nil || stale(n)
        let s = window(f?.session)
        let loggedOut = id?.loggedIn == false
        let logging = loginName == n
        let tone: Tone = logging ? .blue : (loggedOut || dim || s == nil) ? .grey : toneFor(s!.pct)
        var status: Badge?, used: String?
        if logging { status = Badge(text: "Logging in…", tone: .blue) }
        else if loggedOut { status = Badge(text: "Not logged in", tone: .amber) }
        else if let l = f?.live, now.timeIntervalSince(l) < 180 { status = Badge(text: "Active now", tone: .blue) }
        else if let l = f?.live { used = "used \(ago(l))" }

        func meter(_ caption: String, _ w: Window?, _ len: TimeInterval) -> MeterVM? {
            guard let w = window(w) else { return nil }
            var pace: Double?
            if let r = w.resets { let left = r.timeIntervalSince(now); if left > 0 && left <= len { pace = (len - left) / len * 100 } }
            var badge: Badge?
            if let p = pace, !dim {
                let diff = Double(w.pct) - p
                badge = diff > 5 ? Badge(text: "▲ \(Int(diff.rounded()))% over pace", tone: w.pct >= 90 ? .red : .amber)
                    : diff < -5 ? Badge(text: "Under pace", tone: .blue) : Badge(text: "On pace", tone: .green)
            }
            let resets = w.resets.map { "Resets \(clock($0)) · in \(duration(Int($0.timeIntervalSince(now))))" } ?? "Reset time unknown"
            return MeterVM(caption: caption, pct: w.pct, dim: dim, resets: resets, pace: pace, badge: badge)
        }
        let meters = [meter("5-HOUR", f?.session, sessionWindow), meter("WEEKLY", f?.weekly, weeklyWindow)].compactMap { $0 }

        var apiNote: String?
        let a = api[n] ?? APIState()
        if a.blocked > now { apiNote = "Usage API paused until \(clock(a.blocked)) (rate-limited)" }
        else if let e = a.error, e != "no login token", f == nil || now.timeIntervalSince(f!.updated) > staleSeconds { apiNote = "Usage API: \(e)" }

        return CardVM(name: n, tone: tone, plan: id?.loggedIn == true ? id?.plan : nil,
                      email: id?.loggedIn == true ? email(id?.email) : nil, status: status, used: used,
                      meters: meters, empty: meters.isEmpty && !loggedOut ? "No usage yet. Open it and send a message." : nil,
                      apiNote: apiNote, loggedIn: id?.loggedIn ?? true)
    }

    // The logged-in account with the most room: lowest of its higher 5-hour / weekly %; main wins ties.
    func bestAccount() -> String? {
        let ok = names.filter { identities[$0]?.loggedIn == true }
        guard ok.count > 1 else { return nil }
        func load(_ n: String) -> (Int, Int) {
            let s = window(feeds[n]?.session)?.pct ?? 0, w = window(feeds[n]?.weekly)?.pct ?? 0
            return (max(s, w), s)
        }
        return ok.min { a, b in
            let la = load(a), lb = load(b)
            if la != lb { return la < lb }
            return a == "main"
        }
    }

    // MARK: Actions from the panel

    func handle(_ a: PanelAction) {
        switch a {
        case .copyCommand(let n):
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(command(n), forType: .string)
            return                                          // keep the panel open ("copied")
        case .refresh: refreshNow(); return
        default: break
        }
        panel.close()
        switch a {
        case .continueLast(let n): runInTerminal(cwd: recentFolders(limit: 1).first ?? homeDir, ["run", n, "--continue"])
        case .openFolder(let n, let p): runInTerminal(cwd: p, ["run", n])
        case .deleteSession(let path, let title): deleteSession(path, title)
        case .resume(let n, let id, let p): runInTerminal(cwd: isDir(p) ? p : homeDir, ["run", n, "--resume", id])
        case .chooseFolder(let n): chooseFolder(n)
        case .login(let n): login(n, email: identities[n]?.email ?? "")
        case .loginTerminal(let n): runInTerminal(cwd: homeDir, ["login", n], hold: true)
        case .remove(let n): removeAccount(n)
        case .add: addAccount()
        case .usagePage: NSWorkspace.shared.open(usagePageURL)
        case .cancelLogin: cancelLogin()
        case .quit: NSApp.terminate(nil)
        case .settings: settingsWindow.show(model: panel.model)
        case .copyCommand, .refresh: break
        }
    }

    // Moves a conversation (and its folder of subagent logs, if any) to the Trash, after asking.
    func deleteSession(_ path: String, _ title: String) {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = "Move “\(title)” to the Trash?"
        a.informativeText = "The conversation disappears from every account. You can put it back from the Trash."
        a.addButton(withTitle: "Move to Trash"); a.addButton(withTitle: "Cancel")
        a.buttons.first?.hasDestructiveAction = true
        guard a.runModal() == .alertFirstButtonReturn else { return }
        let fm = FileManager.default, side = (path as NSString).deletingPathExtension
        do {
            try fm.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: nil)
            if isDir(side) { try? fm.trashItem(at: URL(fileURLWithPath: side), resultingItemURL: nil) }
            note = ("Moved “\(title)” to the Trash.", false)
        } catch {
            note = ("Could not delete “\(title)”.", true)
        }
        render()
    }

    func chooseFolder(_ n: String) {
        NSApp.activate(ignoringOtherApps: true)
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = false; p.allowsMultipleSelection = false
        p.message = "Open Claude (\(n)) in…"; p.prompt = "Open"
        p.directoryURL = URL(fileURLWithPath: homeDir)
        if p.runModal() == .OK, let url = p.url { runInTerminal(cwd: url.path, ["run", n]) }
    }

    // MARK: Accounts

    // Ask for values in a small modal dialog. Returns nil on Cancel.
    func ask(_ title: String, _ message: String, fields: [String]) -> [String]? {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = title; a.informativeText = message
        a.addButton(withTitle: "Continue"); a.addButton(withTitle: "Cancel")
        let stack = NSStackView(frame: NSRect(x: 0, y: 0, width: 260, height: CGFloat(fields.count) * 30))
        stack.orientation = .vertical; stack.spacing = 6
        let boxes = fields.map { ph -> NSTextField in
            let f = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24)); f.placeholderString = ph
            stack.addArrangedSubview(f); return f
        }
        a.accessoryView = stack
        a.window.initialFirstResponder = boxes.first
        guard a.runModal() == .alertFirstButtonReturn else { return nil }
        return boxes.map { $0.stringValue.trimmingCharacters(in: .whitespaces) }
    }

    func addAccount() {
        guard let v = ask("Add Claude Account",
                          "Pick a short name. You'll get a command claude-<name> that shares all your history. Your browser opens next so you can sign in to that account. If the browser is already signed in to claude.ai as another account, sign out there first or use a private window.",
                          fields: ["name, e.g. work", "email (optional, pre-fills the login page)"]) else { return }
        let name = v[0].lowercased(), email = v[1]
        guard name.range(of: "^[a-z0-9][a-z0-9-]{0,19}$", options: .regularExpression) != nil,
              !["main", "acc"].contains(name) else {
            note = ("Name must be lowercase letters, digits or -, up to 20 (not main).", true); render(); return
        }
        loginName = name; note = nil; render()
        DispatchQueue.global().async {
            let r = tool(binDir + "/claude-acc", ["add", name, "--no-login"])
            DispatchQueue.main.async {
                guard r.status == 0 else {
                    self.loginName = nil
                    self.note = (r.out.split(separator: "\n").first.map(String.init) ?? "claude-acc failed", true)
                    self.render(); return
                }
                self.readAll()
                self.login(name, email: email)
            }
        }
    }

    // `claude auth login` with no terminal opens the browser itself and exits when you've signed in.
    func login(_ name: String, email: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: binDir + "/claude")
        p.arguments = ["auth", "login"] + (email.isEmpty ? [] : ["--email", email])
        var env = ProcessInfo.processInfo.environment
        env.removeValue(forKey: "CLAUDE_CONFIG_DIR"); env.removeValue(forKey: "CLAUDE_ACCOUNT")
        if name != "main" { env["CLAUDE_CONFIG_DIR"] = configDir(name); env["CLAUDE_ACCOUNT"] = name }
        p.environment = env
        p.standardInput = FileHandle.nullDevice; p.standardOutput = Pipe(); p.standardError = Pipe()
        p.terminationHandler = { proc in
            DispatchQueue.main.async {
                let cancelled = self.loginProcess == nil
                self.loginProcess = nil; self.loginName = nil
                if proc.terminationStatus == 0 { self.finishLogin(name) }
                else { self.note = (cancelled ? "Login cancelled for \(name)." : "Login failed for \(name). Try “Log in in a terminal…”.", true); self.render() }
            }
        }
        do { try p.run() } catch { note = ("Could not start claude auth login.", true); loginName = nil; render(); return }
        loginProcess = p; loginName = name; note = nil
        render()
        // Give up after 10 minutes so a closed browser tab doesn't leave it waiting forever.
        DispatchQueue.main.asyncAfter(deadline: .now() + 600) { [weak p] in
            if let p = p, p.isRunning { p.terminate() }
        }
    }

    func finishLogin(_ name: String) {
        DispatchQueue.global().async {
            let id = identity(name)
            DispatchQueue.main.async {
                self.identities[name] = id
                let twin = self.identities.first { $0.key != name && $0.value.email != nil && $0.value.email == id.email }?.key
                if !id.loggedIn {
                    self.note = ("\(name) is still not logged in.", true)
                } else if let twin = twin {
                    self.note = ("\(name) is the same account as \(twin). Log in again with a different one.", true)
                } else {
                    self.note = ("\(name) logged in as \(self.email(id.email) ?? "?").", false)
                }
                self.render()
            }
        }
    }

    func cancelLogin() {
        let p = loginProcess
        loginProcess = nil
        p?.terminate()
    }

    func removeAccount(_ n: String) {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        if n == "main" {   // plain `claude` keeps the shared history in ~/.claude, so only its login goes
            a.messageText = "Remove main's login?"
            a.informativeText = "This logs plain `claude` out. History, sessions, settings and the other accounts are kept; log in again any time."
            a.addButton(withTitle: "Log out")
        } else {
            a.messageText = "Remove account \(n)?"
            a.informativeText = "This logs \(n) out and deletes claude-\(n). Shared history and sessions are kept."
            a.addButton(withTitle: "Remove")
        }
        a.addButton(withTitle: "Cancel")
        a.buttons.first?.hasDestructiveAction = true
        guard a.runModal() == .alertFirstButtonReturn else { return }
        DispatchQueue.global().async {
            let r = tool(binDir + "/claude-acc", ["rm", n, "--yes"])
            DispatchQueue.main.async {
                self.identities[n] = nil
                self.note = r.status == 0 ? (n == "main" ? "Logged main out." : "Removed \(n).", false) : ("Could not remove \(n).", true)
                self.readAll(); self.render()
            }
        }
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)  // menu bar only, no Dock icon
let delegate = App()
app.delegate = delegate
app.run()
