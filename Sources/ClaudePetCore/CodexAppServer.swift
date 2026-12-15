import Foundation

/// Codex's live quota, asked of Codex itself rather than read back from its files.
///
/// **Why this exists next to `CodexRolloutReader`:** the rollouts only hold the percentage Codex had
/// when its last turn ended, while Codex's own app asks its server. The two disagreed (88% here, 100%
/// there) and no file on disk carries the live figure — checked in `~/.codex` (sqlite, logs, global
/// state) and `~/Library/Application Support/Codex`. `codex app-server`'s `account/rateLimits/read` is
/// the same call the app makes.
///
/// **This is the one exception to "ClaudePet never makes a network request", so it is opt-in
/// (`MetricsStore.codexLiveEnabled`, off by default):** ClaudePet itself opens no socket and never
/// reads `~/.codex/auth.json`. It starts the user's own `codex` binary and asks over stdio; Codex
/// authenticates and contacts its server with its own credentials. Without the setting nothing runs.
public enum CodexAppServerReader {
    /// How long one `fetch` may take before the child is killed. The app-server answers in well under
    /// a second once it has started; this bounds a hung one.
    public static let timeout: TimeInterval = 15

    /// Where a GUI app can find `codex`: its PATH is launchd's, not the user's shell's.
    static let candidatePaths = [
        "/Applications/Codex.app/Contents/Resources/codex",
        "/opt/homebrew/bin/codex",
        "/usr/local/bin/codex",
        NSHomeDirectory() + "/.local/bin/codex",
        NSHomeDirectory() + "/.bun/bin/codex",
        NSHomeDirectory() + "/.npm-global/bin/codex",
    ]

    /// The first candidate that is executable, else whatever the user's login shell resolves
    /// (nvm/volta installs live only on the shell's PATH).
    public static func locateBinary() -> String? {
        let fm = FileManager.default
        if let hit = candidatePaths.first(where: { fm.isExecutableFile(atPath: $0) }) { return hit }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = ["-lc", "command -v codex"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let path = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return fm.isExecutableFile(atPath: path) ? path : nil
    }

    /// Blocking: call off the main actor. `[]` for any failure (no codex, not signed in, timeout,
    /// an older Codex without the method) — the caller then keeps the rollout reading.
    public static func fetch(binary: String? = nil, now: Date = Date()) -> [CodexLimit] {
        guard let bin = binary ?? locateBinary() else { return [] }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: bin)
        p.arguments = ["app-server"]
        let stdin = Pipe(), stdout = Pipe()
        p.standardInput = stdin
        p.standardOutput = stdout
        p.standardError = FileHandle.nullDevice

        let lock = NSLock()
        var buffer = Data()
        var result: [CodexLimit]?
        let done = DispatchSemaphore(value: 0)
        stdout.fileHandleForReading.readabilityHandler = { h in
            let chunk = h.availableData
            lock.lock(); defer { lock.unlock() }
            guard !chunk.isEmpty, result == nil else { return }
            buffer.append(chunk)
            while let nl = buffer.firstIndex(of: 0x0A) {
                let line = buffer[buffer.startIndex..<nl]
                buffer.removeSubrange(buffer.startIndex...nl)
                if let limits = parse(responseLine: Data(line), recordedAt: now) {
                    result = limits
                    done.signal()
                    return
                }
            }
        }
        defer {
            stdout.fileHandleForReading.readabilityHandler = nil
            if p.isRunning { p.terminate() }
        }
        guard (try? p.run()) != nil else { return [] }

        let handle = stdin.fileHandleForWriting
        let requests = [
            #"{"id":1,"method":"initialize","params":{"clientInfo":{"name":"ClaudePet","version":"\#(ClaudePetCore.version)"}}}"#,
            #"{"method":"initialized"}"#,
            #"{"id":2,"method":"account/rateLimits/read"}"#,
        ]
        for r in requests { try? handle.write(contentsOf: Data((r + "\n").utf8)) }

        guard done.wait(timeout: .now() + timeout) == .success else { return [] }
        lock.lock(); defer { lock.unlock() }
        return result ?? []
    }

    /// One JSON-RPC line as limits, or nil unless it is the reply to request 2 with a usable window.
    /// A window with a missing field is dropped, never defaulted — same rule as the other readers.
    static func parse(responseLine line: Data, recordedAt: Date) -> [CodexLimit]? {
        guard let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              (obj["id"] as? NSNumber)?.intValue == 2,
              let result = obj["result"] as? [String: Any],
              let limits = result["rateLimits"] as? [String: Any] else { return nil }
        let rows = ["primary", "secondary"].compactMap { key -> CodexLimit? in
            guard let w = limits[key] as? [String: Any],
                  let minutes = (w["windowDurationMins"] as? NSNumber)?.intValue,
                  let pct = (w["usedPercent"] as? NSNumber)?.doubleValue,
                  let reset = (w["resetsAt"] as? NSNumber)?.doubleValue,
                  minutes > 0, pct >= 0 else { return nil }
            return CodexLimit(windowMinutes: minutes, utilization: pct,
                              resetsAt: Date(timeIntervalSince1970: reset), recordedAt: recordedAt)
        }
        return rows.isEmpty ? nil : rows.sorted { $0.windowMinutes < $1.windowMinutes }
    }

    /// The live percentages with the rollouts' token counts: Codex reports a percentage and never a
    /// count, and the count (see `CodexLimit.tokensUsed`) is only ever summed from the rollouts. The
    /// match is by window length; a rollout window that already rolled over has no count to lend.
    public static func merge(live: [CodexLimit], rollouts: [CodexLimit]) -> [CodexLimit] {
        live.map { l in
            let tokens = rollouts.first {
                $0.windowMinutes == l.windowMinutes && abs($0.resetsAt.timeIntervalSince(l.resetsAt)) < 120
            }?.tokensUsed
            return CodexLimit(windowMinutes: l.windowMinutes, utilization: l.utilization,
                              resetsAt: l.resetsAt, recordedAt: l.recordedAt, tokensUsed: tokens)
        }
    }
}
