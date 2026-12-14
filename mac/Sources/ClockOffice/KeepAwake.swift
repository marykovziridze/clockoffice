import Foundation
import IOKit.ps
import IOKit.pwr_mgt

/// Keeps the Mac from falling asleep by itself while the phone page is on and the charger is in, so the phone finds
/// it. The screen may still go dark, the lid and the Sleep command still put it to sleep, and on battery nothing is
/// held. macOS lets go of it when the app ends, however it ends.
@MainActor
final class KeepAwake {
    /// Whether the phone page is on.
    var wanted = false { didSet { if wanted != oldValue { settle() } } }
    private(set) var held = false
    private var id = IOPMAssertionID(0)
    private let plugged: () -> Bool
    private var source: CFRunLoopSource?

    init(plugged: @escaping () -> Bool = KeepAwake.onCharger) {
        self.plugged = plugged
        // Called by macOS on the main thread whenever the charger goes in or out.
        let me = Unmanaged.passUnretained(self).toOpaque()
        source = IOPSNotificationCreateRunLoopSource({ p in
            guard let p else { return }
            let me = Unmanaged<KeepAwake>.fromOpaque(p).takeUnretainedValue()
            MainActor.assumeIsolated { me.settle() }
        }, me)?.takeRetainedValue()
        if let source { CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes) }
    }

    deinit {
        if let source { CFRunLoopSourceInvalidate(source) }
        if held { IOPMAssertionRelease(id) }
    }

    func settle() {
        let should = wanted && plugged()
        guard should != held else { return }
        if should {
            held = IOPMAssertionCreateWithName(kIOPMAssertPreventUserIdleSystemSleep as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                               "ClockOffice: the phone page is on" as CFString, &id) == kIOReturnSuccess
        } else {
            IOPMAssertionRelease(id)
            held = false
        }
    }

    nonisolated static func onCharger() -> Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let kind = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() else { return false }
        return kind as String == kIOPMACPowerKey
    }
}
