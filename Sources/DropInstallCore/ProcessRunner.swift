import Foundation

public struct ProcessResult: Sendable {
    public let exitCode: Int32
    public let stdout: String
    public let stderr: String
    public let timedOut: Bool
    public let cancelled: Bool
    public var succeeded: Bool { exitCode == 0 && !timedOut && !cancelled }
}

public struct CommandRecord: Codable, Hashable, Sendable {
    public var executable: String
    public var arguments: [String]
    public var exitCode: Int32
    public var startedAt: Date
    public var duration: TimeInterval
    public var display: String { ([executable] + arguments).joined(separator: " ") }
}

private final class OutputBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    func append(_ d: Data) { lock.lock(); data.append(d); lock.unlock() }
    var string: String { lock.lock(); defer { lock.unlock() }; return String(decoding: data, as: UTF8.self) }
}

private final class ProcessBox: @unchecked Sendable {
    let process = Process()
    private let lock = NSLock()
    private var _timedOut = false, _cancelled = false
    var timedOut: Bool { lock.lock(); defer { lock.unlock() }; return _timedOut }
    var cancelled: Bool { lock.lock(); defer { lock.unlock() }; return _cancelled }
    func markTimedOut() { lock.lock(); _timedOut = true; lock.unlock(); terminateIfRunning() }
    func cancel() { lock.lock(); _cancelled = true; lock.unlock(); terminateIfRunning() }
    private func terminateIfRunning() { if process.isRunning { process.terminate() } }
}

/// Runs external tools with an argument array (never a shell string), a scrubbed environment,
/// a timeout and cooperative cancellation.
public enum ProcessRunner {
    public static let defaultPath = "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin"

    /// Only these variables are passed to child processes, so secrets in the parent environment don't leak.
    public static func sanitizedEnvironment(extra: [String: String] = [:]) -> [String: String] {
        let parent = ProcessInfo.processInfo.environment
        var env: [String: String] = ["PATH": defaultPath]
        for key in ["HOME", "USER", "LANG", "LC_ALL", "TMPDIR", "DEVELOPER_DIR", "SHELL"] {
            if let v = parent[key] { env[key] = v }
        }
        for (k, v) in extra { env[k] = v }
        return env
    }

    public static func run(
        _ executable: String, _ arguments: [String] = [],
        cwd: URL? = nil, environment: [String: String]? = nil,
        timeout: TimeInterval = 300,
        onOutput: (@Sendable (String) -> Void)? = nil
    ) async throws -> ProcessResult {
        guard FileManager.default.isExecutableFile(atPath: executable) else {
            throw InstallError.commandFailed(command: "\(executable) (not found)", exitCode: 127)
        }
        let box = ProcessBox()
        let p = box.process
        p.executableURL = URL(fileURLWithPath: executable)
        p.arguments = arguments
        if let cwd { p.currentDirectoryURL = cwd }
        p.environment = environment ?? sanitizedEnvironment()
        p.standardInput = FileHandle.nullDevice      // never wait on a prompt or agree to a licence for the user
        let out = Pipe(), err = Pipe()
        p.standardOutput = out; p.standardError = err
        let outBuf = OutputBuffer(), errBuf = OutputBuffer()
        out.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil; return }
            outBuf.append(d); onOutput?(String(decoding: d, as: UTF8.self))
        }
        err.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil; return }
            errBuf.append(d); onOutput?(String(decoding: d, as: UTF8.self))
        }

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<ProcessResult, Error>) in
                p.terminationHandler = { proc in
                    out.fileHandleForReading.readabilityHandler = nil
                    err.fileHandleForReading.readabilityHandler = nil
                    if let rest = try? out.fileHandleForReading.readToEnd() { outBuf.append(rest) }
                    if let rest = try? err.fileHandleForReading.readToEnd() { errBuf.append(rest) }
                    cont.resume(returning: ProcessResult(
                        exitCode: proc.terminationStatus, stdout: outBuf.string, stderr: errBuf.string,
                        timedOut: box.timedOut, cancelled: box.cancelled))
                }
                if box.cancelled {
                    out.fileHandleForReading.readabilityHandler = nil
                    err.fileHandleForReading.readabilityHandler = nil
                    cont.resume(returning: ProcessResult(exitCode: 130, stdout: "", stderr: "", timedOut: false, cancelled: true))
                    return
                }
                do { try p.run() } catch {
                    out.fileHandleForReading.readabilityHandler = nil
                    err.fileHandleForReading.readabilityHandler = nil
                    cont.resume(throwing: InstallError.commandFailed(command: executable, exitCode: 126))
                    return
                }
                if timeout > 0 {
                    DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { box.markTimedOut() }
                }
            }
        } onCancel: { box.cancel() }
    }

    /// Runs and records the command, streaming output to `log`.
    public static func runLogged(
        _ executable: String, _ arguments: [String] = [], cwd: URL? = nil,
        timeout: TimeInterval = 300, log: OperationLog
    ) async throws -> ProcessResult {
        let started = Date()
        log.append("$ " + ([executable] + arguments).joined(separator: " "))
        let result = try await run(executable, arguments, cwd: cwd, timeout: timeout) { log.appendRaw($0) }
        log.record(CommandRecord(executable: executable, arguments: arguments, exitCode: result.exitCode,
                                 startedAt: started, duration: Date().timeIntervalSince(started)))
        if result.cancelled { throw InstallError.cancelled }
        if result.timedOut { throw InstallError.timedOut(([executable] + arguments).joined(separator: " ")) }
        return result
    }
}

/// Thread-safe collector for the technical log and executed commands of one operation.
public final class OperationLog: @unchecked Sendable {
    private let lock = NSLock()
    private var text = ""
    private var commands: [CommandRecord] = []
    private var warnings: [String] = []
    public var onChange: (@Sendable (String) -> Void)?
    public init() {}
    public func append(_ line: String) { appendRaw(line.hasSuffix("\n") ? line : line + "\n") }
    public func appendRaw(_ chunk: String) {
        lock.lock(); text += chunk
        if text.count > 400_000 { text = "…(earlier output trimmed)…\n" + String(text.suffix(300_000)) }
        let snapshot = text; lock.unlock()
        onChange?(snapshot)
    }
    public func record(_ c: CommandRecord) { lock.lock(); commands.append(c); lock.unlock() }
    public func warn(_ w: String) { lock.lock(); warnings.append(w); lock.unlock(); append("warning: " + w) }
    public var fullText: String { lock.lock(); defer { lock.unlock() }; return text }
    public var records: [CommandRecord] { lock.lock(); defer { lock.unlock() }; return commands }
    public var warningList: [String] { lock.lock(); defer { lock.unlock() }; return warnings }
}
