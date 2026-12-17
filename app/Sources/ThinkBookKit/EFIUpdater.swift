import Foundation
import CryptoKit

// Automatic OpenCore EFI update checker and safe installer for ThinkBook 16p 2025 (G6 ADR · 21U0).
//
// Safety guarantees:
//   1. Verifies the downloaded ZIP against GitHub's SHA-256 asset digest when provided.
//   2. Verifies archive integrity (EFI/BOOT/BOOTx64.efi, EFI/OC/OpenCore.efi, plutil -lint config.plist).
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

public struct EFIRelease: Equatable, Sendable {
    public let tag: String
    public let version: String
    public let channel: EFIChannel
    public let notes: String
    public let zipURL: URL
    public let zipName: String
    public let zipSize: Int64
    public let expectedSHA256: String?
    public let htmlURL: URL
}

public struct EFICheckResult: Equatable, Sendable {
    public let latest: EFIRelease
    public let installedVersion: String?
    public let updateAvailable: Bool
    public let isHigherVersion: Bool

    public init(latest: EFIRelease, installedVersion: String?, updateAvailable: Bool, isHigherVersion: Bool) {
        self.latest = latest
        self.installedVersion = installedVersion
        self.updateAvailable = updateAvailable
        self.isHigherVersion = isHigherVersion
    }
}

public enum EFIUpdateError: Error, CustomStringConvertible {
    case badResponse(String)
    case noRelease(EFIChannel)
    case hashMismatch
    case invalidArchive(String)
    case missingEFI
    case mountFailed(String)

    public var description: String {
        switch self {
        case .badResponse(let why): return L("Could not check for EFI updates: %@", why)
        case .noRelease(let ch): return L("No EFI release found for channel %@.", ch.title)
        case .hashMismatch: return L("EFI archive SHA-256 mismatch. Nothing was changed.")
        case .invalidArchive(let why): return L("Downloaded EFI archive is invalid (%@). Nothing was changed.", why)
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

    // MARK: - Check GitHub Releases

    public static func check(channel: EFIChannel, efi: EFIPartition? = nil) async throws -> EFICheckResult {
        var req = URLRequest(url: URL(string: "https://api.github.com/repos/\(repo)/releases?per_page=20")!)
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

        var candidates: [EFIRelease] = []
        for item in list {
            if (item["draft"] as? Bool) == true || (item["prerelease"] as? Bool) == true { continue }
            guard let tag = item["tag_name"] as? String, channel.matchesTag(tag) else { continue }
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

            var expectedSHA: String?
            if let digest = zipAsset["digest"] as? String, digest.lowercased().hasPrefix("sha256:") {
                let hex = String(digest.dropFirst(7)).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if hex.count == 64 { expectedSHA = hex }
            }
            let htmlURL = (item["html_url"] as? String).flatMap(URL.init(string:))
                ?? G6ADRDriversStatus.efiRepoURL
            let size = (zipAsset["size"] as? NSNumber)?.int64Value ?? 0
            let version = normalizeVersion(tag)
            candidates.append(EFIRelease(
                tag: tag,
                version: version,
                channel: channel,
                notes: item["body"] as? String ?? "",
                zipURL: zipURL,
                zipName: zipName,
                zipSize: size,
                expectedSHA256: expectedSHA,
                htmlURL: htmlURL
            ))
        }

        guard let latest = candidates.max(by: { isNewer($1.version, than: $0.version) }) else {
            throw EFIUpdateError.noRelease(channel)
        }
        let installed = installedVersion(efi: efi, channel: channel)
        let higher = installed.map { isNewer(latest.version, than: $0) } ?? false
        return EFICheckResult(
            latest: latest,
            installedVersion: installed,
            updateAvailable: installed == nil || higher,
            isHigherVersion: higher
        )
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

        // 1. Preserve PlatformInfo -> Generic SMBIOS identity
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

        // 2. Preserve macOS boot language (prev-lang:kbd)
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

    // MARK: - Download, Backup, Merge & Atomic Install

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

    /// Downloads, verifies, merges SMBIOS, backs up the existing EFI, and atomically installs the new EFI.
    /// Returns the path of the created backup directory.
    @discardableResult
    public static func install(_ release: EFIRelease, onto initialEFI: EFIPartition, log: @escaping Log) throws -> URL {
        let fm = FileManager.default
        let work = workDir("efi-update")
        try? fm.removeItem(at: work)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }

        // 1. Download EFI archive
        let zipPath = work.appendingPathComponent(release.zipName)
        log(L("Downloading %@ (%@)…", release.tag, ByteCountFormatter.string(fromByteCount: release.zipSize, countStyle: .file)))
        try Shell.run("/usr/bin/curl", ["-fsSL", "--retry", "2", "--connect-timeout", "20", "-o", zipPath.path, release.zipURL.absoluteString])

        // 2. Verify SHA-256 against GitHub release asset digest when present
        if let want = release.expectedSHA256 {
            log(L("Verifying SHA-256 checksum…"))
            let got = try sha256(zipPath)
            guard got == want else { throw EFIUpdateError.hashMismatch }
            log(L("SHA-256 verified (%@…).", String(got.prefix(12))))
        }

        // 3. Extract and locate EFI root
        let extractDir = work.appendingPathComponent("extract", isDirectory: true)
        try fm.createDirectory(at: extractDir, withIntermediateDirectories: true)
        log(L("Extracting EFI archive…"))
        try Shell.run("/usr/bin/ditto", ["-x", "-k", zipPath.path, extractDir.path])
        guard let extractedEFI = locateEFIRoot(in: extractDir) else {
            throw EFIUpdateError.invalidArchive("EFI/OC/OpenCore.efi or EFI/BOOT/BOOTx64.efi not found")
        }

        // 4. Mount EFI automatically if needed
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

        // 5. Stage new EFI & preserve existing SMBIOS + boot language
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

        // Write version marker into staged EFI/OC
        if let markerData = versionMarkerData(version: release.version, channel: release.channel) {
            try markerData.write(to: stageEFI.appendingPathComponent("OC/\(versionFileName)"))
        }

        // 6. Full backup of existing EFI/BOOT and EFI/OC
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

        // 7. Atomic swap of EFI/BOOT and EFI/OC (only uses admin elevation if volume isn't user-writable)
        let efiParent = fm.fileExists(atPath: liveEFI.path) ? liveEFI.path : mount
        log(L("Installing OpenCore EFI %@ onto %@…", release.tag, efi.device))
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

        recordInstalledVersion(release.version, channel: release.channel, efi: efi)
        log(L("EFI updated to %@. Restart your Mac to boot the new OpenCore EFI.", release.tag))
        return backup
    }
}
