import Foundation
import CryptoKit

/// Status of the NullMoth RTX 5060 (Blackwell) Chrome video green-screen fix in
/// `/Library/GPUBundles/nvmtl/nvrm610.conf` (`nvidia-macos-driver` #472/#519).
///
/// Enabling `NVMTL_NO_NVDEC=1` and `NVMTL_NO_NVDEC_HEVC=1` (and removing legacy
/// `NVMTL_NVENCVT=`) disables NVDEC decoding while keeping Metal, 240 Hz and NVENC.
public struct NullMothNVDECFixStatus: Equatable, Sendable {
    public enum State: Equatable, Sendable {
        case notInstalled
        case fixed
        case legacyWorkaround
        case unfixed
        case unreadable(String)
    }

    public let state: State
    public let configPath: String
    public let hasNoNVDEC: Bool
    public let hasNoNVDECHEVC: Bool
    public let hasLegacyNVENCVT: Bool
    public let legacyNVENCVTLine: String?

    public init(
        state: State,
        configPath: String,
        hasNoNVDEC: Bool = false,
        hasNoNVDECHEVC: Bool = false,
        hasLegacyNVENCVT: Bool = false,
        legacyNVENCVTLine: String? = nil
    ) {
        self.state = state
        self.configPath = configPath
        self.hasNoNVDEC = hasNoNVDEC
        self.hasNoNVDECHEVC = hasNoNVDECHEVC
        self.hasLegacyNVENCVT = hasLegacyNVENCVT
        self.legacyNVENCVTLine = legacyNVENCVTLine
    }

    public var isInstalled: Bool {
        if case .notInstalled = state { return false }
        return true
    }

    public var isFixed: Bool {
        state == .fixed
    }

    public var canToggle: Bool {
        switch state {
        case .fixed, .legacyWorkaround, .unfixed: return true
        case .notInstalled, .unreadable: return false
        }
    }

    public var badgeText: String {
        switch state {
        case .notInstalled: return L("Not detected")
        case .fixed: return L("Fixed")
        case .legacyWorkaround: return L("Needs update")
        case .unfixed: return L("Unfixed")
        case .unreadable: return L("Unreadable")
        }
    }

    public var subtitle: String {
        switch state {
        case .notInstalled:
            return L("NullMoth nvrm610.conf not found at %@", configPath)
        case .fixed:
            return L("NVMTL_NO_NVDEC=1 & NVMTL_NO_NVDEC_HEVC=1 active in nvrm610.conf (disables NVDEC only; keeps Metal, 240 Hz & NVENC).")
        case .legacyWorkaround:
            let legacy = legacyNVENCVTLine ?? "NVMTL_NVENCVT=…"
            return L("Legacy %@ detected (can cause intermittent black screens). Turn on to replace it with NVMTL_NO_NVDEC=1 & NVMTL_NO_NVDEC_HEVC=1.", legacy)
        case .unfixed:
            return L("Recommended on RTX 5060 to fix Chrome video green screens (writes NVMTL_NO_NVDEC=1 & NVMTL_NO_NVDEC_HEVC=1 to nvrm610.conf).")
        case .unreadable(let msg):
            return msg
        }
    }

    public var summaryLine: String {
        switch state {
        case .notInstalled:
            return L("NullMoth nvrm610.conf not found")
        case .fixed:
            return "NVMTL_NO_NVDEC=1, NVMTL_NO_NVDEC_HEVC=1"
        case .legacyWorkaround:
            return L("Legacy %@ detected (update recommended)", legacyNVENCVTLine ?? "NVMTL_NVENCVT")
        case .unfixed:
            return L("Not applied (recommended on RTX 5060)")
        case .unreadable(let msg):
            return msg
        }
    }

    public static func read(at url: URL = NullMothConfig.defaultConfigURL) -> NullMothNVDECFixStatus {
        NullMothConfig.readStatus(at: url)
    }
}

public enum NullMothConfig {
    public static let defaultConfigURL = URL(fileURLWithPath: "/Library/GPUBundles/nvmtl/nvrm610.conf")

    public static func readStatus(at url: URL = defaultConfigURL) -> NullMothNVDECFixStatus {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else {
            return NullMothNVDECFixStatus(state: .notInstalled, configPath: url.path)
        }
        let content: String
        do {
            content = try String(contentsOf: url, encoding: .utf8)
        } catch {
            return NullMothNVDECFixStatus(state: .unreadable(error.localizedDescription), configPath: url.path)
        }
        return parseStatus(content, configPath: url.path)
    }

    public static func parseStatus(_ content: String, configPath: String = defaultConfigURL.path) -> NullMothNVDECFixStatus {
        var hasNoNVDEC = false
        var hasNoNVDECHEVC = false
        var legacyLine: String?

        let normalized = content.replacingOccurrences(of: "\r\n", with: "\n")
        for line in normalized.components(separatedBy: "\n") {
            guard let (key, value) = parseAssignment(line) else { continue }
            if key == "NVMTL_NO_NVDEC" && value == "1" {
                hasNoNVDEC = true
            } else if key == "NVMTL_NO_NVDEC_HEVC" && value == "1" {
                hasNoNVDECHEVC = true
            } else if key == "NVMTL_NVENCVT" {
                legacyLine = line.trimmingCharacters(in: .whitespaces)
            }
        }

        let hasLegacy = legacyLine != nil
        let state: NullMothNVDECFixStatus.State
        if hasNoNVDEC && hasNoNVDECHEVC && !hasLegacy {
            state = .fixed
        } else if hasLegacy {
            state = .legacyWorkaround
        } else {
            state = .unfixed
        }
        return NullMothNVDECFixStatus(
            state: state,
            configPath: configPath,
            hasNoNVDEC: hasNoNVDEC,
            hasNoNVDECHEVC: hasNoNVDECHEVC,
            hasLegacyNVENCVT: hasLegacy,
            legacyNVENCVTLine: legacyLine
        )
    }

    /// Transforms `nvrm610.conf` content while preserving unrelated keys, comments, and newline style.
    public static func transform(_ content: String, enabled: Bool) -> String {
        let newline = content.contains("\r\n") ? "\r\n" : "\n"
        let normalized = content.replacingOccurrences(of: "\r\n", with: "\n")
        var lines = normalized.components(separatedBy: "\n")
        if lines.last == "" { lines.removeLast() }

        var out: [String] = []
        for line in lines {
            if let (key, value) = parseAssignment(line) {
                if enabled {
                    if key == "NVMTL_NVENCVT" || key.hasPrefix("NVMTL_NO_NVDEC") {
                        continue
                    }
                } else {
                    if (key == "NVMTL_NO_NVDEC" || key == "NVMTL_NO_NVDEC_HEVC") && value == "1" {
                        continue
                    }
                }
            }
            out.append(line)
        }

        if enabled {
            out.append("NVMTL_NO_NVDEC=1")
            out.append("NVMTL_NO_NVDEC_HEVC=1")
        }

        return out.isEmpty ? "" : out.joined(separator: newline) + newline
    }

    private static let adminSwapScript = #"""
    set -euo pipefail
    CFG="$1"
    NEW_CFG="$2"
    WANT_HASH="$3"
    RESTART_DECODER="$4"

    if [ -L "$CFG" ]; then
      echo "Refusing to modify symlink $CFG." >&2
      exit 1
    fi
    GOT_HASH=$(/usr/bin/shasum -a 256 "$CFG" | /usr/bin/cut -d' ' -f1)
    if [ "$GOT_HASH" != "$WANT_HASH" ]; then
      echo "nvrm610.conf changed since it was read; aborting." >&2
      exit 1
    fi
    MODE=$(/usr/bin/stat -f '%Lp' "$CFG")
    UID_VAL=$(/usr/bin/stat -f '%u' "$CFG")
    GID_VAL=$(/usr/bin/stat -f '%g' "$CFG")
    TMP="$(/usr/bin/dirname "$CFG")/.nvrm610.conf.tbt-new.$$"
    trap 'rm -f "$TMP"' EXIT
    /usr/bin/install -o "$UID_VAL" -g "$GID_VAL" -m "$MODE" "$NEW_CFG" "$TMP"
    mv -f "$TMP" "$CFG"
    trap - EXIT
    if [ "$RESTART_DECODER" = "1" ]; then
      /usr/bin/killall VTDecoderXPCService 2>/dev/null || true
    fi
    """#

    private static let localSwapScript = #"""
    set -euo pipefail
    CFG="$1"
    NEW_CFG="$2"
    WANT_HASH="$3"
    RESTART_DECODER="$4"

    if [ -L "$CFG" ]; then
      echo "Refusing to modify symlink $CFG." >&2
      exit 1
    fi
    GOT_HASH=$(/usr/bin/shasum -a 256 "$CFG" | /usr/bin/cut -d' ' -f1)
    if [ "$GOT_HASH" != "$WANT_HASH" ]; then
      echo "nvrm610.conf changed since it was read; aborting." >&2
      exit 1
    fi
    MODE=$(/usr/bin/stat -f '%Lp' "$CFG")
    TMP="$(/usr/bin/dirname "$CFG")/.nvrm610.conf.tbt-new.$$"
    trap 'rm -f "$TMP"' EXIT
    /usr/bin/install -m "$MODE" "$NEW_CFG" "$TMP"
    mv -f "$TMP" "$CFG"
    trap - EXIT
    if [ "$RESTART_DECODER" = "1" ]; then
      /usr/bin/killall VTDecoderXPCService 2>/dev/null || true
    fi
    """#

    /// Safely toggles the RTX 5060 video green-screen fix in `nvrm610.conf`.
    /// Backs up the existing file first, verifies its SHA-256 before atomically replacing it,
    /// preserves file ownership/permissions, and restarts `VTDecoderXPCService`.
    @discardableResult
    public static func setNVDECFix(
        _ enabled: Bool,
        at url: URL = defaultConfigURL,
        backupRoot: URL = EFIUpdater.backupsRoot,
        restartDecoder: Bool = true,
        log: @escaping Log
    ) throws -> NullMothNVDECFixStatus {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else {
            throw ShellError(L("NullMoth nvrm610.conf not found at %@", url.path))
        }
        let attrs = try fm.attributesOfItem(atPath: url.path)
        if attrs[.type] as? FileAttributeType == .typeSymbolicLink {
            throw ShellError(L("Refusing to modify symlink %@.", url.path))
        }

        let oldData = try Data(contentsOf: url)
        guard let oldContent = String(data: oldData, encoding: .utf8) else {
            throw ShellError(L("Could not decode %@ as UTF-8.", url.path))
        }
        let originalHash = SHA256.hash(data: oldData).map { String(format: "%02x", $0) }.joined()
        let current = parseStatus(oldContent, configPath: url.path)

        if enabled && current.state == .fixed {
            log(L("RTX 5060 video green-screen fix is already enabled in nvrm610.conf."))
            return current
        }
        if !enabled && !current.hasNoNVDEC && !current.hasNoNVDECHEVC {
            log(L("RTX 5060 video green-screen fix is already disabled in nvrm610.conf."))
            return current
        }

        let newContent = transform(oldContent, enabled: enabled)
        let newData = Data(newContent.utf8)

        let work = fm.temporaryDirectory
            .appendingPathComponent("ThinkBookToolbox-nvrm-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: work) }
        let staged = work.appendingPathComponent("nvrm610.conf")
        try newData.write(to: staged, options: .atomic)

        let backupDir = uniqueBackupDirectory(in: backupRoot)
        try fm.createDirectory(at: backupDir, withIntermediateDirectories: true)
        try oldData.write(to: backupDir.appendingPathComponent("nvrm610.conf"), options: .atomic)
        log(L("Backed up nvrm610.conf to %@", backupDir.path))

        let restartFlag = restartDecoder ? "1" : "0"
        let dirWritable = fm.isWritableFile(atPath: url.deletingLastPathComponent().path)
        let fileWritable = fm.isWritableFile(atPath: url.path)
        if dirWritable && fileWritable {
            try Shell.run("/bin/bash", ["-c", localSwapScript, "--", url.path, staged.path, originalHash, restartFlag], onLine: log)
        } else {
            try Shell.runAsAdmin(
                script: adminSwapScript,
                arguments: [url.path, staged.path, originalHash, restartFlag],
                prompt: "ThinkBook 16p G6 Toolbox needs administrator access to update NullMoth nvrm610.conf.",
                onLine: log
            )
        }

        let updated = parseStatus(newContent, configPath: url.path)
        if enabled {
            log(L("Enabled RTX 5060 video green-screen fix in nvrm610.conf. Press Cmd+Q to restart your browser."))
        } else {
            log(L("Restored default nvrm610.conf settings. Press Cmd+Q to restart your browser."))
        }
        return updated
    }

    static func parseAssignment(_ line: String) -> (key: String, value: String)? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("#"),
              let eq = trimmed.firstIndex(of: "=") else { return nil }
        let key = trimmed[..<eq].trimmingCharacters(in: .whitespaces)
        guard !key.isEmpty else { return nil }
        let value = trimmed[trimmed.index(after: eq)...].trimmingCharacters(in: .whitespaces)
        return (key, value)
    }

    private static func uniqueBackupDirectory(in backupRoot: URL) -> URL {
        let fm = FileManager.default
        let base = "\(timestamp())-nvrm610"
        var candidate = backupRoot.appendingPathComponent(base, isDirectory: true)
        var counter = 1
        while fm.fileExists(atPath: candidate.path) {
            candidate = backupRoot.appendingPathComponent("\(base)-\(counter)", isDirectory: true)
            counter += 1
        }
        return candidate
    }

    private static func timestamp() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmmss"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f.string(from: Date())
    }
}
