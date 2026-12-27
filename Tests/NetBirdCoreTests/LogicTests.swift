// The app's logic that needs no daemon and no UI.
import Foundation
import Testing
@testable import NetBirdCore

private func scratch() throws -> URL {
    let d = FileManager.default.temporaryDirectory.appending(path: "nbmac-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
    return d
}

private func mode(_ u: URL) throws -> Int { try #require(FileManager.default.attributesOfItem(atPath: u.path)[.posixPermissions] as? Int) }

@Test func versionOrder() {
    #expect(ReleaseVersion.newer("0.10.0", than: "0.9.1"))
    #expect(ReleaseVersion.newer("1.0.1", than: "1.0"))
    #expect(!ReleaseVersion.newer("1.0", than: "1.0.0"))
    #expect(!ReleaseVersion.newer("1.1-beta", than: "1.0"))
    #expect(!ReleaseVersion.newer("2.0", than: "dev"))
}

@Test func whatsNewIsTheFirstParagraph() {
    #expect(ReleaseVersion.whatsNew("New: fixes.\n\nDownload it.") == "New: fixes.")
    #expect(ReleaseVersion.whatsNew("Download NetBirdMac.dmg") == "")
}

@Test func remainingRoundsUp() {
    let now = Date()
    func r(_ s: Double) -> String { EventText.remaining(until: now + s, now: now) }
    #expect(r(-5) == "less than a minute")
    #expect(r(60) == "1 minute")
    #expect(r(541) == "10 minutes")
    #expect(r(3601) == "2 hours")
    #expect(r(86400) == "1 day")
}

@Test func eventFilterAndTitle() {
    var e = Daemon_SystemEvent()
    e.category = .dns
    e.severity = .warning
    #expect(EventText.title(e) == "Warning: DNS")
    #expect(!EventText.skip(e))
    e.metadata["type"] = "policy_applied"
    #expect(EventText.skip(e))
}

@Test func emailIsMergedIntoTheStateFile() throws {
    let dir = try scratch().appending(path: "netbird")  // not there yet, as on a fresh Mac
    defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }
    let s = UserState(dir: dir)
    #expect(s.email(profile: "p1") == nil)
    try s.setEmail("a@example.com", profile: "p1")
    let url = dir.appending(path: "p1.state.json")
    #expect(try mode(url) == 0o600)
    try Data(#"{"email":"a@example.com","other":1}"#.utf8).write(to: url)
    try s.setEmail("b@example.com", profile: "p1")
    #expect(s.email(profile: "p1") == "b@example.com")
    #expect(try String(contentsOf: url, encoding: .utf8).contains("other"))
    try s.setEmail("", profile: "p1")  // the daemon didn't say: keep what we have
    #expect(s.email(profile: "p1") == "b@example.com")
    try s.setEmail("x@example.com", profile: "../p1")
    #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == ["p1.state.json"])
    try s.setActiveProfile("p1")
    #expect(try mode(dir.appending(path: "active_profile.txt")) == 0o600)
}

/// Runs the real swap script on fake bundles, in a folder with a space.
private struct SwapBed {
    let root: URL, apps: URL, app: URL, staged: URL, trash: URL, downloads: URL

    init() throws {
        root = try scratch()
        apps = root.appending(path: "My Apps")
        app = apps.appending(path: "A.app")
        downloads = root.appending(path: "dl")
        staged = downloads.appending(path: "A.app")
        trash = root.appending(path: "trash")
        for d in [app, staged, trash] { try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
        try Data("old".utf8).write(to: app.appending(path: "v"))
        try Data("new".utf8).write(to: staged.appending(path: "v"))
    }

    var version: String? { try? String(contentsOf: app.appending(path: "v"), encoding: .utf8) }

    func swap() throws {
        let gone = Process()  // stands in for the exited app
        gone.executableURL = URL(filePath: "/usr/bin/true")
        try gone.run()
        gone.waitUntilExit()
        try BundleSwap.start(
            waitingFor: gone.processIdentifier, app: app, staged: staged, oldName: "A old.app", trash: trash, downloads: downloads,
            opener: "/usr/bin/true"
        ).waitUntilExit()
    }
}

@Test func swapReplacesTheAppAndTrashesTheOld() throws {
    let b = try SwapBed()
    defer { try? FileManager.default.removeItem(at: b.root) }
    try b.swap()
    #expect(b.version == "new")
    #expect(try FileManager.default.contentsOfDirectory(atPath: b.apps.path) == ["A.app"])
    #expect(try FileManager.default.contentsOfDirectory(atPath: b.trash.path) == ["A old.app"])
    #expect(!FileManager.default.fileExists(atPath: b.downloads.path))
}

@Test func swapThatCannotHappenKeepsTheOldApp() throws {
    let b = try SwapBed()
    defer { try? FileManager.default.removeItem(at: b.root) }
    try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: b.apps.path)
    try b.swap()
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: b.apps.path)
    #expect(b.version == "old")
}

@Test func onlyNetBirdsSignatureIsAccepted() {
    func out(_ status: String, _ signer: String) -> String {
        """
        Package "NetBird.pkg":
           Status: \(status)
           Certificate Chain:
            1. \(signer)
               Expires: 2027-02-01 22:12:15 +0000
               ------------------------------------------------------------------------
            2. Developer ID Certification Authority
        """
    }
    let good = "signed by a developer certificate issued by Apple for distribution"
    let netbird = "Developer ID Installer: NetBird GmbH (TA739QLA7A)"
    func ok(_ s: String) -> Bool { DaemonPackage.isSigned(by: DaemonPackage.team, pkgutil: s) }
    #expect(ok(out(good, netbird)))
    #expect(!ok(out(good, "Developer ID Installer: Somebody Else (ABCDE12345)")))
    #expect(!ok(out("signed by untrusted certificate", netbird)))
    #expect(!ok(out("signed by a certificate that has since expired", netbird)))
    #expect(!ok("Package \"NetBird.pkg\":\n   Status: no signature"))
}

@Test func versionComesFromTheDownloadLink() {
    let v = DaemonPackage.version(inRedirect:)
    #expect(v("https://github.com/netbirdio/netbird/releases/download/v0.86.0/netbird_0.86.0_darwin_arm64.pkg") == "0.86.0")
    #expect(v("https://pkgs.netbird.io/") == nil)
    #expect(v("https://example.com/download/") == nil)
}

@Test func serverAddresses() {
    #expect(ServerAddress.normalize(" vpn.example.com ") == "https://vpn.example.com")
    #expect(ServerAddress.normalize("vpn.example.com:8443") == "https://vpn.example.com:8443")
    #expect(ServerAddress.normalize("http://10.0.0.1:80") == "http://10.0.0.1:80")
    #expect(ServerAddress.normalize("") == nil)
    #expect(ServerAddress.normalize("my server") == nil)
    #expect(ServerAddress.normalize("ftp://vpn.example.com") == nil)
    #expect(ServerAddress.isCloud("https://api.netbird.io:443"))
    #expect(!ServerAddress.isCloud("https://vpn.example.com:443"))
}
