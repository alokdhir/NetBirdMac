// NetBird's user-side files (~/Library/Application Support/netbird), which its
// own UI and CLI read and write too. The daemon runs as root and can't.
import Foundation

public struct UserState: Sendable {
    public let dir: URL

    public init(dir: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appending(path: "netbird")) {
        self.dir = dir
    }

    /// The signed-in email of a profile, from <id>.state.json.
    public func email(profile id: String) -> String? {
        guard let e = state(id)?["email"] as? String, !e.isEmpty else { return nil }
        return e
    }

    /// Keeps whatever else the file holds.
    public func setEmail(_ email: String, profile id: String) throws {
        guard !email.isEmpty, let url = stateFile(id) else { return }
        var obj = state(id) ?? [:]
        obj["email"] = email
        try write(JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]), to: url)
    }

    /// The profile `netbird up` uses.
    public func setActiveProfile(_ id: String) throws {
        try write(Data(id.utf8), to: dir.appending(path: "active_profile.txt"))
    }

    private func stateFile(_ id: String) -> URL? {
        guard !id.isEmpty, !id.contains("/"), !id.hasPrefix(".") else { return nil }
        return dir.appending(path: "\(id).state.json")
    }

    private func state(_ id: String) -> [String: Any]? {
        guard let url = stateFile(id), let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    /// Atomic, readable by the user only, as NetBird writes them.
    private func write(_ data: Data, to url: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let tmp = dir.appending(path: ".\(url.lastPathComponent).\(UUID().uuidString)")
        guard fm.createFile(atPath: tmp.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        guard rename(tmp.path, url.path) == 0 else {
            let e = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            try? fm.removeItem(at: tmp)
            throw e
        }
    }
}
