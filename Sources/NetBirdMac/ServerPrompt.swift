// Asks which NetBird server to use, before a profile's first sign-in.
import AppKit
import NetBirdCore
import SwiftUI

@MainActor
enum ServerPrompt {
    /// The server's URL, or nil if cancelled.
    static func ask() async -> String? {
        await withCheckedContinuation { c in
            // From the run loop, not from this task: a modal alert inside a
            // main actor task would hold up all the others until it's answered.
            RunLoop.main.perform {
                MainActor.assumeIsolated { c.resume(returning: run()) }
            }
        }
    }

    private static func run() -> String? {
        let draft = Draft()
        var text = "Choose Self-hosted if you have your own server. Your browser then opens to sign in."
        while true {
            let alert = NSAlert()
            alert.messageText = "Which NetBird server do you use?"
            alert.informativeText = text
            let view = NSHostingView(rootView: Accessory(draft: draft))
            view.frame = NSRect(x: 0, y: 0, width: 300, height: 64)
            alert.accessoryView = view
            alert.addButton(withTitle: "Sign In")
            alert.addButton(withTitle: "Cancel")
            NSApp.activate()
            guard alert.runModal() == .alertFirstButtonReturn else { return nil }
            if let url = ServerAddress.normalize(draft.url) { return url }
            text = ServerPicker.invalid
        }
    }

    @Observable
    final class Draft {
        var url = ServerAddress.cloud
    }

    struct Accessory: View {
        @Bindable var draft: Draft
        var body: some View {
            VStack(spacing: 10) { ServerPicker(url: $draft.url) }
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                // Room for the URL field, which comes and goes.
                .frame(width: 300, height: 64, alignment: .top)
        }
    }
}
