import Foundation

public struct MountedImage: Sendable, Hashable {
    public let mountPoint: URL
    public let devEntry: String
}

public enum DiskImageService {
    /// Pure parser for `hdiutil attach -plist` output.
    public static func parseAttach(plist data: Data) -> [MountedImage] {
        guard let obj = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let entities = obj["system-entities"] as? [[String: Any]] else { return [] }
        return entities.compactMap { e in
            guard let mp = e["mount-point"] as? String else { return nil }
            return MountedImage(mountPoint: URL(fileURLWithPath: mp), devEntry: e["dev-entry"] as? String ?? "")
        }
    }

    public static func verify(_ dmg: URL, log: OperationLog) async throws {
        let r = try await ProcessRunner.runLogged("/usr/bin/hdiutil", ["verify", dmg.path], timeout: 900, log: log)
        guard r.succeeded else { throw InstallError.invalidDiskImage(String((r.stderr + r.stdout).suffix(300))) }
    }

    /// Read-only, hidden from Finder, stdin closed (so licence prompts can never be auto-accepted).
    public static func attach(_ dmg: URL, log: OperationLog) async throws -> MountedImage {
        let r = try await ProcessRunner.runLogged("/usr/bin/hdiutil",
            ["attach", "-plist", "-readonly", "-nobrowse", "-noautoopen", "-noverify", dmg.path], timeout: 300, log: log)
        guard r.succeeded else {
            let msg = (r.stderr + r.stdout).lowercased().contains("license") || r.stderr.contains("agreement")
                ? "This image has a software licence agreement. Open it in Finder, read and accept it there, then drop the app inside."
                : String(r.stderr.suffix(300))
            throw InstallError.invalidDiskImage(msg)
        }
        guard let mounted = parseAttach(plist: Data(r.stdout.utf8)).first else {
            throw InstallError.invalidDiskImage("the image mounted but no volume was reported")
        }
        return mounted
    }

    /// Normal detach with one retry; never forces.
    @discardableResult
    public static func detach(_ image: MountedImage, log: OperationLog) async -> Bool {
        for attempt in 0..<2 {
            if let r = try? await ProcessRunner.runLogged("/usr/bin/hdiutil", ["detach", image.mountPoint.path], timeout: 60, log: log), r.succeeded { return true }
            if attempt == 0 { try? await Task.sleep(nanoseconds: 1_000_000_000) }
        }
        log.warn("Could not unmount \(image.mountPoint.path). Eject it from Finder.")
        return false
    }
}

public struct PackageInfo: Sendable, Hashable {
    public var url: URL
    public var signature: SignatureReport
    public var payloadSample: [String]
    public var payloadCount: Int
}

public enum PackageService {
    public static func inspect(_ pkg: URL, verifier: SignatureVerifying = SignatureVerifier()) async -> PackageInfo {
        let sig = await verifier.verifyPackage(pkg)
        var files: [String] = []
        if let r = try? await ProcessRunner.run("/usr/sbin/pkgutil", ["--payload-files", pkg.path], timeout: 60), r.succeeded {
            files = r.stdout.split(whereSeparator: \.isNewline).map(String.init)
        }
        return PackageInfo(url: pkg, signature: sig, payloadSample: Array(files.prefix(40)), payloadCount: files.count)
    }

    public static func receipts() async -> Set<String> {
        guard let r = try? await ProcessRunner.run("/usr/sbin/pkgutil", ["--pkgs"], timeout: 30), r.succeeded else { return [] }
        return Set(r.stdout.split(whereSeparator: \.isNewline).map(String.init))
    }

    /// Opens the package in the native Installer app. Installer handles authorization and Gatekeeper itself;
    /// DropInstall never uses sudo and never bypasses signature checks.
    public static func openInInstaller(_ pkg: URL, log: OperationLog) async throws {
        let r = try await ProcessRunner.runLogged("/usr/bin/open", ["-a", "Installer", pkg.path], timeout: 30, log: log)
        guard r.succeeded else { throw InstallError.installFailed("could not open Installer: \(r.stderr.suffix(200))") }
    }
}

public struct ScriptApproval: Sendable {
    public var scriptSHA256: String
    public var allowNetwork: Bool
    public var acknowledgedCriticalFindings: Bool
    public init(scriptSHA256: String, allowNetwork: Bool, acknowledgedCriticalFindings: Bool) {
        self.scriptSHA256 = scriptSHA256; self.allowNetwork = allowNetwork; self.acknowledgedCriticalFindings = acknowledgedCriticalFindings
    }
}

public enum ScriptRunner {
    /// Runs a reviewed script with bash. The approval is bound to the exact content that was analysed.
    public static func run(_ report: ScriptReport, approval: ScriptApproval?, log: OperationLog) async throws -> ProcessResult {
        guard let approval else { throw InstallError.scriptNotApproved }
        guard FileHash.sha256(report.url) == report.sha256, approval.scriptSHA256 == report.sha256 else { throw InstallError.scriptChanged }
        if report.requiresStrongConfirmation && !approval.acknowledgedCriticalFindings { throw InstallError.scriptNotApproved }
        if report.usesNetwork && !approval.allowNetwork { throw InstallError.networkNotApproved("\(report.url.lastPathComponent) downloads or uploads data") }
        // Arguments are passed as an array; the script path is never interpolated into a shell string.
        return try await ProcessRunner.runLogged("/bin/bash", [report.url.path], cwd: report.url.deletingLastPathComponent(), timeout: 3600, log: log)
    }
}
