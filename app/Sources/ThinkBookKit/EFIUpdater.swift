import Foundation
import CryptoKit

// Automatic OpenCore EFI update checker, local archive SHA-256 verifier, and safe installer
// for ThinkBook 16p 2025 (G6 ADR · 21U0).
//
// Safety guarantees:
//   1. Strictly requires SHA-256 verification before installing (online GitHub digest/.sha256,
//      local official-release match, local .sha256 sidecar file, or user-provided SHA-256).
//   2. Verifies archive integrity: PE32+ ("MZ") headers on BOOTx64.efi & OpenCore.efi,
//      plutil -lint on config.plist, OpenCore top-level sections, and core kexts (Lilu/VirtualSMC).
//   3. Preserves the user's real SMBIOS (PlatformInfo -> Generic) and boot language (prev-lang:kbd)
//      so placeholder SMBIOS values from public GitHub releases never overwrite iCloud/Continuity identity.
//   4. Backs up existing EFI/BOOT and EFI/OC to ~/Documents/ThinkBookToolbox Backups/ first.
//   5. Atomically swaps ONLY EFI/BOOT and EFI/OC (leaving EFI/Microsoft, EFI/Lenovo, etc. untouched)
//      with automatic rollback if any step fails.

public enum EFIChannel: String, CaseIterable, Identifiable, Sendable {
    case discrete
    case hybrid

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .discrete: return L("Discrete-Direct (main)")
        case .hybrid: return L("Hybrid Dual-GPU (igpu)")
        }
    }

    public func matchesTag(_ tag: String) -> Bool {
        let lower = tag.lowercased()
        switch self {
        case .discrete: return !lower.contains("igpu")
        case .hybrid: return lower.contains("igpu")
        }
    }

    public static func detectedDefault(from status: G6ADRDriversStatus) -> EFIChannel {
        status.kexts["com.hkvm.RembrandtGfx"] != nil ? .hybrid : .discrete
    }
}

public struct EFIRelease: Identifiable, Equatable, Sendable {
    public var id: String { tag }
    public let tag: String
    public let version: String
    public let channel: EFIChannel
    public let isPrerelease: Bool
    public let notes: String
    public let publishedAt: String?
    public let publishedDate: Date?
    public let zipURL: URL
    public let zipName: String
    public let zipSize: Int64
    public let expectedSHA256: String?
    public let sha256AssetURL: URL?
    public let htmlURL: URL

    public var hasChecksumSource: Bool {
        expectedSHA256 != nil || sha256AssetURL != nil
    }

    public var formattedPublishedDateTime: String? {
        guard let d = publishedDate else { return publishedAt }
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f.string(from: d)
    }
}

public struct EFICheckResult: Equatable, Sendable {
    public let latest: EFIRelease
    public let releases: [EFIRelease]
    public let allChannelReleases: [EFIRelease]
    public let installedVersion: String?
    public let updateAvailable: Bool
    public let isHigherVersion: Bool

    public init(latest: EFIRelease, releases: [EFIRelease], allChannelReleases: [EFIRelease],
                installedVersion: String?, updateAvailable: Bool, isHigherVersion: Bool) {
        self.latest = latest
        self.releases = releases
        self.allChannelReleases = allChannelReleases
        self.installedVersion = installedVersion
        self.updateAvailable = updateAvailable
        self.isHigherVersion = isHigherVersion
    }
}

public struct LocalEFIVerification: Equatable, Sendable {
    public enum ChecksumStatus: Equatable, Sendable {
        case matchedOfficial(tag: String, channel: EFIChannel)
        case matchedSidecar(fileName: String)
        case matchedManual
        case mismatch(expected: String)
        case unverified
    }

    public let fileURL: URL
    public let fileName: String
    public let fileSize: Int64
    public let actualSHA256: String
    public let checksumStatus: ChecksumStatus
    public let structureValid: Bool
    public let structureError: String?
    public let detectedChannel: EFIChannel?
    public let kextCount: Int

    public var isChecksumVerified: Bool {
        switch checksumStatus {
        case .matchedOfficial, .matchedSidecar, .matchedManual: return true
        case .mismatch, .unverified: return false
        }
    }

    public var canInstall: Bool {
        structureValid && isChecksumVerified
    }

    public var resolvedVersionTag: String {
        if case .matchedOfficial(let tag, _) = checksumStatus { return tag }
        let stem = fileURL.deletingPathExtension().lastPathComponent
        if let r = stem.range(of: #"v\d+\.\d+(?:\.\d+)?(?:-igpu)?"#, options: [.regularExpression, .caseInsensitive]) {
            return String(stem[r])
        }
        return stem
    }
}

public enum EFIUpdateError: Error, CustomStringConvertible {
    case badResponse(String)
    case noRelease(EFIChannel)
    case missingChecksum
    case hashMismatch
    case invalidArchive(String)
    case missingEFI
    case mountFailed(String)

    public var description: String {
        switch self {
        case .badResponse(let why): return L("Could not check for EFI updates: %@", why)
        case .noRelease(let ch): return L("No EFI release found for channel %@.", ch.title)
        case .missingChecksum: return L("Cannot install without a verified SHA-256 checksum. Nothing was changed.")
        case .hashMismatch: return L("EFI archive SHA-256 mismatch. Nothing was changed.")
        case .invalidArchive(let why): return L("EFI archive failed validation (%@). Nothing was changed.", why)
        case .missingEFI: return L("No EFI partition selected.")
        case .mountFailed(let why): return L("Could not mount EFI partition (%@).", why)
        }
    }
}

public enum EFIUpdater {
    public static let repo = "Yangcheng811/ThinkBook-16p-2025-G6-ADR-Hackintosh"
    public static let versionFileName = ".thinkbook-efi-version"
    public static let autoCheckDefaultsKey = "autoCheckEFIUpdates"

    public static var backupsRoot: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ThinkBookToolbox Backups", isDirectory: true)
    }

    private static func defaultsKey(_ channel: EFIChannel) -> String {
        "efiInstalledVersion.\(channel.rawValue)"
    }

    public static var autoCheckEnabled: Bool {
        get { UserDefaults.standard.object(forKey: autoCheckDefaultsKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: autoCheckDefaultsKey) }
    }

    /// Normalizes tags like "v1.2.2" -> "1.2.2" and "v1.0.2-igpu" -> "1.0.2-igpu".
    public static func normalizeVersion(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
    }

    /// Extracts a valid 64-character lowercase hex SHA-256 digest from free-form text (e.g. `.sha256` file or pasted hash).
    public static func parseSHA256(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let cleaned = trimmed.lowercased().hasPrefix("sha256:") ? String(trimmed.dropFirst(7)) : trimmed
        let tokens = cleaned.split { $0.isWhitespace || $0 == "=" }
        for tok in tokens {
            let s = String(tok).lowercased()
            if s.count == 64 && s.allSatisfy({ $0.isHexDigit }) {
                return s
            }
        }
        return nil
    }

    /// Compares EFI versions within a channel (ignoring leading "v" and "-igpu" channel suffix).
    public static func isNewer(_ a: String, than b: String) -> Bool {
        func core(_ s: String) -> String {
            var t = normalizeVersion(s)
            if t.lowercased().hasSuffix("-igpu") {
                t = String(t.dropLast(5))
            }
            return t
        }
        return Updater.isNewer(core(a), than: core(b))
    }

    /// Reads the installed EFI version from the mounted EFI marker file first, falling back to UserDefaults.
    public static func installedVersion(efi: EFIPartition?, channel: EFIChannel) -> String? {
        if let mount = efi?.mountPoint {
            let marker = URL(fileURLWithPath: mount).appendingPathComponent("EFI/OC/\(versionFileName)")
            if let data = try? Data(contentsOf: marker) {
                if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let ver = json["version"] as? String {
                    let ch = json["channel"] as? String
                    if ch == nil || ch == channel.rawValue {
                        return normalizeVersion(ver)
                    }
                } else if let text = String(data: data, encoding: .utf8) {
                    let v = normalizeVersion(text)
                    if !v.isEmpty, channel.matchesTag(v) { return v }
                }
            }
        }
        if let saved = UserDefaults.standard.string(forKey: defaultsKey(channel)), !saved.isEmpty {
            return normalizeVersion(saved)
        }
        return nil
    }

    /// Records the installed EFI version in UserDefaults and (if mounted & writable) on the EFI volume.
    public static func recordInstalledVersion(_ version: String, channel: EFIChannel, efi: EFIPartition? = nil) {
        let norm = normalizeVersion(version)
        UserDefaults.standard.set(norm, forKey: defaultsKey(channel))
        if let mount = efi?.mountPoint {
            let ocDir = URL(fileURLWithPath: mount).appendingPathComponent("EFI/OC")
            if FileManager.default.isWritableFile(atPath: ocDir.path),
               let payload = versionMarkerData(version: norm, channel: channel) {
                try? payload.write(to: ocDir.appendingPathComponent(versionFileName))
            }
        }
    }

    private static func versionMarkerData(version: String, channel: EFIChannel) -> Data? {
        let dict: [String: Any] = [
            "version": normalizeVersion(version),
            "channel": channel.rawValue,
            "updatedAt": ISO8601DateFormatter().string(from: Date()),
            "repo": repo,
        ]
        return try? JSONSerialization.data(withJSONObject: dict, options: [.prettyPrinted, .sortedKeys])
    }

    // MARK: - Check GitHub Releases (latest + previous versions)

    public static func check(channel: EFIChannel, efi: EFIPartition? = nil) async throws -> EFICheckResult {
        var req = URLRequest(url: URL(string: "https://api.github.com/repos/\(repo)/releases?per_page=100")!)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("ThinkBookToolbox/\(Updater.currentVersion)", forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 20
        req.cachePolicy = .reloadIgnoringLocalCacheData

        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse else { throw EFIUpdateError.badResponse("no response") }
        guard http.statusCode == 200 else { throw EFIUpdateError.badResponse("HTTP \(http.statusCode)") }
        guard let list = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            throw EFIUpdateError.badResponse("unexpected reply")
        }

        let iso = ISO8601DateFormatter()
        var allReleases: [EFIRelease] = []
        for item in list {
            if (item["draft"] as? Bool) == true { continue }
            guard let tag = item["tag_name"] as? String else { continue }
            let isPre = (item["prerelease"] as? Bool) == true
            let releaseChannel: EFIChannel = tag.lowercased().contains("igpu") ? .hybrid : .discrete
            let assets = item["assets"] as? [[String: Any]] ?? []
            let zipAsset = assets.first { a in
                let name = (a["name"] as? String ?? "").lowercased()
                return name.hasSuffix(".zip") && name.contains("efi")
            } ?? assets.first { a in
                (a["name"] as? String ?? "").lowercased().hasSuffix(".zip")
            }
            guard let zipAsset,
                  let zipName = zipAsset["name"] as? String,
                  let urlStr = zipAsset["browser_download_url"] as? String,
                  let zipURL = URL(string: urlStr) else { continue }

            let expectedSHA = (zipAsset["digest"] as? String).flatMap(parseSHA256)
            let shaAssetURL = assets.first { a in
                let n = (a["name"] as? String ?? "").lowercased()
                return n == "\(zipName.lowercased()).sha256" || n.hasSuffix(".sha256")
            }.flatMap { $0["browser_download_url"] as? String }.flatMap(URL.init(string:))

            let htmlURL = (item["html_url"] as? String).flatMap(URL.init(string:))
                ?? G6ADRDriversStatus.efiRepoURL
            let size = (zipAsset["size"] as? NSNumber)?.int64Value ?? 0
            let pubRaw = item["published_at"] as? String ?? item["created_at"] as? String
            let pubDate = pubRaw.flatMap { iso.date(from: $0) }
            let publishedAt = pubRaw.map { String($0.prefix(10)) }
            let version = normalizeVersion(tag)
            allReleases.append(EFIRelease(
                tag: tag,
                version: version,
                channel: releaseChannel,
                isPrerelease: isPre,
                notes: item["body"] as? String ?? "",
                publishedAt: publishedAt,
                publishedDate: pubDate,
                zipURL: zipURL,
                zipName: zipName,
                zipSize: size,
                expectedSHA256: expectedSHA,
                sha256AssetURL: shaAssetURL,
                htmlURL: htmlURL
            ))
        }

        allReleases.sort { ($0.publishedDate ?? .distantPast) > ($1.publishedDate ?? .distantPast) }

        let channelReleases = allReleases
            .filter { $0.channel == channel }
            .sorted { isNewer($0.version, than: $1.version) }

        let stableLatest = channelReleases.first { !$0.isPrerelease }
        guard let latest = stableLatest ?? channelReleases.first else {
            throw EFIUpdateError.noRelease(channel)
        }
        let installed = installedVersion(efi: efi, channel: channel)
        let higher = installed.map { isNewer(latest.version, than: $0) } ?? false
        return EFICheckResult(
            latest: latest,
            releases: channelReleases,
            allChannelReleases: allReleases,
            installedVersion: installed,
            updateAvailable: installed == nil || higher,
            isHigherVersion: higher
        )
    }

    // MARK: - Local Archive & Structural Verification

    /// Validates an extracted EFI root directory thoroughly:
    ///   - PE32+ ("MZ") headers on BOOT/BOOTx64.efi and OC/OpenCore.efi
    ///   - `plutil -lint` on OC/config.plist
    ///   - Required OpenCore top-level sections + enabled Lilu.kext & VirtualSMC.kext
    private static func validateEFIStructure(at efiRoot: URL) throws -> (channel: EFIChannel, kextCount: Int) {
        let fm = FileManager.default
        let bootEFI = efiRoot.appendingPathComponent("BOOT/BOOTx64.efi")
        let ocEFI = efiRoot.appendingPathComponent("OC/OpenCore.efi")
        let cfgURL = efiRoot.appendingPathComponent("OC/config.plist")

        func checkPEBinary(_ url: URL, name: String) throws {
            guard fm.fileExists(atPath: url.path) else {
                throw EFIUpdateError.invalidArchive("\(name) missing")
            }
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            guard data.count > 1024, data[0] == 0x4D, data[1] == 0x5A else {
                throw EFIUpdateError.invalidArchive("\(name) is not a valid UEFI PE binary")
            }
        }
        try checkPEBinary(bootEFI, name: "EFI/BOOT/BOOTx64.efi")
        try checkPEBinary(ocEFI, name: "EFI/OC/OpenCore.efi")

        guard fm.fileExists(atPath: cfgURL.path) else {
            throw EFIUpdateError.invalidArchive("EFI/OC/config.plist missing")
        }
        try Shell.run("/usr/bin/plutil", ["-lint", cfgURL.path])

        let cfgData = try Data(contentsOf: cfgURL)
        guard let cfg = try PropertyListSerialization.propertyList(from: cfgData, format: nil) as? [String: Any] else {
            throw EFIUpdateError.invalidArchive("config.plist is not a dictionary")
        }
        for section in ["ACPI", "Kernel", "Misc", "NVRAM", "PlatformInfo", "UEFI"] {
            guard cfg[section] is [String: Any] else {
                throw EFIUpdateError.invalidArchive("config.plist missing OpenCore section '\(section)'")
            }
        }

        let kernelAdd = (cfg["Kernel"] as? [String: Any])?["Add"] as? [[String: Any]] ?? []
        let enabledBundles = Set(kernelAdd.compactMap { entry -> String? in
            guard (entry["Enabled"] as? Bool) == true else { return nil }
            return entry["BundlePath"] as? String
        })
        guard enabledBundles.contains("Lilu.kext"), enabledBundles.contains("VirtualSMC.kext") else {
            throw EFIUpdateError.invalidArchive("config.plist missing required Lilu.kext / VirtualSMC.kext")
        }

        let hasRembrandt = enabledBundles.contains { $0.localizedCaseInsensitiveContains("RembrandtGfx.kext") }
        return (channel: hasRembrandt ? .hybrid : .discrete, kextCount: enabledBundles.count)
    }

    /// Inspects a user-selected local EFI `.zip`, computes its SHA-256, checks against official releases,
    /// sidecar `.sha256` file, or user-provided SHA-256, and validates the extracted OpenCore EFI structure.
    public static func verifyLocalArchive(
        at url: URL,
        knownReleases: [EFIRelease] = [],
        manualSHA256: String? = nil,
        sidecarURL: URL? = nil
    ) throws -> LocalEFIVerification {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else {
            throw EFIUpdateError.invalidArchive("file does not exist")
        }
        let attrs = try fm.attributesOfItem(atPath: url.path)
        let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        let actual = try sha256(url)

        // 1. Checksum verification priority: manual SHA-256 > explicit/adjacent .sha256 sidecar > official GitHub releases
        var status: LocalEFIVerification.ChecksumStatus = .unverified
        var matchedOfficialChannel: EFIChannel?

        if let manualRaw = manualSHA256, !manualRaw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if let expected = parseSHA256(manualRaw) {
                status = (expected == actual) ? .matchedManual : .mismatch(expected: expected)
            } else {
                status = .mismatch(expected: manualRaw.trimmingCharacters(in: .whitespacesAndNewlines))
            }
        } else if let sidecar = sidecarURL ?? findAdjacentSidecar(for: url),
                  let text = try? String(contentsOf: sidecar, encoding: .utf8),
                  let expected = parseSHA256(text) {
            status = (expected == actual)
                ? .matchedSidecar(fileName: sidecar.lastPathComponent)
                : .mismatch(expected: expected)
        } else if let match = knownReleases.first(where: { $0.expectedSHA256 == actual }) {
            status = .matchedOfficial(tag: match.tag, channel: match.channel)
            matchedOfficialChannel = match.channel
        }

        // 2. Structural & OpenCore config validation in a temporary directory
        let work = fm.temporaryDirectory.appendingPathComponent("ThinkBookToolbox-verify-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }

        var structureValid = false
        var structureError: String?
        var detectedChannel = matchedOfficialChannel
        var kextCount = 0

        do {
            try Shell.run("/usr/bin/ditto", ["-x", "-k", url.path, work.path])
            guard let efiRoot = locateEFIRoot(in: work) else {
                throw EFIUpdateError.invalidArchive("EFI/OC/OpenCore.efi or EFI/BOOT/BOOTx64.efi not found")
            }
            let info = try validateEFIStructure(at: efiRoot)
            structureValid = true
            detectedChannel = matchedOfficialChannel ?? info.channel
            kextCount = info.kextCount
        } catch {
            structureValid = false
            structureError = "\(error)"
        }

        return LocalEFIVerification(
            fileURL: url,
            fileName: url.lastPathComponent,
            fileSize: size,
            actualSHA256: actual,
            checksumStatus: status,
            structureValid: structureValid,
            structureError: structureError,
            detectedChannel: detectedChannel,
            kextCount: kextCount
        )
    }

    private static func findAdjacentSidecar(for zipURL: URL) -> URL? {
        let fm = FileManager.default
        let candidates = [
            URL(fileURLWithPath: zipURL.path + ".sha256"),
            zipURL.deletingPathExtension().appendingPathExtension("sha256"),
        ]
        return candidates.first { fm.fileExists(atPath: $0.path) }
    }

    // MARK: - SMBIOS & Personal Config Preservation

    private static func isPlaceholderString(_ value: String) -> Bool {
        let s = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { return true }
        let u = s.uppercased()
        if u.contains("XXXX") || u.contains("YOUR_") || u.contains("REPLACE") { return true }
        if u.hasPrefix("00000000-0000") || u == "M0000000000000001" || u == "C02000000001" { return true }
        return false
    }

    private static func isPlaceholderData(_ data: Data) -> Bool {
        data.isEmpty || data.allSatisfy { $0 == 0 }
    }

    /// Preserves the user's existing SMBIOS (PlatformInfo -> Generic) and boot language (prev-lang:kbd)
    /// when upgrading from a public release config.plist that ships with placeholder SMBIOS values.
    public static func mergePersonalSettings(newConfigData: Data, existingConfigData: Data, log: @escaping Log) throws -> Data {
        guard var newCfg = try PropertyListSerialization.propertyList(from: newConfigData, format: nil) as? [String: Any] else {
            throw EFIUpdateError.invalidArchive("new config.plist is not a dictionary")
        }
        guard let oldCfg = try PropertyListSerialization.propertyList(from: existingConfigData, format: nil) as? [String: Any] else {
            throw ShellError(L("config.plist is not a dictionary"))
        }

        if let oldPI = oldCfg["PlatformInfo"] as? [String: Any],
           let oldGen = oldPI["Generic"] as? [String: Any] {
            var newPI = newCfg["PlatformInfo"] as? [String: Any] ?? [:]
            var newGen = newPI["Generic"] as? [String: Any] ?? [:]

            var preservedFields: [String] = []
            for key in ["SystemProductName", "SystemSerialNumber", "MLB", "SystemUUID"] {
                if let val = oldGen[key] as? String, !isPlaceholderString(val) {
                    newGen[key] = val
                    preservedFields.append(key)
                }
            }
            if let rom = oldGen["ROM"] as? Data, !isPlaceholderData(rom) {
                newGen["ROM"] = rom
                preservedFields.append("ROM")
            }
            for key in ["SpoofVendor", "AdviseFeatures", "SystemMemoryStatus"] {
                if let val = oldGen[key] { newGen[key] = val }
            }

            newPI["Generic"] = newGen
            newCfg["PlatformInfo"] = newPI

            if !preservedFields.isEmpty {
                let model = (newGen["SystemProductName"] as? String) ?? "SMBIOS"
                let serial = (newGen["SystemSerialNumber"] as? String) ?? ""
                let masked = serial.count >= 4 ? "\(serial.prefix(4))***" : "***"
                log(L("Preserved existing SMBIOS (%@, serial %@; %ld fields).", model, masked, preservedFields.count))
            } else {
                log(L("Warning: existing config.plist had placeholder SMBIOS values; remember to generate unique SMBIOS."))
            }
        }

        let appleGuid = "7C436110-AB2A-4BBB-A880-FE41995C9F82"
        if let oldNV = oldCfg["NVRAM"] as? [String: Any],
           let oldAdd = oldNV["Add"] as? [String: Any],
           let oldVars = oldAdd[appleGuid] as? [String: Any],
           let prevLang = oldVars["prev-lang:kbd"] {
            var newNV = newCfg["NVRAM"] as? [String: Any] ?? [:]
            var newAdd = newNV["Add"] as? [String: Any] ?? [:]
            var newVars = newAdd[appleGuid] as? [String: Any] ?? [:]
            newVars["prev-lang:kbd"] = prevLang
            newAdd[appleGuid] = newVars
            newNV["Add"] = newAdd
            newCfg["NVRAM"] = newNV
            log(L("Preserved NVRAM boot language (prev-lang:kbd)."))
        }

        return try PropertyListSerialization.data(fromPropertyList: newCfg, format: .xml, options: 0)
    }

    // MARK: - Download, Verify, Backup, Merge & Atomic Install

    private static func locateEFIRoot(in dir: URL) -> URL? {
        let fm = FileManager.default
        func isValidEFI(_ candidate: URL) -> Bool {
            fm.fileExists(atPath: candidate.appendingPathComponent("OC/config.plist").path)
                && fm.fileExists(atPath: candidate.appendingPathComponent("OC/OpenCore.efi").path)
                && fm.fileExists(atPath: candidate.appendingPathComponent("BOOT/BOOTx64.efi").path)
        }
        let direct = dir.appendingPathComponent("EFI")
        if isValidEFI(direct) { return direct }
        if isValidEFI(dir) { return dir }
        if let entries = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey]) {
            for e in entries where e.lastPathComponent != "__MACOSX" {
                let nested = e.appendingPathComponent("EFI")
                if isValidEFI(nested) { return nested }
                if isValidEFI(e) { return e }
            }
        }
        return nil
    }

    private static let atomicSwapScript = #"""
    set -euo pipefail
    MOUNT="$1"
    STAGE_EFI="$2"
    WANT_HASH="$3"

    EFI_DIR="$MOUNT/EFI"
    mkdir -p "$EFI_DIR"

    if [ -n "$WANT_HASH" ] && [ -f "$EFI_DIR/OC/config.plist" ]; then
      GOT_HASH=$(/usr/bin/shasum -a 256 "$EFI_DIR/OC/config.plist" | /usr/bin/cut -d' ' -f1)
      if [ "$GOT_HASH" != "$WANT_HASH" ]; then
        echo "EFI config.plist changed since backup; aborting." >&2
        exit 1
      fi
    fi

    /usr/bin/plutil -lint "$STAGE_EFI/OC/config.plist" >/dev/null

    rm -rf "$EFI_DIR/OC.tbt-new" "$EFI_DIR/BOOT.tbt-new" "$EFI_DIR/OC.tbt-prev" "$EFI_DIR/BOOT.tbt-prev"
    /usr/bin/ditto "$STAGE_EFI/OC" "$EFI_DIR/OC.tbt-new"
    /usr/bin/ditto "$STAGE_EFI/BOOT" "$EFI_DIR/BOOT.tbt-new"

    /usr/bin/plutil -lint "$EFI_DIR/OC.tbt-new/config.plist" >/dev/null
    [ -f "$EFI_DIR/OC.tbt-new/OpenCore.efi" ] || { echo "OpenCore.efi missing in staged EFI" >&2; exit 1; }
    [ -f "$EFI_DIR/BOOT.tbt-new/BOOTx64.efi" ] || { echo "BOOTx64.efi missing in staged EFI" >&2; exit 1; }

    rollback() {
      if [ -d "$EFI_DIR/OC.tbt-prev" ] && [ ! -d "$EFI_DIR/OC" ]; then
        mv "$EFI_DIR/OC.tbt-prev" "$EFI_DIR/OC" 2>/dev/null || true
      fi
      if [ -d "$EFI_DIR/BOOT.tbt-prev" ] && [ ! -d "$EFI_DIR/BOOT" ]; then
        mv "$EFI_DIR/BOOT.tbt-prev" "$EFI_DIR/BOOT" 2>/dev/null || true
      fi
    }
    trap rollback ERR

    if [ -d "$EFI_DIR/OC" ]; then mv "$EFI_DIR/OC" "$EFI_DIR/OC.tbt-prev"; fi
    mv "$EFI_DIR/OC.tbt-new" "$EFI_DIR/OC"
    if [ -d "$EFI_DIR/BOOT" ]; then mv "$EFI_DIR/BOOT" "$EFI_DIR/BOOT.tbt-prev"; fi
    mv "$EFI_DIR/BOOT.tbt-new" "$EFI_DIR/BOOT"

    trap - ERR
    rm -rf "$EFI_DIR/OC.tbt-prev" "$EFI_DIR/BOOT.tbt-prev"
    echo "Replaced EFI/BOOT and EFI/OC safely."
    """#

    /// Downloads an online GitHub Release (latest or previous version), strictly verifies SHA-256,
    /// validates EFI structure, preserves SMBIOS, backs up existing EFI, and installs atomically.
    @discardableResult
    public static func install(_ release: EFIRelease, onto initialEFI: EFIPartition, log: @escaping Log) throws -> URL {
        let fm = FileManager.default
        let work = workDir("efi-update")
        try? fm.removeItem(at: work)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }

        // Resolve mandatory expected SHA-256 before downloading
        var expectedSHA = release.expectedSHA256
        if expectedSHA == nil, let shaURL = release.sha256AssetURL {
            let shaFile = work.appendingPathComponent("release.sha256")
            try Shell.run("/usr/bin/curl", ["-fsSL", "--retry", "2", "--connect-timeout", "20", "-o", shaFile.path, shaURL.absoluteString])
            if let text = try? String(contentsOf: shaFile, encoding: .utf8) {
                expectedSHA = parseSHA256(text)
            }
        }
        guard let wantSHA = expectedSHA else {
            throw EFIUpdateError.missingChecksum
        }

        let zipPath = work.appendingPathComponent(release.zipName)
        log(L("Downloading %@ (%@)…", release.tag, ByteCountFormatter.string(fromByteCount: release.zipSize, countStyle: .file)))
        try Shell.run("/usr/bin/curl", ["-fsSL", "--retry", "2", "--connect-timeout", "20", "-o", zipPath.path, release.zipURL.absoluteString])

        return try verifyAndInstallZip(
            zipPath: zipPath,
            expectedSHA256: wantSHA,
            versionTag: release.tag,
            channel: release.channel,
            onto: initialEFI,
            work: work,
            log: log
        )
    }

    /// Installs a verified local EFI `.zip` archive onto the target EFI partition.
    /// Re-verifies SHA-256 and archive structure immediately before touching the EFI partition.
    @discardableResult
    public static func installLocal(
        _ verification: LocalEFIVerification,
        channel: EFIChannel,
        onto initialEFI: EFIPartition,
        log: @escaping Log
    ) throws -> URL {
        guard verification.canInstall else {
            throw verification.isChecksumVerified
                ? EFIUpdateError.invalidArchive(verification.structureError ?? "validation failed")
                : EFIUpdateError.missingChecksum
        }
        let fm = FileManager.default
        let work = workDir("efi-update")
        try? fm.removeItem(at: work)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }

        log(L("Using local EFI archive: %@", verification.fileName))
        return try verifyAndInstallZip(
            zipPath: verification.fileURL,
            expectedSHA256: verification.actualSHA256,
            versionTag: verification.resolvedVersionTag,
            channel: verification.detectedChannel ?? channel,
            onto: initialEFI,
            work: work,
            log: log
        )
    }

    private static func verifyAndInstallZip(
        zipPath: URL,
        expectedSHA256: String,
        versionTag: String,
        channel: EFIChannel,
        onto initialEFI: EFIPartition,
        work: URL,
        log: @escaping Log
    ) throws -> URL {
        let fm = FileManager.default
        guard let want = parseSHA256(expectedSHA256) else { throw EFIUpdateError.missingChecksum }

        // 1. Strict SHA-256 verification immediately before extraction
        log(L("Verifying SHA-256 checksum…"))
        let got = try sha256(zipPath)
        guard got == want else { throw EFIUpdateError.hashMismatch }
        log(L("SHA-256 verified (%@…).", String(got.prefix(12))))

        // 2. Extract and strictly validate EFI structure
        let extractDir = work.appendingPathComponent("extract", isDirectory: true)
        try fm.createDirectory(at: extractDir, withIntermediateDirectories: true)
        log(L("Extracting EFI archive…"))
        try Shell.run("/usr/bin/ditto", ["-x", "-k", zipPath.path, extractDir.path])
        guard let extractedEFI = locateEFIRoot(in: extractDir) else {
            throw EFIUpdateError.invalidArchive("EFI/OC/OpenCore.efi or EFI/BOOT/BOOTx64.efi not found")
        }
        let info = try validateEFIStructure(at: extractedEFI)
        log(L("Verified OpenCore EFI structure (%ld enabled kexts, %@).", info.kextCount, info.channel.title))

        // 3. Mount EFI automatically if needed
        var efi = initialEFI
        if efi.mountPoint == nil {
            log(L("Mounting EFI partition %@…", efi.device))
            try mountEFI(efi.device, log: log)
            if let refreshed = EFIPartition.list().first(where: { $0.device == efi.device }), refreshed.mountPoint != nil {
                efi = refreshed
            } else {
                throw EFIUpdateError.mountFailed(efi.device)
            }
        }
        guard let mount = efi.mountPoint else { throw EFIUpdateError.mountFailed(efi.device) }
        let liveEFI = URL(fileURLWithPath: mount).appendingPathComponent("EFI")
        let liveConfigURL = liveEFI.appendingPathComponent("OC/config.plist")

        // 4. Stage new EFI & preserve existing SMBIOS + boot language
        let stageEFI = work.appendingPathComponent("stage/EFI", isDirectory: true)
        try fm.createDirectory(at: stageEFI.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Shell.run("/usr/bin/ditto", [extractedEFI.path, stageEFI.path])

        let newConfigURL = stageEFI.appendingPathComponent("OC/config.plist")
        var originalHash = ""
        if fm.fileExists(atPath: liveConfigURL.path) {
            let existingData = try Data(contentsOf: liveConfigURL)
            originalHash = SHA256.hash(data: existingData).map { String(format: "%02x", $0) }.joined()
            let newData = try Data(contentsOf: newConfigURL)
            let merged = try mergePersonalSettings(newConfigData: newData, existingConfigData: existingData, log: log)
            try merged.write(to: newConfigURL, options: .atomic)
        }
        try Shell.run("/usr/bin/plutil", ["-lint", newConfigURL.path])
        log(L("Validated merged config.plist (plutil OK)."))

        let normVersion = normalizeVersion(versionTag)
        if let markerData = versionMarkerData(version: normVersion, channel: channel) {
            try markerData.write(to: stageEFI.appendingPathComponent("OC/\(versionFileName)"))
        }

        // 5. Full backup of existing EFI/BOOT and EFI/OC
        let volLabel = efi.volumeName.isEmpty ? efi.device : efi.volumeName
        let backup = backupsRoot.appendingPathComponent("\(timestamp())-efi-\(volLabel)", isDirectory: true)
        let backupEFI = backup.appendingPathComponent("EFI", isDirectory: true)
        try fm.createDirectory(at: backupEFI, withIntermediateDirectories: true)
        for sub in ["BOOT", "OC"] {
            let src = liveEFI.appendingPathComponent(sub)
            if fm.fileExists(atPath: src.path) {
                try Shell.run("/usr/bin/ditto", [src.path, backupEFI.appendingPathComponent(sub).path])
            }
        }
        let backupCfg = backupEFI.appendingPathComponent("OC/config.plist")
        if fm.fileExists(atPath: backupCfg.path) {
            try Shell.run("/usr/bin/plutil", ["-lint", backupCfg.path])
        }
        log(L("Backed up current EFI to %@", backup.path))

        // 6. Atomic swap of EFI/BOOT and EFI/OC (only elevates if volume isn't user-writable)
        let efiParent = fm.fileExists(atPath: liveEFI.path) ? liveEFI.path : mount
        log(L("Installing OpenCore EFI %@ onto %@…", versionTag, efi.device))
        if fm.isWritableFile(atPath: efiParent) {
            let out = try Shell.run("/bin/sh", ["-c", atomicSwapScript, "--", mount, stageEFI.path, originalHash])
            for line in out.split(separator: "\n") { log(String(line)) }
        } else {
            try Shell.runAsAdmin(
                script: atomicSwapScript,
                arguments: [mount, stageEFI.path, originalHash],
                prompt: "ThinkBook Toolbox needs administrator access to update OpenCore EFI on \(efi.device).",
                onLine: log
            )
        }

        recordInstalledVersion(normVersion, channel: channel, efi: efi)
        log(L("EFI updated to %@. Restart your Mac to boot the new OpenCore EFI.", versionTag))
        return backup
    }
}
