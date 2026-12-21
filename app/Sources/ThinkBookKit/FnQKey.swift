import Foundation

/// Recognises Fn+Q in the VPC events the kext forwards (KextEventListener .vpc).
///
/// - G4 IRH: the firmware stores 0xF4 in EC0.WEID (EC query _Q44), and the event code is 0xF4.
/// - G6 ADR: _Q44 only sets WEID when \_SB.WM00 exists, which it doesn't there, so WEID stays 0.
///   Kext 1.5.0+ then reads the EC's VPC event registers and sends them in the upper 16 bits
///   (VPC2 << 8 | VPC1). Which bit Fn+Q sets isn't known yet: `tbctl keys` shows the bits,
///   and `tbctl fnq-bit N` stores the bit to treat as Fn+Q.
public enum FnQKey {
    /// EC0.WEID for Fn+Q on firmware that sets it.
    public static let weid: UInt32 = 0xF4

    static let domain = "local.thinkbook.Toolbox"
    static let bitKey = "fnQVPCBit"

    /// The app's own defaults; tbctl (no bundle) writes the app's domain.
    static var store: UserDefaults {
        Bundle.main.bundleIdentifier == domain ? .standard : (UserDefaults(suiteName: domain) ?? .standard)
    }

    /// The VPC event bit (0–15) that means Fn+Q on this laptop, if set.
    /// Verified on ThinkBook 16p 2025 G6 ADR (21U0) with ThinkBookVPC 1.5.0: Fn+Q sets bit 0 (0x0001).
    public static var vpcBit: Int? {
        get {
            if let raw = store.object(forKey: bitKey) as? Int {
                return (0...15).contains(raw) ? raw : nil
            }
            return ThinkBookModel.current == .g6ADR ? 0 : nil
        }
        set {
            if let n = newValue, (0...15).contains(n) {
                store.set(n, forKey: bitKey)
            } else {
                store.set(-1, forKey: bitKey)
            }
        }
    }

    /// VPC event bits carried by an event code (0 when the code is a WEID).
    public static func bits(_ code: UInt32) -> UInt32 { code & 0xFFFF == 0 ? code >> 16 : 0 }

    public static func isFnQ(_ code: UInt32) -> Bool {
        if code == weid { return true }
        guard let bit = vpcBit else { return false }
        return bits(code) & (1 << UInt32(bit)) != 0
    }

    /// For `tbctl keys`: "WEID 0xF4" or "bits 0x2000 (13)".
    public static func describe(_ code: UInt32) -> String {
        let b = bits(code)
        guard b != 0 || code == 0 else { return String(format: "WEID 0x%02X", code) }
        let set = (0..<16).filter { b & (1 << UInt32($0)) != 0 }.map(String.init).joined(separator: ", ")
        return String(format: "VPC bits 0x%04X", b) + (set.isEmpty ? " (none)" : " (bit \(set))")
    }
}
