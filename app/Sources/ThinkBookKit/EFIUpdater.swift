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
    public let isDeprecated: Bool
    public let notes: String
    public let publishedAt: String?
    public let publishedDate: Date?
    public let zipURL: URL
    public let zipName: String
    public let zipSize: Int64
    public let expectedSHA256: String?
    public let expectedEFITreeSHA256: String?
    public let sha256AssetURL: URL?
    public let htmlURL: URL

    public var hasChecksumSource: Bool {
        expectedSHA256 != nil || expectedEFITreeSHA256 != nil || sha256AssetURL != nil
    }

    public var primaryChecksum: String? {
        expectedSHA256 ?? expectedEFITreeSHA256
    }

    public var formattedPublishedDateTime: String? {
        guard let d = publishedDate else { return publishedAt }
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f.string(from: d)
    }
}

public struct InstalledEFIInfo: Equatable, Sendable {
    public let version: String
    public let channel: EFIChannel
    public let fromEFI: Bool

    public init(version: String, channel: EFIChannel, fromEFI: Bool) {
        self.version = version
        self.channel = channel
        self.fromEFI = fromEFI
    }
}

public struct EFICheckResult: Equatable, Sendable {
    public let latest: EFIRelease
    public let releases: [EFIRelease]
    public let allChannelReleases: [EFIRelease]
    public let installedVersion: String?
    public let installedInfo: InstalledEFIInfo?
    public let updateAvailable: Bool
    public let isHigherVersion: Bool

    public var isDifferentChannelInstalled: Bool {
        guard let info = installedInfo else { return false }
        return info.channel != latest.channel
    }

    public init(latest: EFIRelease, releases: [EFIRelease], allChannelReleases: [EFIRelease],
                installedVersion: String?, installedInfo: InstalledEFIInfo? = nil,
                updateAvailable: Bool, isHigherVersion: Bool) {
        self.latest = latest
        self.releases = releases
        self.allChannelReleases = allChannelReleases
        self.installedVersion = installedVersion
        self.installedInfo = installedInfo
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
    public let actualEFITreeSHA256: String?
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
        if let r = stem.range(
            of: #"v\d+\.\d+(?:\.\d+)?(?:-igpu)?(?:-(?:alpha|beta|rc)(?:\.\d+)?)?(?:-igpu)?"#,
            options: [.regularExpression, .caseInsensitive]
        ) {
            return String(stem[r])
        }
        return stem
    }
}

public struct VerboseBootStatus: Equatable, Sendable {
    public enum Source: Equatable, Sendable {
        case configPlist
        case nvram
    }
    public let enabled: Bool
    public let source: Source
    public let bootArgs: String

    public init(enabled: Bool, source: Source, bootArgs: String) {
        self.enabled = enabled
        self.source = source
        self.bootArgs = bootArgs
    }
}

public enum EFIUpdateError: Error, Equatable, CustomStringConvertible {
    case badResponse(String)
    case noRelease(EFIChannel)
    case missingChecksum
    case hashMismatch
    case invalidArchive(String)
    case missingEFI
    case mountFailed(String)
    case cancelled
    case downloadTimedOut
    case downloadFailed(String)

    public var isDownloadError: Bool {
        switch self {
        case .downloadTimedOut, .downloadFailed: return true
        default: return false
        }
    }

    public var description: String {
        switch self {
        case .badResponse(let why): return L("Could not check for EFI updates: %@", why)
        case .noRelease(let ch): return L("No EFI release found for channel %@.", ch.title)
        case .missingChecksum: return L("Cannot install without a verified SHA-256 checksum. Nothing was changed.")
        case .hashMismatch: return L("EFI archive SHA-256 mismatch. Nothing was changed.")
        case .invalidArchive(let why): return L("EFI archive failed validation (%@). Nothing was changed.", why)
        case .missingEFI: return L("No EFI partition selected.")
        case .mountFailed(let why): return L("Could not mount EFI partition (%@).", why)
        case .cancelled: return L("Download cancelled. Nothing was changed.")
        case .downloadTimedOut:
            return L("Download timed out or stalled. Check your network/proxy and try again, or switch to Local Archive to install a manually downloaded EFI .zip.")
        case .downloadFailed(let why):
            return L("Download failed (%@). Check your network/proxy and try again, or switch to Local Archive.", why)
        }
    }
}

public enum EFIUpdater {
    public static let repo = "Yangcheng811/ThinkBook-16p-2025-G6-ADR-Hackintosh"
    public static let versionsMarkdownURL = URL(string: "https://raw.githubusercontent.com/\(repo)/main/VERSIONS.md")!
    public static let versionsAPIRawURL = URL(string: "https://api.github.com/repos/\(repo)/contents/VERSIONS.md")!
    public static let versionsPageURL = URL(string: "https://github.com/\(repo)/blob/main/VERSIONS.md")!
    public static let versionFileName = ".thinkbook-efi-version"
    public static let autoCheckDefaultsKey = "autoCheckEFIUpdates"
    public static let includeBetaDefaultsKey = "includeBetaEFIUpdates"

    public static var backupsRoot: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ThinkBookToolbox Backups", isDirectory: true)
    }

    private static let activeVersionKey = "efiInstalledVersion.active"
    private static let activeChannelKey = "efiInstalledChannel.active"

    private static func legacyDefaultsKey(_ channel: EFIChannel) -> String {
        "efiInstalledVersion.\(channel.rawValue)"
    }

    public static var autoCheckEnabled: Bool {
        get { UserDefaults.standard.object(forKey: autoCheckDefaultsKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: autoCheckDefaultsKey) }
    }

    public static var includeBetaUpdates: Bool {
        get { UserDefaults.standard.bool(forKey: includeBetaDefaultsKey) }
        set { UserDefaults.standard.set(newValue, forKey: includeBetaDefaultsKey) }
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

    /// Strips leading "v" and the "-igpu" channel token while preserving any prerelease suffix
    /// (e.g. "v1.0.4-igpu-beta.2" -> "1.0.4-beta.2", "v1.0.4-igpu" -> "1.0.4").
    public static func comparableVersion(_ s: String) -> String {
        let norm = normalizeVersion(s)
        let parts = norm.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
        guard !parts.isEmpty else { return norm }
        let filtered = [parts[0]] + parts.dropFirst().filter { $0.lowercased() != "igpu" }
        return filtered.joined(separator: "-")
    }

    /// Compares EFI versions within a channel (ignoring leading "v" and "-igpu" channel token).
    public static func isNewer(_ a: String, than b: String) -> Bool {
        Updater.isNewer(comparableVersion(a), than: comparableVersion(b))
    }

    /// Selects the latest release in a channel respecting `includeBetas` while always excluding deprecated releases.
    public static func selectLatest(from channelReleases: [EFIRelease], includeBetas: Bool) -> EFIRelease? {
        let sorted = channelReleases.sorted { isNewer($0.version, than: $1.version) }
        if includeBetas {
            return sorted.first { !$0.isDeprecated } ?? sorted.first
        }
        return sorted.first { !$0.isPrerelease && !$0.isDeprecated }
            ?? sorted.first { !$0.isDeprecated }
            ?? sorted.first
    }

    /// Detects which channel a mounted EFI's config.plist belongs to (checks RembrandtGfx.kext).
    private static func detectChannelFromMountedEFI(_ mount: String) -> EFIChannel? {
        let cfgURL = URL(fileURLWithPath: mount).appendingPathComponent("EFI/OC/config.plist")
        guard let data = try? Data(contentsOf: cfgURL),
              let cfg = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let add = (cfg["Kernel"] as? [String: Any])?["Add"] as? [[String: Any]] else { return nil }
        let hasRembrandt = add.contains { entry in
            (entry["Enabled"] as? Bool) == true
                && ((entry["BundlePath"] as? String)?.localizedCaseInsensitiveContains("RembrandtGfx.kext") == true)
        }
        return hasRembrandt ? .hybrid : .discrete
    }

    /// Reads the single active EFI version & channel currently installed on `efi` (from EFI marker first, then UserDefaults).
    /// An EFI partition can hold only one channel at a time, so switching branches never shows stale data from the other branch.
    public static func installedInfo(efi: EFIPartition?) -> InstalledEFIInfo? {
        if let mount = efi?.mountPoint {
            let marker = URL(fileURLWithPath: mount).appendingPathComponent("EFI/OC/\(versionFileName)")
            if let data = try? Data(contentsOf: marker) {
                if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let ver = json["version"] as? String {
                    let norm = normalizeVersion(ver)
                    let ch = (json["channel"] as? String).flatMap(EFIChannel.init(rawValue:))
                        ?? (norm.lowercased().contains("igpu") ? .hybrid : detectChannelFromMountedEFI(mount) ?? .discrete)
                    return InstalledEFIInfo(version: norm, channel: ch, fromEFI: true)
                } else if let text = String(data: data, encoding: .utf8) {
                    let norm = normalizeVersion(text)
                    if !norm.isEmpty {
                        let ch: EFIChannel = norm.lowercased().contains("igpu") ? .hybrid : (detectChannelFromMountedEFI(mount) ?? .discrete)
                        return InstalledEFIInfo(version: norm, channel: ch, fromEFI: true)
                    }
                }
            }
        }
        if let savedVer = UserDefaults.standard.string(forKey: activeVersionKey), !savedVer.isEmpty,
           let savedChRaw = UserDefaults.standard.string(forKey: activeChannelKey),
           let savedCh = EFIChannel(rawValue: savedChRaw) {
            return InstalledEFIInfo(version: normalizeVersion(savedVer), channel: savedCh, fromEFI: false)
        }
        // One-time migration from legacy per-channel keys (prefer hybrid if both existed, or whichever is set)
        for ch in [EFIChannel.hybrid, EFIChannel.discrete] {
            if let legacy = UserDefaults.standard.string(forKey: legacyDefaultsKey(ch)), !legacy.isEmpty {
                return InstalledEFIInfo(version: normalizeVersion(legacy), channel: ch, fromEFI: false)
            }
        }
        return nil
    }

    /// Returns the installed EFI version ONLY if the currently installed EFI belongs to `channel`; otherwise `nil`.
    public static func installedVersion(efi: EFIPartition?, channel: EFIChannel) -> String? {
        guard let info = installedInfo(efi: efi), info.channel == channel else { return nil }
        return info.version
    }

    /// Records the single active installed EFI version & channel in UserDefaults and (if mounted & writable) on the EFI volume.
    public static func recordInstalledVersion(_ version: String, channel: EFIChannel, efi: EFIPartition? = nil) {
        let norm = normalizeVersion(version)
        UserDefaults.standard.set(norm, forKey: activeVersionKey)
        UserDefaults.standard.set(channel.rawValue, forKey: activeChannelKey)
        // Clear legacy per-channel keys so stale records from the other branch never leak back
        for ch in EFIChannel.allCases {
            UserDefaults.standard.removeObject(forKey: legacyDefaultsKey(ch))
        }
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

    // MARK: - Check GitHub Releases + VERSIONS.md Archive

    public static func check(
        channel: EFIChannel,
        efi: EFIPartition? = nil,
        includeBetas: Bool = EFIUpdater.includeBetaUpdates
    ) async throws -> EFICheckResult {
        async let releasesTask = fetchGitHubReleases()
        async let versionsTask = fetchVersionsMarkdown()

        var releaseByTag: [String: EFIRelease] = [:]
        var releaseError: Error?
        do {
            for r in try await releasesTask { releaseByTag[r.tag] = r }
        } catch {
            releaseError = error
        }

        let markdownReleases = (try? await versionsTask) ?? []
        if releaseByTag.isEmpty && markdownReleases.isEmpty, let err = releaseError {
            throw err
        }

        // Merge GitHub Releases (latest binary assets + ZIP SHA-256) with VERSIONS.md (all historical versions + EFI tree SHA-256 + bilingual notes)
        var mergedByTag = releaseByTag
        for md in markdownReleases {
            if let gh = mergedByTag[md.tag] {
                mergedByTag[md.tag] = EFIRelease(
                    tag: gh.tag,
                    version: gh.version,
                    channel: gh.channel,
                    isPrerelease: gh.isPrerelease || md.isPrerelease,
                    isDeprecated: md.isDeprecated,
                    notes: !gh.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? gh.notes : md.notes,
                    publishedAt: gh.publishedAt ?? md.publishedAt,
                    publishedDate: gh.publishedDate ?? md.publishedDate,
                    zipURL: gh.zipURL,
                    zipName: gh.zipName,
                    zipSize: gh.zipSize,
                    expectedSHA256: gh.expectedSHA256,
                    expectedEFITreeSHA256: md.expectedEFITreeSHA256,
                    sha256AssetURL: gh.sha256AssetURL,
                    htmlURL: gh.htmlURL
                )
            } else {
                mergedByTag[md.tag] = md
            }
        }

        let allReleases = Array(mergedByTag.values).sorted {
            if let d0 = $0.publishedDate, let d1 = $1.publishedDate, d0 != d1 { return d0 > d1 }
            return isNewer($0.version, than: $1.version)
        }

        let channelReleases = allReleases
            .filter { $0.channel == channel }
            .sorted { isNewer($0.version, than: $1.version) }

        guard let latest = selectLatest(from: channelReleases, includeBetas: includeBetas) else {
            throw EFIUpdateError.noRelease(channel)
        }
        let info = installedInfo(efi: efi)
        let installed = (info?.channel == channel) ? info?.version : nil
        let higher = installed.map { isNewer(latest.version, than: $0) } ?? false
        return EFICheckResult(
            latest: latest,
            releases: channelReleases,
            allChannelReleases: allReleases,
            installedVersion: installed,
            installedInfo: info,
            updateAvailable: installed == nil || higher,
            isHigherVersion: higher
        )
    }

    private static func fetchGitHubReleases() async throws -> [EFIRelease] {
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
        var out: [EFIRelease] = []
        for item in list {
            if (item["draft"] as? Bool) == true { continue }
            guard let tag = item["tag_name"] as? String else { continue }
            let version = normalizeVersion(tag)
            let isPre = (item["prerelease"] as? Bool) == true || Updater.isPrereleaseVersion(comparableVersion(version))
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
            out.append(EFIRelease(
                tag: tag,
                version: version,
                channel: releaseChannel,
                isPrerelease: isPre,
                isDeprecated: false,
                notes: item["body"] as? String ?? "",
                publishedAt: publishedAt,
                publishedDate: pubDate,
                zipURL: zipURL,
                zipName: zipName,
                zipSize: size,
                expectedSHA256: expectedSHA,
                expectedEFITreeSHA256: nil,
                sha256AssetURL: shaAssetURL,
                htmlURL: htmlURL
            ))
        }
        return out
    }

    public static func fetchVersionsMarkdown(
        primaryURL: URL = versionsMarkdownURL,
        fallbackURL: URL = versionsAPIRawURL
    ) async throws -> [EFIRelease] {
        // 1. Primary: raw.githubusercontent.com
        if let releases = await fetchVersionsFromURL(primaryURL, accept: nil, timeout: 15), !releases.isEmpty {
            return releases
        }
        // 2. Fallback: api.github.com/repos/.../contents/VERSIONS.md with raw Accept header
        if let releases = await fetchVersionsFromURL(fallbackURL, accept: "application/vnd.github.raw+json", timeout: 20), !releases.isEmpty {
            return releases
        }
        return []
    }

    private static func fetchVersionsFromURL(_ url: URL, accept: String?, timeout: TimeInterval) async -> [EFIRelease]? {
        var req = URLRequest(url: url)
        req.setValue("ThinkBookToolbox/\(Updater.currentVersion)", forHTTPHeaderField: "User-Agent")
        if let accept { req.setValue(accept, forHTTPHeaderField: "Accept") }
        req.timeoutInterval = timeout
        req.cachePolicy = .reloadIgnoringLocalCacheData
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse, http.statusCode == 200 else { return nil }
        let markdown = String(decoding: data, as: UTF8.self)
        return parseVersionsMarkdown(markdown)
    }

    /// Parses structured `<!-- tb-efi: ... -->` entries and their Markdown changelogs from VERSIONS.md.
    public static func parseVersionsMarkdown(_ markdown: String) -> [EFIRelease] {
        let lines = markdown.components(separatedBy: .newlines)
        let iso = ISO8601DateFormatter()
        var results: [EFIRelease] = []

        var i = 0
        while i < lines.count {
            let line = lines[i].trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("<!-- tb-efi:"), line.hasSuffix("-->") {
                let inner = line
                    .dropFirst("<!-- tb-efi:".count)
                    .dropLast("-->".count)
                    .trimmingCharacters(in: .whitespaces)
                var kv: [String: String] = [:]
                for token in inner.split(separator: " ") {
                    let parts = token.split(separator: "=", maxSplits: 1)
                    if parts.count == 2 { kv[String(parts[0])] = String(parts[1]) }
                }

                // Collect changelog lines until the next section heading or horizontal rule
                var bodyLines: [String] = []
                var j = i + 1
                while j < lines.count {
                    let next = lines[j]
                    let trimmed = next.trimmingCharacters(in: .whitespaces)
                    if trimmed.hasPrefix("## ") || trimmed.hasPrefix("### ") || trimmed == "---" || trimmed.hasPrefix("<!-- tb-efi:") {
                        break
                    }
                    // Skip redundant metadata bullet lines already displayed in the window header
                    if trimmed.hasPrefix("- **更新时间") || trimmed.hasPrefix("- **下载") || trimmed.hasPrefix("- **EFI Tree SHA-256") {
                        j += 1
                        continue
                    }
                    bodyLines.append(next)
                    j += 1
                }
                i = j

                guard let tag = kv["tag"],
                      let zipStr = kv["zip"],
                      let zipURL = URL(string: zipStr) else { continue }
                let channel: EFIChannel = (kv["channel"] == "hybrid" || tag.lowercased().contains("igpu")) ? .hybrid : .discrete
                let version = normalizeVersion(tag)
                let isPre = kv["prerelease"] == "true" || Updater.isPrereleaseVersion(comparableVersion(version))
                let isDep = kv["deprecated"] == "true"
                let pubRaw = kv["published"]
                let pubDate = pubRaw.flatMap { iso.date(from: $0) }
                let publishedAt = pubRaw.map { String($0.prefix(10)) }
                let efiTreeSHA = kv["efi_sha256"].flatMap(parseSHA256)
                let zipSHA = kv["zip_sha256"].flatMap(parseSHA256)
                let notes = bodyLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                let htmlURL = URL(string: "https://github.com/\(repo)/tree/\(tag)") ?? versionsPageURL

                results.append(EFIRelease(
                    tag: tag,
                    version: version,
                    channel: channel,
                    isPrerelease: isPre,
                    isDeprecated: isDep,
                    notes: notes,
                    publishedAt: publishedAt,
                    publishedDate: pubDate,
                    zipURL: zipURL,
                    zipName: zipURL.lastPathComponent,
                    zipSize: 0,
                    expectedSHA256: zipSHA,
                    expectedEFITreeSHA256: efiTreeSHA,
                    sha256AssetURL: nil,
                    htmlURL: htmlURL
                ))
            } else {
                i += 1
            }
        }
        return results
    }

    // MARK: - Deterministic EFI Tree SHA-256

    /// Computes a deterministic SHA-256 over all regular files inside `efiRoot` sorted by UTF-8 relative path.
    /// Matches the `EFI Tree SHA-256` values published in VERSIONS.md regardless of ZIP compression headers.
    public static func efiTreeSHA256(at efiRoot: URL) throws -> String {
        let fm = FileManager.default
        let rootPath = efiRoot.standardizedFileURL.path
        let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
        guard let enumerator = fm.enumerator(
            at: efiRoot.standardizedFileURL,
            includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey]
        ) else {
            throw EFIUpdateError.invalidArchive("cannot enumerate EFI directory")
        }

        var entries: [(rel: String, url: URL)] = []
        for case let fileURL as URL in enumerator {
            let values = try fileURL.resourceValues(forKeys: [.isRegularFileKey])
            guard values.isRegularFile == true else { continue }
            let name = fileURL.lastPathComponent
            if name == ".DS_Store" || name.hasPrefix("._") || name == versionFileName { continue }
            let full = fileURL.standardizedFileURL.path
            guard full.hasPrefix(prefix) else { continue }
            let rel = String(full.dropFirst(prefix.count))
            entries.append((rel, fileURL))
        }

        entries.sort { $0.rel.utf8.lexicographicallyPrecedes($1.rel.utf8) }

        var outer = SHA256()
        for entry in entries {
            let fileHash = try sha256(entry.url)
            let line = "\(entry.rel)\n\(fileHash)\n"
            outer.update(data: Data(line.utf8))
        }
        return outer.finalize().map { String(format: "%02x", $0) }.joined()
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

        // 1. Structural & OpenCore config validation + deterministic EFI tree SHA-256
        let work = fm.temporaryDirectory.appendingPathComponent("ThinkBookToolbox-verify-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }

        var structureValid = false
        var structureError: String?
        var detectedChannel: EFIChannel?
        var kextCount = 0
        var actualTreeSHA: String?

        do {
            try Shell.run("/usr/bin/ditto", ["-x", "-k", url.path, work.path])
            guard let efiRoot = locateEFIRoot(in: work) else {
                throw EFIUpdateError.invalidArchive("EFI/OC/OpenCore.efi or EFI/BOOT/BOOTx64.efi not found")
            }
            let info = try validateEFIStructure(at: efiRoot)
            actualTreeSHA = try efiTreeSHA256(at: efiRoot)
            structureValid = true
            detectedChannel = info.channel
            kextCount = info.kextCount
        } catch {
            structureValid = false
            structureError = "\(error)"
        }

        // 2. Checksum verification priority: manual SHA-256 > explicit/adjacent .sha256 sidecar > official releases (ZIP or EFI tree SHA-256)
        func matchesDigest(_ expected: String) -> Bool {
            expected == actual || (actualTreeSHA != nil && expected == actualTreeSHA)
        }

        var status: LocalEFIVerification.ChecksumStatus = .unverified
        if let manualRaw = manualSHA256, !manualRaw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if let expected = parseSHA256(manualRaw) {
                status = matchesDigest(expected) ? .matchedManual : .mismatch(expected: expected)
            } else {
                status = .mismatch(expected: manualRaw.trimmingCharacters(in: .whitespacesAndNewlines))
            }
        } else if let sidecar = sidecarURL ?? findAdjacentSidecar(for: url),
                  let text = try? String(contentsOf: sidecar, encoding: .utf8),
                  let expected = parseSHA256(text) {
            status = matchesDigest(expected)
                ? .matchedSidecar(fileName: sidecar.lastPathComponent)
                : .mismatch(expected: expected)
        } else if let match = knownReleases.first(where: { r in
            (r.expectedSHA256 != nil && r.expectedSHA256 == actual)
                || (r.expectedEFITreeSHA256 != nil && actualTreeSHA != nil && r.expectedEFITreeSHA256 == actualTreeSHA)
        }) {
            status = .matchedOfficial(tag: match.tag, channel: match.channel)
            detectedChannel = match.channel
        }

        return LocalEFIVerification(
            fileURL: url,
            fileName: url.lastPathComponent,
            fileSize: size,
            actualSHA256: actual,
            actualEFITreeSHA256: actualTreeSHA,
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
           let oldVars = oldAdd[appleGuid] as? [String: Any] {
            var newNV = newCfg["NVRAM"] as? [String: Any] ?? [:]
            var newAdd = newNV["Add"] as? [String: Any] ?? [:]
            var newVars = newAdd[appleGuid] as? [String: Any] ?? [:]

            if let prevLang = oldVars["prev-lang:kbd"] {
                newVars["prev-lang:kbd"] = prevLang
                log(L("Preserved NVRAM boot language (prev-lang:kbd)."))
            }
            if let oldArgs = oldVars["boot-args"] as? String, hasVerboseFlag(oldArgs),
               let newArgs = newVars["boot-args"] as? String, !hasVerboseFlag(newArgs) {
                newVars["boot-args"] = "-v " + newArgs
                var newDel = newNV["Delete"] as? [String: Any] ?? [:]
                var delKeys = newDel[appleGuid] as? [String] ?? []
                if !delKeys.contains("boot-args") {
                    delKeys.append("boot-args")
                }
                newDel[appleGuid] = delKeys
                newNV["Delete"] = newDel
                log(L("Preserved verbose boot (-v) flag."))
            }

            newAdd[appleGuid] = newVars
            newNV["Add"] = newAdd
            newCfg["NVRAM"] = newNV
        }

        // Preserve user's custom OpenCore boot theme (PickerVariant / PickerAttributes / DefaultBackgroundColor)
        if let oldBoot = (oldCfg["Misc"] as? [String: Any])?["Boot"] as? [String: Any],
           let oldVariant = oldBoot["PickerVariant"] as? String,
           oldVariant.lowercased().hasPrefix("custom\\") || oldVariant.lowercased().hasPrefix("custom/") {
            var newMisc = newCfg["Misc"] as? [String: Any] ?? [:]
            var newBoot = newMisc["Boot"] as? [String: Any] ?? [:]
            newBoot["PickerMode"] = (oldBoot["PickerMode"] as? String) ?? "External"
            newBoot["PickerVariant"] = oldVariant
            if let oldAttrs = (oldBoot["PickerAttributes"] as? NSNumber)?.intValue {
                newBoot["PickerAttributes"] = oldAttrs
            }
            newMisc["Boot"] = newBoot
            newCfg["Misc"] = newMisc

            let ocGuid = OpenCoreTheme.openCoreNVRAMGuid
            if let oldBg = (((oldCfg["NVRAM"] as? [String: Any])?["Add"] as? [String: Any])?[ocGuid] as? [String: Any])?["DefaultBackgroundColor"] {
                var newNV = newCfg["NVRAM"] as? [String: Any] ?? [:]
                var newAdd = newNV["Add"] as? [String: Any] ?? [:]
                var uiVars = newAdd[ocGuid] as? [String: Any] ?? [:]
                uiVars["DefaultBackgroundColor"] = oldBg
                newAdd[ocGuid] = uiVars
                newNV["Add"] = newAdd

                var newDel = newNV["Delete"] as? [String: Any] ?? [:]
                var delKeys = newDel[ocGuid] as? [String] ?? []
                if !delKeys.contains("DefaultBackgroundColor") {
                    delKeys.append("DefaultBackgroundColor")
                }
                newDel[ocGuid] = delKeys
                newNV["Delete"] = newDel
                newCfg["NVRAM"] = newNV
            }
            log(L("Preserved OpenCore boot theme (%@).", oldVariant))
        }

        return try PropertyListSerialization.data(fromPropertyList: newCfg, format: .xml, options: 0)
    }

    // MARK: - Verbose Boot (-v) Toggle

    private static let appleNVRAMGuid = "7C436110-AB2A-4BBB-A880-FE41995C9F82"

    /// Exact token check so flags like `-vi2c-force-polling` are never mistaken for `-v`.
    public static func hasVerboseFlag(_ bootArgs: String) -> Bool {
        bootArgs.split(whereSeparator: \.isWhitespace).contains("-v")
    }

    /// Reads live boot-args from IODeviceTree NVRAM (`boot-args`, compatible with CFString/CFData)
    /// and falls back to `sysctl kern.bootargs`.
    public static func liveBootArgs() -> String {
        Registry.nvramString("boot-args", fallbackGuid: appleNVRAMGuid)
            ?? Registry.sysctlString("kern.bootargs")
            ?? ""
    }

    /// Reads `-v` status from mounted EFI's `config.plist` if available, falling back to live NVRAM / `kern.bootargs`.
    public static func readVerboseBoot(efi: EFIPartition?) -> VerboseBootStatus {
        if let cfgURL = efi?.configURL,
           let data = try? Data(contentsOf: cfgURL),
           let cfg = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
           let nv = cfg["NVRAM"] as? [String: Any],
           let add = nv["Add"] as? [String: Any],
           let vars = add[appleNVRAMGuid] as? [String: Any],
           let args = vars["boot-args"] as? String {
            return VerboseBootStatus(enabled: hasVerboseFlag(args), source: .configPlist, bootArgs: args)
        }
        let liveArgs = liveBootArgs()
        return VerboseBootStatus(enabled: hasVerboseFlag(liveArgs), source: .nvram, bootArgs: liveArgs)
    }

    /// Pure transformation for toggling `-v` in `config.plist` while ensuring `"boot-args"` is listed
    /// under `NVRAM -> Delete -> 7C436110-AB2A-4BBB-A880-FE41995C9F82` so physical NVRAM is overwritten on boot.
    public static func applyVerboseBoot(
        _ enabled: Bool,
        to configData: Data
    ) throws -> (data: Data, changed: Bool, bootArgs: String) {
        guard var cfg = try PropertyListSerialization.propertyList(from: configData, format: nil) as? [String: Any] else {
            throw ShellError(L("config.plist is not a dictionary"))
        }

        var nv = cfg["NVRAM"] as? [String: Any] ?? [:]
        var add = nv["Add"] as? [String: Any] ?? [:]
        var vars = add[appleNVRAMGuid] as? [String: Any] ?? [:]
        let oldArgs = (vars["boot-args"] as? String) ?? ""
        var tokens = oldArgs.split(whereSeparator: \.isWhitespace).map(String.init).filter { $0 != "-v" }
        if enabled { tokens.insert("-v", at: 0) }
        let newArgs = tokens.joined(separator: " ")

        var del = nv["Delete"] as? [String: Any] ?? [:]
        var delKeys = del[appleNVRAMGuid] as? [String] ?? []
        let hasDelete = delKeys.contains("boot-args")

        if hasVerboseFlag(oldArgs) == enabled && hasDelete {
            return (data: configData, changed: false, bootArgs: oldArgs)
        }

        vars["boot-args"] = newArgs
        add[appleNVRAMGuid] = vars
        nv["Add"] = add

        if !hasDelete {
            delKeys.append("boot-args")
        }
        del[appleNVRAMGuid] = delKeys
        nv["Delete"] = del
        cfg["NVRAM"] = nv

        let newData = try PropertyListSerialization.data(fromPropertyList: cfg, format: .xml, options: 0)
        return (data: newData, changed: true, bootArgs: newArgs)
    }

    private static let configSwapScript = #"""
    set -euo pipefail
    CFG="$1"
    NEW_CFG="$2"
    WANT_HASH="$3"

    GOT_HASH=$(/usr/bin/shasum -a 256 "$CFG" | /usr/bin/cut -d' ' -f1)
    if [ "$GOT_HASH" != "$WANT_HASH" ]; then
      echo "config.plist changed since it was read; aborting." >&2
      exit 1
    fi
    /usr/bin/plutil -lint "$NEW_CFG" >/dev/null
    cp "$NEW_CFG" "$CFG.tbt-new"
    /usr/bin/plutil -lint "$CFG.tbt-new" >/dev/null
    mv "$CFG.tbt-new" "$CFG"
    """#

    /// Safely adds or removes the exact `-v` boot argument in `EFI/OC/config.plist` (auto-mounting EFI if needed,
    /// backing up `config.plist` first, and validating with `plutil -lint`). Takes effect on next reboot.
    @discardableResult
    public static func setVerboseBoot(_ enabled: Bool, on initialEFI: EFIPartition, log: @escaping Log) throws -> VerboseBootStatus {
        let fm = FileManager.default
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
        guard let cfgURL = efi.configURL, fm.fileExists(atPath: cfgURL.path) else {
            throw EFIUpdateError.invalidArchive("EFI/OC/config.plist not found")
        }

        let oldData = try Data(contentsOf: cfgURL)
        let originalHash = SHA256.hash(data: oldData).map { String(format: "%02x", $0) }.joined()
        let transformed = try applyVerboseBoot(enabled, to: oldData)

        if !transformed.changed {
            log(enabled ? L("Verbose boot (-v) is already enabled in config.plist.")
                        : L("Verbose boot (-v) is already disabled in config.plist."))
            return VerboseBootStatus(enabled: enabled, source: .configPlist, bootArgs: transformed.bootArgs)
        }

        let newArgs = transformed.bootArgs
        let newData = transformed.data
        let work = fm.temporaryDirectory.appendingPathComponent("ThinkBookToolbox-verbose-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }
        let stagedCfg = work.appendingPathComponent("config.plist")
        try newData.write(to: stagedCfg, options: .atomic)
        try Shell.run("/usr/bin/plutil", ["-lint", stagedCfg.path])

        // Backup existing config.plist before editing
        let volLabel = efi.volumeName.isEmpty ? efi.device : efi.volumeName
        let backup = backupsRoot.appendingPathComponent("\(timestamp())-bootargs-\(volLabel)", isDirectory: true)
        try fm.createDirectory(at: backup, withIntermediateDirectories: true)
        try oldData.write(to: backup.appendingPathComponent("config.plist"))
        log(L("Backed up config.plist to %@", backup.path))

        if fm.isWritableFile(atPath: cfgURL.deletingLastPathComponent().path) {
            try Shell.run("/bin/sh", ["-c", configSwapScript, "--", cfgURL.path, stagedCfg.path, originalHash])
        } else {
            try Shell.runAsAdmin(
                script: configSwapScript,
                arguments: [cfgURL.path, stagedCfg.path, originalHash],
                prompt: "ThinkBook 16p G6 Toolbox needs administrator access to update boot-args in EFI/OC/config.plist.",
                onLine: log
            )
        }

        log(enabled ? L("Enabled verbose boot (-v) in EFI/OC/config.plist. Restart to apply.")
                    : L("Disabled verbose boot (-v) in EFI/OC/config.plist. Restart to apply."))
        return VerboseBootStatus(enabled: enabled, source: .configPlist, bootArgs: newArgs)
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

    private static func mapDownloadError(_ error: Error) -> EFIUpdateError {
        if let e = error as? EFIUpdateError { return e }
        if let de = error as? DownloadError {
            switch de {
            case .cancelled: return .cancelled
            case .stalled, .timedOut: return .downloadTimedOut
            case .httpError(let code): return .downloadFailed("HTTP \(code)")
            case .networkError(let why): return .downloadFailed(why)
            }
        }
        return .downloadFailed(error.localizedDescription)
    }

    /// Downloads an online GitHub Release (latest or previous version), strictly verifies SHA-256,
    /// validates EFI structure, preserves SMBIOS, backs up existing EFI, and installs atomically.
    @discardableResult
    public static func install(
        _ release: EFIRelease,
        onto initialEFI: EFIPartition,
        cancelToken: DownloadCancelToken? = nil,
        policy: DownloadPolicy = .defaultArchive,
        progress: (@Sendable (DownloadProgress) -> Void)? = nil,
        onDownloadFinished: (@Sendable () -> Void)? = nil,
        log: @escaping Log
    ) throws -> URL {
        let fm = FileManager.default
        let work = workDir("efi-update")
        try? fm.removeItem(at: work)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }

        if cancelToken?.isCancelled == true { throw EFIUpdateError.cancelled }

        // Resolve mandatory expected SHA-256 (ZIP digest and/or deterministic EFI Tree SHA-256)
        var expectedZipSHA = release.expectedSHA256
        if expectedZipSHA == nil, let shaURL = release.sha256AssetURL {
            let shaFile = work.appendingPathComponent("release.sha256")
            do {
                try NetworkDownloader.downloadFileSync(
                    from: shaURL,
                    to: shaFile,
                    policy: .smallMetadata,
                    cancelToken: cancelToken
                )
            } catch {
                throw mapDownloadError(error)
            }
            if let text = try? String(contentsOf: shaFile, encoding: .utf8) {
                expectedZipSHA = parseSHA256(text)
            }
        }
        let expectedTreeSHA = release.expectedEFITreeSHA256
        guard expectedZipSHA != nil || expectedTreeSHA != nil else {
            throw EFIUpdateError.missingChecksum
        }

        if cancelToken?.isCancelled == true { throw EFIUpdateError.cancelled }

        let zipPath = work.appendingPathComponent(release.zipName)
        if release.zipSize > 0 {
            log(L("Downloading %@ (%@)…", release.tag, ByteCountFormatter.string(fromByteCount: release.zipSize, countStyle: .file)))
        } else {
            log(L("Downloading %@…", release.tag))
        }
        do {
            try NetworkDownloader.downloadFileSync(
                from: release.zipURL,
                to: zipPath,
                expectedSizeHint: release.zipSize > 0 ? release.zipSize : nil,
                policy: policy,
                cancelToken: cancelToken,
                onProgress: progress,
                onRetry: { attempt, total, reason in
                    log(L("Download interrupted (%@); retrying (%ld/%ld)…", reason, attempt, total))
                }
            )
        } catch {
            throw mapDownloadError(error)
        }

        if cancelToken?.isCancelled == true { throw EFIUpdateError.cancelled }
        onDownloadFinished?()

        return try verifyAndInstallZip(
            zipPath: zipPath,
            expectedZipSHA256: expectedZipSHA,
            expectedEFITreeSHA256: expectedTreeSHA,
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
            expectedZipSHA256: verification.actualSHA256,
            expectedEFITreeSHA256: verification.actualEFITreeSHA256,
            versionTag: verification.resolvedVersionTag,
            channel: verification.detectedChannel ?? channel,
            onto: initialEFI,
            work: work,
            log: log
        )
    }

    private static func verifyAndInstallZip(
        zipPath: URL,
        expectedZipSHA256: String?,
        expectedEFITreeSHA256: String?,
        versionTag: String,
        channel: EFIChannel,
        onto initialEFI: EFIPartition,
        work: URL,
        log: @escaping Log
    ) throws -> URL {
        let fm = FileManager.default
        let wantZip = expectedZipSHA256.flatMap(parseSHA256)
        let wantTree = expectedEFITreeSHA256.flatMap(parseSHA256)
        guard wantZip != nil || wantTree != nil else { throw EFIUpdateError.missingChecksum }

        // 1. Strict ZIP SHA-256 verification when provided
        if let wantZip {
            log(L("Verifying ZIP SHA-256 checksum…"))
            let gotZip = try sha256(zipPath)
            guard gotZip == wantZip else { throw EFIUpdateError.hashMismatch }
            log(L("ZIP SHA-256 verified (%@…).", String(gotZip.prefix(12))))
        }

        // 2. Extract and strictly validate EFI structure + deterministic EFI Tree SHA-256
        let extractDir = work.appendingPathComponent("extract", isDirectory: true)
        try fm.createDirectory(at: extractDir, withIntermediateDirectories: true)
        log(L("Extracting EFI archive…"))
        try Shell.run("/usr/bin/ditto", ["-x", "-k", zipPath.path, extractDir.path])
        guard let extractedEFI = locateEFIRoot(in: extractDir) else {
            throw EFIUpdateError.invalidArchive("EFI/OC/OpenCore.efi or EFI/BOOT/BOOTx64.efi not found")
        }
        let info = try validateEFIStructure(at: extractedEFI)
        if let wantTree {
            log(L("Verifying EFI Tree SHA-256…"))
            let gotTree = try efiTreeSHA256(at: extractedEFI)
            guard gotTree == wantTree else { throw EFIUpdateError.hashMismatch }
            log(L("EFI Tree SHA-256 verified (%@…).", String(gotTree.prefix(12))))
        }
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

        // 4. Stage new EFI & preserve existing SMBIOS, boot language, and custom boot themes
        let stageEFI = work.appendingPathComponent("stage/EFI", isDirectory: true)
        try fm.createDirectory(at: stageEFI.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Shell.run("/usr/bin/ditto", [extractedEFI.path, stageEFI.path])

        let liveCustomThemes = liveEFI.appendingPathComponent("OC/Resources/Image/Custom", isDirectory: true)
        if fm.fileExists(atPath: liveCustomThemes.path) {
            let stageCustomThemes = stageEFI.appendingPathComponent("OC/Resources/Image/Custom", isDirectory: true)
            try fm.createDirectory(at: stageCustomThemes.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Shell.run("/usr/bin/ditto", [liveCustomThemes.path, stageCustomThemes.path])
            let count = (try? fm.contentsOfDirectory(atPath: liveCustomThemes.path).filter { !$0.hasPrefix(".") }.count) ?? 0
            if count > 0 {
                log(L("Preserved custom OpenCore themes (%ld).", count))
            }
        }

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
                prompt: "ThinkBook 16p G6 Toolbox needs administrator access to update OpenCore EFI on \(efi.device).",
                onLine: log
            )
        }

        recordInstalledVersion(normVersion, channel: channel, efi: efi)
        log(L("EFI updated to %@. Restart your Mac to boot the new OpenCore EFI.", versionTag))
        return backup
    }
}
