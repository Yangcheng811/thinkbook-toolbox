// The VPC methods and the arguments ThinkBookVPC lets user space pass to them.
// Plain C++ with no kernel headers, so tests/kext-policy.cpp can check it on the build machine.
#pragma once
#include <stddef.h>
#include <stdint.h>

// Must match ThinkBookKit/VPC.swift
enum TBVPCMethod : uint32_t {
    kTBMethodGBMD = 0,   // get battery mode            (no arg)
    kTBMethodSBMC = 1,   // set battery mode            (arg)
    kTBMethodHALS = 2,   // get hotkey/always-on state  (no arg)
    kTBMethodSALS = 3,   // set hotkey/always-on state  (arg)
    kTBMethodDYTC = 4,   // dynamic thermal control     (arg)
    kTBMethodKBLC = 5,   // keyboard backlight control  (arg)
    kTBMethodWMSK = 6,   // WMIU.WMSK(0, 2, arg): mute LEDs (1/2 mic on/off, 4/5 speaker on/off)
    kTBMethodCount
};

// ---------------------------------------------------------------------------
// Lenovo WMI "Other Mode" fan control policy & ABI (v1.6.0+)
// Clean-room implementation from ACPI _WDG + Linux lenovo-wmi-other spec.
// ---------------------------------------------------------------------------
static constexpr uint32_t kTBFanStatusVersion          = 1;
static constexpr uint32_t kTBFanAttrFullSpeed          = 0x04020000U;
static constexpr uint32_t kTBFanAttrFan1RPM            = 0x04030001U;
static constexpr uint32_t kTBFanAttrFan2RPM            = 0x04030002U;
static constexpr uint32_t kTBFanAttrCPUTemp            = 0x05040000U;
static constexpr uint32_t kTBFanAttrGPUTemp            = 0x05050000U;
static constexpr uint32_t kTBFanWMAEMethodGet          = 0x11U;
static constexpr uint32_t kTBFanWMAEMethodSet          = 0x12U;
static constexpr uint32_t kTBFanCapSupportGet          = 1U << 0;
static constexpr uint32_t kTBFanCapSupportSet          = 1U << 1;

static constexpr uint32_t kTBFanMinTTLSeconds          = 2;
static constexpr uint32_t kTBFanMaxTTLSeconds          = 15;
static constexpr uint32_t kTBFanStepRPM                = 100;
static constexpr uint32_t kTBFanSanityMinRPM           = 500;
static constexpr uint32_t kTBFanSanityMaxRPM           = 10000;
// Ryzen 9 8945HX has TjMax = 100°C and regularly reaches 95-99°C under normal load.
static constexpr uint32_t kTBFanEmergencyCPUTempC      = 100;
static constexpr uint32_t kTBFanEmergencyGPUTempC      = 87;
static constexpr uint32_t kTBFanEmergencyClearCPUTempC = 93;
static constexpr uint32_t kTBFanEmergencyClearGPUTempC = 80;
static constexpr uint32_t kTBFanEmergencyMinFloorPct   = 80;

enum TBFanStatusFlags : uint32_t {
    kTBFanFlagSupported          = 1U << 0,
    kTBFanFlagFan1Writable       = 1U << 1,
    kTBFanFlagFan2Writable       = 1U << 2,
    kTBFanFlagFullSpeedWritable  = 1U << 3,
    kTBFanFlagLeaseActive        = 1U << 4,
    kTBFanFlagEmergencyOverheat  = 1U << 5,
    kTBFanFlagLeaseBoundToClient = 1U << 6,
    kTBFanFlagFullSpeedLeaseHeld = 1U << 7,
};

enum TBFanSetFlags : uint32_t {
    kTBFanSetBindToClient = 1U << 0,
};

enum TBFanReleaseReason : uint32_t {
    kTBFanReleaseNone        = 0,
    kTBFanReleaseManual      = 1,
    kTBFanReleaseTimeout     = 2,
    kTBFanReleaseClientClose = 3,
    kTBFanReleaseSleep       = 4,
    kTBFanReleaseShutdown    = 5,
    kTBFanReleaseOverheat    = 6,
};

// Fixed 64-byte POD returned by kTBSelectorFanGetStatus.
struct TBFanStatus {
    uint32_t version;
    uint32_t flags;
    uint32_t fan1MinRPM;
    uint32_t fan1MaxRPM;
    uint32_t fan2MinRPM;
    uint32_t fan2MaxRPM;
    uint32_t fan1ActualRPM;
    uint32_t fan2ActualRPM;
    uint32_t fan1TargetRPM;
    uint32_t fan2TargetRPM;
    uint32_t fullSpeed;
    uint32_t leaseTTLSeconds;
    uint32_t leaseRemainingMS;
    uint32_t lastReleaseReason;
    uint32_t cpuTempC;
    uint32_t gpuTempC;
};
static_assert(sizeof(TBFanStatus) == 64, "TBFanStatus must remain 64 bytes");

// Clamp & quantize a requested fan RPM. 0 always returns control to the EC.
// Non-zero values are clamped to [minRPM, maxRPM] and rounded to 100 RPM steps
// while never falling below minRPM or exceeding maxRPM.
static inline uint32_t sanitizeFanRPM(uint32_t requested, uint32_t minRPM, uint32_t maxRPM) {
    if (requested == 0) return 0;
    if (minRPM < kTBFanSanityMinRPM || maxRPM < minRPM || maxRPM > kTBFanSanityMaxRPM) return 0;
    uint32_t clamped = requested;
    if (clamped < minRPM) clamped = minRPM;
    if (clamped > maxRPM) clamped = maxRPM;
    uint32_t rounded = ((clamped + (kTBFanStepRPM / 2)) / kTBFanStepRPM) * kTBFanStepRPM;
    uint32_t minStep = ((minRPM + kTBFanStepRPM - 1) / kTBFanStepRPM) * kTBFanStepRPM;
    uint32_t maxStep = (maxRPM / kTBFanStepRPM) * kTBFanStepRPM;
    if (minStep > maxStep) return clamped;
    if (rounded < minStep) rounded = minStep;
    if (rounded > maxStep) rounded = maxStep;
    return rounded;
}

static inline uint32_t clampFanLeaseTTL(uint32_t ttlSeconds) {
    if (ttlSeconds < kTBFanMinTTLSeconds) return kTBFanMinTTLSeconds;
    if (ttlSeconds > kTBFanMaxTTLSeconds) return kTBFanMaxTTLSeconds;
    return ttlSeconds;
}

static inline bool isOverheatEmergency(uint32_t cpuTempC, uint32_t gpuTempC) {
    return (cpuTempC >= kTBFanEmergencyCPUTempC && cpuTempC <= 130) ||
           (gpuTempC >= kTBFanEmergencyGPUTempC && gpuTempC <= 130);
}

static inline bool isOverheatCleared(uint32_t cpuTempC, uint32_t gpuTempC) {
    bool cpuOk = (cpuTempC == 0) || (cpuTempC <= kTBFanEmergencyClearCPUTempC);
    bool gpuOk = (gpuTempC == 0) || (gpuTempC <= kTBFanEmergencyClearGPUTempC);
    return cpuOk && gpuOk;
}

static inline uint32_t maxSafeFanRPM(uint32_t minRPM, uint32_t maxRPM) {
    return sanitizeFanRPM(maxRPM, minRPM, maxRPM);
}

// Minimum allowed RPM (>= 80% maxRPM) while overheat emergency protection is active.
static inline uint32_t emergencyMinFanRPM(uint32_t minRPM, uint32_t maxRPM) {
    if (minRPM < kTBFanSanityMinRPM || maxRPM < minRPM || maxRPM > kTBFanSanityMaxRPM) return 0;
    uint32_t pctTarget = (maxRPM * kTBFanEmergencyMinFloorPct + 99U) / 100U;
    return sanitizeFanRPM(pctTarget, minRPM, maxRPM);
}

// ---------------------------------------------------------------------------
// ACPI WMI binary parsers (pure C++, host-testable)
// ---------------------------------------------------------------------------
struct TBFanWDGInfo {
    bool hasOtherMethod = false;
    char otherMethodOID[3] = {0, 0, 0};
    bool hasCapData00 = false;
    char capData00OID[3] = {0, 0, 0};
    uint8_t capData00Instances = 0;
    bool hasFanTestData = false;
    char fanTestDataOID[3] = {0, 0, 0};
};

struct TBFanTestRanges {
    bool hasFan1 = false;
    uint32_t fan1MinRPM = 0;
    uint32_t fan1MaxRPM = 0;
    bool hasFan2 = false;
    uint32_t fan2MinRPM = 0;
    uint32_t fan2MaxRPM = 0;
};

static inline bool tbIsAsciiAlnum(uint8_t c) {
    return (c >= '0' && c <= '9') || (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z');
}

static inline bool tbGuidEqual(const uint8_t *a, const uint8_t b[16]) {
    for (int i = 0; i < 16; i++) {
        if (a[i] != b[i]) return false;
    }
    return true;
}

static inline uint32_t tbReadLE32(const uint8_t *p) {
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}

static inline bool parseLenovoWDG(const uint8_t *bytes, uint32_t len, TBFanWDGInfo *out) {
    if (!bytes || !out || len < 20) return false;
    *out = TBFanWDGInfo{};

    // Standard Lenovo WMI GUIDs in mixed-endian ACPI _WDG byte order:
    // LENOVO_OTHER_METHOD:      DC2A8805-3A8C-41BA-A6F7-092E0089CD3B
    static const uint8_t kGuidOther[16] = {
        0x05, 0x88, 0x2A, 0xDC, 0x8C, 0x3A, 0xBA, 0x41,
        0xA6, 0xF7, 0x09, 0x2E, 0x00, 0x89, 0xCD, 0x3B
    };
    // LENOVO_CAPABILITY_DATA_00: 362A3AFE-3D96-4665-8530-96DAD5BB300E
    static const uint8_t kGuidCap00[16] = {
        0xFE, 0x3A, 0x2A, 0x36, 0x96, 0x3D, 0x65, 0x46,
        0x85, 0x30, 0x96, 0xDA, 0xD5, 0xBB, 0x30, 0x0E
    };
    // LENOVO_FAN_TEST_DATA:     B642801B-3D21-45DE-90AE-6E86F164FB21
    static const uint8_t kGuidFanTest[16] = {
        0x1B, 0x80, 0x42, 0xB6, 0x21, 0x3D, 0xDE, 0x45,
        0x90, 0xAE, 0x6E, 0x86, 0xF1, 0x64, 0xFB, 0x21
    };

    for (uint32_t off = 0; off + 20 <= len; off += 20) {
        const uint8_t *e = bytes + off;
        uint8_t c0 = e[16], c1 = e[17];
        uint8_t inst = e[18];
        uint8_t flags = e[19];
        if (!tbIsAsciiAlnum(c0) || !tbIsAsciiAlnum(c1)) continue;

        if ((flags & 0x02U) && tbGuidEqual(e, kGuidOther)) {
            out->hasOtherMethod = true;
            out->otherMethodOID[0] = (char)c0;
            out->otherMethodOID[1] = (char)c1;
            out->otherMethodOID[2] = '\0';
        } else if (!(flags & 0x0AU) && inst > 0 && tbGuidEqual(e, kGuidCap00)) {
            out->hasCapData00 = true;
            out->capData00OID[0] = (char)c0;
            out->capData00OID[1] = (char)c1;
            out->capData00OID[2] = '\0';
            out->capData00Instances = inst;
        } else if (!(flags & 0x0AU) && inst > 0 && tbGuidEqual(e, kGuidFanTest)) {
            out->hasFanTestData = true;
            out->fanTestDataOID[0] = (char)c0;
            out->fanTestDataOID[1] = (char)c1;
            out->fanTestDataOID[2] = '\0';
        }
    }
    return out->hasOtherMethod && out->hasCapData00 && out->hasFanTestData;
}

// WQAB layout (Linux lenovo-wmi-capdata fan_test_data):
//   uint32_t count;
//   uint32_t id[count];
//   uint32_t max_speed[count];
//   uint32_t min_speed[count];
static inline bool parseLenovoFanTestData(const uint8_t *bytes, uint32_t len, TBFanTestRanges *out) {
    if (!bytes || !out || len < 16) return false;
    *out = TBFanTestRanges{};
    uint32_t count = tbReadLE32(bytes);
    if (count == 0 || count > 8) return false;
    uint32_t needed = (1U + 3U * count) * 4U;
    if (len < needed) return false;

    for (uint32_t i = 0; i < count; i++) {
        uint32_t id    = tbReadLE32(bytes + (1U + i) * 4U);
        uint32_t maxR  = tbReadLE32(bytes + (1U + count + i) * 4U);
        uint32_t minR  = tbReadLE32(bytes + (1U + 2U * count + i) * 4U);
        if (minR < kTBFanSanityMinRPM || maxR < minR || maxR > kTBFanSanityMaxRPM) continue;
        if (id == 1) {
            out->hasFan1 = true;
            out->fan1MinRPM = minR;
            out->fan1MaxRPM = maxR;
        } else if (id == 2) {
            out->hasFan2 = true;
            out->fan2MinRPM = minR;
            out->fan2MaxRPM = maxR;
        }
    }
    return out->hasFan1 || out->hasFan2;
}

static inline bool parseLenovoCapData00Entry(const uint8_t *bytes, uint32_t len,
                                             uint32_t *id, uint32_t *supported, uint32_t *defaultValue) {
    if (!bytes || len < 12) return false;
    if (id) *id = tbReadLE32(bytes);
    if (supported) *supported = tbReadLE32(bytes + 4);
    if (defaultValue) *defaultValue = tbReadLE32(bytes + 8);
    return true;
}

// ---------------------------------------------------------------------------
// Argument whitelist. Anything not listed here is refused with kIOReturnBadArgument.
// ---------------------------------------------------------------------------
static inline bool argumentAllowed(uint32_t method, uint32_t arg) {
    switch (method) {
    case kTBMethodGBMD:
    case kTBMethodHALS:
        return true; // getters, argument ignored

    case kTBMethodSBMC:
        // 3/5 conservation on/off, 7/8 rapid charge on/off
        return arg == 0x03 || arg == 0x05 || arg == 0x07 || arg == 0x08;

    case kTBMethodSALS:
        // 8/9 kbd light on/off, A/B always-on USB on/off, E/F Fn-lock on/off
        return arg == 0x08 || arg == 0x09 || arg == 0x0A || arg == 0x0B ||
               arg == 0x0E || arg == 0x0F;

    case kTBMethodDYTC: {
        uint32_t cmd = arg & 0x1FF;
        if (arg == 0x1FF) return true;             // reset -> balanced
        if (cmd == 0 || cmd == 2) return arg == cmd; // query / get
        if (cmd == 1) {                            // set
            uint32_t function = (arg >> 12) & 0xF;
            uint32_t mode     = (arg >> 16) & 0xF;
            uint32_t valid    = (arg >> 20) & 0xF;
            if ((arg & 0xFF000E00) != 0) return false; // stray bits
            if (valid > 1) return false;
            // MMC (0xB) with balance/perform/low-power, or CQL (0x1) toggle with balance
            if (function == 0xB) return mode == 0x2 || mode == 0x3 || mode == 0xF;
            if (function == 0x1) return mode == 0xF;
            return false;
        }
        return false;
    }

    case kTBMethodKBLC: {
        uint32_t cmd   = arg & 0xF;
        uint32_t type  = (arg >> 4) & 0xF;
        uint32_t level = (arg >> 16) & 0xF;
        if ((arg & 0xFFF0FF00) != 0) return false;
        if (cmd == 1) return type == 0;            // query type
        if (cmd == 2) return level == 0;           // get level
        if (cmd == 3) return level <= 3;           // set level (0 off .. 3 auto)
        return false;
    }

    case kTBMethodWMSK:
        // Lenovo LUD "set feature": mic-mute LED on/off (1/2), speaker-mute LED on/off (4/5)
        return arg == 0x01 || arg == 0x02 || arg == 0x04 || arg == 0x05;
    }
    return false;
}
