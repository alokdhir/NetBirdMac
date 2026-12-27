// Installs NetBird itself when this Mac doesn't have it, and updates it when
// NetBird has released a newer one: downloads NetBird's own package, checks that NetBird signed it, and opens it in Apple's
// Installer, which asks for the password. The package installs and starts
// the daemon; AppModel's status stream then finds it. Looks for a newer
// version at launch and once a day.
import AppKit
import NetBirdCore

@Observable
@MainActor
final class DaemonInstaller {
    enum Phase: Equatable {
        case idle
        case downloading
        case opened  // in Installer; the user takes it from there
        case failed(String)
    }

    private(set) var phase: Phase = .idle
    /// The running daemon's version, and the newest one NetBird has out.
    private var current: String?
    private var latest: String?
    /// The version an update replaces; nil for a first install.
    @ObservationIgnored private var replacing: String?
    @ObservationIgnored private var nextCheck = Date.distantPast
    @ObservationIgnored private var quitUI: QuitOnLaunch?
    @ObservationIgnored private var finishedAt: Date?

    private static let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appending(path: "\(Updater.bundleID)/netbird")
    private static let pkg = dir.appending(path: "NetBird.pkg")

    /// The version to offer, if there's a newer one.
    var available: String? {
        guard let latest, let current, ReleaseVersion.newer(latest, than: current) else { return nil }
        return latest
    }

    /// Quiet on failure, like the app's own check; tries again in an hour.
    func check() async {
        nextCheck = Date() + 3600
        guard DaemonPackage.isFromPackage, let v = try? await DaemonPackage.latestVersion() else { return }
        latest = v
        nextCheck = Date() + 24 * 3600
    }

    func update() {
        guard phase != .downloading, let available, let current else { return }
        let alert = NSAlert()
        alert.messageText = "NetBird \(available) is available"
        alert.informativeText = """
            You have \(current). This downloads NetBird's official package from pkgs.netbird.io and opens it in \
            Installer, which asks for your password. NetBird disconnects while it installs.
            """
        if DaemonPackage.isCustomBuild {
            alert.alertStyle = .critical
            alert.informativeText += "\n\nThe NetBird on this Mac is a custom build, not NetBird's own. "
                + "Updating replaces it, and any patches in it are lost."
        }
        alert.addButton(withTitle: "Update")
        alert.addButton(withTitle: "Later")
        NSApp.activate()
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        replacing = current
        download()
    }

    func install() {
        guard phase != .downloading else { return }
        let alert = NSAlert()
        alert.messageText = "Install NetBird?"
        alert.informativeText = """
            NetBirdMac needs NetBird's background service. This downloads NetBird's official package from \
            pkgs.netbird.io and opens it in Installer, which asks for your password.

            The package also installs and opens NetBird's own menu bar app. NetBirdMac quits that one, so you don't get two.

            When it's done, NetBirdMac asks which server you use and signs you in.
            """
        alert.addButton(withTitle: "Install")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate()
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        replacing = nil
        download()
    }

    func download() {
        guard phase != .downloading else { return }
        phase = .downloading
        Task {
            do {
                try await Task.detached { try await Self.fetchAndVerify() }.value
                open()
            } catch {
                phase = .failed((error as? Updater.UpdateError)?.message ?? error.localizedDescription)
            }
        }
    }

    /// Also for "Open Installer Again", when its window was closed.
    func open() {
        finishedAt = nil
        // The service comes up a moment before the package opens NetBird's
        // app; long after that, it's the user opening it.
        // Someone who already had it open keeps it.
        let inUse = !NSRunningApplication.runningApplications(withBundleIdentifier: DaemonPackage.uiBundleID).isEmpty
        quitUI = inUse ? nil : QuitOnLaunch(bundleID: DaemonPackage.uiBundleID) { [weak self] in
            guard let done = self?.finishedAt else { return false }
            return Date().timeIntervalSince(done) > 60
        }
        phase = NSWorkspace.shared.open(Self.pkg) ? .opened : .failed("couldn't open the package")
    }

    /// The daemon sent its status. During an update that's still the old one
    /// until its version changes. True once, when a first install is done.
    func daemonIsUp(version: String) -> Bool {
        var installed = false
        if current != version { current = version }
        if phase != .idle, phase != .downloading, version != replacing {
            installed = replacing == nil
            phase = .idle
            finishedAt = Date()
            try? FileManager.default.removeItem(at: Self.dir)  // installed: the package has done its job
        }
        if Date() >= nextCheck { Task { await check() } }
        return installed
    }

    private nonisolated static func fetchAndVerify() async throws {
        let (dir, pkg) = await (Self.dir, Self.pkg)
        try? FileManager.default.removeItem(at: dir)
        try FileManager.default.createDirectory(
            at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let (tmp, resp) = try await URLSession.shared.download(from: DaemonPackage.url)
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else {
            throw Updater.UpdateError(message: "the download failed (\((resp as? HTTPURLResponse)?.statusCode ?? 0))")
        }
        try FileManager.default.moveItem(at: tmp, to: pkg)
        guard DaemonPackage.isGenuine(pkg) else {
            try? FileManager.default.removeItem(at: dir)
            throw Updater.UpdateError(message: "the package isn't signed by NetBird")
        }
    }
}
