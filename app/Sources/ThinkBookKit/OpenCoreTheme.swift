import Foundation
import CryptoKit
import CoreGraphics
import ImageIO

// OpenCore (OpenCanopy) boot theme manager for ThinkBook 16p 2025 (G6 ADR).
// Supports switching between Acidanthera\GoldenGate (default), the bundled Tachibana Sherry
// theme (GPL-3.0, Custom\TachibanaSherry), and imported local OpenCanopy theme folders.
// Every write backs up config.plist, validates with plutil -lint, and swaps atomically
// without touching .efi binaries or SMBIOS fields.

public enum OpenCoreThemeChoice: Equatable, Hashable, Sendable {
    case goldenGate
    case tachibanaSherry
    case custom(name: String)

    public var pickerVariant: String {
        switch self {
        case .goldenGate: return OpenCoreTheme.goldenGateVariant
        case .tachibanaSherry: return OpenCoreTheme.tachibanaSherryVariant
        case .custom(let name): return "Custom\\\(name)"
        }
    }

    public var displayName: String {
        switch self {
        case .goldenGate: return L("GoldenGate (Default)")
        case .tachibanaSherry: return L("Tachibana Sherry (Bundled)")
        case .custom(let name): return name
        }
    }

    public var isCustomFolder: Bool {
        switch self {
        case .goldenGate: return false
        case .tachibanaSherry, .custom: return true
        }
    }

    public var customFolderName: String? {
        switch self {
        case .goldenGate: return nil
        case .tachibanaSherry: return OpenCoreTheme.tachibanaSherryName
        case .custom(let name): return name
        }
    }

    public static func from(pickerVariant raw: String) -> OpenCoreThemeChoice? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        if lower.isEmpty || lower == "auto" || lower == "acidanthera\\goldengate" || lower == "acidanthera/goldengate" {
            return .goldenGate
        }
        if lower == "custom\\tachibanasherry" || lower == "custom/tachibanasherry" {
            return .tachibanaSherry
        }
        if lower.hasPrefix("custom\\") || lower.hasPrefix("custom/") {
            let name = String(trimmed.dropFirst("custom\\".count))
            if !name.isEmpty { return .custom(name: name) }
        }
        return nil
    }
}

public enum ThemeBackgroundMode: String, CaseIterable, Identifiable, Sendable {
    case auto
    case light
    case dark

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .auto: return L("Auto (from wallpaper)")
        case .light: return L("Light (dark labels)")
        case .dark: return L("Dark (light labels)")
        }
    }
}

public struct CustomThemeInspection: Equatable, Sendable {
    public let folderURL: URL
    public let sanitizedName: String
    public let icnsCount: Int
    public let hasBackground: Bool
    public let sampledBGRA: Data?

    public var sampledHexRGB: String? {
        sampledBGRA.flatMap(OpenCoreTheme.hexRGB(fromBGRA:))
    }

    public var sampledIsLight: Bool? {
        sampledBGRA.map(OpenCoreTheme.isLightBGRA)
    }
}

public struct OpenCoreThemeStatus: Equatable, Sendable {
    public enum Source: Equatable, Sendable {
        case configPlist
        case cached
        case unmounted
    }

    public let source: Source
    public let pickerMode: String?
    public let pickerVariant: String?
    public let pickerAttributes: Int?
    public let backgroundColor: Data?
    public let installedCustomThemes: [String]
    public let choice: OpenCoreThemeChoice?

    public var displayName: String {
        if let choice { return choice.displayName }
        if let v = pickerVariant, !v.isEmpty { return v }
        return L("Mount EFI to detect")
    }

    public var backgroundHexRGB: String? {
        backgroundColor.flatMap(OpenCoreTheme.hexRGB(fromBGRA:))
    }

    public var isLightBackground: Bool? {
        backgroundColor.map(OpenCoreTheme.isLightBGRA)
    }

    public var extraCustomThemes: [String] {
        installedCustomThemes.filter { $0.lowercased() != OpenCoreTheme.tachibanaSherryName.lowercased() }
    }
}

public struct OpenCoreThemeItem: Identifiable, Equatable, Sendable {
    public enum Category: String, Equatable, Sendable {
        case builtIn
        case custom
    }

    public var id: String { choice.pickerVariant }
    public let choice: OpenCoreThemeChoice
    public let category: Category
    public let title: String
    public let subtitle: String
    public let author: String
    public let license: String
    public let resolution: String
    public let icnsCount: Int
    public let backgroundMode: ThemeBackgroundMode
    public let backgroundHexRGB: String?
    public let isLightBackground: Bool
    public let previewImageURL: URL?
    public let localFolderURL: URL?
    public let installedOnEFI: Bool
    public let inLocalLibrary: Bool
    public let repoURL: URL?
    public let highlights: [String]
}

public enum OpenCoreTheme {
    public static let openCoreNVRAMGuid = "4D1EDE05-38C7-4A6A-9CC6-4BCCA8B38C14"
    public static let openCoreVendorNVRAMGuid = "4D1FDA02-38C7-4A6A-9CC6-4BCCA8B30102"
    public static let goldenGateVariant = "Acidanthera\\GoldenGate"
    public static let tachibanaSherryName = "TachibanaSherry"
    public static let tachibanaSherryVariant = "Custom\\TachibanaSherry"

    /// Default dark OpenCanopy background (`00000000`, light label text).
    public static let darkBackgroundColor = Data([0x00, 0x00, 0x00, 0x00])
    /// Tachibana Sherry light sky-blue `#EEF4FB` in OpenCore BGRA byte order (`FBF4EE00`, dark label text).
    public static let tachibanaSherryBackgroundColor = Data([0xFB, 0xF4, 0xEE, 0x00])
    /// Generic neutral light background (`#F2F2F2`, dark label text).
    public static let defaultLightBackgroundColor = Data([0xF2, 0xF2, 0xF2, 0x00])
    /// `OC_ATTR_USE_FLAVOUR_ICON` (bit 7 = 128 = 0x80).
    public static let flavourIconAttribute = 128
    /// Default base OpenCanopy PickerAttributes (`0x11` = 17: mouse + custom icons).
    public static let defaultBasePickerAttributes = 17

    public static let repoURL = URL(string: "https://github.com/Yangcheng811/Tachibana-Sherry-OpenCore-Theme")!
    public static let goldenGateRepoURL = URL(string: "https://github.com/acidanthera/OcBinaryData")!
    public static let themeStudioAppName = "OpenCanopy Theme Studio.app"
    public static let themeStudioBundleID = "io.github.yangcheng811.opencanopy-theme-studio"
    public static let themeStudioRepoURL = URL(string: "https://github.com/Yangcheng811/OpenCanopy-Theme-Studio")!
    private static let lastVariantDefaultsKey = "openCoreTheme.lastVariant"
    private static let localMetadataFileName = ".thinkbook-theme.json"

    public static var localThemesRoot: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ThinkBookToolbox/Themes", isDirectory: true)
    }

    private static let allowedDocNames: Set<String> = [
        "license", "license.txt", "license.md",
        "credits", "credits.md", "credits.txt",
        "readme.md", "readme.txt", "copying", "copying.txt",
    ]

    // MARK: - Embedded OpenCanopy Theme Studio & Bundled Theme Location

    /// Locates the embedded `OpenCanopy Theme Studio.app` inside `Contents/Helpers/`,
    /// with fallbacks for `tbctl` alongside the app or an installed copy in `/Applications`.
    public static func bundledThemeStudioURL(bundleURL: URL? = Bundle.main.bundleURL) -> URL? {
        let fm = FileManager.default
        var candidates: [URL] = []
        if let bundleURL {
            candidates.append(bundleURL.appendingPathComponent("Contents/Helpers/\(themeStudioAppName)", isDirectory: true))
        }
        if let exe = Bundle.main.executableURL?.resolvingSymlinksInPath() {
            let dir = exe.deletingLastPathComponent()
            candidates.append(dir.appendingPathComponent("../Helpers/\(themeStudioAppName)", isDirectory: true))
            candidates.append(dir.appendingPathComponent("ThinkBookToolbox.app/Contents/Helpers/\(themeStudioAppName)", isDirectory: true))
        }
        candidates.append(URL(fileURLWithPath: "/Applications/ThinkBookToolbox.app/Contents/Helpers/\(themeStudioAppName)", isDirectory: true))
        candidates.append(URL(fileURLWithPath: "/Applications/\(themeStudioAppName)", isDirectory: true))

        for url in candidates {
            let std = url.standardizedFileURL
            if fm.fileExists(atPath: std.appendingPathComponent("Contents/Info.plist").path) {
                return std
            }
        }
        return nil
    }

    /// Locates the bundled GPL-3.0 `TachibanaSherry` theme directory inside the embedded
    /// `OpenCanopy Theme Studio.app` helper (preferred, avoiding duplicate DMG payloads)
    /// or the standalone `Contents/Resources/Themes/` fallback.
    public static func bundledTachibanaSherryURL() -> URL? {
        let fm = FileManager.default
        var candidates: [URL] = []
        if let studio = bundledThemeStudioURL() {
            candidates.append(studio.appendingPathComponent("Contents/Resources/resources/themes/\(tachibanaSherryName)", isDirectory: true))
        }
        if let res = Bundle.main.resourceURL {
            candidates.append(res.appendingPathComponent("Themes/\(tachibanaSherryName)", isDirectory: true))
        }
        if let exe = Bundle.main.executableURL?.resolvingSymlinksInPath() {
            let dir = exe.deletingLastPathComponent()
            candidates.append(dir.appendingPathComponent("ThinkBookToolbox.app/Contents/Helpers/\(themeStudioAppName)/Contents/Resources/resources/themes/\(tachibanaSherryName)", isDirectory: true))
            candidates.append(dir.appendingPathComponent("ThinkBookToolbox.app/Contents/Resources/Themes/\(tachibanaSherryName)", isDirectory: true))
            candidates.append(dir.appendingPathComponent("../Resources/Themes/\(tachibanaSherryName)", isDirectory: true))
        }
        candidates.append(URL(fileURLWithPath: "/Applications/ThinkBookToolbox.app/Contents/Helpers/\(themeStudioAppName)/Contents/Resources/resources/themes/\(tachibanaSherryName)", isDirectory: true))
        candidates.append(URL(fileURLWithPath: "/Applications/ThinkBookToolbox.app/Contents/Resources/Themes/\(tachibanaSherryName)", isDirectory: true))
        candidates.append(URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent("assets/Themes/\(tachibanaSherryName)", isDirectory: true))

        for url in candidates {
            let std = url.standardizedFileURL
            if fm.fileExists(atPath: std.appendingPathComponent("Background.icns").path),
               fm.fileExists(atPath: std.appendingPathComponent("LICENSE").path) {
                return std
            }
        }
        return nil
    }

    /// Locates a bundled lightweight preview image (`preview.jpg` inside embedded Studio or `Themes/Previews/<name>.jpg`).
    public static func bundledPreviewURL(for name: String) -> URL? {
        let fm = FileManager.default
        var candidates: [URL] = []
        if let studio = bundledThemeStudioURL() {
            candidates.append(studio.appendingPathComponent("Contents/Resources/resources/themes/\(name)/preview.jpg"))
        }
        if let res = Bundle.main.resourceURL {
            candidates.append(res.appendingPathComponent("Themes/Previews/\(name).jpg"))
        }
        if let exe = Bundle.main.executableURL?.resolvingSymlinksInPath() {
            let dir = exe.deletingLastPathComponent()
            candidates.append(dir.appendingPathComponent("ThinkBookToolbox.app/Contents/Helpers/\(themeStudioAppName)/Contents/Resources/resources/themes/\(name)/preview.jpg"))
            candidates.append(dir.appendingPathComponent("ThinkBookToolbox.app/Contents/Resources/Themes/Previews/\(name).jpg"))
            candidates.append(dir.appendingPathComponent("../Resources/Themes/Previews/\(name).jpg"))
        }
        candidates.append(URL(fileURLWithPath: "/Applications/ThinkBookToolbox.app/Contents/Helpers/\(themeStudioAppName)/Contents/Resources/resources/themes/\(name)/preview.jpg"))
        candidates.append(URL(fileURLWithPath: "/Applications/ThinkBookToolbox.app/Contents/Resources/Themes/Previews/\(name).jpg"))
        candidates.append(URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent("assets/Themes/Previews/\(name).jpg"))

        return candidates.map(\.standardizedFileURL).first { fm.fileExists(atPath: $0.path) }
    }

    private static let previewCache: NSCache<NSString, CGImage> = {
        let c = NSCache<NSString, CGImage>()
        c.countLimit = 24
        return c
    }()

    /// Loads a display-ready CGImage from a `.jpg`/`.png` preview or OpenCanopy `.icns` file,
    /// picking the highest-resolution representation and downsampling large 5K assets cleanly.
    public static func loadPreviewCGImage(at url: URL, maxPixelSize: Int = 1280) -> CGImage? {
        let key = "\(url.path)#\(maxPixelSize)" as NSString
        if let cached = previewCache.object(forKey: key) { return cached }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let count = CGImageSourceGetCount(source)
        guard count > 0 else { return nil }
        var bestIndex = 0
        var bestPixels = 0
        for i in 0..<count {
            if let props = CGImageSourceCopyPropertiesAtIndex(source, i, nil) as? [CFString: Any],
               let w = props[kCGImagePropertyPixelWidth] as? Int,
               let h = props[kCGImagePropertyPixelHeight] as? Int,
               w * h > bestPixels {
                bestPixels = w * h
                bestIndex = i
            }
        }
        let thumbOpts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        let img = CGImageSourceCreateThumbnailAtIndex(source, bestIndex, thumbOpts as CFDictionary)
            ?? CGImageSourceCreateImageAtIndex(source, bestIndex, nil)
        if let img { previewCache.setObject(img, forKey: key) }
        return img
    }

    // MARK: - Local Custom Theme Library & Catalog

    /// Imports a validated OpenCanopy theme directory into the user's local theme library
    /// (`~/Library/Application Support/ThinkBookToolbox/Themes/<Name>/`), copying only `.icns`
    /// and license/readme files so the theme immediately appears with preview and can be applied anytime.
    @discardableResult
    public static func importToLocalLibrary(
        from sourceFolder: URL,
        backgroundMode: ThemeBackgroundMode = .auto,
        libraryRoot: URL = localThemesRoot
    ) throws -> OpenCoreThemeItem {
        let fm = FileManager.default
        let inspection = try inspectThemeFolder(at: sourceFolder)
        let cleanName = inspection.sanitizedName
        guard cleanName.lowercased() != tachibanaSherryName.lowercased() else {
            throw ShellError(L("TachibanaSherry is reserved for the bundled theme; rename your folder before importing."))
        }

        try fm.createDirectory(at: libraryRoot, withIntermediateDirectories: true)
        let dest = libraryRoot.appendingPathComponent(cleanName, isDirectory: true)
        let temp = libraryRoot.appendingPathComponent(".\(cleanName).tbt-import-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: temp) }

        let copied = try stageFilteredThemeFiles(from: sourceFolder, to: temp)
        let meta: [String: String] = [
            "backgroundMode": backgroundMode.rawValue,
            "sourceName": sourceFolder.lastPathComponent,
            "importedAt": ISO8601DateFormatter().string(from: Date()),
        ]
        if let metaData = try? JSONSerialization.data(withJSONObject: meta, options: [.prettyPrinted, .sortedKeys]) {
            try metaData.write(to: temp.appendingPathComponent(localMetadataFileName), options: .atomic)
        }

        if fm.fileExists(atPath: dest.path) {
            try fm.removeItem(at: dest)
        }
        try fm.moveItem(at: temp, to: dest)

        let bgURL = dest.appendingPathComponent("Background.icns")
        let hasBg = fm.fileExists(atPath: bgURL.path)
        let sampled = hasBg ? sampleTopLeftBGRA(at: bgURL) : nil
        let resolvedBGRA = resolveBackgroundColor(mode: backgroundMode, sampledBGRA: sampled)
        return OpenCoreThemeItem(
            choice: .custom(name: cleanName),
            category: .custom,
            title: cleanName,
            subtitle: "Custom\\\(cleanName)",
            author: L("Imported by user"),
            license: fm.fileExists(atPath: dest.appendingPathComponent("LICENSE").path) ? L("See bundled LICENSE") : L("Not specified"),
            resolution: L("Custom OpenCanopy theme"),
            icnsCount: copied,
            backgroundMode: backgroundMode,
            backgroundHexRGB: hexRGB(fromBGRA: resolvedBGRA),
            isLightBackground: isLightBGRA(resolvedBGRA),
            previewImageURL: hasBg ? bgURL : nil,
            localFolderURL: dest,
            installedOnEFI: false,
            inLocalLibrary: true,
            repoURL: nil,
            highlights: [
                L("Stored in local theme library (%ld .icns files).", copied),
                L("Applies cleanly to EFI/OC/Resources/Image/Custom/%@.", cleanName),
            ]
        )
    }

    public static func updateLocalThemeBackgroundMode(
        named rawName: String,
        mode: ThemeBackgroundMode,
        libraryRoot: URL = localThemesRoot
    ) throws {
        let cleanName = sanitizeThemeName(rawName)
        let dir = libraryRoot.appendingPathComponent(cleanName, isDirectory: true)
        guard FileManager.default.fileExists(atPath: dir.path) else { return }
        let metaURL = dir.appendingPathComponent(localMetadataFileName)
        var dict = (try? Data(contentsOf: metaURL))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: String] } ?? [:]
        dict["backgroundMode"] = mode.rawValue
        let data = try JSONSerialization.data(withJSONObject: dict, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: metaURL, options: .atomic)
    }

    public static func removeLocalTheme(named rawName: String, libraryRoot: URL = localThemesRoot) throws {
        let cleanName = sanitizeThemeName(rawName)
        guard !cleanName.isEmpty, cleanName != ".", cleanName != ".." else { return }
        let target = libraryRoot.appendingPathComponent(cleanName, isDirectory: true).standardizedFileURL
        let rootStd = libraryRoot.standardizedFileURL
        guard target.path.hasPrefix(rootStd.path + "/") else { return }
        if FileManager.default.fileExists(atPath: target.path) {
            try FileManager.default.removeItem(at: target)
        }
    }

    /// Builds the complete theme catalog: built-in GoldenGate & Tachibana Sherry + local library & EFI custom themes.
    public static func catalog(
        efi: EFIPartition?,
        libraryRoot: URL = localThemesRoot
    ) -> [OpenCoreThemeItem] {
        let fm = FileManager.default
        let status = readStatus(efi: efi)
        let efiCustomRoot = efi?.mountPoint.map {
            URL(fileURLWithPath: $0).appendingPathComponent("EFI/OC/Resources/Image/Custom", isDirectory: true)
        }

        let sherryOnEFI = status.installedCustomThemes.contains { $0.lowercased() == tachibanaSherryName.lowercased() }

        var items: [OpenCoreThemeItem] = [
            OpenCoreThemeItem(
                choice: .goldenGate,
                category: .builtIn,
                title: L("GoldenGate (Default)"),
                subtitle: goldenGateVariant,
                author: "Acidanthera (OpenCorePkg)",
                license: "BSD-3-Clause",
                resolution: L("Adaptive HiDPI"),
                icnsCount: 26,
                backgroundMode: .dark,
                backgroundHexRGB: "#000000",
                isLightBackground: false,
                previewImageURL: bundledPreviewURL(for: "GoldenGate"),
                localFolderURL: nil,
                installedOnEFI: true,
                inLocalLibrary: false,
                repoURL: goldenGateRepoURL,
                highlights: [
                    L("Official OpenCore OpenCanopy default theme shipped with Acidanthera OcBinaryData."),
                    L("Clean dark-backdrop styling with light boot entry labels (DefaultBackgroundColor 00000000)."),
                    L("Safe fallback theme whenever you want to restore the stock OpenCore look."),
                ]
            ),
            OpenCoreThemeItem(
                choice: .tachibanaSherry,
                category: .builtIn,
                title: L("Tachibana Sherry"),
                subtitle: tachibanaSherryVariant,
                author: "Yangcheng811 · upstream: ylhcq",
                license: "GPL-3.0",
                resolution: "2560×1600 (16:10 HiDPI)",
                icnsCount: 29,
                backgroundMode: .light,
                backgroundHexRGB: "#EEF4FB",
                isLightBackground: true,
                previewImageURL: bundledPreviewURL(for: "TachibanaSherry"),
                localFolderURL: bundledTachibanaSherryURL(),
                installedOnEFI: sherryOnEFI,
                inLocalLibrary: false,
                repoURL: repoURL,
                highlights: [
                    L("Native 2560×1600 (16:10 HiDPI) artwork adapted specifically for ThinkBook 16p macOS boot."),
                    L("Complete set of 29 HiDPI .icns icons including custom Apple, Windows, Linux & ResetNVRAM flavour icons."),
                    L("Automatically sets #EEF4FB light background (FBF4EE00) so OpenCanopy renders crisp dark labels without flicker."),
                    L("Independently licensed under GPL-3.0 (upstream GRUB theme by ylhcq; character Tachibana Sherry © Acacia)."),
                ]
            ),
        ]

        // Collect custom themes from local library + mounted EFI Custom/
        var customNames = Set<String>()
        var localDirs: [String: URL] = [:]
        if let entries = try? fm.contentsOfDirectory(at: libraryRoot, includingPropertiesForKeys: [.isDirectoryKey]) {
            for e in entries {
                let isDir = (try? e.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
                guard isDir, !e.lastPathComponent.hasPrefix("."),
                      e.lastPathComponent.lowercased() != tachibanaSherryName.lowercased(),
                      countICNS(in: e) > 0 else { continue }
                customNames.insert(e.lastPathComponent)
                localDirs[e.lastPathComponent] = e
            }
        }
        var efiDirs: [String: URL] = [:]
        if let efiCustomRoot {
            for name in status.extraCustomThemes {
                let dir = efiCustomRoot.appendingPathComponent(name, isDirectory: true)
                customNames.insert(name)
                efiDirs[name] = dir
            }
        }

        for name in customNames.sorted(by: { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }) {
            let localDir = localDirs[name]
            let efiDir = efiDirs[name]
            guard let inspectDir = localDir ?? efiDir else { continue }
            let icns = countICNS(in: inspectDir)
            let bgURL = inspectDir.appendingPathComponent("Background.icns")
            let hasBg = fm.fileExists(atPath: bgURL.path)
            let sampled = hasBg ? sampleTopLeftBGRA(at: bgURL) : nil

            let savedMode: ThemeBackgroundMode = {
                guard let localDir else { return .auto }
                let metaURL = localDir.appendingPathComponent(localMetadataFileName)
                guard let data = try? Data(contentsOf: metaURL),
                      let dict = try? JSONSerialization.jsonObject(with: data) as? [String: String],
                      let raw = dict["backgroundMode"],
                      let parsed = ThemeBackgroundMode(rawValue: raw) else { return .auto }
                return parsed
            }()

            let resolvedBGRA = resolveBackgroundColor(mode: savedMode, sampledBGRA: sampled)
            let hasLicense = fm.fileExists(atPath: inspectDir.appendingPathComponent("LICENSE").path)
            var highlights: [String] = []
            if localDir != nil && efiDir != nil {
                highlights.append(L("Available in both local library and EFI partition (%ld .icns files).", icns))
            } else if localDir != nil {
                highlights.append(L("Stored in local theme library (%ld .icns files); click Apply to install onto EFI.", icns))
            } else {
                highlights.append(L("Detected directly on EFI/OC/Resources/Image/Custom/%@ (%ld .icns files).", name, icns))
            }
            if hasBg, let hex = hexRGB(fromBGRA: resolvedBGRA) {
                highlights.append(L("Background %@ (%@ text contrast).", hex, isLightBGRA(resolvedBGRA) ? L("Dark labels") : L("Light labels")))
            } else {
                highlights.append(L("No Background.icns found; uses solid background color."))
            }

            items.append(OpenCoreThemeItem(
                choice: .custom(name: name),
                category: .custom,
                title: name,
                subtitle: "Custom\\\(name)",
                author: L("User Custom Theme"),
                license: hasLicense ? L("See bundled LICENSE") : L("Not specified"),
                resolution: hasBg ? L("Custom Background.icns") : L("Icons only"),
                icnsCount: icns,
                backgroundMode: savedMode,
                backgroundHexRGB: hexRGB(fromBGRA: resolvedBGRA),
                isLightBackground: isLightBGRA(resolvedBGRA),
                previewImageURL: hasBg ? bgURL : nil,
                localFolderURL: localDir,
                installedOnEFI: efiDir != nil,
                inLocalLibrary: localDir != nil,
                repoURL: nil,
                highlights: highlights
            ))
        }

        return items
    }

    // MARK: - Reading Status

    /// Reads the effective OpenCanopy background color following `OpenCore.efi` precedence:
    /// `4D1FDA02-38C7-4A6A-9CC6-4BCCA8B30102:background-color` first, then
    /// `4D1EDE05-38C7-4A6A-9CC6-4BCCA8B38C14:DefaultBackgroundColor`.
    public static func readBackgroundColor(from config: [String: Any]) -> Data? {
        guard let nvAdd = (config["NVRAM"] as? [String: Any])?["Add"] as? [String: Any] else { return nil }
        if let vendor = nvAdd[openCoreVendorNVRAMGuid] as? [String: Any],
           let bg = vendor["background-color"] as? Data, !bg.isEmpty {
            return bg
        }
        if let ui = nvAdd[openCoreNVRAMGuid] as? [String: Any],
           let bg = ui["DefaultBackgroundColor"] as? Data, !bg.isEmpty {
            return bg
        }
        return nil
    }

    /// Resolves the intended custom-theme background color to preserve across EFI upgrades.
    /// Avoids letting a stale stock `00000000` in `4D1FDA02:background-color` clobber an
    /// explicit non-zero `4D1EDE05:DefaultBackgroundColor` from older configs.
    public static func preservedBackgroundColor(from config: [String: Any]) -> Data? {
        guard let nvAdd = (config["NVRAM"] as? [String: Any])?["Add"] as? [String: Any] else { return nil }
        let vendorBg = ((nvAdd[openCoreVendorNVRAMGuid] as? [String: Any])?["background-color"] as? Data).flatMap { $0.isEmpty ? nil : $0 }
        let defaultBg = ((nvAdd[openCoreNVRAMGuid] as? [String: Any])?["DefaultBackgroundColor"] as? Data).flatMap { $0.isEmpty ? nil : $0 }
        if let vendorBg, vendorBg != darkBackgroundColor {
            return vendorBg
        }
        if let defaultBg, defaultBg != darkBackgroundColor {
            return defaultBg
        }
        return vendorBg ?? defaultBg
    }

    /// Writes `backgroundColor` to both `4D1EDE05:DefaultBackgroundColor` and
    /// `4D1FDA02:background-color` and ensures both keys are listed in `NVRAM -> Delete`
    /// so OpenCore overwrites any cached NVRAM value on reboot.
    public static func writeBackgroundColor(_ backgroundColor: Data, to config: inout [String: Any]) {
        var nv = config["NVRAM"] as? [String: Any] ?? [:]
        var add = nv["Add"] as? [String: Any] ?? [:]

        var uiVars = add[openCoreNVRAMGuid] as? [String: Any] ?? [:]
        uiVars["DefaultBackgroundColor"] = backgroundColor
        add[openCoreNVRAMGuid] = uiVars

        var vendorVars = add[openCoreVendorNVRAMGuid] as? [String: Any] ?? [:]
        vendorVars["background-color"] = backgroundColor
        add[openCoreVendorNVRAMGuid] = vendorVars
        nv["Add"] = add

        var del = nv["Delete"] as? [String: Any] ?? [:]
        var uiDel = del[openCoreNVRAMGuid] as? [String] ?? []
        if !uiDel.contains("DefaultBackgroundColor") {
            uiDel.append("DefaultBackgroundColor")
        }
        del[openCoreNVRAMGuid] = uiDel

        var vendorDel = del[openCoreVendorNVRAMGuid] as? [String] ?? []
        if !vendorDel.contains("background-color") {
            vendorDel.append("background-color")
        }
        del[openCoreVendorNVRAMGuid] = vendorDel
        nv["Delete"] = del

        config["NVRAM"] = nv
    }

    public static func readStatus(efi: EFIPartition?) -> OpenCoreThemeStatus {
        let fm = FileManager.default
        if let cfgURL = efi?.configURL,
           let data = try? Data(contentsOf: cfgURL),
           let cfg = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
            let boot = (cfg["Misc"] as? [String: Any])?["Boot"] as? [String: Any]
            let mode = boot?["PickerMode"] as? String
            let variant = boot?["PickerVariant"] as? String
            let attrs = (boot?["PickerAttributes"] as? NSNumber)?.intValue
            let bg = readBackgroundColor(from: cfg)

            var customNames: [String] = []
            if let mount = efi?.mountPoint {
                let customDir = URL(fileURLWithPath: mount).appendingPathComponent("EFI/OC/Resources/Image/Custom", isDirectory: true)
                if let entries = try? fm.contentsOfDirectory(at: customDir, includingPropertiesForKeys: [.isDirectoryKey]) {
                    for entry in entries {
                        let isDir = (try? entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
                        guard isDir, !entry.lastPathComponent.hasPrefix(".") else { continue }
                        if countICNS(in: entry) > 0 {
                            customNames.append(entry.lastPathComponent)
                        }
                    }
                }
            }
            customNames.sort { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
            let choice = variant.flatMap(OpenCoreThemeChoice.from(pickerVariant:)) ?? .goldenGate
            return OpenCoreThemeStatus(
                source: .configPlist,
                pickerMode: mode,
                pickerVariant: variant,
                pickerAttributes: attrs,
                backgroundColor: bg,
                installedCustomThemes: customNames,
                choice: choice
            )
        }

        if let cached = UserDefaults.standard.string(forKey: lastVariantDefaultsKey), !cached.isEmpty {
            return OpenCoreThemeStatus(
                source: .cached,
                pickerMode: nil,
                pickerVariant: cached,
                pickerAttributes: nil,
                backgroundColor: nil,
                installedCustomThemes: [],
                choice: OpenCoreThemeChoice.from(pickerVariant: cached)
            )
        }

        return OpenCoreThemeStatus(
            source: .unmounted,
            pickerMode: nil,
            pickerVariant: nil,
            pickerAttributes: nil,
            backgroundColor: nil,
            installedCustomThemes: [],
            choice: nil
        )
    }

    // MARK: - Custom Theme Inspection & Color Sampling

    public static func sanitizeThemeName(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-")
        var out = ""
        var lastWasUnderscore = false
        for scalar in trimmed.unicodeScalars {
            if allowed.contains(scalar) {
                out.unicodeScalars.append(scalar)
                lastWasUnderscore = (scalar == "_")
            } else if !lastWasUnderscore && !out.isEmpty {
                out.append("_")
                lastWasUnderscore = true
            }
        }
        while out.hasPrefix("_") || out.hasPrefix("-") { out.removeFirst() }
        while out.hasSuffix("_") || out.hasSuffix("-") { out.removeLast() }
        if out.count > 48 { out = String(out.prefix(48)) }
        return out.isEmpty ? "CustomTheme" : out
    }

    public static func inspectThemeFolder(at url: URL) throws -> CustomThemeInspection {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else {
            throw ShellError(L("Selected theme path is not a folder."))
        }
        let icnsCount = countICNS(in: url)
        guard icnsCount > 0 else {
            throw ShellError(L("No .icns theme files found in %@.", url.lastPathComponent))
        }
        let bgURL = url.appendingPathComponent("Background.icns")
        let hasBg = fm.fileExists(atPath: bgURL.path)
        let sampled = hasBg ? sampleTopLeftBGRA(at: bgURL) : nil
        return CustomThemeInspection(
            folderURL: url,
            sanitizedName: sanitizeThemeName(url.lastPathComponent),
            icnsCount: icnsCount,
            hasBackground: hasBg,
            sampledBGRA: sampled
        )
    }

    /// Samples the top-left corner of an OpenCanopy `Background.icns` image and returns
    /// OpenCore's 4-byte `DefaultBackgroundColor` in BGRA order (`[B, G, R, 0x00]`).
    public static func sampleTopLeftBGRA(at imageURL: URL) -> Data? {
        guard let source = CGImageSourceCreateWithURL(imageURL as CFURL, nil) else { return nil }
        let count = CGImageSourceGetCount(source)
        guard count > 0 else { return nil }

        // Pick the highest-resolution representation inside the .icns container.
        var bestIndex = 0
        var bestPixels = 0
        for i in 0..<count {
            if let props = CGImageSourceCopyPropertiesAtIndex(source, i, nil) as? [CFString: Any],
               let w = props[kCGImagePropertyPixelWidth] as? Int,
               let h = props[kCGImagePropertyPixelHeight] as? Int,
               w * h > bestPixels {
                bestPixels = w * h
                bestIndex = i
            }
        }
        guard let image = CGImageSourceCreateImageAtIndex(source, bestIndex, nil),
              image.width > 0, image.height > 0 else { return nil }

        let patchW = min(16, image.width)
        let patchH = min(16, image.height)
        guard let cropped = image.cropping(to: CGRect(x: 0, y: 0, width: patchW, height: patchH)) else { return nil }

        var pixels = [UInt8](repeating: 0, count: patchW * patchH * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &pixels,
            width: patchW,
            height: patchH,
            bitsPerComponent: 8,
            bytesPerRow: patchW * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: patchW, height: patchH))

        var sumR = 0, sumG = 0, sumB = 0
        let total = patchW * patchH
        for i in 0..<total {
            sumR += Int(pixels[i * 4])
            sumG += Int(pixels[i * 4 + 1])
            sumB += Int(pixels[i * 4 + 2])
        }
        let r = UInt8(clamping: sumR / total)
        let g = UInt8(clamping: sumG / total)
        let b = UInt8(clamping: sumB / total)
        return Data([b, g, r, 0x00])
    }

    public static func isLightBGRA(_ bgra: Data) -> Bool {
        guard bgra.count >= 3 else { return false }
        let b = Double(bgra[0]), g = Double(bgra[1]), r = Double(bgra[2])
        return (0.299 * r + 0.587 * g + 0.114 * b) >= 128.0
    }

    public static func hexRGB(fromBGRA bgra: Data) -> String? {
        guard bgra.count >= 3 else { return nil }
        return String(format: "#%02X%02X%02X", bgra[2], bgra[1], bgra[0])
    }

    public static func resolveBackgroundColor(mode: ThemeBackgroundMode, sampledBGRA: Data?) -> Data {
        switch mode {
        case .dark:
            return darkBackgroundColor
        case .light:
            if let sampled = sampledBGRA, isLightBGRA(sampled) { return sampled }
            return defaultLightBackgroundColor
        case .auto:
            guard let sampled = sampledBGRA else { return darkBackgroundColor }
            return sampled
        }
    }

    // MARK: - Pure config.plist Transformation

    /// Returns updated `config.plist` XML data for `choice` and `backgroundColor`.
    /// Never modifies `PlatformInfo` (SMBIOS) or `.efi` entries.
    public static func applyThemeConfig(
        _ choice: OpenCoreThemeChoice,
        backgroundColor: Data,
        to configData: Data
    ) throws -> Data {
        guard var cfg = try PropertyListSerialization.propertyList(from: configData, format: nil) as? [String: Any] else {
            throw ShellError(L("config.plist is not a dictionary"))
        }

        // 1. Misc -> Boot
        var misc = cfg["Misc"] as? [String: Any] ?? [:]
        var boot = misc["Boot"] as? [String: Any] ?? [:]
        boot["PickerMode"] = "External"
        boot["PickerVariant"] = choice.pickerVariant
        if choice.isCustomFolder {
            let existingAttrs = (boot["PickerAttributes"] as? NSNumber)?.intValue ?? defaultBasePickerAttributes
            boot["PickerAttributes"] = existingAttrs | flavourIconAttribute
        }
        misc["Boot"] = boot
        cfg["Misc"] = misc

        // 2. NVRAM -> Add & Delete -> both 4D1EDE05:DefaultBackgroundColor and 4D1FDA02:background-color
        writeBackgroundColor(backgroundColor, to: &cfg)

        return try PropertyListSerialization.data(fromPropertyList: cfg, format: .xml, options: 0)
    }

    // MARK: - Staging & Atomic Installation

    /// Stages only safe OpenCanopy theme files (`.icns` + license/credits/readme docs) from `src` to `dst`.
    @discardableResult
    public static func stageFilteredThemeFiles(from src: URL, to dst: URL) throws -> Int {
        let fm = FileManager.default
        try fm.createDirectory(at: dst, withIntermediateDirectories: true)
        let entries = try fm.contentsOfDirectory(at: src, includingPropertiesForKeys: [.isRegularFileKey])
        var icnsCount = 0
        for item in entries {
            let values = try item.resourceValues(forKeys: [.isRegularFileKey])
            guard values.isRegularFile == true else { continue }
            let name = item.lastPathComponent
            let lower = name.lowercased()
            if lower.hasSuffix(".icns") {
                try fm.copyItem(at: item, to: dst.appendingPathComponent(name))
                icnsCount += 1
            } else if allowedDocNames.contains(lower) {
                try fm.copyItem(at: item, to: dst.appendingPathComponent(name))
            }
        }
        guard icnsCount > 0 else {
            throw ShellError(L("No .icns theme files found in %@.", src.lastPathComponent))
        }
        return icnsCount
    }

    private static let themeSwapScript = #"""
    set -euo pipefail
    CFG="$1"
    NEW_CFG="$2"
    WANT_HASH="$3"
    THEME_SRC="${4:-}"
    THEME_DST="${5:-}"

    GOT_HASH=$(/usr/bin/shasum -a 256 "$CFG" | /usr/bin/cut -d' ' -f1)
    if [ "$GOT_HASH" != "$WANT_HASH" ]; then
      echo "config.plist changed since it was read; aborting." >&2
      exit 1
    fi
    /usr/bin/plutil -lint "$NEW_CFG" >/dev/null

    if [ -n "$THEME_SRC" ] && [ -n "$THEME_DST" ]; then
      mkdir -p "$(/usr/bin/dirname "$THEME_DST")"
      rm -rf "$THEME_DST.tbt-new" "$THEME_DST.tbt-prev"
      /usr/bin/ditto "$THEME_SRC" "$THEME_DST.tbt-new"
      if [ -d "$THEME_DST" ]; then
        mv "$THEME_DST" "$THEME_DST.tbt-prev"
      fi
      mv "$THEME_DST.tbt-new" "$THEME_DST"
      rm -rf "$THEME_DST.tbt-prev"
    fi

    cp "$NEW_CFG" "$CFG.tbt-new"
    /usr/bin/plutil -lint "$CFG.tbt-new" >/dev/null
    mv "$CFG.tbt-new" "$CFG"
    """#

    /// Switches or imports an OpenCore boot theme on `initialEFI` (auto-mounting if needed,
    /// backing up `config.plist`, copying theme `.icns` + license docs, validating with `plutil -lint`,
    /// and swapping atomically).
    @discardableResult
    public static func installTheme(
        _ choice: OpenCoreThemeChoice,
        sourceFolder: URL? = nil,
        backgroundMode: ThemeBackgroundMode = .auto,
        on initialEFI: EFIPartition,
        backupRoot: URL = EFIUpdater.backupsRoot,
        log: @escaping Log
    ) throws -> OpenCoreThemeStatus {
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
        guard let mount = efi.mountPoint, let cfgURL = efi.configURL, fm.fileExists(atPath: cfgURL.path) else {
            throw EFIUpdateError.invalidArchive("EFI/OC/config.plist not found")
        }

        let work = fm.temporaryDirectory.appendingPathComponent("ThinkBookToolbox-theme-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: work) }

        var stagedThemeDir: URL?
        var targetThemeDir: URL?
        let backgroundColor: Data

        switch choice {
        case .goldenGate:
            backgroundColor = darkBackgroundColor

        case .tachibanaSherry:
            guard let bundled = bundledTachibanaSherryURL() else {
                throw ShellError(L("Bundled Tachibana Sherry theme files were not found in the app bundle."))
            }
            let staged = work.appendingPathComponent(tachibanaSherryName, isDirectory: true)
            let copied = try stageFilteredThemeFiles(from: bundled, to: staged)
            log(L("Prepared bundled Tachibana Sherry theme (%ld .icns files, GPL-3.0).", copied))
            stagedThemeDir = staged
            targetThemeDir = URL(fileURLWithPath: mount)
                .appendingPathComponent("EFI/OC/Resources/Image/Custom/\(tachibanaSherryName)", isDirectory: true)
            backgroundColor = tachibanaSherryBackgroundColor

        case .custom(let rawName):
            let cleanName = sanitizeThemeName(rawName)
            let destDir = URL(fileURLWithPath: mount)
                .appendingPathComponent("EFI/OC/Resources/Image/Custom/\(cleanName)", isDirectory: true)
            if let src = sourceFolder {
                let inspection = try inspectThemeFolder(at: src)
                let staged = work.appendingPathComponent(cleanName, isDirectory: true)
                let copied = try stageFilteredThemeFiles(from: src, to: staged)
                log(L("Prepared custom theme %@ (%ld .icns files).", cleanName, copied))
                stagedThemeDir = staged
                targetThemeDir = destDir
                backgroundColor = resolveBackgroundColor(mode: backgroundMode, sampledBGRA: inspection.sampledBGRA)
            } else {
                guard fm.fileExists(atPath: destDir.path), countICNS(in: destDir) > 0 else {
                    throw ShellError(L("Theme folder Custom/%@ not found on EFI.", cleanName))
                }
                let bgURL = destDir.appendingPathComponent("Background.icns")
                let sampled = fm.fileExists(atPath: bgURL.path) ? sampleTopLeftBGRA(at: bgURL) : nil
                backgroundColor = resolveBackgroundColor(mode: backgroundMode, sampledBGRA: sampled)
            }
        }

        let effectiveChoice: OpenCoreThemeChoice
        if case .custom(let rawName) = choice {
            effectiveChoice = .custom(name: sanitizeThemeName(rawName))
        } else {
            effectiveChoice = choice
        }

        let oldData = try Data(contentsOf: cfgURL)
        let originalHash = SHA256.hash(data: oldData).map { String(format: "%02x", $0) }.joined()
        let newData = try applyThemeConfig(effectiveChoice, backgroundColor: backgroundColor, to: oldData)

        let stagedCfg = work.appendingPathComponent("config.plist")
        try newData.write(to: stagedCfg, options: .atomic)
        try Shell.run("/usr/bin/plutil", ["-lint", stagedCfg.path])

        // Backup existing config.plist before modifying
        let volLabel = efi.volumeName.isEmpty ? efi.device : efi.volumeName
        let backup = uniqueBackupDirectory(in: backupRoot, suffix: "theme-\(volLabel)")
        try fm.createDirectory(at: backup, withIntermediateDirectories: true)
        try oldData.write(to: backup.appendingPathComponent("config.plist"), options: .atomic)
        log(L("Backed up config.plist to %@", backup.path))

        let scriptArgs = [
            cfgURL.path,
            stagedCfg.path,
            originalHash,
            stagedThemeDir?.path ?? "",
            targetThemeDir?.path ?? "",
        ]
        let ocDir = cfgURL.deletingLastPathComponent().path
        if fm.isWritableFile(atPath: ocDir) {
            try Shell.run("/bin/bash", ["-c", themeSwapScript, "--"] + scriptArgs, onLine: log)
        } else {
            try Shell.runAsAdmin(
                script: themeSwapScript,
                arguments: scriptArgs,
                prompt: "ThinkBook 16p G6 Toolbox needs administrator access to update the OpenCore boot theme on \(efi.device).",
                onLine: log
            )
        }

        UserDefaults.standard.set(effectiveChoice.pickerVariant, forKey: lastVariantDefaultsKey)
        let bgHex = hexRGB(fromBGRA: backgroundColor) ?? "#000000"
        log(L("Switched OpenCore boot theme to %@ (background %@). Restart to apply.", effectiveChoice.pickerVariant, bgHex))
        return readStatus(efi: efi)
    }

    // MARK: - Helpers

    private static func countICNS(in dir: URL) -> Int {
        guard let items = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return 0 }
        return items.filter { $0.lowercased().hasSuffix(".icns") && !$0.hasPrefix("._") }.count
    }

    private static func uniqueBackupDirectory(in root: URL, suffix: String) -> URL {
        let fm = FileManager.default
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmmss"
        f.locale = Locale(identifier: "en_US_POSIX")
        let base = "\(f.string(from: Date()))-\(suffix)"
        var candidate = root.appendingPathComponent(base, isDirectory: true)
        var n = 1
        while fm.fileExists(atPath: candidate.path) {
            candidate = root.appendingPathComponent("\(base)-\(n)", isDirectory: true)
            n += 1
        }
        return candidate
    }
}
