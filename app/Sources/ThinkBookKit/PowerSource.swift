import Foundation
import IOKit.ps

/// The power source macOS is running from, and the adapter's wattage when macOS knows it
/// (IOPSCopyExternalPowerAdapterDetails; on this Hackintosh SMCBatteryManager often leaves it 0).
public enum PowerSource {
    public static var onAC: Bool? {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let type = IOPSGetProvidingPowerSourceType(blob)?.takeUnretainedValue() as String? else { return nil }
        return type == kIOPMACPowerKey
    }

    /// Adapter wattage, or nil when nothing is plugged in or the value isn't published.
    public static var adapterWatts: Int? {
        guard let d = IOPSCopyExternalPowerAdapterDetails()?.takeRetainedValue() as? [String: Any],
              let w = (d[kIOPSPowerAdapterWattsKey] as? NSNumber)?.intValue, w > 0 else { return nil }
        return w
    }
}

/// Calls `onChange` (on the main queue) whenever macOS reports a power source change: plugging
/// in or out, and battery level updates. Keep the watcher alive for as long as you need it.
public final class PowerSourceWatcher {
    private var source: CFRunLoopSource?
    private let onChange: () -> Void

    public init(_ onChange: @escaping () -> Void) {
        self.onChange = onChange
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        if let src = IOPSNotificationCreateRunLoopSource({ ctx in
            guard let ctx else { return }
            let w = Unmanaged<PowerSourceWatcher>.fromOpaque(ctx).takeUnretainedValue()
            DispatchQueue.main.async { w.onChange() }
        }, ctx)?.takeRetainedValue() {
            source = src
            CFRunLoopAddSource(CFRunLoopGetMain(), src, .defaultMode)
        }
    }

    deinit {
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .defaultMode) }
    }
}
