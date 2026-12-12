import Foundation

public enum InstallError: LocalizedError, Sendable {
    case cancelled
    case unreadableSource(String)
    case unsupportedFormat(String)
    case invalidArchive(String)
    case maliciousArchive([String])
    case insufficientDiskSpace(needed: Int64, available: Int64)
    case invalidDiskImage(String)
    case invalidBundle(String)
    case unsupportedArchitecture(app: [Architecture], host: Architecture)
    case destinationRejected(String)
    case destinationNotWritable(String)
    case existingApplicationConflict(URL)
    case applicationRunning(String)
    case signatureInvalid(String)
    case missingDependencies([String])
    case networkNotApproved(String)
    case scriptNotApproved
    case scriptChanged
    case buildFailed(String)
    case testsFailed(String)
    case noBuildableProduct(String)
    case installFailed(String)
    case verificationFailed(String)
    case commandFailed(command: String, exitCode: Int32)
    case timedOut(String)

    public var errorDescription: String? {
        switch self {
        case .cancelled: return "The operation was cancelled."
        case .unreadableSource(let m): return "The file can't be read: \(m)"
        case .unsupportedFormat(let m): return "This format isn't supported: \(m)"
        case .invalidArchive(let m): return "The archive is invalid or damaged: \(m)"
        case .maliciousArchive(let e): return "The archive contains unsafe paths and was not extracted (\(e.count) problem(s), e.g. \(e.first ?? ""))."
        case .insufficientDiskSpace(let n, let a):
            let f = ByteCountFormatter()
            return "Not enough free disk space. About \(f.string(fromByteCount: n)) is needed, \(f.string(fromByteCount: a)) is available."
        case .invalidDiskImage(let m): return "The disk image could not be verified or mounted: \(m)"
        case .invalidBundle(let m): return "This isn't a valid application bundle: \(m)"
        case .unsupportedArchitecture(let a, let h):
            return "This app only contains \(a.map(\.rawValue).joined(separator: ", ")) code and can't run on this \(h.rawValue) Mac."
        case .destinationRejected(let m): return "That install location isn't allowed: \(m)"
        case .destinationNotWritable(let m): return "DropInstall can't write to \(m). Choose ~/Applications or fix the folder's permissions."
        case .existingApplicationConflict(let u): return "An application already exists at \(u.path)."
        case .applicationRunning(let n): return "\(n) is currently running. Quit it, then try again. DropInstall never force-quits apps."
        case .signatureInvalid(let m): return "The code signature check failed: \(m)"
        case .missingDependencies(let t): return "Required tools are missing: \(t.joined(separator: ", "))."
        case .networkNotApproved(let m): return "This step needs network access, which hasn't been approved: \(m)"
        case .scriptNotApproved: return "Running this script requires your explicit approval."
        case .scriptChanged: return "The script changed after it was reviewed, so it was not run."
        case .buildFailed(let m): return "The build failed: \(m)"
        case .testsFailed(let m): return "Tests failed: \(m)"
        case .noBuildableProduct(let m): return m
        case .installFailed(let m): return "Installation failed: \(m)"
        case .verificationFailed(let m): return "Verification failed: \(m)"
        case .commandFailed(let c, let code): return "`\(c)` exited with status \(code)."
        case .timedOut(let m): return "Timed out: \(m)"
        }
    }

    /// A practical next step shown beneath the error.
    public var suggestion: String {
        switch self {
        case .insufficientDiskSpace: return "Free up space or change the temporary workspace in Settings."
        case .missingDependencies: return "Open Diagnostics to see what's missing and how to install it."
        case .applicationRunning: return "Quit the application and press Install again."
        case .existingApplicationConflict: return "Choose “Replace” in the review screen; the old version is backed up first."
        case .destinationNotWritable: return "Use ~/Applications, which never needs administrator rights."
        case .buildFailed, .testsFailed: return "Expand Technical Details to read the build output, then check the project's README."
        case .maliciousArchive: return "Don't open this archive. Obtain the file again from the original source."
        case .unsupportedArchitecture: return "Download a build that supports your Mac's architecture."
        default: return "Expand Technical Details or open the report for more information."
        }
    }
}
