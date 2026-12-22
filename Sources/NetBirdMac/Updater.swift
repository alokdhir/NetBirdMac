// Self-updater, after charm-bak's (no Sparkle): checks the latest GitHub
// release once a day and on Check for Updates. Nothing is downloaded until
// Update is clicked; then the zip is fetched, unpacked and verified
// (Developer ID, this app's team and bundle id, notarized, the claimed
// version), and a small shell script swaps the bundles once the app has
// exited and reopens it. The tunnel lives in the NetBird daemon, so a
// restart of this app never drops the connection.
// Only release builds (Info.plist NetBirdMacRelease) install; a build from
// source only reports.
import AppKit
import Foundation
import Security

@Observable
@MainActor
final class Updater {
    static let shared = Updater()

    enum Phase: Equatable {
        case idle
        case available(String)
        case downloading(String)
        case failed(String, reason: String)
    }

    private(set) var phase: Phase = .idle
    private(set) var checking = false

    @ObservationIgnored private var zipURL: URL?
    @ObservationIgnored private var notes = ""
    @ObservationIgnored private var ticker: Timer?
    @ObservationIgnored weak var notifier: Notifier?

    nonisolated static let repo = "alokdhir/NetBirdMac"
    nonisolated static let bundleID = "io.github.alokdhir.netbird.NetBirdMac"
    private static let checkEvery: TimeInterval = 24 * 60 * 60

    static var isRelease: Bool { Bundle.main.object(forInfoDictionaryKey: "NetBirdMacRelease") as? Bool ?? false }
    static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    func start(notifier: Notifier) {
        self.notifier = notifier
        guard Self.isRelease else { return }
        Task { await check() }
        ticker = Timer.scheduledTimer(withTimeInterval: Self.checkEvery, repeats: true) { _ in
            Task { @MainActor in await Updater.shared.check() }
        }
        // The timer doesn't run while the Mac sleeps: a mostly-asleep laptop
        // checks on wake once a day has passed since the last check.
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { _ in
            Task { @MainActor in
                let last = UserDefaults.standard.object(forKey: Self.lastCheckKey) as? Date ?? .distantPast
                if Date().timeIntervalSince(last) >= Self.checkEvery { await Updater.shared.check() }
            }
        }
    }

    private static let lastCheckKey = "lastUpdateCheck"

    // MARK: checking

    private struct Release: Decodable {
        struct Asset: Decodable { let name: String; let browser_download_url: URL }
        let tag_name: String
        let body: String?
        let draft: Bool
        let prerelease: Bool
        let assets: [Asset]
    }

    enum CheckResult { case newer(String), latest(String), failed }

    nonisolated static func zipName(_ v: String) -> String { "NetBirdMac-\(v).zip" }

    /// Quiet on failure: a scheduled check that can't reach GitHub isn't
    /// worth a word (Check for Updates says it).
    @discardableResult
    func check() async -> CheckResult {
        if case .downloading(let v) = phase { return .newer(v) }
        var req = URLRequest(url: URL(string: "https://api.github.com/repos/\(Self.repo)/releases/latest")!)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.timeoutInterval = 30
        guard let (data, resp) = try? await URLSession.shared.data(for: req) else { return .failed }
        UserDefaults.standard.set(Date(), forKey: Self.lastCheckKey)
        // 404: the repo has no published release yet, so this is the latest.
        if (resp as? HTTPURLResponse)?.statusCode == 404 { return .latest(Self.currentVersion) }
        guard (resp as? HTTPURLResponse)?.statusCode == 200,
              let rel = try? JSONDecoder().decode(Release.self, from: data),
              !rel.draft, !rel.prerelease
        else { return .failed }
        let version = rel.tag_name.hasPrefix("v") ? String(rel.tag_name.dropFirst()) : rel.tag_name
        guard ReleaseVersion.newer(version, than: Self.currentVersion),
              let zip = rel.assets.first(where: { $0.name == Self.zipName(version) })
        else { return .latest(version) }
        guard Self.isRelease else { return .newer(version) }
        zipURL = zip.browser_download_url
        notes = Self.whatsNew(rel.body ?? "")
        phase = .available(version)
        let key = "updateNotified"
        if UserDefaults.standard.string(forKey: key) != version {
            UserDefaults.standard.set(version, forKey: key)
            notifier?.postUpdate(version: version)
        }
        return .newer(version)
    }

    /// The menu's Check for Updates: same check, and it always answers.
    func checkNow() {
        guard !checking else { return }
        checking = true
        Task {
            let result = await check()
            checking = false
            let alert = NSAlert()
            switch result {
            case .newer where Self.isRelease:
                update()
                return
            case .newer(let v):
                alert.messageText = "NetBirdMac \(v) is out"
                alert.informativeText = "This copy (\(Self.currentVersion)) was built from source, so it doesn't update itself: git pull, then ./build.sh."
            case .latest:
                alert.messageText = "NetBirdMac \(Self.currentVersion) is the latest version."
            case .failed:
                alert.messageText = "Couldn't check for updates"
                alert.informativeText = "GitHub didn't answer. NetBirdMac tries again by itself once a day."
            }
            NSApp.activate()
            alert.runModal()
        }
    }

    /// The release notes' first paragraph, when it says what's new.
    nonisolated static func whatsNew(_ body: String) -> String {
        let first = body.components(separatedBy: "\n\n").first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return first.hasPrefix("Download ") ? "" : first
    }

    // MARK: updating

    func update() {
        switch phase {
        case .available(let v):
            guard confirm(v) else { return }
            Task { await download(v) }
        case .failed(let v, _):
            Task { await download(v) }  // Try again: already said yes
        default:
            break
        }
    }

    private func confirm(_ version: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = "NetBirdMac \(version) is available"
        alert.informativeText = (notes.isEmpty ? "" : notes + "\n\n")
            + "You have \(Self.currentVersion). Updating downloads it and restarts NetBirdMac; your NetBird connection stays up."
        alert.addButton(withTitle: "Update")
        alert.addButton(withTitle: "Later")
        NSApp.activate()
        return alert.runModal() == .alertFirstButtonReturn
    }

    private func download(_ version: String) async {
        guard let zipURL else { return }
        guard let target = installTarget() else {
            phase = .failed(version, reason: "NetBirdMac can't replace itself where it is; move it to Applications first")
            return
        }
        phase = .downloading(version)
        do {
            let app = try await Task.detached { try await Self.fetchAndVerify(zipURL, version: version) }.value
            swapOnExit(staged: app, target: target)
            NSApp.terminate(nil)
        } catch {
            phase = .failed(version, reason: (error as? UpdateError)?.message ?? error.localizedDescription)
        }
    }

    struct UpdateError: Error { let message: String }

    nonisolated static let cacheDir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appending(path: "\(bundleID)/update")

    nonisolated static func fetchAndVerify(_ url: URL, version: String) async throws -> URL {
        let dir = cacheDir
        try? FileManager.default.removeItem(at: dir)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let (tmp, resp) = try await URLSession.shared.download(from: url)
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else {
            throw UpdateError(message: "the download failed (\((resp as? HTTPURLResponse)?.statusCode ?? 0))")
        }
        let zip = dir.appending(path: zipName(version))
        try FileManager.default.moveItem(at: tmp, to: zip)
        guard run("/usr/bin/ditto", ["-x", "-k", zip.path, dir.path]) == 0 else {
            throw UpdateError(message: "couldn't unpack the download")
        }
        let app = dir.appending(path: "NetBirdMac.app")
        try verify(app, version: version)
        return app
    }

    nonisolated static func verify(_ app: URL, version: String) throws {
        guard let team = ownTeam() else {
            throw UpdateError(message: "this copy isn't signed by a team, so there's nothing to check the update against")
        }
        // Developer ID (intermediate's and leaf's Apple OIDs), this team,
        // this bundle id; every architecture and nested binary.
        let requirement = """
            anchor apple generic and identifier "\(bundleID)" \
            and certificate 1[field.1.2.840.113635.100.6.2.6] exists \
            and certificate leaf[field.1.2.840.113635.100.6.1.13] exists \
            and certificate leaf[subject.OU] = "\(team)"
            """
        var code: SecStaticCode?
        var req: SecRequirement?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(requirement as CFString, [], &req) == errSecSuccess, let req
        else { throw UpdateError(message: "couldn't read the update's signature") }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode)
        guard SecStaticCodeCheckValidity(code, flags, req) == errSecSuccess else {
            throw UpdateError(message: "the update isn't signed by NetBirdMac's developer")
        }
        guard run("/usr/sbin/spctl", ["--assess", "--type", "execute", app.path]) == 0 else {
            throw UpdateError(message: "the update isn't notarized by Apple")
        }
        let info = NSDictionary(contentsOf: app.appending(path: "Contents/Info.plist"))
        guard info?["CFBundleShortVersionString"] as? String == version else {
            throw UpdateError(message: "the download isn't version \(version)")
        }
    }

    nonisolated static func ownTeam() -> String? {
        var code: SecStaticCode?
        var info: CFDictionary?
        guard SecStaticCodeCreateWithPath(Bundle.main.bundleURL as CFURL, [], &code) == errSecSuccess, let code,
              SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess
        else { return nil }
        return (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String
    }

    @discardableResult
    nonisolated static func run(_ tool: String, _ args: [String]) -> Int32 {
        let p = Process()
        p.executableURL = URL(filePath: tool)
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return -1 }
        p.waitUntilExit()
        return p.terminationStatus
    }

    /// --update-test: download and verify the latest release whatever its
    /// version, and say how it went.
    nonisolated static func selfTest() -> Int32 {
        func say(_ s: String) { FileHandle.standardError.write(Data((s + "\n").utf8)) }
        let done = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var status: Int32 = 1
        Task.detached {
            defer { done.signal() }
            say("checking \(repo)…")
            do {
                let (data, _) = try await URLSession.shared.data(from: URL(string: "https://api.github.com/repos/\(repo)/releases/latest")!)
                let rel = try JSONDecoder().decode(Release.self, from: data)
                let version = rel.tag_name.hasPrefix("v") ? String(rel.tag_name.dropFirst()) : rel.tag_name
                guard let zip = rel.assets.first(where: { $0.name == zipName(version) }) else {
                    say("no \(zipName(version)) in the release"); return
                }
                say("latest \(version), team \(ownTeam() ?? "none"), news: \(whatsNew(rel.body ?? ""))")
                let app = try await fetchAndVerify(zip.browser_download_url, version: version)
                say("verified: \(app.path)")
                status = 0
            } catch {
                say("failed: \((error as? UpdateError)?.message ?? "\(error)")")
            }
        }
        done.wait()
        return status
    }

    // MARK: swapping

    /// Where the running app lives, if it can be replaced there.
    private func installTarget() -> URL? {
        let app = Bundle.main.bundleURL
        if app.path.contains("/AppTranslocation/") { return nil }  // run from a quarantined download
        return FileManager.default.isWritableFile(atPath: app.deletingLastPathComponent().path) ? app : nil
    }

    /// Waits for this process to exit, moves the old bundle to the Trash,
    /// the new one in (or the old one back on failure) and opens it.
    private func swapOnExit(staged: URL, target: URL) {
        let trash = FileManager.default.homeDirectoryForCurrentUser
            .appending(path: ".Trash/NetBirdMac \(Self.currentVersion) \(Int(Date().timeIntervalSince1970)).app")
        let script = """
            while kill -0 "$1" 2>/dev/null; do sleep 0.2; done
            mv "$2" "$4" || { open "$2"; exit 1; }
            if mv "$3" "$2"; then rm -rf "$5"; else mv "$4" "$2"; fi
            open "$2"
            """
        let p = Process()
        p.executableURL = URL(filePath: "/bin/sh")
        p.arguments = ["-c", script, "netbirdmac-update", String(getpid()), target.path, staged.path, trash.path, Self.cacheDir.path]
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try? p.run()
    }
}

enum ReleaseVersion {
    /// "0.10.0" is newer than "0.9.1"; anything that isn't dotted numbers
    /// is never newer, and nothing is newer than it.
    static func newer(_ a: String, than b: String) -> Bool {
        func parts(_ s: String) -> [Int]? {
            let p = s.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
            return p.isEmpty || p.contains(nil) ? nil : p.compactMap { $0 }
        }
        guard let x = parts(a), let y = parts(b) else { return false }
        for i in 0..<max(x.count, y.count) {
            let l = i < x.count ? x[i] : 0, r = i < y.count ? y[i] : 0
            if l != r { return l > r }
        }
        return false
    }
}
