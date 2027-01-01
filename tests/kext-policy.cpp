// Checks ThinkBookVPC's argument allow-list on the build machine (no kernel needed).
//   c++ -std=c++17 -Wall -Wextra -Werror tests/kext-policy.cpp -o /tmp/kext-policy && /tmp/kext-policy
#include "../kext/ThinkBookVPCPolicy.hpp"
#include <cstdio>
#include <cstdlib>
#include <initializer_list>

static int failures = 0;
static void expect(bool ok, const char *what, uint32_t method, uint32_t arg) {
    if (!ok) { std::printf("FAIL: %s method %u arg 0x%x\n", what, method, arg); failures++; }
}
static void allow(uint32_t m, std::initializer_list<uint32_t> args) {
    for (uint32_t a : args) expect(argumentAllowed(m, a), "should allow", m, a);
}
static void deny(uint32_t m, std::initializer_list<uint32_t> args) {
    for (uint32_t a : args) expect(!argumentAllowed(m, a), "should refuse", m, a);
}

int main() {
    // Getters ignore their argument.
    allow(kTBMethodGBMD, {0, 1, 0xFFFFFFFF});
    allow(kTBMethodHALS, {0, 0xFFFFFFFF});

    // Conservation 3/5, rapid charge 7/8. Nothing else (e.g. battery calibration).
    allow(kTBMethodSBMC, {3, 5, 7, 8});
    deny(kTBMethodSBMC, {0, 1, 2, 4, 6, 9, 0x13, 0xFFFFFFFF});

    // Keyboard light 8/9, always-on USB A/B, Fn lock E/F.
    allow(kTBMethodSALS, {8, 9, 0xA, 0xB, 0xE, 0xF});
    deny(kTBMethodSALS, {0, 7, 0xC, 0xD, 0x10, 0x12, 0x13, 0x108});

    // DYTC: query, get, reset, MMC set to balanced/performance/low power, CQL toggle.
    allow(kTBMethodDYTC, {0x0, 0x2, 0x1FF, 0x2B001, 0x3B001, 0xFB001, 0x12B001, 0x13B001, 0x1FB001, 0xF1001, 0x1F1001});
    deny(kTBMethodDYTC, {0x100, 0x102, 0x3, 0x4B001, 0x1B001, 0x2B101, 0x22B001, 0x1000000 | 0x2B001,
                         0x2C001, 0x21001, 0x2A001, 0xFFFFFFFF});

    // Keyboard backlight: query type, get level, set level 0..3.
    allow(kTBMethodKBLC, {0x1, 0x2, 0x3, 0x10003, 0x20003, 0x30003});
    deny(kTBMethodKBLC, {0x0, 0x4, 0x11, 0x10002, 0x40003, 0x100003, 0x103, 0xFFFFFFFF});

    // Mute LEDs only.
    allow(kTBMethodWMSK, {1, 2, 4, 5});
    deny(kTBMethodWMSK, {0, 3, 6, 0x100});

    // Unknown methods are always refused.
    for (uint32_t m : {uint32_t(kTBMethodCount), 8u, 100u, 0xFFFFFFFFu}) deny(m, {0, 1});

    // Fan control policy: RPM sanitization, TTL clamp, overheat hysteresis, WMI binary parsers.
    auto checkBool = [&](bool cond, const char *msg) {
        if (!cond) { std::printf("FAIL: %s\n", msg); failures++; }
    };
    checkBool(sanitizeFanRPM(0, 1700, 5100) == 0, "0 RPM must stay 0 (EC auto)");
    checkBool(sanitizeFanRPM(100, 1700, 5100) == 1700, "below min clamps to min");
    checkBool(sanitizeFanRPM(1749, 1700, 5100) == 1700, "1749 rounds to 1700");
    checkBool(sanitizeFanRPM(1750, 1700, 5100) == 1800, "1750 rounds to 1800");
    checkBool(sanitizeFanRPM(3240, 1700, 5100) == 3200, "3240 rounds to 3200");
    checkBool(sanitizeFanRPM(3260, 1700, 5100) == 3300, "3260 rounds to 3300");
    checkBool(sanitizeFanRPM(9000, 1700, 5100) == 5100, "above max clamps to max");
    checkBool(sanitizeFanRPM(2500, 1750, 5150) == 2500, "non-100 min/max still aligns");
    checkBool(sanitizeFanRPM(1750, 1750, 5150) == 1800, "non-100 min rounds up safely");
    checkBool(sanitizeFanRPM(5150, 1750, 5150) == 5100, "non-100 max rounds down safely");
    checkBool(sanitizeFanRPM(2000, 0, 5100) == 0, "invalid min returns 0");

    checkBool(clampFanLeaseTTL(0) == 2, "TTL 0 clamps to 2s");
    checkBool(clampFanLeaseTTL(1) == 2, "TTL 1 clamps to 2s");
    checkBool(clampFanLeaseTTL(2) == 2, "TTL 2 preserved");
    checkBool(clampFanLeaseTTL(8) == 8, "TTL 8 preserved");
    checkBool(clampFanLeaseTTL(15) == 15, "TTL 15 preserved");
    checkBool(clampFanLeaseTTL(60) == 15, "TTL 60 clamps to 15s");

    checkBool(!isOverheatEmergency(80, 75), "80/75 not overheat");
    checkBool(!isOverheatEmergency(99, 75), "CPU 99 (below 100 TjMax) not overheat");
    checkBool(isOverheatEmergency(100, 70), "CPU 100 triggers overheat");
    checkBool(isOverheatEmergency(70, 87), "GPU 87 triggers overheat");
    checkBool(!isOverheatEmergency(255, 0), "invalid 255 ignored");
    checkBool(!isOverheatCleared(94, 70), "CPU 94 still in overheat cooldown");
    checkBool(!isOverheatCleared(70, 82), "GPU 82 still in overheat cooldown");
    checkBool(isOverheatCleared(93, 80), "93/80 clears overheat");
    checkBool(isOverheatCleared(90, 0), "90/0 clears overheat");
    checkBool(maxSafeFanRPM(1500, 5500) == 5500, "maxSafeFanRPM 5500");
    checkBool(emergencyMinFanRPM(1500, 5500) == 4400, "80% of 5500 is 4400 RPM");
    checkBool(emergencyMinFanRPM(1700, 5100) == 4100, "80% of 5100 is 4100 RPM");

    // _WDG parser fixture (exact ACPI WMI 20-byte entries)
    const uint8_t wdgFixture[60] = {
        0x05, 0x88, 0x2A, 0xDC, 0x8C, 0x3A, 0xBA, 0x41, 0xA6, 0xF7, 0x09, 0x2E, 0x00, 0x89, 0xCD, 0x3B, 'A', 'E', 1, 0x02,
        0xFE, 0x3A, 0x2A, 0x36, 0x96, 0x3D, 0x65, 0x46, 0x85, 0x30, 0x96, 0xDA, 0xD5, 0xBB, 0x30, 0x0E, 'A', '9', 45, 0x01,
        0x1B, 0x80, 0x42, 0xB6, 0x21, 0x3D, 0xDE, 0x45, 0x90, 0xAE, 0x6E, 0x86, 0xF1, 0x64, 0xFB, 0x21, 'A', 'B', 1, 0x01,
    };
    TBFanWDGInfo wdg{};
    checkBool(parseLenovoWDG(wdgFixture, sizeof(wdgFixture), &wdg), "parseLenovoWDG succeeds");
    checkBool(wdg.otherMethodOID[0] == 'A' && wdg.otherMethodOID[1] == 'E', "WDG otherMethodOID AE");
    checkBool(wdg.capData00OID[0] == 'A' && wdg.capData00OID[1] == '9' && wdg.capData00Instances == 45, "WDG capData00 A9 x45");
    checkBool(wdg.fanTestDataOID[0] == 'A' && wdg.fanTestDataOID[1] == 'B', "WDG fanTestDataOID AB");

    // WQAB parser fixture (2 fans, 1700..5100 RPM)
    const uint8_t wqabFixture[28] = {
        0x02, 0x00, 0x00, 0x00,
        0x01, 0x00, 0x00, 0x00,
        0x02, 0x00, 0x00, 0x00,
        0xEC, 0x13, 0x00, 0x00,
        0xEC, 0x13, 0x00, 0x00,
        0xA4, 0x06, 0x00, 0x00,
        0xA4, 0x06, 0x00, 0x00,
    };
    TBFanTestRanges ranges{};
    checkBool(parseLenovoFanTestData(wqabFixture, sizeof(wqabFixture), &ranges), "parseLenovoFanTestData succeeds");
    checkBool(ranges.hasFan1 && ranges.fan1MinRPM == 1700 && ranges.fan1MaxRPM == 5100, "WQAB fan1 1700..5100");
    checkBool(ranges.hasFan2 && ranges.fan2MinRPM == 1700 && ranges.fan2MaxRPM == 5100, "WQAB fan2 1700..5100");

    // WQA9 parser fixture (Fan 1 writable)
    const uint8_t wqa9Fixture[12] = {
        0x01, 0x00, 0x03, 0x04,
        0x07, 0x00, 0x00, 0x00,
        0x01, 0x00, 0x00, 0x00,
    };
    uint32_t capId = 0, capSup = 0, capDef = 0;
    checkBool(parseLenovoCapData00Entry(wqa9Fixture, sizeof(wqa9Fixture), &capId, &capSup, &capDef), "parseLenovoCapData00Entry succeeds");
    checkBool(capId == kTBFanAttrFan1RPM && capSup == 0x7 && capDef == 1, "WQA9 Fan1 fields match");

    // WQA9 read-only fallback temperature attributes (0x05040000 CPUT, 0x05050000 GPUT)
    const uint8_t wqa9CpuTemp[12] = { 0x00, 0x00, 0x04, 0x05, 0x03, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 };
    const uint8_t wqa9GpuTemp[12] = { 0x00, 0x00, 0x05, 0x05, 0x03, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 };
    checkBool(parseLenovoCapData00Entry(wqa9CpuTemp, sizeof(wqa9CpuTemp), &capId, &capSup, &capDef)
              && capId == kTBFanAttrCPUTemp && (capSup & kTBFanCapSupportGet) != 0, "WQA9 CPUTemp RO fallback");
    checkBool(parseLenovoCapData00Entry(wqa9GpuTemp, sizeof(wqa9GpuTemp), &capId, &capSup, &capDef)
              && capId == kTBFanAttrGPUTemp && (capSup & kTBFanCapSupportGet) != 0, "WQA9 GPUTemp RO fallback");

    if (failures) { std::printf("%d allow-list check(s) failed\n", failures); return EXIT_FAILURE; }
    std::printf("kext allow-list & fan policy: all checks passed\n");
    return 0;
}
