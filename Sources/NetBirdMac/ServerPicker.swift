// NetBird Cloud or a server of one's own, as in NetBird's own app: in the
// question before a first sign-in, and in the Add and Edit Profile sheets.
import NetBirdCore
import SwiftUI

struct ServerPicker: View {
    static let invalid = "Enter your server's URL, like https://vpn.example.com."

    @Binding var url: String
    /// The one not chosen, for going back to it.
    @State private var other: String?
    @FocusState private var typing: Bool

    private var selfHosted: Binding<Bool> {
        Binding(get: { !ServerAddress.isCloud(url) }, set: { on in
            guard on == ServerAddress.isCloud(url) else { return }
            let new = other ?? (on ? "" : ServerAddress.cloud)
            other = url
            url = new
            typing = on
        })
    }

    var body: some View {
        Picker("Server", selection: selfHosted) {
            Text("NetBird Cloud").tag(false)
            Text("Self-hosted").tag(true)
        }
        .pickerStyle(.segmented)
        if selfHosted.wrappedValue {
            TextField("Management URL", text: $url, prompt: Text(verbatim: "https://vpn.example.com"))
                .focused($typing)
        }
    }
}
