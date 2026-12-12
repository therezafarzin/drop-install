import Foundation

public struct BuildCommand: Hashable, Sendable {
    public var executable: String
    public var arguments: [String]
    public var cwd: URL
    public var purpose: String
    public var display: String { ([executable] + arguments).joined(separator: " ") }
}

public struct XcodeListing: Hashable, Sendable {
    public var schemes: [String]
    public var configurations: [String]
    public var targets: [String]
}

public enum BuildCommandFactory {
    public static let xcodebuildPath = "/usr/bin/xcodebuild"

    static func container(_ p: DetectedProject) -> [String] {
        guard let main = p.mainFile else { return [] }
        return [p.kind == .xcodeWorkspace ? "-workspace" : "-project", main.path]
    }

    public static func list(project p: DetectedProject) -> BuildCommand {
        BuildCommand(executable: xcodebuildPath, arguments: container(p) + ["-list", "-json"], cwd: p.root, purpose: "Discover schemes and configurations")
    }

    public static func xcodebuild(project p: DetectedProject, scheme: String, configuration: String,
                                  derivedData: URL, action: String = "build", jobs: Int? = nil) -> BuildCommand {
        var args = container(p) + ["-scheme", scheme, "-configuration", configuration,
                                   "-derivedDataPath", derivedData.path, "-destination", "platform=macOS"]
        if let j = jobs, j > 0 { args += ["-jobs", String(j)] }
        args.append(action)
        return BuildCommand(executable: xcodebuildPath, arguments: args, cwd: p.root,
                            purpose: action == "test" ? "Run tests for scheme \(scheme)" : "Build scheme \(scheme) (\(configuration))")
    }

    public static func swiftBuild(root: URL, configuration: String, jobs: Int? = nil) -> BuildCommand {
        var args = ["build", "-c", configuration.lowercased() == "debug" ? "debug" : "release"]
        if let j = jobs, j > 0 { args += ["--jobs", String(j)] }
        return BuildCommand(executable: "/usr/bin/swift", arguments: args, cwd: root, purpose: "Build Swift package")
    }

    public static func swiftTest(root: URL) -> BuildCommand {
        BuildCommand(executable: "/usr/bin/swift", arguments: ["test"], cwd: root, purpose: "Run Swift package tests")
    }

    public static func xcodegen(root: URL, path: String) -> BuildCommand {
        BuildCommand(executable: path, arguments: ["generate", "--spec", root.appendingPathComponent("project.yml").path], cwd: root,
                     purpose: "Generate the Xcode project from project.yml")
    }

    public static func podInstall(root: URL, path: String) -> BuildCommand {
        BuildCommand(executable: path, arguments: ["install"], cwd: root, purpose: "Install CocoaPods dependencies (network)")
    }

    /// Parses `xcodebuild -list -json` for either a project or a workspace.
    public static func parseListing(_ data: Data) -> XcodeListing? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let body = (obj["project"] as? [String: Any]) ?? (obj["workspace"] as? [String: Any])
        guard let b = body else { return nil }
        return XcodeListing(schemes: b["schemes"] as? [String] ?? [], configurations: b["configurations"] as? [String] ?? [],
                            targets: b["targets"] as? [String] ?? [])
    }

    /// Finds .app bundles produced under DerivedData's Products folder (top level of each configuration folder).
    public static func builtApps(derivedData: URL, fm: FileManager = .default) -> [URL] {
        let products = derivedData.appendingPathComponent("Build/Products")
        var apps: [URL] = []
        for cfg in (try? fm.contentsOfDirectory(at: products, includingPropertiesForKeys: nil)) ?? [] {
            for item in (try? fm.contentsOfDirectory(at: cfg, includingPropertiesForKeys: nil)) ?? [] where item.pathExtension == "app" {
                apps.append(item)
            }
        }
        return apps
    }
}
