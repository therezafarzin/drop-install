import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif

public struct ScriptReport: Codable, Hashable, Identifiable, Sendable {
    public var id: String { url.path }
    public var url: URL
    public var sha256: String
    public var lineCount: Int
    public var findings: [SecurityFinding]
    public var categories: Set<String>
    public var isText: Bool
    public var requiresStrongConfirmation: Bool { findings.contains { $0.severity == .critical } }
    public var usesNetwork: Bool { categories.contains("network") }
}

public enum FileHash {
    public static func sha256(_ url: URL) -> String {
        guard let data = try? Data(contentsOf: url) else { return "unreadable" }
        return sha256(data)
    }
    public static func sha256(_ data: Data) -> String {
        #if canImport(CryptoKit)
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        #else
        return "size-\(data.count)"   // non-macOS fallback used only for development/testing
        #endif
    }
}

/// Static, pattern-based review of shell scripts. It never executes anything.
/// It is a screening aid and can miss obfuscated behaviour; that is why approval is always explicit.
public enum SecurityAnalyzer {
    struct Rule { let pattern: String; let severity: Severity; let category: String; let message: String }

    static let rules: [Rule] = [
        .init(pattern: #"(^|[;&|\s])sudo\b"#, severity: .critical, category: "privilege", message: "Uses sudo (privilege escalation)."),
        .init(pattern: #"osascript.*administrator privileges"#, severity: .critical, category: "privilege", message: "Requests administrator privileges through AppleScript."),
        .init(pattern: #"(curl|wget)\b[^|;]*\|\s*(sudo\s+)?(ba|z)?sh\b"#, severity: .critical, category: "network", message: "Downloads and immediately executes remote code."),
        .init(pattern: #"\brm\s+(-[a-zA-Z]*[rR][a-zA-Z]*|--recursive)\b[^#\n]*(\s/(\s|$)|\s~/?(\s|$)|\$HOME/?(\s|$)|\s/\*)"#, severity: .critical, category: "destructive", message: "Recursive delete that may target / or your home folder."),
        .init(pattern: #"\brm\s+-[a-zA-Z]*[rR]"#, severity: .warning, category: "destructive", message: "Recursively deletes files."),
        .init(pattern: #"\b(mkfs|diskutil\s+(erase|partition|reformat)|dd\s+if=)"#, severity: .critical, category: "destructive", message: "Can erase or overwrite disks."),
        .init(pattern: #"xattr\s+[^#\n]*(-d\s+com\.apple\.quarantine|-cr\b|-rc\b)"#, severity: .critical, category: "gatekeeper", message: "Removes the quarantine flag (bypasses Gatekeeper checks)."),
        .init(pattern: #"spctl\s+[^#\n]*--(master-disable|global-disable)|csrutil\s+disable"#, severity: .critical, category: "gatekeeper", message: "Disables a macOS security protection."),
        .init(pattern: #">>?\s*~?/?[^\s]*\.(zshrc|zprofile|bashrc|bash_profile|profile|zshenv)\b"#, severity: .critical, category: "shell-config", message: "Modifies a shell configuration file."),
        .init(pattern: #"\b(curl|wget|git\s+(clone|pull|fetch)|npm\s+(install|i|ci)|pnpm\s+install|yarn\s+install|pip3?\s+install|brew\s+(install|upgrade|update)|cargo\s+(install|fetch)|pod\s+install|gem\s+install|scp|rsync\s+[^#\n]*:)\b"#, severity: .warning, category: "network", message: "Accesses the network or downloads dependencies."),
        .init(pattern: #"\b(defaults\s+write|launchctl|networksetup|pmset|dscl|scutil|systemsetup|nvram|tccutil|profiles\s+)"#, severity: .warning, category: "system-config", message: "Changes system or user configuration."),
        .init(pattern: #"\b(chmod\s+(-R\s+)?7[0-9][0-9]|chown\b)"#, severity: .warning, category: "system-config", message: "Changes file permissions or ownership."),
        .init(pattern: #"\b(cp|mv|ditto|rsync)\b[^#\n]*/Applications"#, severity: .warning, category: "replaces-app", message: "Copies into /Applications and may replace an existing app."),
        .init(pattern: #"/Library/(LaunchDaemons|LaunchAgents|Extensions|PrivilegedHelperTools)|/etc/"#, severity: .warning, category: "system-config", message: "Touches system-level locations."),
        .init(pattern: #"\beval\b|base64\s+(-d|--decode)[^#\n]*\||\bopenssl\s+enc\b[^#\n]*\|\s*(ba)?sh"#, severity: .warning, category: "obfuscation", message: "Uses eval or decodes content before running it."),
    ]
    static let compiled: [(Rule, NSRegularExpression)] = rules.compactMap { r in
        (try? NSRegularExpression(pattern: r.pattern, options: [.anchorsMatchLines])).map { (r, $0) }
    }

    public static func analyze(script url: URL) -> ScriptReport {
        guard let data = try? Data(contentsOf: url) else {
            return ScriptReport(url: url, sha256: "unreadable", lineCount: 0,
                                findings: [SecurityFinding(.warning, "unreadable", "The script could not be read.", source: url.lastPathComponent)],
                                categories: ["unreadable"], isText: false)
        }
        guard let text = String(data: data, encoding: .utf8) else {
            return ScriptReport(url: url, sha256: FileHash.sha256(data), lineCount: 0,
                                findings: [SecurityFinding(.critical, "binary", "The file isn't readable text, so it can't be reviewed.", source: url.lastPathComponent)],
                                categories: ["binary"], isText: false)
        }
        return analyze(text: text, url: url, hash: FileHash.sha256(data))
    }

    public static func analyze(text: String, url: URL, hash: String = "") -> ScriptReport {
        var findings: [SecurityFinding] = []
        var cats = Set<String>()
        let lines = text.components(separatedBy: .newlines)
        for (i, raw) in lines.enumerated() {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            let range = NSRange(line.startIndex..., in: line)
            for (rule, re) in compiled where re.firstMatch(in: line, options: [], range: range) != nil {
                findings.append(SecurityFinding(rule.severity, rule.category, rule.message, source: url.lastPathComponent, line: i + 1))
                cats.insert(rule.category)
            }
        }
        return ScriptReport(url: url, sha256: hash, lineCount: lines.count, findings: findings, categories: cats, isText: true)
    }
}
