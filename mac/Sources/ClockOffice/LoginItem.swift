import Foundation
import ServiceManagement

/// "Open at login", asked of macOS in the background only. Its service can stop answering (seen 2026-12-14: every
/// program that asked waited forever), and the menu asked it while being built: a right-click froze the whole app.
/// The menu shows the last answer; while there is none, the switch is greyed out.
@MainActor
final class LoginItem {
    /// Nil until macOS has answered.
    private(set) var on: Bool?
    /// One question at a time: with a service that never answers, at most one thread is left waiting.
    private var asking = false
    private let read: @Sendable () -> Bool
    private let change: @Sendable (Bool) throws -> Void
    private let queue = DispatchQueue(label: "clockoffice.login-item", qos: .userInitiated)

    init(read: @escaping @Sendable () -> Bool = { SMAppService.mainApp.status == .enabled },
         change: @escaping @Sendable (Bool) throws -> Void = { on in
             if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
         }) {
        self.read = read; self.change = change
    }

    func look() { ask(nil) { _ in } }

    /// Switches it, and tells what went wrong, or nil.
    func toggle(_ told: @escaping @MainActor (String?) -> Void) {
        guard let on else { return }
        ask(!on, told)
    }

    private func ask(_ next: Bool?, _ told: @escaping @MainActor (String?) -> Void) {
        guard !asking else { return }
        asking = true
        let read = read, change = change
        queue.async {
            var problem: String?
            if let next { do { try change(next) } catch { problem = error.localizedDescription } }
            let now = read()
            DispatchQueue.main.async {
                self.asking = false
                self.on = now
                told(problem)
            }
        }
    }
    /// True while macOS owes an answer.
    var waiting: Bool { asking }
}
