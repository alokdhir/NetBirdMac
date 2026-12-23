// Self-updater, after charm-bak's (no Sparkle): checks the latest GitHub
// release once a day and on Settings' Check Now. Nothing is downloaded until
// Update is clicked; then the zip is fetched, unpacked and verified
// (Developer ID, this app's team and bundle id, notarized, the claimed
// version), and a small shell script swaps the bundles once the app has
// exited and reopens it. The tunnel lives in the NetBird daemon, so a
// restart of this app never drops the connection.
// Only release builds (Info.plist NetBirdMacRelease) check by themselves and
// install; a build from source only answers Check Now.
import AppKit
import Foundation
import NetBirdCore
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
        let defaults = UserDefaults.standard
        if let v = defaults.string(forKey: Self.pendingKey) {
            defaults.removeObject(forKey: Self.pendingKey)
            if v == Self.currentVersion { notifier.updated(to: v) } else { failedSwap = v }
        }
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
    /// The version being swapped in as the app quits.
    private static let pendingKey = "pendingUpdate"
    /// Still the old version after that: the swap didn't work.
    @ObservationIgnored private var failedSwap: String?

    // MARK: checking

    private struct Release: Decodable {
        struct Asset: Decodable { let name: String; let browser_download_url: URL }
        let tag_name: String
        let body: String?
        let draft: Bool
        let prerelease: Bool
        let assets: [Asset]
    }

    enum CheckResult { case newer(String), latest(String), failed(String) }

    nonisolated static func zipName(_ v: String) -> String { "NetBirdMac-\(v).zip" }

    /// Quiet on failure: a scheduled check that can't reach GitHub isn't
    /// worth a word (Check Now says it).
    @discardableResult
    func check() async -> CheckResult {
        if case .downloading(let v) = phase { return .newer(v) }
        var req = URLRequest(url: URL(string: "https://api.github.com/repos/\(Self.repo)/releases/latest")!)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.timeoutInterval = 30
        let data: Data, http: HTTPURLResponse?
        do {
            let (d, r) = try await URLSession.shared.data(for: req)
            data = d
            http = r as? HTTPURLResponse
        } catch {
            return .failed("GitHub can't be reached: \(error.localizedDescription)")
        }
        // Unauthenticated API calls are limited per network address.
        if http?.statusCode == 429 || (http?.statusCode == 403 && http?.value(forHTTPHeaderField: "x-ratelimit-remaining") == "0") {
            return .failed("GitHub is limiting requests from your network. Try again in an hour.")
        }
        UserDefaults.standard.set(Date(), forKey: Self.lastCheckKey)
        // 404: the repo has no published release yet, so this is the latest.
        if http?.statusCode == 404 { return .latest(Self.currentVersion) }
        guard http?.statusCode == 200,
              let rel = try? JSONDecoder().decode(Release.self, from: data),
              !rel.draft, !rel.prerelease
        else { return .failed("GitHub's answer made no sense (HTTP \(http?.statusCode ?? 0)).") }
        let version = rel.tag_name.hasPrefix("v") ? String(rel.tag_name.dropFirst()) : rel.tag_name
        guard ReleaseVersion.newer(version, than: Self.currentVersion),
              let zip = rel.assets.first(where: { $0.name == Self.zipName(version) })
        else { return .latest(version) }
        guard Self.isRelease else { return .newer(version) }
        zipURL = zip.browser_download_url
        notes = ReleaseVersion.whatsNew(rel.body ?? "")
        phase = failedSwap == version ? .failed(version, reason: "couldn't replace the app") : .available(version)
        let key = "updateNotified"
        if UserDefaults.standard.string(forKey: key) != version {
            UserDefaults.standard.set(version, forKey: key)
            notifier?.postUpdate(version: version)
        }
        return .newer(version)
    }

    /// Settings' Check Now: same check, and it always answers.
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
            case .failed(let why):
                alert.messageText = "Couldn't check for updates"
                alert.informativeText = why
            }
            NSApp.activate()
            alert.runModal()
        }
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
        let target = Bundle.main.bundleURL
        if let problem = Self.cannotReplace(target) {
            phase = .failed(version, reason: problem)
            return
        }
        failedSwap = nil
        phase = .downloading(version)
        do {
            let app = try await Task.detached { try await Self.fetchAndVerify(zipURL, version: version) }.value
            try BundleSwap.start(
                waitingFor: getpid(), app: target, staged: app,
                oldName: "NetBirdMac \(Self.currentVersion) \(Int(Date().timeIntervalSince1970)).app",
                trash: FileManager.default.homeDirectoryForCurrentUser.appending(path: ".Trash"), downloads: Self.cacheDir)
            UserDefaults.standard.set(version, forKey: Self.pendingKey)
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
        let unpacked = dir.appending(path: "unpacked")
        try FileManager.default.createDirectory(
            at: unpacked, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let (tmp, resp) = try await URLSession.shared.download(from: url)
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else {
            throw UpdateError(message: "the download failed (\((resp as? HTTPURLResponse)?.statusCode ?? 0))")
        }
        let zip = dir.appending(path: zipName(version))
        try FileManager.default.moveItem(at: tmp, to: zip)
        guard run("/usr/bin/ditto", ["-x", "-k", zip.path, unpacked.path]) == 0 else {
            throw UpdateError(message: "couldn't unpack the download")
        }
        let app = unpacked.appending(path: "NetBirdMac.app")
        guard try FileManager.default.contentsOfDirectory(atPath: unpacked.path) == ["NetBirdMac.app"],
              try FileManager.default.attributesOfItem(atPath: app.path)[.type] as? FileAttributeType == .typeDirectory
        else { throw UpdateError(message: "the download isn't just NetBirdMac.app") }
        try verify(app, version: version)
        return app
    }

    nonisolated static func verify(_ app: URL, version: String) throws {
        guard let team = ownTeam() else {
            throw UpdateError(message: "this copy isn't signed by a team, so there's nothing to check the update against")
        }
        // Developer ID (intermediate's and leaf's Apple OIDs), this team,
        // this bundle id, notarized; every architecture and nested binary.
        // (Not spctl: it passes everything when Gatekeeper is turned off.)
        let signed = """
            anchor apple generic and identifier "\(bundleID)" \
            and certificate 1[field.1.2.840.113635.100.6.2.6] exists \
            and certificate leaf[field.1.2.840.113635.100.6.1.13] exists \
            and certificate leaf[subject.OU] = "\(team)"
            """
        func requirement(_ s: String) -> SecRequirement? {
            var r: SecRequirement?
            return SecRequirementCreateWithString(s as CFString, [], &r) == errSecSuccess ? r : nil
        }
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
              let developer = requirement(signed), let notarized = requirement(signed + " and notarized")
        else { throw UpdateError(message: "couldn't read the update's signature") }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode)
        guard SecStaticCodeCheckValidity(code, flags, developer) == errSecSuccess else {
            throw UpdateError(message: "the update isn't signed by NetBirdMac's developer")
        }
        guard SecStaticCodeCheckValidity(code, flags, notarized) == errSecSuccess else {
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
                say("latest \(version), team \(ownTeam() ?? "none"), news: \(ReleaseVersion.whatsNew(rel.body ?? ""))")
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

    /// Why the app can't be replaced where it is, if it can't. Its folder must
    /// be writable for the swap, and the bundle itself to move it to the Trash.
    private static func cannotReplace(_ app: URL) -> String? {
        if app.path.contains("/AppTranslocation/") {  // run from a quarantined download
            return "move NetBirdMac to Applications first"
        }
        let fm = FileManager.default
        guard fm.isWritableFile(atPath: app.deletingLastPathComponent().path) else {
            return "you can't change the folder NetBirdMac is in"
        }
        guard fm.isWritableFile(atPath: app.path) else {
            return "this copy was installed by another user; install the new version from the DMG"
        }
        return nil
    }
}
