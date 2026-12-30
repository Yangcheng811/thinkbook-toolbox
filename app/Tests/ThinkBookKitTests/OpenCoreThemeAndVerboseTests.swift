import XCTest
@testable import ThinkBookKit

final class OpenCoreThemeAndVerboseTests: XCTestCase {
    private func sampleConfig(
        bootArgs: String = "debug=0x100 keepsyms=1 -vi2c-force-polling",
        includeBootArgsDelete: Bool = false,
        pickerVariant: String = "Acidanthera\\GoldenGate",
        pickerAttributes: Int = 17,
        bgColor: Data = OpenCoreTheme.darkBackgroundColor,
        vendorBgColor: Data? = OpenCoreTheme.darkBackgroundColor
    ) throws -> Data {
        var delDict: [String: Any] = [:]
        if includeBootArgsDelete {
            delDict["7C436110-AB2A-4BBB-A880-FE41995C9F82"] = ["boot-args"]
        }
        var addDict: [String: Any] = [
            "4D1EDE05-38C7-4A6A-9CC6-4BCCA8B38C14": [
                "DefaultBackgroundColor": bgColor
            ],
            "7C436110-AB2A-4BBB-A880-FE41995C9F82": [
                "boot-args": bootArgs,
                "prev-lang:kbd": Data("zh-Hans:252".utf8),
            ],
        ]
        if let vendorBgColor {
            addDict[OpenCoreTheme.openCoreVendorNVRAMGuid] = [
                "background-color": vendorBgColor
            ]
        }
        let cfg: [String: Any] = [
            "Misc": [
                "Boot": [
                    "PickerMode": "External",
                    "PickerVariant": pickerVariant,
                    "PickerAttributes": pickerAttributes,
                ]
            ],
            "NVRAM": [
                "Add": addDict,
                "Delete": delDict,
            ],
            "PlatformInfo": [
                "Generic": [
                    "SystemProductName": "MacBookPro16,1",
                    "SystemSerialNumber": "C02TEST12345",
                    "MLB": "C02TESTMLB0000001",
                    "SystemUUID": "11111111-2222-3333-4444-555555555555",
                    "ROM": Data([0x11, 0x22, 0x33, 0x44, 0x55, 0x66]),
                ]
            ],
        ]
        return try PropertyListSerialization.data(fromPropertyList: cfg, format: .xml, options: 0)
    }

    func testVerboseBootAddsDeleteEntryAndDoesNotEarlyReturnWhenMissing() throws {
        // Case 1: boot-args already lacks -v, but NVRAM -> Delete is missing "boot-args"
        // Must NOT early-return; must inject "boot-args" into Delete so OpenCore overwrites physical NVRAM.
        let initial = try sampleConfig(bootArgs: "debug=0x100 -vi2c-force-polling", includeBootArgsDelete: false)
        let resOff = try EFIUpdater.applyVerboseBoot(false, to: initial)
        XCTAssertTrue(resOff.changed)
        XCTAssertFalse(EFIUpdater.hasVerboseFlag(resOff.bootArgs))
        let plistOff = try PropertyListSerialization.propertyList(from: resOff.data, format: nil) as! [String: Any]
        let delOff = ((plistOff["NVRAM"] as? [String: Any])?["Delete"] as? [String: Any])?["7C436110-AB2A-4BBB-A880-FE41995C9F82"] as? [String]
        XCTAssertEqual(delOff, ["boot-args"])

        // Case 2: now both state and Delete match -> idempotent early return
        let resNoop = try EFIUpdater.applyVerboseBoot(false, to: resOff.data)
        XCTAssertFalse(resNoop.changed)

        // Case 3: enabling -v prepends -v and preserves -vi2c-force-polling + Delete entry (no duplicate)
        let resOn = try EFIUpdater.applyVerboseBoot(true, to: resOff.data)
        XCTAssertTrue(resOn.changed)
        XCTAssertTrue(EFIUpdater.hasVerboseFlag(resOn.bootArgs))
        XCTAssertTrue(resOn.bootArgs.contains("-vi2c-force-polling"))
        let plistOn = try PropertyListSerialization.propertyList(from: resOn.data, format: nil) as! [String: Any]
        let delOn = ((plistOn["NVRAM"] as? [String: Any])?["Delete"] as? [String: Any])?["7C436110-AB2A-4BBB-A880-FE41995C9F82"] as? [String]
        XCTAssertEqual(delOn, ["boot-args"])

        // Case 4: disabling -v removes exact -v without touching -vi2c-force-polling
        let resBackOff = try EFIUpdater.applyVerboseBoot(false, to: resOn.data)
        XCTAssertTrue(resBackOff.changed)
        XCTAssertFalse(EFIUpdater.hasVerboseFlag(resBackOff.bootArgs))
        XCTAssertTrue(resBackOff.bootArgs.contains("-vi2c-force-polling"))
    }

    func testApplyThemeTachibanaSherryAndGoldenGate() throws {
        let initial = try sampleConfig(pickerVariant: "Acidanthera\\GoldenGate", pickerAttributes: 17)

        // Switch to Tachibana Sherry
        let sherryData = try OpenCoreTheme.applyThemeConfig(
            .tachibanaSherry,
            backgroundColor: OpenCoreTheme.tachibanaSherryBackgroundColor,
            to: initial
        )
        let sherryCfg = try PropertyListSerialization.propertyList(from: sherryData, format: nil) as! [String: Any]
        let boot = (sherryCfg["Misc"] as? [String: Any])?["Boot"] as? [String: Any]
        XCTAssertEqual(boot?["PickerMode"] as? String, "External")
        XCTAssertEqual(boot?["PickerVariant"] as? String, "Custom\\TachibanaSherry")
        XCTAssertEqual((boot?["PickerAttributes"] as? NSNumber)?.intValue, 145) // 17 | 128

        let ocGuid = OpenCoreTheme.openCoreNVRAMGuid
        let vendorGuid = OpenCoreTheme.openCoreVendorNVRAMGuid
        let bgAdd = (((sherryCfg["NVRAM"] as? [String: Any])?["Add"] as? [String: Any])?[ocGuid] as? [String: Any])?["DefaultBackgroundColor"] as? Data
        let vendorBgAdd = (((sherryCfg["NVRAM"] as? [String: Any])?["Add"] as? [String: Any])?[vendorGuid] as? [String: Any])?["background-color"] as? Data
        XCTAssertEqual(bgAdd, OpenCoreTheme.tachibanaSherryBackgroundColor)
        XCTAssertEqual(vendorBgAdd, OpenCoreTheme.tachibanaSherryBackgroundColor)
        XCTAssertEqual(OpenCoreTheme.readBackgroundColor(from: sherryCfg), OpenCoreTheme.tachibanaSherryBackgroundColor)
        XCTAssertEqual(OpenCoreTheme.hexRGB(fromBGRA: bgAdd!), "#EEF4FB")
        XCTAssertTrue(OpenCoreTheme.isLightBGRA(bgAdd!))

        let bgDel = ((sherryCfg["NVRAM"] as? [String: Any])?["Delete"] as? [String: Any])?[ocGuid] as? [String]
        let vendorBgDel = ((sherryCfg["NVRAM"] as? [String: Any])?["Delete"] as? [String: Any])?[vendorGuid] as? [String]
        XCTAssertEqual(bgDel, ["DefaultBackgroundColor"])
        XCTAssertEqual(vendorBgDel, ["background-color"])

        // SMBIOS must remain completely untouched
        let gen = ((sherryCfg["PlatformInfo"] as? [String: Any])?["Generic"] as? [String: Any])
        XCTAssertEqual(gen?["SystemSerialNumber"] as? String, "C02TEST12345")

        // Switch back to GoldenGate
        let defaultData = try OpenCoreTheme.applyThemeConfig(
            .goldenGate,
            backgroundColor: OpenCoreTheme.darkBackgroundColor,
            to: sherryData
        )
        let defaultCfg = try PropertyListSerialization.propertyList(from: defaultData, format: nil) as! [String: Any]
        let defaultBoot = (defaultCfg["Misc"] as? [String: Any])?["Boot"] as? [String: Any]
        XCTAssertEqual(defaultBoot?["PickerVariant"] as? String, "Acidanthera\\GoldenGate")
        let defaultBg = (((defaultCfg["NVRAM"] as? [String: Any])?["Add"] as? [String: Any])?[ocGuid] as? [String: Any])?["DefaultBackgroundColor"] as? Data
        let defaultVendorBg = (((defaultCfg["NVRAM"] as? [String: Any])?["Add"] as? [String: Any])?[vendorGuid] as? [String: Any])?["background-color"] as? Data
        XCTAssertEqual(defaultBg, OpenCoreTheme.darkBackgroundColor)
        XCTAssertEqual(defaultVendorBg, OpenCoreTheme.darkBackgroundColor)
        let defaultDel = ((defaultCfg["NVRAM"] as? [String: Any])?["Delete"] as? [String: Any])?[ocGuid] as? [String]
        let defaultVendorDel = ((defaultCfg["NVRAM"] as? [String: Any])?["Delete"] as? [String: Any])?[vendorGuid] as? [String]
        XCTAssertEqual(defaultDel, ["DefaultBackgroundColor"])
        XCTAssertEqual(defaultVendorDel, ["background-color"])
    }

    func testBackgroundColorReadPrecedenceAndUpgradeAutoHeal() throws {
        // 1. readBackgroundColor follows OpenCore.efi: 4D1FDA02:background-color overrides 4D1EDE05:DefaultBackgroundColor
        let conflictedData = try sampleConfig(
            pickerVariant: "Custom\\TachibanaSherry",
            bgColor: OpenCoreTheme.tachibanaSherryBackgroundColor,
            vendorBgColor: OpenCoreTheme.darkBackgroundColor
        )
        let conflictedCfg = try PropertyListSerialization.propertyList(from: conflictedData, format: nil) as! [String: Any]
        XCTAssertEqual(OpenCoreTheme.readBackgroundColor(from: conflictedCfg), OpenCoreTheme.darkBackgroundColor)

        // 2. Fallback to 4D1EDE05:DefaultBackgroundColor when 4D1FDA02:background-color is absent
        let fallbackData = try sampleConfig(
            pickerVariant: "Custom\\TachibanaSherry",
            bgColor: OpenCoreTheme.tachibanaSherryBackgroundColor,
            vendorBgColor: nil
        )
        let fallbackCfg = try PropertyListSerialization.propertyList(from: fallbackData, format: nil) as! [String: Any]
        XCTAssertEqual(OpenCoreTheme.readBackgroundColor(from: fallbackCfg), OpenCoreTheme.tachibanaSherryBackgroundColor)

        // 3. preservedBackgroundColor heals legacy configs where stale 4D1FDA02=00000000 coexisted with light DefaultBackgroundColor
        XCTAssertEqual(OpenCoreTheme.preservedBackgroundColor(from: conflictedCfg), OpenCoreTheme.tachibanaSherryBackgroundColor)

        // 4. Custom non-zero 4D1FDA02 wins over DefaultBackgroundColor; dark-only custom theme preserves 00000000
        let customLight = Data([0xE0, 0xF0, 0xF8, 0x00])
        let vendorOnlyData = try sampleConfig(
            pickerVariant: "Custom\\MyTheme",
            bgColor: OpenCoreTheme.darkBackgroundColor,
            vendorBgColor: customLight
        )
        let vendorOnlyCfg = try PropertyListSerialization.propertyList(from: vendorOnlyData, format: nil) as! [String: Any]
        XCTAssertEqual(OpenCoreTheme.preservedBackgroundColor(from: vendorOnlyCfg), customLight)

        let darkCustomData = try sampleConfig(
            pickerVariant: "Custom\\BsxImacPurple",
            bgColor: OpenCoreTheme.darkBackgroundColor,
            vendorBgColor: OpenCoreTheme.darkBackgroundColor
        )
        let darkCustomCfg = try PropertyListSerialization.propertyList(from: darkCustomData, format: nil) as! [String: Any]
        XCTAssertEqual(OpenCoreTheme.preservedBackgroundColor(from: darkCustomCfg), OpenCoreTheme.darkBackgroundColor)
    }

    func testMergePersonalSettingsPreservesThemeAndVerboseDelete() throws {
        // Simulate legacy user config where DefaultBackgroundColor is light FBF4EE00 while stale 4D1FDA02:background-color is 00000000
        let existing = try sampleConfig(
            bootArgs: "-v debug=0x100",
            includeBootArgsDelete: true,
            pickerVariant: "Custom\\TachibanaSherry",
            pickerAttributes: 145,
            bgColor: OpenCoreTheme.tachibanaSherryBackgroundColor,
            vendorBgColor: OpenCoreTheme.darkBackgroundColor
        )
        let incoming = try sampleConfig(
            bootArgs: "debug=0x100 keepsyms=1",
            includeBootArgsDelete: false,
            pickerVariant: "Acidanthera\\GoldenGate",
            pickerAttributes: 17,
            bgColor: OpenCoreTheme.darkBackgroundColor,
            vendorBgColor: OpenCoreTheme.darkBackgroundColor
        )

        var logs: [String] = []
        let mergedData = try EFIUpdater.mergePersonalSettings(newConfigData: incoming, existingConfigData: existing) { logs.append($0) }
        let merged = try PropertyListSerialization.propertyList(from: mergedData, format: nil) as! [String: Any]

        let boot = (merged["Misc"] as? [String: Any])?["Boot"] as? [String: Any]
        XCTAssertEqual(boot?["PickerVariant"] as? String, "Custom\\TachibanaSherry")
        XCTAssertEqual((boot?["PickerAttributes"] as? NSNumber)?.intValue, 145)

        let nv = merged["NVRAM"] as? [String: Any]
        let ocGuid = OpenCoreTheme.openCoreNVRAMGuid
        let vendorGuid = OpenCoreTheme.openCoreVendorNVRAMGuid
        let bg = ((nv?["Add"] as? [String: Any])?[ocGuid] as? [String: Any])?["DefaultBackgroundColor"] as? Data
        let vendorBg = ((nv?["Add"] as? [String: Any])?[vendorGuid] as? [String: Any])?["background-color"] as? Data
        XCTAssertEqual(bg, OpenCoreTheme.tachibanaSherryBackgroundColor)
        XCTAssertEqual(vendorBg, OpenCoreTheme.tachibanaSherryBackgroundColor)
        let ocDel = (nv?["Delete"] as? [String: Any])?[ocGuid] as? [String]
        let vendorDel = (nv?["Delete"] as? [String: Any])?[vendorGuid] as? [String]
        XCTAssertEqual(ocDel, ["DefaultBackgroundColor"])
        XCTAssertEqual(vendorDel, ["background-color"])

        let appleGuid = "7C436110-AB2A-4BBB-A880-FE41995C9F82"
        let args = ((nv?["Add"] as? [String: Any])?[appleGuid] as? [String: Any])?["boot-args"] as? String ?? ""
        XCTAssertTrue(EFIUpdater.hasVerboseFlag(args))
        let appleDel = (nv?["Delete"] as? [String: Any])?[appleGuid] as? [String]
        XCTAssertEqual(appleDel, ["boot-args"])
    }

    func testSanitizeThemeNameAndBackgroundResolution() {
        XCTAssertEqual(OpenCoreTheme.sanitizeThemeName("My Cool Theme! (v2)"), "My_Cool_Theme_v2")
        XCTAssertEqual(OpenCoreTheme.sanitizeThemeName("___"), "CustomTheme")
        XCTAssertEqual(OpenCoreTheme.resolveBackgroundColor(mode: .dark, sampledBGRA: OpenCoreTheme.tachibanaSherryBackgroundColor),
                       OpenCoreTheme.darkBackgroundColor)
        XCTAssertEqual(OpenCoreTheme.resolveBackgroundColor(mode: .light, sampledBGRA: OpenCoreTheme.darkBackgroundColor),
                       OpenCoreTheme.defaultLightBackgroundColor)
        XCTAssertEqual(OpenCoreTheme.resolveBackgroundColor(mode: .auto, sampledBGRA: OpenCoreTheme.tachibanaSherryBackgroundColor),
                       OpenCoreTheme.tachibanaSherryBackgroundColor)
    }

    func testLocalThemeLibraryCatalogAndPreviewLoading() throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("tbt-lib-\(UUID().uuidString)", isDirectory: true)
        let libRoot = tmp.appendingPathComponent("Themes", isDirectory: true)
        let srcFolder = tmp.appendingPathComponent("Sakura Theme!", isDirectory: true)
        try fm.createDirectory(at: srcFolder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }

        if let bundled = OpenCoreTheme.bundledTachibanaSherryURL() {
            try fm.copyItem(at: bundled.appendingPathComponent("Background.icns"),
                            to: srcFolder.appendingPathComponent("Background.icns"))
            try fm.copyItem(at: bundled.appendingPathComponent("Apple.icns"),
                            to: srcFolder.appendingPathComponent("Apple.icns"))
            try Data("nope".utf8).write(to: srcFolder.appendingPathComponent("Bad.efi"))

            let imported = try OpenCoreTheme.importToLocalLibrary(
                from: srcFolder,
                backgroundMode: .auto,
                libraryRoot: libRoot
            )
            XCTAssertEqual(imported.title, "Sakura_Theme")
            XCTAssertEqual(imported.icnsCount, 2)
            XCTAssertTrue(imported.isLightBackground)
            XCTAssertNotNil(imported.previewImageURL)
            XCTAssertNotNil(imported.previewImageURL.flatMap { OpenCoreTheme.loadPreviewCGImage(at: $0) })
            XCTAssertFalse(fm.fileExists(atPath: libRoot.appendingPathComponent("Sakura_Theme/Bad.efi").path))

            let items = OpenCoreTheme.catalog(efi: nil, libraryRoot: libRoot)
            XCTAssertEqual(items.count, 3)
            XCTAssertTrue(items.contains { $0.choice == .goldenGate })
            XCTAssertTrue(items.contains { $0.choice == .tachibanaSherry })
            XCTAssertTrue(items.contains { $0.choice == .custom(name: "Sakura_Theme") })

            try OpenCoreTheme.updateLocalThemeBackgroundMode(named: "Sakura_Theme", mode: .dark, libraryRoot: libRoot)
            let updated = OpenCoreTheme.catalog(efi: nil, libraryRoot: libRoot).first { $0.title == "Sakura_Theme" }
            XCTAssertEqual(updated?.backgroundMode, .dark)
            XCTAssertEqual(updated?.isLightBackground, false)

            try OpenCoreTheme.removeLocalTheme(named: "Sakura_Theme", libraryRoot: libRoot)
            XCTAssertEqual(OpenCoreTheme.catalog(efi: nil, libraryRoot: libRoot).count, 2)
        }
    }

    func testBundledThemeStudioHelperResolution() throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("tbt-studio-\(UUID().uuidString)", isDirectory: true)
        let fakeApp = tmp.appendingPathComponent("ThinkBookToolbox.app", isDirectory: true)
        let helperContents = fakeApp
            .appendingPathComponent("Contents/Helpers/\(OpenCoreTheme.themeStudioAppName)/Contents", isDirectory: true)
        try fm.createDirectory(at: helperContents, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }

        try Data("<plist/>".utf8).write(to: helperContents.appendingPathComponent("Info.plist"))

        let resolved = OpenCoreTheme.bundledThemeStudioURL(bundleURL: fakeApp)
        XCTAssertEqual(
            resolved?.standardizedFileURL.path,
            fakeApp.appendingPathComponent("Contents/Helpers/\(OpenCoreTheme.themeStudioAppName)").standardizedFileURL.path
        )
    }
}
