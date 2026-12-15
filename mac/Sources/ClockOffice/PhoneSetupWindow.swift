import AppKit
import CoreImage.CIFilterBuiltins
import SwiftUI
import ClockOfficeCore
import ClockOfficeUI

/// The window that sets up the phone: one code to scan, one number to compare. Its page lives as long as the window.
@MainActor
final class PhoneSetupWindow: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private var setup: PhoneSetup?

    func show(_ setup: PhoneSetup) {
        close()
        self.setup = setup
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 560), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        w.title = "Set up your phone"
        w.isReleasedWhenClosed = false
        w.delegate = self
        window = w
        draw(done: false)
        w.center()
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
        // Nobody needs it for longer.
        DispatchQueue.main.asyncAfter(deadline: .now() + 900) { [weak self, weak w] in if let w, self?.window === w { self?.close() } }
    }

    /// The phone opened the real page: it knows this Mac now.
    func done() { if window != nil { draw(done: true); setup?.stop() } }

    private func draw(done: Bool) {
        guard let window, let setup else { return }
        window.contentView = NSHostingView(rootView: Themed { PhoneSetupView(code: Self.code(setup.address), number: setup.number, fingerprint: setup.fingerprint, done: done) { [weak self] in self?.close() } })
    }

    func close() { window?.close() }
    func windowWillClose(_ notification: Notification) {
        setup?.stop(); setup = nil
        window?.contentView = nil; window = nil
    }

    static func code(_ words: String) -> NSImage? {
        let f = CIFilter.qrCodeGenerator()
        f.message = Data(words.utf8); f.correctionLevel = "M"
        guard let out = f.outputImage?.transformed(by: CGAffineTransform(scaleX: 12, y: 12)),
              let cg = CIContext().createCGImage(out, from: out.extent) else { return nil }
        return NSImage(cgImage: cg, size: out.extent.size)
    }
}

struct PhoneSetupView: View {
    let code: NSImage?
    let number: String
    let fingerprint: String
    let done: Bool
    let close: () -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(spacing: 0) {
            if done {
                Spacer()
                DialView(.faded, size: 72)
                Text("Your phone is set up").font(.system(size: 20, weight: .bold)).padding(.top, 22)
                Text("Add the page to its Home Screen: on an iPhone Share, Add to Home Screen; on Android Chrome's menu, Add to Home screen.")
                    .font(Theme.body).foregroundStyle(theme.sub).multilineTextAlignment(.center).padding(.top, 6)
                Spacer()
                Button("Done", action: close).keyboardShortcut(.defaultAction)
            } else {
                Text("Scan with your phone’s camera").font(.system(size: 17, weight: .semibold))
                Text("Tailscale has to be on").font(Theme.body).foregroundStyle(theme.sub).padding(.top, 2)
                if let code {
                    // Always dark on white: a camera reads it that way in either appearance.
                    Image(nsImage: code).interpolation(.none).resizable().frame(width: 232, height: 232).padding(10)
                        .background(Color.white, in: RoundedRectangle(cornerRadius: 8)).padding(.vertical, 20)
                        .accessibilityLabel("QR code that opens the setup page")
                }
                Text("iPhone: before you install, its number must be").font(Theme.body).foregroundStyle(theme.sub)
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                Text(number).font(.system(size: 34, weight: .semibold).monospacedDigit()).padding(.top, 4)
                    .accessibilityLabel(number.map(String.init).joined(separator: " "))
                Text("Android: its fingerprint must start with").font(Theme.body).foregroundStyle(theme.sub)
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true).padding(.top, 14)
                Text(fingerprint).font(.system(size: 22, weight: .semibold).monospaced()).padding(.top, 4)
            }
        }
        .foregroundStyle(theme.ink)
        .padding(28)
        .frame(width: 360, height: 560)
        .background(theme.panel)
    }
}
