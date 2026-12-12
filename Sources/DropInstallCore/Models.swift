import Foundation

public enum FileKind: String, Codable, Sendable {
    case dmg, pkg, mpkg, app, zip, tar, tarGz, gz, sevenZ, directory, script, unknown

    public var displayName: String {
        switch self {
        case .dmg: return "Disk Image (DMG)"
        case .pkg: return "Installer Package (PKG)"
        case .mpkg: return "Installer Meta-Package (MPKG)"
        case .app: return "Application Bundle"
        case .zip: return "ZIP Archive"
        case .tar: return "TAR Archive"
        case .tarGz: return "Compressed TAR Archive"
        case .gz: return "GZip File"
        case .sevenZ: return "7-Zip Archive"
        case .directory: return "Folder"
        case .script: return "Shell Script"
        case .unknown: return "Unknown"
        }
    }
    public var isExtractableArchive: Bool { [.zip, .tar, .tarGz, .gz].contains(self) }
}

public enum ProjectKind: String, Codable, Sendable, CaseIterable {
    case xcodeWorkspace, xcodeProject, swiftPackage, xcodeGen, cocoaPods
    case cmake, makefile, cFamily, rust, node, python, scriptBased

    public var displayName: String {
        switch self {
        case .xcodeWorkspace: return "Xcode Workspace"
        case .xcodeProject: return "Xcode Project"
        case .swiftPackage: return "Swift Package"
        case .xcodeGen: return "XcodeGen Project"
        case .cocoaPods: return "CocoaPods Project"
        case .cmake: return "CMake Project"
        case .makefile: return "Makefile Project"
        case .cFamily: return "C/C++ Sources"
        case .rust: return "Rust Project"
        case .node: return "Node.js Project"
        case .python: return "Python Project"
        case .scriptBased: return "Script-Based Project"
        }
    }
    /// Kinds for which DropInstall implements build orchestration. Others are detection-only.
    public var isBuildable: Bool {
        [.xcodeWorkspace, .xcodeProject, .xcodeGen, .swiftPackage].contains(self)
    }
}

public enum Confidence: String, Codable, Sendable { case high, medium, low }

public enum Severity: Int, Codable, Sendable, Comparable {
    case info = 0, warning = 1, critical = 2
    public static func < (l: Severity, r: Severity) -> Bool { l.rawValue < r.rawValue }
}

public struct SecurityFinding: Codable, Hashable, Identifiable, Sendable {
    public var id: String { "\(severity.rawValue)|\(category)|\(source ?? "")|\(line ?? 0)|\(message)" }
    public var severity: Severity
    public var category: String
    public var message: String
    public var source: String?
    public var line: Int?
    public init(_ severity: Severity, _ category: String, _ message: String, source: String? = nil, line: Int? = nil) {
        self.severity = severity; self.category = category; self.message = message
        self.source = source; self.line = line
    }
}

public struct DetectedProject: Codable, Hashable, Identifiable, Sendable {
    public var id: String { root.path + "|" + kind.rawValue + "|" + (mainFile?.lastPathComponent ?? "") }
    public var kind: ProjectKind
    public var root: URL
    public var mainFile: URL?
    public var indicators: [String]
    public var confidence: Confidence
    public var requiredTools: [String]
    public var needsNetwork: Bool
    public var note: String?
    public init(kind: ProjectKind, root: URL, mainFile: URL? = nil, indicators: [String] = [],
                confidence: Confidence = .high, requiredTools: [String] = [], needsNetwork: Bool = false, note: String? = nil) {
        self.kind = kind; self.root = root; self.mainFile = mainFile; self.indicators = indicators
        self.confidence = confidence; self.requiredTools = requiredTools; self.needsNetwork = needsNetwork; self.note = note
    }
}

public enum OperationStage: Int, Codable, Sendable, CaseIterable {
    case importing, inspecting, identifying, checkingRequirements, securityReview, building, installing, verifying, completed

    public var title: String {
        switch self {
        case .importing: return "Importing"
        case .inspecting: return "Inspecting"
        case .identifying: return "Identifying"
        case .checkingRequirements: return "Checking Requirements"
        case .securityReview: return "Security Review"
        case .building: return "Building"
        case .installing: return "Installing"
        case .verifying: return "Verifying"
        case .completed: return "Completed"
        }
    }
    public var explanation: String {
        switch self {
        case .importing: return "Reading the file and preparing a private workspace."
        case .inspecting: return "Looking inside without running anything."
        case .identifying: return "Working out what kind of software this is."
        case .checkingRequirements: return "Checking tools, disk space and compatibility."
        case .securityReview: return "Reviewing signatures, scripts and risky operations."
        case .building: return "Compiling the project from source."
        case .installing: return "Placing the application at its destination."
        case .verifying: return "Confirming the result is complete and intact."
        case .completed: return "Finished."
        }
    }
}

public enum Architecture: String, Codable, Sendable, Hashable {
    case arm64, x86_64, i386, other
    public var displayName: String { self == .x86_64 ? "Intel (x86_64)" : self == .arm64 ? "Apple Silicon (arm64)" : rawValue }
}

public enum OperationOutcome: String, Codable, Sendable {
    case success, failed, cancelled
    case builtNotInstalled      // build succeeded but nothing was installed
    case awaitingInstaller      // handed to macOS Installer; not verified yet
    case completedUnverified    // a script finished but DropInstall cannot prove what changed
    public var isSuccess: Bool { self == .success }
}

public struct VerificationCheck: Codable, Hashable, Sendable {
    public var name: String
    public var passed: Bool
    public var detail: String
    public init(_ name: String, _ passed: Bool, _ detail: String) { self.name = name; self.passed = passed; self.detail = detail }
}

public struct VerificationResult: Codable, Sendable {
    public var checks: [VerificationCheck]
    public var passed: Bool { !checks.isEmpty && checks.allSatisfy(\.passed) }
    public init(checks: [VerificationCheck] = []) { self.checks = checks }
}
