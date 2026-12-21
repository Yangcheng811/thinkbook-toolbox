import Foundation
import CoreGraphics
#if canImport(ColorSync)
import ColorSync
#else
import ApplicationServices
#endif

// Factory color calibration (see docs/vantage-color-and-third-pass.md).
//
// On Windows, Lenovo Vantage downloads a per-unit X-Rite calibration for this laptop's panel
// (by serial number) into %ProgramData%\Lenovo\SmartColorAddin\AddinData\icc\ColorCalibration\
// and installs TPLCD_<panel>_<mode>.icm. Only the "Default" profile is useful on macOS: it
// describes the panel's real (P3-class) gamut and carries the vcgt calibration curve. The
// sRGB/P3/AdobeRGB/REC709 profiles depend on Windows' MHC2 GPU clamp, which macOS ignores, so
// installing one of those would make ColorSync assume the wrong gamut.
//
// macOS mounts the Windows (NTFS) partition read-only, so the profile is copied from there.
// The quality report next to it holds the laptop's serial number: only its ΔE figures are read,
// and the report itself is never copied.

public enum ColorCalibration {

    // MARK: Types

    public struct Profile: Equatable, Sendable {
        public let url: URL
        public let description: String          // e.g. "CSO1626_Default"
        public let panelVendor: String?         // "CSO"
        public let panelCode: String?           // "1626" (hex product code)
        public let isXRite: Bool                // creator 'XRCM'
        public let hasCalibrationCurve: Bool    // vcgt tag
        public let usesWindowsClamp: Bool       // MHC2 tag (sRGB/P3/... modes): not for macOS
        public let calibratedBrightness: Int?   // % the panel was measured at (meta "Brightness")
        public var deltaEMean: Double?          // from the quality report, if found
        public var deltaEMax: Double?
        public var targetLuminance: Double?     // cd/m²
    }

    public struct Display: Sendable {
        public let id: CGDirectDisplayID
        public let vendorCode: String           // PNP id, e.g. "CSO"
        public let modelCode: String            // hex, e.g. "1626"
        public let isBuiltIn: Bool
    }

    public enum Failure: Error, CustomStringConvertible {
        case notFound
        case unreadable(String)
        case notADisplayProfile
        case wrongMode(String)
        case noDisplay
        case panelMismatch(profile: String, display: String)
        case colorSyncRefused

        public var description: String {
            switch self {
            case .notFound:
                return L("No factory calibration found. Start Windows once with Lenovo Vantage, or choose the TPLCD_…_Default.icm file yourself.")
            case .unreadable(let why): return L("The profile could not be read (%@).", why)
            case .notADisplayProfile: return L("This file is not a display color profile.")
            case .wrongMode(let mode):
                return L("This is Lenovo's %@ mode profile, which only works on Windows. Choose the …_Default.icm profile instead.", mode)
            case .noDisplay: return L("The built-in display was not found.")
            case .panelMismatch(let p, let d):
                return L("This profile is for panel %@, but this display is %@.", p, d)
            case .colorSyncRefused: return L("macOS refused to set the display profile.")
            }
        }
    }

    // MARK: Finding the profile

    /// Default profiles on mounted Windows partitions: Vantage's download folder first (it has the
    /// quality report), then the installed copy in the Windows color folder.
    public static func findOnWindowsVolumes() -> [URL] {
        let fm = FileManager.default
        let volumes = (try? fm.contentsOfDirectory(atPath: "/Volumes")) ?? []
        var found: [URL] = []
        for v in volumes {
            let root = URL(fileURLWithPath: "/Volumes").appendingPathComponent(v)
            for sub in ["ProgramData/Lenovo/SmartColorAddin/AddinData/icc/ColorCalibration",
                        "Windows/System32/spool/drivers/color"] {
                let dir = root.appendingPathComponent(sub)
                guard let names = try? fm.contentsOfDirectory(atPath: dir.path) else { continue }
                for n in names where n.range(of: #"^TPLCD_[0-9A-Fa-f]{4}_Default\.ic[cm]$"#, options: .regularExpression) != nil {
                    found.append(dir.appendingPathComponent(n))
                }
            }
        }
        return found
    }

    // MARK: Reading a profile

    public static func inspect(_ url: URL) throws -> Profile {
        let d: Data
        do { d = try Data(contentsOf: url) } catch { throw Failure.unreadable(error.localizedDescription) }
        guard d.count > 132, d.u32(36) == 0x61637370 /* 'acsp' */ else { throw Failure.notADisplayProfile }
        guard d.u32(12) == 0x6D6E7472 /* 'mntr' */ else { throw Failure.notADisplayProfile }

        var tags: [String: (Int, Int)] = [:]
        let count = Int(d.u32(128))
        for i in 0..<min(count, 200) {
            let p = 132 + 12 * i
            guard p + 12 <= d.count else { break }
            tags[d.fourCC(p)] = (Int(d.u32(p + 4)), Int(d.u32(p + 8)))
        }

        let desc = tags["desc"].flatMap { d.iccText(at: $0.0, length: $0.1) } ?? url.deletingPathExtension().lastPathComponent
        let fileName = url.deletingPathExtension().lastPathComponent

        // Mode: from the file name (TPLCD_1626_sRGB) or the description (CSO1626_sRGB).
        let mode = (fileName.split(separator: "_").last.map(String.init)) ?? ""
        if tags["MHC2"] != nil || ["sRGB", "DisplayP3", "AdobeRGB", "REC709"].contains(mode) {
            throw Failure.wrongMode(mode.isEmpty ? "MHC2" : mode)
        }

        // Panel: "CSO1626_Default" gives vendor + code; the file name gives the code.
        var vendor: String?, code: String?
        if let m = desc.range(of: #"^[A-Z]{3}[0-9A-Fa-f]{4}_"#, options: .regularExpression) {
            let s = String(desc[m]).dropLast()
            vendor = String(s.prefix(3)); code = String(s.suffix(4)).uppercased()
        }
        if code == nil, let m = fileName.range(of: #"TPLCD_[0-9A-Fa-f]{4}"#, options: .regularExpression) {
            code = String(fileName[m].suffix(4)).uppercased()
        }

        var brightness: Int?
        if let meta = tags["meta"], let dict = d.iccDict(at: meta.0, length: meta.1) {
            brightness = dict["Brightness"].flatMap { Int($0) }
        }

        var profile = Profile(url: url, description: desc, panelVendor: vendor, panelCode: code,
                              isXRite: d.fourCC(80) == "XRCM", hasCalibrationCurve: tags["vcgt"] != nil,
                              usesWindowsClamp: tags["MHC2"] != nil, calibratedBrightness: brightness)
        readQualityReport(for: url, into: &profile)
        return profile
    }

    /// Reads only the ΔE and luminance figures from TPLCD_<panel>_Default_Quality.txt (the report
    /// also contains the computer's serial number, which is ignored).
    static func readQualityReport(for url: URL, into p: inout Profile) {
        let report = url.deletingLastPathComponent()
            .appendingPathComponent(url.deletingPathExtension().lastPathComponent + "_Quality.txt")
        guard let text = (try? String(contentsOf: report, encoding: .utf8))
                ?? (try? String(contentsOf: report, encoding: .isoLatin1)) else { return }
        func number(after label: String) -> Double? {
            guard let r = text.range(of: label) else { return nil }
            let rest = text[r.upperBound...].drop { !"0123456789.".contains($0) }
            return Double(rest.prefix { "0123456789.".contains($0) })
        }
        p.deltaEMean = number(after: "dE2000 mean")
        p.deltaEMax = number(after: "dE2000 max")
        p.targetLuminance = number(after: "Target Luminosity")
    }

    // MARK: Displays

    /// The laptop panel: the built-in display, or failing that (some Hackintosh GPU drivers don't
    /// mark the panel built-in) the display whose EDID product code matches `panelCode`.
    public static func panel(matching panelCode: String? = nil) -> Display? {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var n: UInt32 = 0
        guard CGGetOnlineDisplayList(16, &ids, &n) == .success else { return nil }
        let displays = ids.prefix(Int(n)).map { id in
            Display(id: id, vendorCode: pnpID(CGDisplayVendorNumber(id)),
                    modelCode: String(format: "%04X", CGDisplayModelNumber(id) & 0xFFFF),
                    isBuiltIn: CGDisplayIsBuiltin(id) != 0)
        }
        if let code = panelCode?.uppercased(), let d = displays.first(where: { $0.modelCode == code }) { return d }
        return displays.first { $0.isBuiltIn }
    }

    static func pnpID(_ v: UInt32) -> String {
        let letters = [(v >> 10) & 31, (v >> 5) & 31, v & 31].map { Character(UnicodeScalar(UInt8($0 + 64))) }
        return String(letters)
    }

    // MARK: Installing

    public static var profilesFolder: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/ColorSync/Profiles")
    }

    /// Checks the profile against the panel, copies it into ~/Library/ColorSync/Profiles and makes
    /// it the panel's profile for the current user. Returns the installed copy.
    @discardableResult
    public static func install(_ p: Profile) throws -> URL {
        guard let display = panel(matching: p.panelCode) else { throw Failure.noDisplay }
        if let code = p.panelCode, code != display.modelCode {
            throw Failure.panelMismatch(profile: (p.panelVendor ?? "") + code,
                                        display: display.vendorCode + display.modelCode)
        }
        let fm = FileManager.default
        try fm.createDirectory(at: profilesFolder, withIntermediateDirectories: true)
        let name = "ThinkBook Factory Calibration (\(p.panelVendor ?? "")\(p.panelCode ?? "panel")).icc"
        let dest = profilesFolder.appendingPathComponent(name)
        if fm.fileExists(atPath: dest.path) { try fm.removeItem(at: dest) }
        try fm.copyItem(at: p.url, to: dest)              // the profile only, never the report
        try setProfile(dest, for: display)
        return dest
    }

    /// Back to the profile macOS builds from the display's EDID.
    public static func revert() throws {
        guard let display = panel() else { throw Failure.noDisplay }
        try setProfile(nil, for: display)
    }

    /// The custom profile set on the panel, if any.
    public static func activeProfileURL(matching panelCode: String? = nil) -> URL? {
        guard let display = panel(matching: panelCode), let uuid = displayUUID(display.id),
              let info = owned(ColorSyncDeviceCopyDeviceInfo(cf(kColorSyncDisplayDeviceClass), uuid)) as? [String: Any],
              let custom = info[cf(kColorSyncCustomProfiles) as String] as? [String: Any] else { return nil }
        for (_, v) in custom {
            if let u = v as? URL { return u }
            if CFGetTypeID(v as CFTypeRef) == CFURLGetTypeID() { return (v as! CFURL) as URL }
        }
        return nil
    }

    /// True when our installed factory profile is the panel's profile.
    public static func isActive(matching panelCode: String? = nil) -> Bool {
        guard let u = activeProfileURL(matching: panelCode) else { return false }
        return u.lastPathComponent.hasPrefix("ThinkBook Factory Calibration")
    }

    static func setProfile(_ url: URL?, for display: Display) throws {
        guard let uuid = displayUUID(display.id) else { throw Failure.noDisplay }
        let value: CFTypeRef = url.map { $0 as CFURL } ?? kCFNull
        let dict: [CFString: CFTypeRef] = [
            cf(kColorSyncDeviceDefaultProfileID): value,
            cf(kColorSyncProfileUserScope): kCFPreferencesCurrentUser,
        ]
        guard ColorSyncDeviceSetCustomProfiles(cf(kColorSyncDisplayDeviceClass), uuid, dict as CFDictionary) else {
            throw Failure.colorSyncRefused
        }
    }

    static func displayUUID(_ id: CGDirectDisplayID) -> CFUUID? { owned(CGDisplayCreateUUIDFromDisplayID(id)) }

    // ColorSync's headers aren't annotated for Swift in every SDK: depending on the SDK these
    // come in as CF types or as Unmanaged. These overloads accept either.
    static func cf(_ s: CFString) -> CFString { s }
    static func cf(_ s: Unmanaged<CFString>) -> CFString { s.takeUnretainedValue() }
    static func owned<T: AnyObject>(_ v: T?) -> T? { v }
    static func owned<T: AnyObject>(_ v: Unmanaged<T>?) -> T? { v?.takeRetainedValue() }
}

// MARK: - Big-endian ICC helpers

private extension Data {
    func u32(_ o: Int) -> UInt32 {
        guard o >= 0, o + 4 <= count else { return 0 }
        return self[startIndex + o ..< startIndex + o + 4].reduce(0) { $0 << 8 | UInt32($1) }
    }
    func fourCC(_ o: Int) -> String {
        guard o >= 0, o + 4 <= count else { return "" }
        return String(decoding: self[startIndex + o ..< startIndex + o + 4], as: Unicode.ASCII.self)
    }
    func utf16BE(_ o: Int, _ len: Int) -> String? {
        guard o >= 0, len >= 0, o + len <= count else { return nil }
        return String(data: self[startIndex + o ..< startIndex + o + len], encoding: .utf16BigEndian)
    }
    /// 'desc' (v2) or 'mluc' (v4) text.
    func iccText(at o: Int, length: Int) -> String? {
        switch fourCC(o) {
        case "desc":
            let n = Int(u32(o + 8))
            guard n > 1, o + 12 + n <= count else { return nil }
            return String(decoding: self[startIndex + o + 12 ..< startIndex + o + 11 + n], as: UTF8.self)
        case "mluc":
            guard u32(o + 8) > 0 else { return nil }
            let len = Int(u32(o + 20)), off = Int(u32(o + 24))
            return utf16BE(o + off, len)?.trimmingCharacters(in: .controlCharacters)
        default:
            return nil
        }
    }
    /// ICC 'dict' tag (name → value, UTF-16BE strings).
    func iccDict(at o: Int, length: Int) -> [String: String]? {
        guard fourCC(o) == "dict" else { return nil }
        let n = Int(u32(o + 8)), recordSize = Int(u32(o + 12))
        guard recordSize >= 16, n < 1000 else { return nil }
        var out: [String: String] = [:]
        for i in 0..<n {
            let r = o + 16 + recordSize * i
            guard let name = utf16BE(o + Int(u32(r)), Int(u32(r + 4))),
                  let value = utf16BE(o + Int(u32(r + 8)), Int(u32(r + 12))) else { continue }
            out[name] = value
        }
        return out
    }
}
