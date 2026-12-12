import Foundation

public struct ProjectScan: Sendable {
    public var projects: [DetectedProject] = []
    public var appBundles: [URL] = []
    public var packages: [URL] = []
    public var scripts: [URL] = []
    public var readmes: [URL] = []
    public var nestedArchives: [URL] = []
    public init() {}
}

public enum ProjectDetector {
    static let skipDirs: Set<String> = [".git", "node_modules", ".build", "Pods", "DerivedData", "build", "target", "venv", ".venv", "__pycache__", ".swiftpm"]
    static let scriptNames: Set<String> = ["install.sh", "deploy.sh", "package.sh", "build.sh", "setup.sh", "install", "bootstrap.sh", "make-dmg.sh"]
    static let archiveExts: Set<String> = ["zip", "dmg", "pkg", "mpkg", "tar", "tgz", "gz", "7z"]

    public static func scan(root: URL, maxDepth: Int = 3, fm: FileManager = .default) -> ProjectScan {
        var scan = ProjectScan()
        walk(root, depth: 0, maxDepth: maxDepth, fm: fm, into: &scan)
        scan.projects.sort { rank($0) < rank($1) }
        return scan
    }

    private static func rank(_ p: DetectedProject) -> Int {
        let order: [ProjectKind] = [.xcodeWorkspace, .xcodeProject, .xcodeGen, .swiftPackage, .cocoaPods, .cmake, .rust, .node, .python, .makefile, .scriptBased, .cFamily]
        return (order.firstIndex(of: p.kind) ?? 99) * 10 + (p.confidence == .high ? 0 : p.confidence == .medium ? 1 : 2)
    }

    private static func walk(_ dir: URL, depth: Int, maxDepth: Int, fm: FileManager, into scan: inout ProjectScan) {
        let items = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
        let names = Set(items.map(\.lastPathComponent))
        func has(_ n: String) -> Bool { names.contains(n) }
        func file(_ n: String) -> URL { dir.appendingPathComponent(n) }
        let confBase: Confidence = depth == 0 ? .high : .medium

        var sawBuildSystem = false
        for item in items {
            let n = item.lastPathComponent, ext = item.pathExtension.lowercased()
            if ext == "app" { scan.appBundles.append(item); continue }
            if ext == "pkg" || ext == "mpkg" { scan.packages.append(item); continue }
            if archiveExts.contains(ext) && ext != "pkg" && ext != "mpkg" { scan.nestedArchives.append(item) }
            if ext == "xcworkspace", !dir.path.hasSuffix(".xcodeproj"), !dir.path.contains("/Pods") {
                let hasProject = names.contains { $0.hasSuffix(".xcodeproj") }
                scan.projects.append(DetectedProject(kind: .xcodeWorkspace, root: dir, mainFile: item,
                    indicators: ["\(n) present"] + (hasProject ? ["alongside an .xcodeproj"] : []), confidence: confBase,
                    requiredTools: ["xcodebuild"], needsNetwork: usesRemotePackages(dir, items)))
                sawBuildSystem = true
            }
            if ext == "xcodeproj" {
                scan.projects.append(DetectedProject(kind: .xcodeProject, root: dir, mainFile: item,
                    indicators: ["\(n) present"], confidence: confBase, requiredTools: ["xcodebuild"],
                    needsNetwork: usesRemotePackages(dir, [item])))
                sawBuildSystem = true
            }
            if readmeNames.contains(n.lowercased()) { scan.readmes.append(item) }
            if scriptNames.contains(n) { scan.scripts.append(item) }
        }
        if has("Package.swift") {
            let text = (try? String(contentsOf: file("Package.swift"), encoding: .utf8)) ?? ""
            let exec = text.contains(".executableTarget") || text.contains(".executable(")
            let net = text.contains(".package(url:")
            scan.projects.append(DetectedProject(kind: .swiftPackage, root: dir, mainFile: file("Package.swift"),
                indicators: ["Package.swift present", exec ? "declares an executable product" : "declares no executable product"],
                confidence: confBase, requiredTools: ["swift"], needsNetwork: net,
                note: exec ? "Builds a command-line binary, not a .app bundle." : "Library package: there is nothing to install."))
            sawBuildSystem = true
        }
        if has("project.yml") {
            let text = (try? String(contentsOf: file("project.yml"), encoding: .utf8)) ?? ""
            if text.contains("targets:") {
                scan.projects.append(DetectedProject(kind: .xcodeGen, root: dir, mainFile: file("project.yml"),
                    indicators: ["project.yml with a targets section"], confidence: confBase, requiredTools: ["xcodegen", "xcodebuild"],
                    needsNetwork: text.contains("packages:")))
                sawBuildSystem = true
            }
        }
        if has("Podfile") {
            scan.projects.append(DetectedProject(kind: .cocoaPods, root: dir, mainFile: file("Podfile"),
                indicators: ["Podfile present"], confidence: confBase, requiredTools: ["pod", "xcodebuild"], needsNetwork: true,
                note: "Dependencies are downloaded with `pod install`, which needs network access."))
            sawBuildSystem = true
        }
        if has("CMakeLists.txt") { scan.projects.append(simple(.cmake, dir, file("CMakeLists.txt"), ["cmake"], confBase)); sawBuildSystem = true }
        if let mk = ["Makefile", "makefile", "GNUmakefile"].first(where: has) {
            scan.projects.append(simple(.makefile, dir, file(mk), ["make"], confBase)); sawBuildSystem = true
        }
        if has("Cargo.toml") { scan.projects.append(simple(.rust, dir, file("Cargo.toml"), ["cargo"], confBase, net: true)); sawBuildSystem = true }
        if has("package.json") { scan.projects.append(simple(.node, dir, file("package.json"), ["node", "npm"], confBase, net: true)); sawBuildSystem = true }
        if let py = ["pyproject.toml", "setup.py", "requirements.txt"].first(where: has) {
            scan.projects.append(simple(.python, dir, file(py), ["python3"], confBase)); sawBuildSystem = true
        }
        if !sawBuildSystem {
            let cfiles = items.filter { ["c", "cc", "cpp", "cxx", "h", "hpp", "m", "mm"].contains($0.pathExtension.lowercased()) }
            if cfiles.count >= 2 {
                scan.projects.append(DetectedProject(kind: .cFamily, root: dir, indicators: ["\(cfiles.count) C-family source files, no build system"],
                    confidence: .low, requiredTools: ["clang"], note: "No build system found, so DropInstall will not guess a build command."))
            }
        }
        if has("scripts"), depth <= 1 {
            let sdir = file("scripts")
            for s in (try? fm.contentsOfDirectory(at: sdir, includingPropertiesForKeys: nil)) ?? [] where scriptNames.contains(s.lastPathComponent) {
                scan.scripts.append(s)
            }
        }
        if !scan.scripts.filter({ $0.deletingLastPathComponent() == dir }).isEmpty && !sawBuildSystem {
            scan.projects.append(DetectedProject(kind: .scriptBased, root: dir,
                mainFile: scan.scripts.first(where: { $0.deletingLastPathComponent() == dir }),
                indicators: ["documented install/build script present, no recognised build system"], confidence: .medium))
        }

        guard depth < maxDepth else { return }
        for item in items {
            let isDir = (try? item.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
            let ext = item.pathExtension.lowercased()
            if isDir, !skipDirs.contains(item.lastPathComponent), !["app", "xcodeproj", "xcworkspace", "pkg", "mpkg", "framework"].contains(ext) {
                walk(item, depth: depth + 1, maxDepth: maxDepth, fm: fm, into: &scan)
            }
        }
    }

    static let readmeNames: Set<String> = ["readme", "readme.md", "readme.txt", "install.md", "install.txt", "installation.md", "build.md"]

    private static func simple(_ k: ProjectKind, _ dir: URL, _ main: URL, _ tools: [String], _ c: Confidence, net: Bool = false) -> DetectedProject {
        DetectedProject(kind: k, root: dir, mainFile: main, indicators: ["\(main.lastPathComponent) present"], confidence: c,
                        requiredTools: tools, needsNetwork: net,
                        note: "Detected only. DropInstall doesn't invent build steps for \(k.displayName)s; use a documented script from the project.")
    }

    private static func usesRemotePackages(_ dir: URL, _ items: [URL]) -> Bool {
        for item in items where item.pathExtension == "xcodeproj" {
            let pbx = item.appendingPathComponent("project.pbxproj")
            if let t = try? String(contentsOf: pbx, encoding: .utf8), t.contains("XCRemoteSwiftPackageReference") { return true }
        }
        return false
    }
}
