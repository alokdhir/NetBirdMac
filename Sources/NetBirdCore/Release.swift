// Self-update logic without the app around it, so it can be tested.
import Foundation

public enum ReleaseVersion {
    /// "0.10.0" is newer than "0.9.1"; anything that isn't dotted numbers
    /// is never newer, and nothing is newer than it.
    public static func newer(_ a: String, than b: String) -> Bool {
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

    /// The release notes' first paragraph, when it says what's new.
    public static func whatsNew(_ body: String) -> String {
        let first = body.components(separatedBy: "\n\n").first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return first.hasPrefix("Download ") ? "" : first
    }
}

/// Replaces the app bundle once the app has exited.
public enum BundleSwap {
    /// Everything happens by renames inside the app's own folder, so the app
    /// is never half-copied, and the old one goes back if the new one can't
    /// go in. Trashing the old copy comes last and may fail harmlessly.
    /// $1 pid, $2 app, $3 staged, $4 old copy's name, $5 trash, $6 download folder, $7 opener
    static let script = """
        while kill -0 "$1" 2>/dev/null; do sleep 0.2; done
        dir=$(dirname "$2")
        new="$dir/.$4.new"
        old="$dir/$4"
        if mv "$3" "$new" && mv "$2" "$old"; then
            if mv "$new" "$2"; then
                mv "$old" "$5/" || rm -rf "$old"
            else
                mv "$old" "$2"
            fi
        fi
        rm -rf "$new" "$6"
        "$7" "$2"
        """

    /// Starts the helper; throws if it can't, so the caller doesn't quit.
    @discardableResult
    public static func start(
        waitingFor pid: Int32, app: URL, staged: URL, oldName: String, trash: URL, downloads: URL, opener: String = "/usr/bin/open"
    ) throws -> Process {
        let p = Process()
        p.executableURL = URL(filePath: "/bin/sh")
        p.arguments = ["-c", script, "netbirdmac-update", String(pid), app.path, staged.path, oldName, trash.path, downloads.path, opener]
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        return p
    }
}
