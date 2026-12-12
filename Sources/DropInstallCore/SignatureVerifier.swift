import Foundation

public struct SignatureReport: Codable, Hashable, Sendable {
    public var isSigned: Bool
    public var structureValid: Bool
    public var authority: String?
    public var teamID: String?
    public var gatekeeperAccepted: Bool?
    public var notarized: Bool?
    public var details: String
    public static let unavailable = SignatureReport(isSigned: false, structureValid: false, details: "Signature tools unavailable.")
    public var summary: String {
        if !isSigned { return "Not signed" }
        var parts = [structureValid ? "Valid signature" : "Signature invalid"]
        if let a = authority { parts.append(a) }
        if notarized == true { parts.append("notarized") }
        else if gatekeeperAccepted == false { parts.append("rejected by Gatekeeper") }
        return parts.joined(separator: " · ")
    }
}

public protocol SignatureVerifying: Sendable {
    func verifyApp(_ url: URL) async -> SignatureReport
    func verifyPackage(_ url: URL) async -> SignatureReport
}

public struct SignatureVerifier: SignatureVerifying {
    public init() {}

    /// Pure parsing of `codesign -dvv` (stderr) and `spctl --assess -vv` output.
    public static func parse(codesignDetails: String, verifyExit: Int32, spctlOutput: String, spctlExit: Int32) -> SignatureReport {
        let unsigned = codesignDetails.contains("code object is not signed at all")
        func value(_ key: String) -> String? {
            codesignDetails.split(whereSeparator: \.isNewline).first { $0.hasPrefix(key + "=") }
                .map { String($0.dropFirst(key.count + 1)) }
        }
        let team = value("TeamIdentifier").flatMap { $0 == "not set" ? nil : $0 }
        let notarized = spctlOutput.contains("Notarized Developer ID")
        return SignatureReport(
            isSigned: !unsigned && !codesignDetails.isEmpty,
            structureValid: verifyExit == 0,
            authority: value("Authority"), teamID: team,
            gatekeeperAccepted: spctlOutput.isEmpty ? nil : spctlExit == 0,
            notarized: spctlOutput.isEmpty ? nil : notarized,
            details: [codesignDetails, spctlOutput].filter { !$0.isEmpty }.joined(separator: "\n"))
    }

    public static func parse(pkgutilOutput: String) -> SignatureReport {
        let signed = pkgutilOutput.contains("Status: signed")
        let authority = pkgutilOutput.split(whereSeparator: \.isNewline)
            .first { $0.contains("1. ") }.map { $0.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "1. ", with: "") }
        return SignatureReport(isSigned: signed, structureValid: signed, authority: authority, teamID: nil,
                               gatekeeperAccepted: nil, notarized: pkgutilOutput.contains("Notarization: trusted by the Apple notary service"),
                               details: pkgutilOutput)
    }

    public func verifyApp(_ url: URL) async -> SignatureReport {
        do {
            let verify = try await ProcessRunner.run("/usr/bin/codesign", ["--verify", "--deep", "--strict", url.path], timeout: 120)
            let details = try await ProcessRunner.run("/usr/bin/codesign", ["-dvv", url.path], timeout: 60)
            let spctl = try await ProcessRunner.run("/usr/sbin/spctl", ["--assess", "--type", "execute", "-vv", url.path], timeout: 60)
            return Self.parse(codesignDetails: details.stderr, verifyExit: verify.exitCode,
                              spctlOutput: spctl.stderr + spctl.stdout, spctlExit: spctl.exitCode)
        } catch { return SignatureReport(isSigned: false, structureValid: false, details: error.localizedDescription) }
    }

    public func verifyPackage(_ url: URL) async -> SignatureReport {
        do {
            let r = try await ProcessRunner.run("/usr/sbin/pkgutil", ["--check-signature", url.path], timeout: 60)
            return Self.parse(pkgutilOutput: r.stdout + r.stderr)
        } catch { return SignatureReport(isSigned: false, structureValid: false, details: error.localizedDescription) }
    }
}
