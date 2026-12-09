// Today's API-equivalent cost and activity, from Claude Code's session logs
// (~/.claude/projects/**/*.jsonl). All claude-acc accounts share that folder, so this is all accounts.
// Files only ever grow, so each one is read once and then only from where we stopped.
// Counting rules follow CCSwitcher (XueshiQiao/CCSwitcher, SessionParseCacheV2.swift), which matches
// ccusage: messages deduped by message.id:requestId keeping the largest-output copy, active time
// from 10-minute-gap periods plus 2 minutes per period, lines = net lines added by Write/Edit.
import Foundation

let projectsDir = NSHomeDirectory() + "/.claude/projects"

// $ per million tokens: input, output, cache read. Cache writes are 1.25x input (5 min) / 2x (1 h).
// Source: claude-api skill model table, cached 2026-10-06. Longest matching prefix wins.
let prices: [(prefix: String, input: Double, output: Double, read: Double)] = [
    ("claude-fable-5-1", 10, 50, 0.25), ("claude-mythos-5-1", 10, 50, 0.25),
    ("claude-fable-5", 10, 50, 1), ("claude-mythos-5", 10, 50, 1),
    ("claude-opus-5-5", 4, 20, 0.20), ("claude-opus-5", 5, 25, 0.50), ("claude-opus-4", 5, 25, 0.50),
    ("claude-sonnet-5", 2, 10, 0.20), ("claude-sonnet-4", 3, 15, 0.30),
    ("claude-haiku-5-5", 0.10, 0.50, 0.01), ("claude-haiku-4", 1, 5, 0.10),
]

func price(_ model: String) -> (input: Double, output: Double, read: Double)? {
    prices.filter { model.hasPrefix($0.prefix) }.max { $0.prefix.count < $1.prefix.count }
        .map { ($0.input, $0.output, $0.read) }
}

func family(_ model: String) -> String? {
    for f in ["opus", "sonnet", "haiku", "fable", "mythos"] where model.contains(f) {
        return f == "mythos" ? "Fable" : f.capitalized
    }
    return nil
}

struct DayStats {
    var day = Calendar.current.startOfDay(for: Date())
    var cost = 0.0
    var turns = 0                    // prompts you typed
    var lines = 0                    // net lines added by Edit/Write
    var replies: [String: Int] = [:] // model family -> assistant messages
    var times: [TimeInterval] = []   // every user/assistant event today
    var best: [String: (output: Double, cost: Double)] = [:]  // message.id:requestId -> counted copy

    var activeMinutes: Int {
        let t = times.sorted()
        guard var start = t.first else { return 0 }
        var end = start, total = 0.0
        for x in t.dropFirst() {
            if x - end <= 600 { end = x } else { total += end - start + 120; start = x; end = x }
        }
        total += end - start + 120
        return max(1, Int(total / 60))
    }
}

final class StatsReader {
    private(set) var today = DayStats()
    private var offsets: [String: UInt64] = [:]
    private let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f
    }()

    // Call off the main thread.
    func update() -> DayStats {
        let start = Calendar.current.startOfDay(for: Date())
        if start != today.day { today = DayStats(day: start); offsets = [:] }
        guard let e = FileManager.default.enumerator(at: URL(fileURLWithPath: projectsDir),
                                                     includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey]) else { return today }
        for case let url as URL in e where url.pathExtension == "jsonl" {
            guard let v = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
                  let mod = v.contentModificationDate, mod >= start,
                  let size = v.fileSize.map(UInt64.init) else { continue }
            let from = offsets[url.path] ?? 0
            if size <= from { continue }
            offsets[url.path] = from + read(url, from: from)
        }
        return today
    }

    // Parses complete lines after `from`; returns how many bytes were consumed.
    private func read(_ url: URL, from: UInt64) -> UInt64 {
        guard let h = try? FileHandle(forReadingFrom: url) else { return 0 }
        defer { try? h.close() }
        try? h.seek(toOffset: from)
        guard let data = try? h.readToEnd(), let lastNL = data.lastIndex(of: 0x0A) else { return 0 }
        let chunk = data[data.startIndex...lastNL]
        for line in chunk.split(separator: 0x0A) { parse(Data(line)) }
        return UInt64(chunk.count)
    }

    private func parse(_ line: Data) {
        guard let j = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let type = j["type"] as? String, type == "assistant" || type == "user",
              let ts = (j["timestamp"] as? String).flatMap(iso.date(from:)), ts >= today.day else { return }
        today.times.append(ts.timeIntervalSince1970)
        let msg = j["message"] as? [String: Any] ?? [:]

        if type == "user" {
            guard j["isMeta"] as? Bool != true, j["isSidechain"] as? Bool != true else { return }
            if let s = msg["content"] as? String, !s.isEmpty, !s.hasPrefix("<") { today.turns += 1 }
            else if let c = msg["content"] as? [[String: Any]],
                    !c.contains(where: { $0["type"] as? String == "tool_result" }) { today.turns += 1 }
            return
        }

        let id = (msg["id"] as? String ?? "") + ":" + (j["requestId"] as? String ?? "")
        let content = msg["content"] as? [[String: Any]] ?? []
        for block in content where block["type"] as? String == "tool_use" {
            let input = block["input"] as? [String: Any] ?? [:]
            switch block["name"] as? String {
            case "Write": today.lines += lineCount(input["content"])
            case "Edit": today.lines += max(0, lineCount(input["new_string"]) - lineCount(input["old_string"]))
            default: break
            }
        }
        let model = msg["model"] as? String ?? ""
        guard let p = price(model), let u = msg["usage"] as? [String: Any] else { return }
        func n(_ k: String, _ d: [String: Any] = u) -> Double { (d[k] as? NSNumber)?.doubleValue ?? 0 }
        let cc = u["cache_creation"] as? [String: Any]
        let write1h = cc.map { n("ephemeral_1h_input_tokens", $0) } ?? 0
        let write5m = n("cache_creation_input_tokens") - write1h
        let cost = (n("input_tokens") * p.input + n("output_tokens") * p.output
                    + n("cache_read_input_tokens") * p.read
                    + write5m * p.input * 1.25 + write1h * p.input * 2) / 1_000_000
        // A message is logged again as it streams; keep the copy with the most output.
        if let old = today.best[id] {
            guard n("output_tokens") > old.output else { return }
            today.cost += cost - old.cost
        } else {
            today.cost += cost
            if let f = family(model) { today.replies[f, default: 0] += 1 }
        }
        today.best[id] = (n("output_tokens"), cost)
    }

    private func lineCount(_ v: Any?) -> Int {
        guard let s = v as? String, !s.isEmpty else { return 0 }
        return s.reduce(into: 1) { if $1 == "\n" { $0 += 1 } }  // same as components(separatedBy:).count
    }
}
