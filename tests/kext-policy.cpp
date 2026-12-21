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

    if (failures) { std::printf("%d allow-list check(s) failed\n", failures); return EXIT_FAILURE; }
    std::printf("kext allow-list: all checks passed\n");
    return 0;
}
