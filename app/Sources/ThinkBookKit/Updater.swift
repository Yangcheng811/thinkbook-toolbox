import Foundation
import CryptoKit

// In-app updates from the GitHub releases of pandariayu/thinkbook-toolbox (public, so no token).
//
//   check():   GET /repos/…/releases/latest, compare its tag with this app's version.
//   install(): download ThinkBookToolbox-<v>.dmg and its .sha256, check the hash, mount the DMG,
//              check the app inside (bundle id, version, valid signature with our designated
//              requirement), copy it next to the running app, then quit and let a tiny shell
//              script swap the two and relaunch.
//
// The app is ad-hoc signed, so these checks protect against a broken or wrong download, not
// against someone who controls the GitHub repo: trust is GitHub + HTTPS, as with a manual download.

public struct AppRelease: Equatable, Sendable {
    public let version: String
    public let notes: String
    public let isPrerelease: Bool
    public let dmgSize: Int64
    let dmgURL: URL
    let sha256URL: URL

    public init(version: String, notes: String, isPrerelease: Bool = false, dmgSize: Int64 = 0, dmgURL: URL, sha256URL: URL) {
        self.version = version
        self.notes = notes
        self.isPrerelease = isPrerelease
        self.dmgSize = dmgSize
        self.dmgURL = dmgURL
        self.sha256URL = sha256URL
    }
}

public enum UpdateError: Error, Equatable, CustomStringConvertible {
    case badResponse(String)
    case noAsset
    case hashMismatch
    case badApp(String)
    case cannotWrite(String)
    case cancelled
    case downloadTimedOut
    case downloadFailed(String)

    public var description: String {
        switch self {
        case .badResponse(let why): return L("Could not check for updates: %@", why)
        case .noAsset: return L("The latest release has no DMG to install.")
        case .hashMismatch: return L("The download is damaged (SHA-256 mismatch). Nothing was installed.")
        case .badApp(let why): return L("The downloaded app failed a check (%@). Nothing was installed.", why)
        case .cannotWrite(let path): return L("Can't replace the app in %@. Move ThinkBook 16p G6 Toolbox to Applications, or update it from the DMG by hand.", path)
        case .cancelled: return L("Update download cancelled. Nothing was installed.")
        case .downloadTimedOut:
            return L("Update download timed out or stalled. Check your network/proxy and try again, or download the DMG manually from GitHub Releases.")
        case .downloadFailed(let why):
            return L("Update download failed (%@). Check your network/proxy and try again.", why)
        }
    }
}

public enum Updater {
    public static var repo: String {
        G6ADRDriversStatus.read().isG6ADR ? "Yangcheng811/thinkbook-toolbox" : "pandariayu/thinkbook-toolbox"
    }
    static let bundleID = "local.thinkbook.Toolbox"

    public static let autoCheckDefaultsKey = "autoCheckAppUpdates"
    public static let includeBetaDefaultsKey = "includeBetaAppUpdates"

    public static var autoCheckEnabled: Bool {
        get { UserDefaults.standard.object(forKey: autoCheckDefaultsKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: autoCheckDefaultsKey) }
    }

    public static var includeBetaUpdates: Bool {
        get { UserDefaults.standard.bool(forKey: includeBetaDefaultsKey) }
        set { UserDefaults.standard.set(newValue, forKey: includeBetaDefaultsKey) }
    }

    public static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    /// Returns true if a normalized version string carries a prerelease suffix (e.g. "3.1.3-beta.1").
    public static func isPrereleaseVersion(_ version: String) -> Bool {
        let t = version.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
        return t.contains("-")
    }

    /// "1.10.0" > "1.9.2"; a leading "v" is ignored. Pre-releases ("1.10.0-beta.2") sort before
    /// the release they lead to ("1.10.0"), so a beta build still updates to the official version.
    public static func isNewer(_ a: String, than b: String) -> Bool {
        func split(_ s: String) -> (core: [Int], pre: String?) {
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
            let halves = t.split(separator: "-", maxSplits: 1).map(String.init)
            let core = (halves.first ?? "").split(separator: ".").map { Int($0) ?? 0 }
            return (core, halves.count > 1 ? halves[1] : nil)
        }
        let (x, xp) = split(a), (y, yp) = split(b)
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
            if p != q { return p > q }
        }
        switch (xp, yp) {
        case (nil, nil): return false
        case (nil, _?): return true            // 1.10.0 > 1.10.0-beta.1
        case (_?, nil): return false           // 1.10.0-beta.1 < 1.10.0
        case let (p?, q?):                     // beta.2 > beta.1, beta.10 > beta.9
            return p.compare(q, options: [.numeric, .caseInsensitive]) == .orderedDescending
        }
    }

    /// Parses GitHub release dictionaries and selects the highest-version valid AppRelease newer
    /// than `currentVersion` that has both `.dmg` and `.dmg.sha256` assets.
    public static func selectBestRelease(
        from items: [[String: Any]],
        currentVersion: String = Updater.currentVersion,
        includeBetas: Bool
    ) -> AppRelease? {
        var best: AppRelease?
        for item in items {
            if (item["draft"] as? Bool) == true { continue }
            guard let tag = item["tag_name"] as? String else { continue }
            let version = tag.trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
            let isPre = (item["prerelease"] as? Bool) == true || isPrereleaseVersion(version)
            if !includeBetas && isPre { continue }
            guard isNewer(version, than: currentVersion) else { continue }
            let assets = item["assets"] as? [[String: Any]] ?? []
            func assetDict(_ name: String) -> [String: Any]? {
                assets.first { $0["name"] as? String == name }
            }
            guard let dmgAsset = assetDict("ThinkBookToolbox-\(version).dmg"),
                  let dmg = (dmgAsset["browser_download_url"] as? String).flatMap(URL.init(string:)),
                  let shaAsset = assetDict("ThinkBookToolbox-\(version).dmg.sha256"),
                  let sha = (shaAsset["browser_download_url"] as? String).flatMap(URL.init(string:)) else { continue }
            let dmgSize = (dmgAsset["size"] as? NSNumber)?.int64Value ?? 0
            let candidate = AppRelease(
                version: version,
                notes: item["body"] as? String ?? "",
                isPrerelease: isPre,
                dmgSize: dmgSize,
                dmgURL: dmg,
                sha256URL: sha
            )
            if let cur = best {
                if isNewer(candidate.version, than: cur.version) { best = candidate }
            } else {
                best = candidate
            }
        }
        return best
    }

    /// The latest release if it is newer than this app, else nil.
    /// When `includeBetas` is false, checks `/releases/latest` (stable releases only).
    /// When `includeBetas` is true, checks `/releases?per_page=20` (including pre-releases, excluding drafts).
    /// Falls back to GitHub's web redirect / Atom feed when api.github.com returns HTTP 403/429 (rate limit).
    public static func check(includeBetas: Bool = Updater.includeBetaUpdates) async throws -> AppRelease? {
        let endpoint = includeBetas
            ? "https://api.github.com/repos/\(repo)/releases?per_page=20"
            : "https://api.github.com/repos/\(repo)/releases/latest"
        var req = URLRequest(url: URL(string: endpoint)!)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("ThinkBookToolbox/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        req.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        req.timeoutInterval = 20
        // GitHub marks this reply cacheable for 60 s; never answer "up to date" from a stale copy.
        req.cachePolicy = .reloadIgnoringLocalCacheData
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse else { throw UpdateError.badResponse("no response") }
        if http.statusCode == 403 || http.statusCode == 429 {
            return try await checkViaWebFallback(includeBetas: includeBetas)
        }
        guard http.statusCode == 200 else { throw UpdateError.badResponse("HTTP \(http.statusCode)") }

        if includeBetas {
            guard let list = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
                throw UpdateError.badResponse("unexpected reply")
            }
            return selectBestRelease(from: list, currentVersion: currentVersion, includeBetas: true)
        }

        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = json["tag_name"] as? String else { throw UpdateError.badResponse("unexpected reply") }
        let version = tag.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
        let isPre = (json["prerelease"] as? Bool) == true || isPrereleaseVersion(version)
        guard !isPre, isNewer(version, than: currentVersion) else { return nil }
        let assets = json["assets"] as? [[String: Any]] ?? []
        func assetDict(_ name: String) -> [String: Any]? {
            assets.first { $0["name"] as? String == name }
        }
        guard let dmgAsset = assetDict("ThinkBookToolbox-\(version).dmg"),
              let dmg = (dmgAsset["browser_download_url"] as? String).flatMap(URL.init(string:)),
              let shaAsset = assetDict("ThinkBookToolbox-\(version).dmg.sha256"),
              let sha = (shaAsset["browser_download_url"] as? String).flatMap(URL.init(string:)) else { throw UpdateError.noAsset }
        let dmgSize = (dmgAsset["size"] as? NSNumber)?.int64Value ?? 0
        return AppRelease(version: version, notes: json["body"] as? String ?? "", isPrerelease: false, dmgSize: dmgSize, dmgURL: dmg, sha256URL: sha)
    }

    /// Zero-rate-limit fallback using github.com/releases/latest redirect (stable) or releases.atom
    /// (when beta updates are enabled) when api.github.com is rate-limited.
    private static func checkViaWebFallback(includeBetas: Bool) async throws -> AppRelease? {
        if includeBetas {
            return try await checkViaAtomFallback()
        }
        var headReq = URLRequest(url: URL(string: "https://github.com/\(repo)/releases/latest")!)
        headReq.httpMethod = "HEAD"
        headReq.setValue("ThinkBookToolbox/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        headReq.cachePolicy = .reloadIgnoringLocalCacheData
        headReq.timeoutInterval = 20
        let (_, headResp) = try await URLSession.shared.data(for: headReq)
        guard let finalURL = headResp.url,
              let range = finalURL.path.range(of: "/releases/tag/") else {
            throw UpdateError.badResponse("HTTP 403 (API rate limit)")
        }
        let tag = String(finalURL.path[range.upperBound...]).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let version = tag.trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
        guard isNewer(version, than: currentVersion) else { return nil }

        let base = "https://github.com/\(repo)/releases/download/\(tag)"
        guard let dmgURL = URL(string: "\(base)/ThinkBookToolbox-\(version).dmg"),
              let shaURL = URL(string: "\(base)/ThinkBookToolbox-\(version).dmg.sha256") else {
            throw UpdateError.noAsset
        }
        guard await assetExists(at: shaURL) else {
            throw UpdateError.noAsset
        }

        let notes = await fetchAtomNotes(forTag: tag)
        return AppRelease(version: version, notes: notes, isPrerelease: false, dmgURL: dmgURL, sha256URL: shaURL)
    }

    private static func checkViaAtomFallback() async throws -> AppRelease? {
        guard let url = URL(string: "https://github.com/\(repo)/releases.atom") else {
            throw UpdateError.badResponse("HTTP 403 (API rate limit)")
        }
        var req = URLRequest(url: url)
        req.setValue("ThinkBookToolbox/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 15
        req.cachePolicy = .reloadIgnoringLocalCacheData
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else {
            throw UpdateError.badResponse("HTTP 403 (API rate limit)")
        }
        let xml = String(decoding: data, as: UTF8.self)
        let candidates = parseAtomEntries(xml)
            .filter { isNewer($0.version, than: currentVersion) }
            .sorted { isNewer($0.version, than: $1.version) }

        for entry in candidates {
            let base = "https://github.com/\(repo)/releases/download/\(entry.tag)"
            guard let dmgURL = URL(string: "\(base)/ThinkBookToolbox-\(entry.version).dmg"),
                  let shaURL = URL(string: "\(base)/ThinkBookToolbox-\(entry.version).dmg.sha256") else {
                continue
            }
            let hasDMG = await assetExists(at: dmgURL)
            if hasDMG, await assetExists(at: shaURL) {
                return AppRelease(
                    version: entry.version,
                    notes: entry.notes,
                    isPrerelease: isPrereleaseVersion(entry.version),
                    dmgURL: dmgURL,
                    sha256URL: shaURL
                )
            }
        }
        return nil
    }

    private static func assetExists(at url: URL) async -> Bool {
        var req = URLRequest(url: url)
        req.httpMethod = "HEAD"
        req.setValue("ThinkBookToolbox/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 15
        req.cachePolicy = .reloadIgnoringLocalCacheData
        guard let (_, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse else { return false }
        return (200..<400).contains(http.statusCode)
    }

    public struct AtomReleaseEntry: Equatable, Sendable {
        public let tag: String
        public let version: String
        public let notes: String
    }

    /// Parses `<entry>` blocks from a GitHub `releases.atom` feed into `(tag, version, notes)`.
    public static func parseAtomEntries(_ xml: String) -> [AtomReleaseEntry] {
        var out: [AtomReleaseEntry] = []
        for entry in xml.components(separatedBy: "<entry>").dropFirst() {
            guard let tagRange = entry.range(of: "/releases/tag/") else { continue }
            let tail = entry[tagRange.upperBound...]
            let rawTag = tail.prefix { $0 != "\"" && $0 != "'" && $0 != "&" && $0 != "<" && !$0.isWhitespace }
            let tag = String(rawTag).removingPercentEncoding ?? String(rawTag)
            guard !tag.isEmpty else { continue }
            let version = tag.trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
            let notes = extractAtomContent(from: entry)
            out.append(AtomReleaseEntry(tag: tag, version: version, notes: notes))
        }
        return out
    }

    private static func extractAtomContent(from entry: String) -> String {
        guard let start = entry.range(of: "<content"),
              let gt = entry[start.upperBound...].firstIndex(of: ">"),
              let end = entry[gt...].range(of: "</content>") else { return "" }
        var html = String(entry[entry.index(after: gt)..<end.lowerBound])
        let entities = [("&lt;", "<"), ("&gt;", ">"), ("&amp;", "&"), ("&quot;", "\""), ("&#39;", "'")]
        for (k, v) in entities { html = html.replacingOccurrences(of: k, with: v) }
        html = html.replacingOccurrences(of: #"(?i)</(p|li|h[1-6]|div|br\s*/?)>"#, with: "\n", options: .regularExpression)
        html = html.replacingOccurrences(of: #"(?i)<li[^>]*>"#, with: "• ", options: .regularExpression)
        html = html.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
        html = html.replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
        return html.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func fetchAtomNotes(forTag tag: String) async -> String {
        guard let url = URL(string: "https://github.com/\(repo)/releases.atom") else { return "" }
        var req = URLRequest(url: url)
        req.setValue("ThinkBookToolbox/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 15
        req.cachePolicy = .reloadIgnoringLocalCacheData
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200 else { return "" }
        let xml = String(decoding: data, as: UTF8.self)
        return parseAtomEntries(xml).first { $0.tag == tag }?.notes ?? ""
    }

    private static func mapDownloadError(_ error: Error) -> UpdateError {
        if let e = error as? UpdateError { return e }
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

    /// Downloads, checks and stages the update, then starts the swap-and-relaunch helper.
    /// The caller must quit the app right after this returns. `step` reports progress text.
    public static func install(
        _ r: AppRelease,
        cancelToken: DownloadCancelToken? = nil,
        policy: DownloadPolicy = .defaultArchive,
        progress: (@Sendable (DownloadProgress) -> Void)? = nil,
        onDownloadFinished: (@Sendable () -> Void)? = nil,
        step: @escaping @Sendable (String) -> Void
    ) async throws {
        let fm = FileManager.default
        let target = Bundle.main.bundleURL                       // e.g. /Applications/ThinkBookToolbox.app
        let parent = target.deletingLastPathComponent()
        guard fm.isWritableFile(atPath: parent.path), fm.isWritableFile(atPath: target.path) else {
            throw UpdateError.cannotWrite(parent.path)
        }

        let work = fm.temporaryDirectory.appendingPathComponent("ThinkBookToolbox-update-\(UUID().uuidString)")
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        var launchedSwap = false
        defer { if !launchedSwap { try? fm.removeItem(at: work) } }

        // 1. Download (with connect timeout, stall watchdog, total timeout, live progress & cancel support)
        step(L("Downloading %@…", r.version))
        let dmg = work.appendingPathComponent("ThinkBookToolbox-\(r.version).dmg")
        let shaFile = work.appendingPathComponent("ThinkBookToolbox-\(r.version).dmg.sha256")
        do {
            try await NetworkDownloader.downloadFile(
                from: r.dmgURL,
                to: dmg,
                expectedSizeHint: r.dmgSize > 0 ? r.dmgSize : nil,
                policy: policy,
                cancelToken: cancelToken,
                onProgress: progress,
                onRetry: { attempt, total, reason in
                    step(L("Download interrupted (%@); retrying (%ld/%ld)…", reason, attempt, total))
                }
            )
            try await NetworkDownloader.downloadFile(
                from: r.sha256URL,
                to: shaFile,
                policy: .smallMetadata,
                cancelToken: cancelToken
            )
        } catch {
            throw mapDownloadError(error)
        }
        if cancelToken?.isCancelled == true { throw UpdateError.cancelled }
        onDownloadFinished?()
        let shaData = try Data(contentsOf: shaFile)

        // 2. Hash
        step(L("Checking the download…"))
        let expected = String(decoding: shaData, as: UTF8.self).split(whereSeparator: \.isWhitespace).first.map(String.init)?.lowercased()
        let actual = SHA256.hash(data: try Data(contentsOf: dmg, options: .mappedIfSafe))
            .map { String(format: "%02x", $0) }.joined()
        guard let expected, expected == actual else { throw UpdateError.hashMismatch }

        // 3. Mount and check the app inside
        let mount = work.appendingPathComponent("mnt")
        try fm.createDirectory(at: mount, withIntermediateDirectories: true)
        try Shell.run("/usr/bin/hdiutil", ["attach", "-nobrowse", "-readonly", "-noautoopen", "-mountpoint", mount.path, dmg.path])
        defer { _ = try? Shell.run("/usr/bin/hdiutil", ["detach", "-quiet", "-force", mount.path]) }

        guard let appName = try fm.contentsOfDirectory(atPath: mount.path).first(where: { $0.hasSuffix(".app") }) else {
            throw UpdateError.badApp("no app in the DMG")
        }
        let newApp = mount.appendingPathComponent(appName)
        guard let info = NSDictionary(contentsOf: newApp.appendingPathComponent("Contents/Info.plist")),
              info["CFBundleIdentifier"] as? String == bundleID else { throw UpdateError.badApp("bundle id") }
        guard info["CFBundleShortVersionString"] as? String == r.version else { throw UpdateError.badApp("version") }
        do {
            try Shell.run("/usr/bin/codesign", ["--verify", "--deep", "--strict",
                                                "-R=identifier \"\(bundleID)\"", newApp.path])
        } catch {
            throw UpdateError.badApp("signature")
        }

        // 4. Stage next to the running app (same volume, so the final swap is a rename)
        step(L("Installing…"))
        let staged = parent.appendingPathComponent(".ThinkBookToolbox-\(r.version).app")
        try? fm.removeItem(at: staged)
        try Shell.run("/usr/bin/ditto", [newApp.path, staged.path])

        // 5. Swap and relaunch after we quit. The old copy goes to the user's Trash.
        let script = work.appendingPathComponent("swap.sh")
        try """
        #!/bin/sh
        # Waits for ThinkBook 16p G6 Toolbox (pid $1) to quit, swaps in the staged copy, relaunches it.
        while kill -0 "$1" 2>/dev/null; do sleep 0.2; done
        TRASH="$HOME/.Trash/ThinkBookToolbox-old-$(date +%Y%m%d-%H%M%S).app"
        mv "$2" "$TRASH" && mv "$3" "$2" || { mv "$TRASH" "$2" 2>/dev/null; open "$2"; exit 1; }
        open "$2"
        rm -rf "$4"
        """.write(to: script, atomically: true, encoding: .utf8)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = [script.path, String(ProcessInfo.processInfo.processIdentifier), target.path, staged.path, work.path]
        try p.run()   // keeps running after we quit (reparented to launchd)
        launchedSwap = true
    }
}
