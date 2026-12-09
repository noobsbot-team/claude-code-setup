// Data for the menu bar app: usage files, logins, API, recent folders, running sessions, alerts,
// opening Terminal. Mirrors linux/claude-tray so all three platforms read and write the same files.
import AppKit
import Darwin

let homeDir = NSHomeDirectory()
let appDir = homeDir + "/claude-usage-menubar"         // binary, alerts.json, run/*.command, error.log
let accountsDir = homeDir + "/.claude-accounts"
let usageDir = accountsDir + "/.usage"                 // <account>.json, shared with statusline.sh
let binDir = homeDir + "/.local/bin"
let mainDir = homeDir + "/.claude"
let usageURL = URL(string: "https://api.anthropic.com/api/oauth/usage")!
let usagePageURL = URL(string: "https://claude.ai/settings/usage")!
let sessionWindow: TimeInterval = 5 * 3600
let weeklyWindow: TimeInterval = 7 * 86400
let staleSeconds: TimeInterval = 1800   // numbers older than this are drawn dimmed
let backoffBase: TimeInterval = 600     // after a 429 with no Retry-After; doubles each time, max 1 h

struct Window { let pct: Int; let resets: Date? }
// `time` is when the numbers were true; extras.swift's modules take this shape.
struct Account { let name: String; var session: Window?, weekly: Window?, time: Date? }
struct Identity { let loggedIn: Bool; let email: String?; let plan: String? }

// One usage file. `live` = last time Claude Code itself reported (the account in use);
// API answers keep the previous `live`, so they never make an idle account look "in use".
struct Feed {
    var session: Window?, weekly: Window?
    var updated: Date
    var live: Date?
    var fromAPI: Bool
}

func accountNames() -> [String] {
    let extra = ((try? FileManager.default.contentsOfDirectory(atPath: accountsDir)) ?? [])
        .filter { $0.range(of: "^[a-z0-9][a-z0-9-]{0,19}$", options: .regularExpression) != nil && isDir(accountsDir + "/" + $0) }.sorted()   // same rule as claude-acc; skips Claude Code's <name>.lock dirs
    return ["main"] + extra
}

func isDir(_ p: String) -> Bool { var d: ObjCBool = false; return FileManager.default.fileExists(atPath: p, isDirectory: &d) && d.boolValue }
func configDir(_ name: String) -> String { name == "main" ? mainDir : accountsDir + "/" + name }
func command(_ name: String) -> String { name == "main" ? "claude" : "claude-\(name)" }

func clampPct(_ v: Double) -> Int { max(0, min(100, Int(v.rounded()))) }

func feedWindow(_ raw: [String: Any], _ key: String) -> Window? {
    guard let b = raw[key] as? [String: Any], let pct = (b["pct"] as? NSNumber)?.doubleValue else { return nil }
    let t = (b["resets_at"] as? NSNumber)?.doubleValue ?? 0
    return Window(pct: clampPct(pct), resets: t > 0 ? Date(timeIntervalSince1970: t) : nil)
}

func readFeed(_ name: String) -> Feed? {
    guard let data = FileManager.default.contents(atPath: "\(usageDir)/\(name).json"),
          let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let t = (raw["updated"] as? NSNumber)?.doubleValue, t > 0 else { return nil }  // missing or mid-write
    let api = raw["source"] as? String == "api"
    let live = (raw["live"] as? NSNumber)?.doubleValue
    return Feed(session: feedWindow(raw, "session"), weekly: feedWindow(raw, "weekly"),
                updated: Date(timeIntervalSince1970: t),
                live: api ? live.flatMap { $0 > 0 ? Date(timeIntervalSince1970: $0) : nil } : Date(timeIntervalSince1970: t),
                fromAPI: api)
}

// Save an API answer unless Claude Code wrote something newer meanwhile.
func saveAPIFeed(_ name: String, _ s: Window?, _ w: Window?) {
    let old = readFeed(name)
    let now = Date()
    if let o = old, o.updated >= now { return }
    func blob(_ w: Window?) -> [String: Any] { ["pct": w?.pct ?? 0, "resets_at": Int(w?.resets?.timeIntervalSince1970 ?? 0)] }
    var out: [String: Any] = ["updated": Int(now.timeIntervalSince1970), "session": blob(s), "weekly": blob(w), "source": "api"]
    if let l = old?.live { out["live"] = Int(l.timeIntervalSince1970) }
    try? FileManager.default.createDirectory(atPath: usageDir, withIntermediateDirectories: true)
    if let data = try? JSONSerialization.data(withJSONObject: out) {
        try? data.write(to: URL(fileURLWithPath: "\(usageDir)/\(name).json"), options: .atomic)
    }
}

// Run a command-line tool for account `name` ("main" = plain ~/.claude). Blocks; call off the main thread.
func tool(_ path: String, _ args: [String], account name: String? = nil) -> (status: Int32, out: String) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = args
    var env = ProcessInfo.processInfo.environment
    env["PATH"] = "\(binDir):/usr/local/bin:/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin"
    env.removeValue(forKey: "CLAUDE_CONFIG_DIR"); env.removeValue(forKey: "CLAUDE_ACCOUNT")
    if let n = name, n != "main" { env["CLAUDE_CONFIG_DIR"] = configDir(n); env["CLAUDE_ACCOUNT"] = n }
    p.environment = env
    let out = Pipe(); p.standardOutput = out; p.standardError = out
    p.standardInput = FileHandle.nullDevice
    guard (try? p.run()) != nil else { return (-1, "could not run \(path)") }
    let data = out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return (p.terminationStatus, String(decoding: data, as: UTF8.self))
}

func identity(_ name: String) -> Identity {
    let r = tool(binDir + "/claude", ["auth", "status", "--json"], account: name)
    guard let data = r.out.data(using: .utf8),
          let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
        return Identity(loggedIn: false, email: nil, plan: nil)
    }
    return Identity(loggedIn: j["loggedIn"] as? Bool ?? false, email: j["email"] as? String,
                    plan: (j["subscriptionType"] as? String).map { $0.capitalized })
}

// Keychain item holding an account's Claude Code login. Main's is "Claude Code-credentials".
// TODO: the name Claude Code uses for a CLAUDE_CONFIG_DIR login isn't known yet; until it is,
// extra accounts get usage only from the status line (no API check while idle).
func keychainService(_ name: String) -> String? { name == "main" ? "Claude Code-credentials" : nil }

func loadToken(_ name: String) -> String? {
    guard let service = keychainService(name) else { return nil }
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/security")
    p.arguments = ["find-generic-password", "-s", service, "-w"]
    let out = Pipe(); p.standardOutput = out; p.standardError = Pipe()
    guard (try? p.run()) != nil else { return nil }
    let data = out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
    if let inner = obj["claudeAiOauth"] as? [String: Any] { return inner["accessToken"] as? String }
    return obj["accessToken"] as? String
}

func parseDate(_ s: Any?) -> Date? {
    guard let s = s as? String else { return nil }
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let d = f.date(from: s) { return d }
    f.formatOptions = [.withInternetDateTime]
    return f.date(from: s)
}

// API shape: {"five_hour": {"utilization": 38.0, "resets_at": "2026-…Z"}, ...}
func apiWindow(_ raw: [String: Any], _ key: String) -> Window? {
    guard let b = raw[key] as? [String: Any] else { return nil }
    return Window(pct: clampPct((b["utilization"] as? Double) ?? 0), resets: parseDate(b["resets_at"]))
}

enum APIResult { case ok(Window?, Window?), failed(String, code: Int, retryAfter: TimeInterval?) }

// Blocking; call off the main thread. On 401 lets the official CLI refresh the token, then retries once.
func fetchUsage(_ name: String, retried: Bool = false) -> APIResult {
    guard let token = loadToken(name) else { return .failed("no login token", code: 0, retryAfter: nil) }
    var req = URLRequest(url: usageURL, timeoutInterval: 15)
    req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    req.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
    req.setValue("claude-menubar/0.3", forHTTPHeaderField: "User-Agent")
    req.setValue("application/json", forHTTPHeaderField: "Accept")
    let sem = DispatchSemaphore(value: 0)
    var result = APIResult.failed("no response", code: 0, retryAfter: nil)
    URLSession.shared.dataTask(with: req) { data, resp, err in
        defer { sem.signal() }
        let http = resp as? HTTPURLResponse, code = http?.statusCode ?? 0
        if let err = err { result = .failed(err.localizedDescription, code: 0, retryAfter: nil); return }
        guard code == 200, let data = data,
              let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            let msg = [401: "token expired", 429: "rate-limited"][code] ?? "HTTP \(code)"
            result = .failed(msg, code: code, retryAfter: (http?.value(forHTTPHeaderField: "Retry-After")).flatMap(TimeInterval.init))
            return
        }
        result = .ok(apiWindow(raw, "five_hour"), apiWindow(raw, "seven_day"))
    }.resume()
    sem.wait()
    if case .failed(_, let code, _) = result, code == 401, !retried {
        _ = identity(name)
        return fetchUsage(name, retried: true)
    }
    return result
}

// MARK: Recent folders and running sessions

// Most recent project folders from the shared prompt history, newest first.
func recentFolders(limit: Int = 5) -> [String] {
    guard let h = FileHandle(forReadingAtPath: mainDir + "/history.jsonl") else { return [] }
    defer { try? h.close() }
    let size = (try? h.seekToEnd()) ?? 0
    try? h.seek(toOffset: size > 512 * 1024 ? size - 512 * 1024 : 0)
    let text = String(decoding: (try? h.readToEnd()) ?? Data(), as: UTF8.self)
    var seen = Set<String>(), out: [String] = []
    for line in text.split(separator: "\n").reversed() {
        guard let d = line.data(using: .utf8),
              let p = (try? JSONSerialization.jsonObject(with: d) as? [String: Any])?["project"] as? String,
              !seen.contains(p) else { continue }
        seen.insert(p)
        if isDir(p) { out.append(p); if out.count >= limit { break } }
    }
    return out
}

// Recent Claude Code conversations (shared by all accounts), newest first: title, folder, last activity.
// Title: one you set (/rename) > Claude's auto title > your last prompt. Only each file's tail is read, and
// results are cached until the file changes.
struct RecentSession { let id: String, title: String, cwd: String, at: Date, path: String }
private var sessionCache: [String: (Date, RecentSession?)] = [:]

func recentSessions(limit: Int = 5) -> [RecentSession] {
    let fm = FileManager.default, root = mainDir + "/projects"
    var files: [(String, Date)] = []
    for d in (try? fm.contentsOfDirectory(atPath: root)) ?? [] {
        for f in (try? fm.contentsOfDirectory(atPath: root + "/" + d)) ?? [] where f.hasSuffix(".jsonl") {
            let p = root + "/" + d + "/" + f
            if let m = (try? fm.attributesOfItem(atPath: p))?[.modificationDate] as? Date { files.append((p, m)) }
        }
    }
    var out: [RecentSession] = []
    for (p, m) in files.sorted(by: { $0.1 > $1.1 }) {
        if let c = sessionCache[p], c.0 == m { if let s = c.1 { out.append(s) } }
        else { let s = readSession(p, m); sessionCache[p] = (m, s); if let s = s { out.append(s) } }
        if out.count >= limit { break }
    }
    return out
}

private func readSession(_ path: String, _ at: Date) -> RecentSession? {
    guard let h = FileHandle(forReadingAtPath: path) else { return nil }
    defer { try? h.close() }
    let size = (try? h.seekToEnd()) ?? 0
    try? h.seek(toOffset: size > 256 * 1024 ? size - 256 * 1024 : 0)
    let text = String(decoding: (try? h.readToEnd()) ?? Data(), as: UTF8.self)
    var custom: String?, ai: String?, prompt: String?
    for line in text.split(separator: "\n").reversed() {
        guard line.contains("\"customTitle\"") || line.contains("\"aiTitle\"") || line.contains("\"lastPrompt\""),
              let o = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any] else { continue }
        if custom == nil { custom = o["customTitle"] as? String }
        if ai == nil { ai = o["aiTitle"] as? String }
        if prompt == nil { prompt = o["lastPrompt"] as? String }
        if custom != nil { break }
    }
    // The folder it started in (later lines follow any `cd`); --resume looks for the session there.
    try? h.seek(toOffset: 0)
    let head = String(decoding: (try? h.read(upToCount: 64 * 1024)) ?? Data(), as: UTF8.self)
    let cwd = head.split(separator: "\n").lazy.compactMap { line -> String? in
        guard line.contains("\"cwd\"") else { return nil }
        return ((try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any])?["cwd"] as? String
    }.first
    guard let dir = cwd, let title = [custom, ai, prompt].compactMap({ $0 }).first(where: { !$0.isEmpty }) else { return nil }
    let id = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
    return RecentSession(id: id, title: title.replacingOccurrences(of: "\n", with: " "), cwd: dir, at: at, path: path)
}

func shortPath(_ p: String) -> String { p.hasPrefix(homeDir) ? "~" + p.dropFirst(homeDir.count) : p }

struct RunningSession { let account: String, name: String, cwd: String, busy: Bool, background: Bool, at: Date, id: String }

// When a process started, from the kernel (same instant `ps -o lstart` prints).
func processStart(_ pid: Int32) -> Date? {
    var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride
    var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
    guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
    let tv = info.kp_proc.p_un.__p_starttime
    return Date(timeIntervalSince1970: Double(tv.tv_sec) + Double(tv.tv_usec) / 1e6)
}

// sessions/<pid>.json "procStart" looks like `ps -o lstart` output but is in UTC.
let lstartFormatter: DateFormatter = {
    let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "UTC")
    f.dateFormat = "EEE MMM d HH:mm:ss yyyy"; return f
}()

// Open Claude Code sessions, from each account's sessions/<pid>.json, busiest and newest first.
// A file counts only while its process is alive and is the same process (start time matches).
func runningSessions(_ names: [String]) -> [RunningSession] {
    var out: [RunningSession] = []
    for n in names {
        let dir = configDir(n) + "/sessions"
        for f in (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [] where f.hasSuffix(".json") {
            guard let data = FileManager.default.contents(atPath: dir + "/" + f),
                  let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let pid = (j["pid"] as? NSNumber)?.int32Value, j["spare"] as? Bool != true,
                  let started = processStart(pid) else { continue }
            if let ps = j["procStart"] as? String,
               let d = lstartFormatter.date(from: ps.split(separator: " ").joined(separator: " ")),
               abs(d.timeIntervalSince(started)) > 2 { continue }   // pid was reused
            let at = ((j["statusUpdatedAt"] ?? j["startedAt"]) as? NSNumber)?.doubleValue ?? 0
            out.append(RunningSession(account: n, name: j["name"] as? String ?? "", cwd: j["cwd"] as? String ?? "",
                                      busy: j["status"] as? String == "busy", background: j["kind"] as? String == "bg",
                                      at: Date(timeIntervalSince1970: at / 1000), id: j["sessionId"] as? String ?? ""))
        }
    }
    return out.sorted { $0.busy != $1.busy ? $0.busy : $0.at > $1.at }
}

// MARK: Terminal

func shellQuote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

// Opens Terminal running `claude-acc <args>` in `cwd` via a throwaway .command file (no Automation
// permission needed). The window stays open if the command fails, or always with `hold`.
func runInTerminal(cwd: String, _ args: [String], hold: Bool = false) {
    let dir = appDir + "/run"
    try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    // Old scripts from earlier clicks.
    for f in (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [] {
        let p = dir + "/" + f
        if let m = (try? FileManager.default.attributesOfItem(atPath: p))?[.modificationDate] as? Date,
           Date().timeIntervalSince(m) > 3600 { try? FileManager.default.removeItem(atPath: p) }
    }
    let script = """
        #!/bin/bash
        cd \(shellQuote(cwd)) || exit 1
        unset CLAUDE_CONFIG_DIR CLAUDE_ACCOUNT
        clear
        \(([binDir + "/claude-acc"] + args).map(shellQuote).joined(separator: " ")); s=$?
        if [ \(hold ? 1 : 0) = 1 ] || [ $s -ne 0 ]; then echo; read -rp "[exited with $s] Press Enter to close." _; fi

        """
    let path = "\(dir)/claude-\(UUID().uuidString.prefix(8)).command"
    guard (try? script.write(toFile: path, atomically: true, encoding: .utf8)) != nil else { return }
    chmod(path, 0o700)
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    p.arguments = ["-a", "Terminal", path]
    try? p.run()
}

// MARK: Alerts

func notify(_ title: String, _ body: String) {
    func esc(_ s: String) -> String { s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") }
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
    p.arguments = ["-e", "display notification \"\(esc(body))\" with title \"\(esc(title))\""]
    try? p.run()
}

// Notifications when an account passes 80% / 95%, and when a limit that hit 95% resets.
// Remembers per account and window what it already said (alerts.json), so restarts don't repeat;
// the very first run learns the current levels quietly. Same rules as linux/claude-tray.
final class Alerts {
    let path = appDir + "/alerts.json"
    var state: [String: [String: [String: Any]]]?
    init() {
        if let d = FileManager.default.contents(atPath: path),
           let j = try? JSONSerialization.jsonObject(with: d) as? [String: [String: [String: Any]]] { state = j }
    }

    func check(_ feeds: [String: Feed]) {
        let quiet = state == nil
        var st = state ?? [:], changed = quiet
        let now = Date().timeIntervalSince1970
        for (n, f) in feeds {
            for (key, w, label) in [("session", f.session, "5-hour"), ("weekly", f.weekly, "weekly")] {
                guard let w = w else { continue }
                let resets = w.resets?.timeIntervalSince1970 ?? 0
                var s = st[n]?[key]
                let what = "\(n)'s \(label) limit"
                if let cur = s, resets > 0, resets <= now, (cur["resets"] as? Double) == resets {
                    if (cur["level"] as? Int ?? 0) >= 95, cur["told_reset"] as? Bool != true {
                        s?["told_reset"] = true; changed = true
                        if !quiet { notify("Claude: limit reset", "\(what) has reset. \(n) is ready to use again.") }
                        st[n, default: [:]][key] = s
                    }
                    continue
                }
                if s == nil || (s?["resets"] as? Double) != resets { s = ["resets": resets, "level": 0]; changed = true }
                let level = [95, 80].first { w.pct >= $0 } ?? 0
                if level > (s?["level"] as? Int ?? 0) {
                    s?["level"] = level; changed = true
                    let left = resets > now ? " Resets in \(duration(Int(resets - now)))." : ""
                    if !quiet { notify("Claude: \(n) at \(w.pct)%", "\(what) is \(w.pct)% used.\(left)") }
                }
                st[n, default: [:]][key] = s
            }
        }
        state = st
        if changed, let d = try? JSONSerialization.data(withJSONObject: st) {
            try? d.write(to: URL(fileURLWithPath: path), options: .atomic)
        }
    }
}

// MARK: Formatting

func duration(_ secs: Int) -> String {
    let days = secs / 86400, hours = (secs % 86400) / 3600, mins = (secs % 3600) / 60
    if days > 0 { return "\(days)d \(hours)h" }
    if hours > 0 { return "\(hours)h \(String(format: "%02d", mins))m" }
    return "\(max(mins, 1))m"
}

func ago(_ d: Date) -> String {
    let secs = Int(Date().timeIntervalSince(d))
    return secs < 60 ? "just now" : "\(duration(secs)) ago"
}

let todayFormatter: DateFormatter = { let f = DateFormatter(); f.setLocalizedDateFormatFromTemplate("jmm"); return f }()
let weekFormatter: DateFormatter = { let f = DateFormatter(); f.setLocalizedDateFormatFromTemplate("EEEjmm"); return f }()
func clock(_ d: Date) -> String {
    (Calendar.current.isDateInToday(d) ? todayFormatter : weekFormatter).string(from: d)
}

func heat(_ pct: Int) -> NSColor? {
    pct >= 90 ? .systemRed : pct >= 70 ? .systemOrange : nil
}
