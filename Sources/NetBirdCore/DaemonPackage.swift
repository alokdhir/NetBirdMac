// Getting NetBird itself (the daemon) when it isn't on this Mac: the parts
// that need no app around them, so they can be tested.
import AppKit
import Security

public enum DaemonPackage {
    /// NetBird's launchd service: installed by its package, by `netbird
    /// service install` and by Homebrew, whatever else is on disk.
    public static let servicePlist = "/Library/LaunchDaemons/netbird.plist"
    /// NetBird GmbH's Apple developer team, which signs its package.
    public static let team = "TA739QLA7A"
    public static let uiBundleID = "io.netbird.client"

    /// NetBird's own link to its latest package.
    public static var url: URL {
        #if arch(arm64)
        URL(string: "https://pkgs.netbird.io/macos/arm64")!
        #else
        URL(string: "https://pkgs.netbird.io/macos/amd64")!
        #endif
    }

    public static var isInstalled: Bool { FileManager.default.fileExists(atPath: servicePlist) }

    /// Installed by NetBird's package, so its package can update it. (Homebrew's
    /// copy is Homebrew's to update.)
    public static var isFromPackage: Bool {
        guard let args = NSDictionary(contentsOfFile: servicePlist)?["ProgramArguments"] as? [String], let tool = args.first
        else { return false }
        return URL(filePath: tool).resolvingSymlinksInPath().path == daemonPath
    }
    private static let daemonPath = "/Applications/NetBird.app/Contents/MacOS/netbird"

    /// Signed by no developer: built or patched on this Mac, not NetBird's own.
    public static var isCustomBuild: Bool {
        var code: SecStaticCode?
        var info: CFDictionary?
        guard SecStaticCodeCreateWithPath(URL(filePath: daemonPath) as CFURL, [], &code) == errSecSuccess, let code,
              SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess
        else { return false }
        return (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] == nil
    }

    /// The version `url` leads to now: it redirects to the package in NetBird's
    /// latest GitHub release, so what's offered is what gets downloaded.
    public static func latestVersion() async throws -> String? {
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        req.httpMethod = "HEAD"
        let (_, resp) = try await URLSession.shared.data(for: req, delegate: StayPut())
        return (resp as? HTTPURLResponse)?.value(forHTTPHeaderField: "Location").flatMap(version(inRedirect:))
    }

    /// "0.86.0" from ".../releases/download/v0.86.0/netbird_0.86.0_darwin_arm64.pkg".
    static func version(inRedirect location: String) -> String? {
        let parts = location.split(separator: "/")
        guard let i = parts.firstIndex(of: "download"), i + 1 < parts.count, parts[i + 1].hasPrefix("v") else { return nil }
        return String(parts[i + 1].dropFirst())
    }

    private final class StayPut: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest: URLRequest
        ) async -> URLRequest? { nil }
    }

    /// Whether `pkgutil --check-signature` said: a valid Developer ID
    /// signature, and the signer (the chain's first certificate) is `team`.
    public static func isSigned(by team: String, pkgutil output: String) -> Bool {
        let lines = output.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        return lines.contains("Status: signed by a developer certificate issued by Apple for distribution")
            && lines.first { $0.hasPrefix("1. ") }.map {
                $0.hasPrefix("1. Developer ID Installer: ") && $0.hasSuffix(" (\(team))")
            } == true
    }

    public static func isGenuine(_ pkg: URL) -> Bool {
        let p = Process()
        let out = Pipe()
        p.executableURL = URL(filePath: "/usr/sbin/pkgutil")
        p.arguments = ["--check-signature", pkg.path]
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return false }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return p.terminationStatus == 0 && isSigned(by: team, pkgutil: String(decoding: data, as: UTF8.self))
    }
}

/// Quits an app the next time it launches, once. (Watches runningApplications:
/// NSWorkspace's launch notification leaves out menu bar apps.)
@MainActor
public final class QuitOnLaunch {
    private var watch: NSKeyValueObservation?
    private var launching: NSKeyValueObservation?
    private var app: NSRunningApplication?  // must outlive `launching`

    /// `unless` is asked at launch: true leaves the app alone.
    public init(bundleID: String, unless: @escaping @MainActor () -> Bool = { false }) {
        let already = Set(NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).map(\.processIdentifier))
        watch = NSWorkspace.shared.observe(\.runningApplications) { [weak self] _, _ in
            Task { @MainActor in
                guard let self, self.watch != nil,
                      let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
                          .first(where: { !already.contains($0.processIdentifier) })
                else { return }
                self.watch = nil
                if unless() { return }
                self.app = app
                // It can't take a quit request until it has finished launching.
                self.launching = app.observe(\.isFinishedLaunching, options: [.initial, .new]) { app, _ in
                    if app.isFinishedLaunching { app.terminate() }
                }
            }
        }
    }
}
