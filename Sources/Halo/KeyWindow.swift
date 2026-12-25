import AppKit
import SwiftUI

/// Small window for pasting the Claude API key (saved to the Keychain).
@MainActor
final class KeyWindowController {
    static let shared = KeyWindowController()
    private var window: NSWindow?

    func show() {
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 260),
                             styleMask: [.titled, .closable, .fullSizeContentView],
                             backing: .buffered, defer: false)
            w.title = "Claude API Key"
            w.titlebarAppearsTransparent = true
            w.isReleasedWhenClosed = false
            let host = NSHostingView(rootView: KeyView(close: { [weak w] in w?.close() }))
            w.contentView = host
            w.setContentSize(host.fittingSize)
            w.center()
            window = w
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }
}

struct KeyView: View {
    @State private var key = KeyStore.load() ?? ""
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Claude API key")
                .font(.system(size: 17, weight: .semibold, design: .rounded))
            Text("Halo asks Claude Sonnet 5.6 (and Opus 5.6 for hard questions) with your own API key. It\u{2019}s kept in your Mac\u{2019}s Keychain. Create one in the Claude Console under API Keys.")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            SecureField("sk-ant-\u{2026}", text: $key)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 13, design: .monospaced))
                .controlSize(.large)
            HStack(spacing: 10) {
                Spacer()
                Button("Remove") {
                    KeyStore.save("")
                    key = ""
                }
                Button("Save") {
                    KeyStore.save(key)
                    close()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(key.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .controlSize(.large)
        }
        .padding(24)
        .padding(.top, 12)
        .frame(width: 460)
    }
}
