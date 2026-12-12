import Foundation

public struct DependencyStatus: Codable, Hashable, Identifiable, Sendable {
    public var id: String { tool }
    public var tool: String
    public var found: Bool
    public var path: String?
    public var version: String?
    public var why: String
    public var installHint: String
}

public struct ToolInfo: Sendable {
    let why: String; let hint: String; let versionArgs: [String]
}

public enum DependencyInspector {
    static let catalog: [String: ToolInfo] = [
        "xcodebuild": .init(why: "Builds Xcode projects and workspaces.", hint: "Install Xcode from the Mac App Store, then open it once to accept the licence.", versionArgs: ["-version"]),
        "swift": .init(why: "Builds Swift packages.", hint: "Install Xcode, or the Command Line Tools with `xcode-select --install`.", versionArgs: ["--version"]),
        "git": .init(why: "Fetches source and dependencies.", hint: "Install the Command Line Tools with `xcode-select --install`.", versionArgs: ["--version"]),
        "xcodegen": .init(why: "Generates Xcode projects from project.yml.", hint: "Install with `brew install xcodegen` or from github.com/yonaskolb/XcodeGen.", versionArgs: ["--version"]),
        "pod": .init(why: "Installs CocoaPods dependencies.", hint: "Install with `brew install cocoapods` or `sudo gem install cocoapods`.", versionArgs: ["--version"]),
        "cmake": .init(why: "Configures CMake projects.", hint: "Install with `brew install cmake` or from cmake.org.", versionArgs: ["--version"]),
        "make": .init(why: "Runs Makefile builds.", hint: "Install the Command Line Tools with `xcode-select --install`.", versionArgs: ["--version"]),
        "clang": .init(why: "Compiles C/C++ code.", hint: "Install the Command Line Tools with `xcode-select --install`.", versionArgs: ["--version"]),
        "cargo": .init(why: "Builds Rust projects.", hint: "Install Rust from rustup.rs.", versionArgs: ["--version"]),
        "node": .init(why: "Runs Node.js projects.", hint: "Install from nodejs.org or `brew install node`.", versionArgs: ["--version"]),
        "npm": .init(why: "Installs Node.js dependencies.", hint: "Comes with Node.js.", versionArgs: ["--version"]),
        "python3": .init(why: "Runs Python projects.", hint: "Install from python.org or `brew install python`.", versionArgs: ["--version"]),
        "brew": .init(why: "Optional package manager used to install other tools.", hint: "See brew.sh. DropInstall never installs it for you.", versionArgs: ["--version"]),
    ]
    public static let allTools = ["xcodebuild", "swift", "git", "xcodegen", "pod", "cmake", "make", "clang", "cargo", "node", "npm", "python3", "brew"]
    /// Tools in /usr/bin that are only stubs until the Command Line Tools / Xcode are installed.
    static let developerShims: Set<String> = ["xcodebuild", "swift", "git", "make", "clang", "python3"]

    public static func locate(_ tool: String, fm: FileManager = .default) -> String? {
        let home = fm.homeDirectoryForCurrentUser.path
        let dirs = ProcessRunner.defaultPath.split(separator: ":").map(String.init) + ["\(home)/.cargo/bin", "\(home)/.local/bin"]
        return dirs.map { "\($0)/\(tool)" }.first { fm.isExecutableFile(atPath: $0) }
    }

    public static func inspect(_ tools: [String] = allTools) async -> [DependencyStatus] {
        let developerDirOK = (try? await ProcessRunner.run("/usr/bin/xcode-select", ["-p"], timeout: 10))?.succeeded ?? false
        var out: [DependencyStatus] = []
        for tool in tools {
            let info = catalog[tool] ?? ToolInfo(why: "Required by this project.", hint: "Install it and make sure it is on your PATH.", versionArgs: ["--version"])
            guard let path = locate(tool) else {
                out.append(.init(tool: tool, found: false, path: nil, version: nil, why: info.why, installHint: info.hint)); continue
            }
            if path.hasPrefix("/usr/bin/"), developerShims.contains(tool), !developerDirOK {
                out.append(.init(tool: tool, found: false, path: path, version: nil, why: info.why, installHint: info.hint)); continue
            }
            let r = try? await ProcessRunner.run(path, info.versionArgs, timeout: 15)
            if tool == "xcodebuild", r?.succeeded != true {
                out.append(.init(tool: tool, found: false, path: path, version: nil, why: info.why, installHint: info.hint)); continue
            }
            let version = (r?.stdout.isEmpty == false ? r?.stdout : r?.stderr)?.split(whereSeparator: \.isNewline).first.map(String.init)
            out.append(.init(tool: tool, found: true, path: path, version: version, why: info.why, installHint: info.hint))
        }
        return out
    }

    public static func missing(for project: DetectedProject, in statuses: [DependencyStatus]) -> [DependencyStatus] {
        project.requiredTools.compactMap { t in statuses.first { $0.tool == t && !$0.found } }
    }
}
