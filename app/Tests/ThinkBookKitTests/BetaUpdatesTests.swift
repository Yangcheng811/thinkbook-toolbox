import XCTest
@testable import ThinkBookKit

final class BetaUpdatesTests: XCTestCase {
    func testAppVersionOrdering() {
        XCTAssertTrue(Updater.isNewer("3.1.3-beta.1", than: "3.1.2"))
        XCTAssertTrue(Updater.isNewer("v3.1.3-beta.2", than: "3.1.3-beta.1"))
        XCTAssertTrue(Updater.isNewer("3.1.3-beta.10", than: "3.1.3-beta.9"))
        XCTAssertTrue(Updater.isNewer("3.1.3", than: "3.1.3-beta.2"))
        XCTAssertTrue(Updater.isNewer("3.1.3.1", than: "3.1.3"))
        XCTAssertTrue(Updater.isNewer("3.1.4", than: "3.1.3.1"))
        XCTAssertTrue(Updater.isNewer("3.1.3.1", than: "3.1.3.1-beta.1"))
        XCTAssertFalse(Updater.isNewer("3.1.3", than: "3.1.3.1"))
        XCTAssertFalse(Updater.isNewer("3.1.3-beta.2", than: "3.1.3"))
        XCTAssertFalse(Updater.isNewer("v3.1.3", than: "3.1.3"))
        XCTAssertTrue(Updater.isPrereleaseVersion("v3.1.3-beta.1"))
        XCTAssertFalse(Updater.isPrereleaseVersion("v3.1.3"))
    }

    func testSelectBestAppRelease() {
        func makeItem(_ tag: String, pre: Bool = false, draft: Bool = false, withSHA: Bool = true) -> [String: Any] {
            let ver = tag.trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
            var assets: [[String: Any]] = [
                ["name": "ThinkBookToolbox-\(ver).dmg", "browser_download_url": "https://example.com/\(ver).dmg"]
            ]
            if withSHA {
                assets.append(["name": "ThinkBookToolbox-\(ver).dmg.sha256", "browser_download_url": "https://example.com/\(ver).sha256"])
            }
            return [
                "tag_name": tag,
                "prerelease": pre,
                "draft": draft,
                "body": "Notes for \(tag)",
                "assets": assets,
            ]
        }

        let items: [[String: Any]] = [
            makeItem("v3.1.4-beta.1", pre: true, draft: true),     // draft -> must skip
            makeItem("v3.1.3-beta.3", pre: true, withSHA: false),  // missing sha256 -> must skip
            makeItem("v3.1.3-beta.2", pre: true),
            makeItem("v3.1.3-beta.1", pre: true),
            makeItem("v3.1.2", pre: false),
        ]

        // Stable-only from 3.1.2 -> nil (ignores betas)
        XCTAssertNil(Updater.selectBestRelease(from: items, currentVersion: "3.1.2", includeBetas: false))
        // Stable-only from 3.1.1 -> 3.1.2 (stable)
        let stable = Updater.selectBestRelease(from: items, currentVersion: "3.1.1", includeBetas: false)
        XCTAssertEqual(stable?.version, "3.1.2")
        XCTAssertEqual(stable?.isPrerelease, false)

        // With betas from 3.1.2 -> 3.1.3-beta.2 (skips draft 3.1.4-beta.1 & asset-less 3.1.3-beta.3)
        let beta = Updater.selectBestRelease(from: items, currentVersion: "3.1.2", includeBetas: true)
        XCTAssertEqual(beta?.version, "3.1.3-beta.2")
        XCTAssertEqual(beta?.isPrerelease, true)

        // When 3.1.3 stable arrives, stable beats 3.1.3-beta.2 even with betas enabled
        let withStable = items + [makeItem("v3.1.3", pre: false)]
        let winner = Updater.selectBestRelease(from: withStable, currentVersion: "3.1.3-beta.2", includeBetas: true)
        XCTAssertEqual(winner?.version, "3.1.3")
        XCTAssertEqual(winner?.isPrerelease, false)
    }

    func testParseAtomEntries() {
        let xml = """
        <feed>
          <entry>
            <link href="https://github.com/Yangcheng811/thinkbook-toolbox/releases/tag/v3.1.3-beta.1"/>
            <content type="html">&lt;p&gt;Beta release notes&lt;/p&gt;</content>
          </entry>
          <entry>
            <link href="https://github.com/Yangcheng811/thinkbook-toolbox/releases/tag/v3.1.2"/>
            <content type="html">&lt;ul&gt;&lt;li&gt;Stable item&lt;/li&gt;&lt;/ul&gt;</content>
          </entry>
        </feed>
        """
        let entries = Updater.parseAtomEntries(xml)
        XCTAssertEqual(entries.count, 2)
        XCTAssertEqual(entries[0].tag, "v3.1.3-beta.1")
        XCTAssertEqual(entries[0].version, "3.1.3-beta.1")
        XCTAssertEqual(entries[0].notes, "Beta release notes")
        XCTAssertEqual(entries[1].tag, "v3.1.2")
        XCTAssertEqual(entries[1].notes, "• Stable item")
    }

    func testEFIVersionOrderingAndHybridPrereleases() {
        XCTAssertEqual(EFIUpdater.comparableVersion("v1.0.4-igpu"), "1.0.4")
        XCTAssertEqual(EFIUpdater.comparableVersion("v1.0.4-igpu-beta"), "1.0.4-beta")
        XCTAssertEqual(EFIUpdater.comparableVersion("v1.0.4-igpu-beta.2"), "1.0.4-beta.2")
        XCTAssertEqual(EFIUpdater.comparableVersion("v1.2.4-beta"), "1.2.4-beta")

        XCTAssertFalse(Updater.isPrereleaseVersion(EFIUpdater.comparableVersion("v1.0.3-igpu")))
        XCTAssertTrue(Updater.isPrereleaseVersion(EFIUpdater.comparableVersion("v1.0.4-igpu-beta")))

        // Hybrid chain: 1.0.4-igpu > 1.0.4-igpu-beta.2 > 1.0.4-igpu-beta > 1.0.3-igpu
        XCTAssertTrue(EFIUpdater.isNewer("1.0.4-igpu", than: "1.0.4-igpu-beta.2"))
        XCTAssertTrue(EFIUpdater.isNewer("1.0.4-igpu-beta.2", than: "1.0.4-igpu-beta"))
        XCTAssertTrue(EFIUpdater.isNewer("1.0.4-igpu-beta", than: "1.0.3-igpu"))
        XCTAssertFalse(EFIUpdater.isNewer("1.0.4-igpu-beta", than: "1.0.4-igpu"))
        XCTAssertFalse(EFIUpdater.isNewer("1.0.3-igpu", than: "1.0.4-igpu-beta"))

        // Discrete chain: 1.2.4 > 1.2.4-beta.2 > 1.2.4-beta > 1.2.3
        XCTAssertTrue(EFIUpdater.isNewer("1.2.4", than: "1.2.4-beta.2"))
        XCTAssertTrue(EFIUpdater.isNewer("1.2.4-beta.2", than: "1.2.4-beta"))
        XCTAssertTrue(EFIUpdater.isNewer("1.2.4-beta", than: "1.2.3"))
    }

    func testEFISelectLatestAndDeprecatedFiltering() {
        func rel(_ tag: String, ch: EFIChannel, pre: Bool = false, dep: Bool = false) -> EFIRelease {
            EFIRelease(
                tag: tag,
                version: EFIUpdater.normalizeVersion(tag),
                channel: ch,
                isPrerelease: pre,
                isDeprecated: dep,
                notes: "",
                publishedAt: nil,
                publishedDate: nil,
                zipURL: URL(string: "https://example.com/\(tag).zip")!,
                zipName: "\(tag).zip",
                zipSize: 0,
                expectedSHA256: nil,
                expectedEFITreeSHA256: nil,
                sha256AssetURL: nil,
                htmlURL: URL(string: "https://example.com/\(tag)")!
            )
        }

        let discrete = [
            rel("v9.9.9-alpha", ch: .discrete, pre: true, dep: true),
            rel("v1.2.4-beta", ch: .discrete, pre: true, dep: false),
            rel("v1.2.3", ch: .discrete, pre: false, dep: false),
            rel("v0.3.1-alpha", ch: .discrete, pre: true, dep: true),
        ]
        XCTAssertEqual(EFIUpdater.selectLatest(from: discrete, includeBetas: false)?.tag, "v1.2.3")
        XCTAssertEqual(EFIUpdater.selectLatest(from: discrete, includeBetas: true)?.tag, "v1.2.4-beta")

        let hybrid = [
            rel("v1.0.4-igpu-beta", ch: .hybrid, pre: true, dep: false),
            rel("v1.0.3-igpu", ch: .hybrid, pre: false, dep: false),
        ]
        XCTAssertEqual(EFIUpdater.selectLatest(from: hybrid, includeBetas: false)?.tag, "v1.0.3-igpu")
        XCTAssertEqual(EFIUpdater.selectLatest(from: hybrid, includeBetas: true)?.tag, "v1.0.4-igpu-beta")
    }

    func testLocalResolvedVersionTagBetaPatterns() {
        func tag(for name: String) -> String {
            LocalEFIVerification(
                fileURL: URL(fileURLWithPath: "/tmp/\(name)"),
                fileName: name,
                fileSize: 0,
                actualSHA256: "",
                actualEFITreeSHA256: nil,
                checksumStatus: .unverified,
                structureValid: true,
                structureError: nil,
                detectedChannel: nil,
                kextCount: 0
            ).resolvedVersionTag
        }
        XCTAssertEqual(tag(for: "ThinkBook-16p-2025-EFI-v1.2.4-beta.zip"), "v1.2.4-beta")
        XCTAssertEqual(tag(for: "ThinkBook-16p-2025-EFI-v1.0.4-igpu-beta.zip"), "v1.0.4-igpu-beta")
        XCTAssertEqual(tag(for: "ThinkBook-16p-2025-EFI-v1.0.4-igpu-beta.2.zip"), "v1.0.4-igpu-beta.2")
        XCTAssertEqual(tag(for: "ThinkBook-16p-2025-EFI-v1.2.3.zip"), "v1.2.3")
        XCTAssertEqual(tag(for: "ThinkBook-16p-2025-EFI-v1.0.3-igpu.zip"), "v1.0.3-igpu")
    }
}
