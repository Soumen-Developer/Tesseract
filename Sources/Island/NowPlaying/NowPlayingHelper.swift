import Foundation
import OSLog
import TesseractCore

private let helperLog = Logger(subsystem: "io.github.soumen-developer.tesseract", category: "island")

/// Mutable splitter owned by one pipe's serial handler queue.
private final class SplitterBox: @unchecked Sendable {
    var splitter = LineSplitter()
}

/// Runs the music helper (`/usr/bin/perl mediaremote-adapter.pl <framework> <command> …`): a
/// long-lived `stream` and short one-shot commands. The stream exits by itself when this process
/// dies (the parent watch added to the vendored script), so it is never left running.
@MainActor
public final class NowPlayingHelper {
    private let location: HelperLocation
    private var process: Process?
    private var stopRequested = false

    public init(location: HelperLocation) {
        self.location = location
    }

    public var isStreaming: Bool { process?.isRunning ?? false }
    public var streamPID: pid_t? {
        guard let process, process.isRunning else { return nil }
        return process.processIdentifier
    }

    // MARK: One-shot commands

    /// The helper's self-test: true on exit 0 (the first run after boot may exit 4; the caller retries).
    public func selfTest() async -> Bool {
        let (status, _) = await Self.run(location, [location.testClient.path, "test"])
        return status == 0
    }

    /// `get --no-artwork`: the current track, or nil when nothing is playing or the call failed.
    public func currentInfo() async -> NowPlayingInfo? {
        let (status, data) = await Self.run(location, ["get", "--no-artwork"])
        guard status == 0,
              let payload = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        let envelope: [String: Any] = ["type": "data", "diff": false, "payload": payload]
        guard let line = (try? JSONSerialization.data(withJSONObject: envelope)).map({ String(decoding: $0, as: UTF8.self) })
        else { return nil }
        var parser = NowPlayingStreamParser()
        parser.consume(line: line)
        return parser.current
    }

    public func send(_ command: NowPlayingCommand) async -> Bool {
        let (status, _) = await Self.run(location, ["send", String(command.rawValue)])
        return status == 0
    }

    public func seek(toSeconds seconds: Double) async -> Bool {
        let micros = Int64((max(0, seconds) * 1_000_000).rounded())
        let (status, _) = await Self.run(location, ["seek", String(micros)])
        return status == 0
    }

    /// Runs one helper command off the main actor; gives up (SIGTERM) after 15 s.
    private nonisolated static func run(_ location: HelperLocation, _ args: [String]) async -> (Int32, Data) {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
                var arguments = [location.script.path, location.framework.path]
                arguments.append(contentsOf: args)
                p.arguments = arguments
                let out = Pipe()
                p.standardOutput = out
                p.standardError = FileHandle.nullDevice
                p.standardInput = FileHandle.nullDevice
                do { try p.run() } catch {
                    continuation.resume(returning: (-1, Data()))
                    return
                }
                DispatchQueue.global().asyncAfter(deadline: .now() + 15) { if p.isRunning { p.terminate() } }
                let data = out.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                continuation.resume(returning: (p.terminationStatus, data))
            }
        }
    }

    // MARK: Stream

    /// Starts `stream --debounce=100` (artwork stays in; it is 125 to 160 KB per event). `onLine`
    /// gets each whole line on the main actor; `onExit` gets the exit status when the helper ends by
    /// itself or crashes (not after `stop()`). Does nothing if already streaming.
    public func startStream(onLine: @escaping (String) -> Void, onExit: @escaping (Int32) -> Void) {
        guard !isStreaming else { return }
        stopRequested = false
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        p.arguments = [location.script.path, location.framework.path, "stream", "--debounce=100"]
        let out = Pipe()
        let err = Pipe()
        p.standardOutput = out
        p.standardError = err
        p.standardInput = FileHandle.nullDevice

        let box = SplitterBox()  // only touched by the out handler's serial queue
        out.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil; return }
            let lines = box.splitter.append(data)
            if lines.isEmpty { return }
            DispatchQueue.main.async { for line in lines { onLine(line) } }
        }
        err.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil; return }
            let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            // The text can quote payload values (titles, artists): private, only the label is public.
            if !text.isEmpty { helperLog.error("helper stderr: \(text, privacy: .private)") }
        }
        p.terminationHandler = { [weak self] finished in
            let status = finished.terminationStatus
            DispatchQueue.main.async {
                guard let self, self.process === finished else { return }
                self.process = nil
                if !self.stopRequested { onExit(status) }
            }
        }
        do {
            try p.run()
            process = p
        } catch {
            helperLog.error("helper failed to start: \(error.localizedDescription, privacy: .public)")
            out.fileHandleForReading.readabilityHandler = nil
            err.fileHandleForReading.readabilityHandler = nil
            onExit(-1)
        }
    }

    /// SIGTERM, then SIGKILL after 1 s if it is still running. No `onExit` call follows.
    public func stop() {
        guard let p = process else { return }
        stopRequested = true
        process = nil
        if p.isRunning {
            p.terminate()
            let pid = p.processIdentifier
            DispatchQueue.global().asyncAfter(deadline: .now() + 1) {
                if p.isRunning { kill(pid, SIGKILL) }
            }
        }
    }

    /// Helper processes for this script: `/usr/bin/perl` processes whose command line contains the
    /// script path as a plain substring (not a regex), never this process or `excluding`.
    nonisolated static func leftoverPIDs(matching location: HelperLocation, excluding: Set<pid_t> = []) -> [pid_t] {
        let ps = Process()
        ps.executableURL = URL(fileURLWithPath: "/bin/ps")
        ps.arguments = ["-axo", "pid=,command="]
        let out = Pipe()
        ps.standardOutput = out
        ps.standardError = FileHandle.nullDevice
        guard (try? ps.run()) != nil else { return [] }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        ps.waitUntilExit()
        let me = getpid()
        var pids: [pid_t] = []
        for raw in String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline) {
            let line = raw.drop { $0 == " " }
            guard let space = line.firstIndex(of: " "), let pid = pid_t(line[line.startIndex..<space]) else { continue }
            let command = line[line.index(after: space)...].drop { $0 == " " }
            guard command.hasPrefix("/usr/bin/perl "), command.contains(location.script.path),
                  pid != me, !excluding.contains(pid) else { continue }
            pids.append(pid)
        }
        return pids
    }

    /// Kills helper processes left by an earlier run (see `leftoverPIDs`): SIGTERM, then SIGKILL after
    /// 1 s for any still alive. Pass the live stream's pid (and any in-flight one-shot's) in `excluding`.
    public nonisolated static func killLeftovers(matching location: HelperLocation, excluding: Set<pid_t> = []) {
        let pids = leftoverPIDs(matching: location, excluding: excluding)
        for pid in pids { kill(pid, SIGTERM) }
        guard !pids.isEmpty else { return }
        DispatchQueue.global().asyncAfter(deadline: .now() + 1) {
            // Re-check by command line so a recycled pid is never killed.
            for pid in leftoverPIDs(matching: location, excluding: excluding) where pids.contains(pid) {
                kill(pid, SIGKILL)
            }
        }
    }
}
