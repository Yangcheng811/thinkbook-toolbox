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
static constexpr uint32_t kTBPwrAttrCPUSPPT            = 0x01010000U;
static constexpr uint32_t kTBPwrAttrCPUSPL             = 0x01020000U;
static constexpr uint32_t kTBPwrAttrCPUFPPT            = 0x01030000U;
static constexpr uint32_t kTBPwrAttrCPUTempLimit       = 0x01040000U;
static constexpr uint32_t kTBPwrCap01CPUSPPT           = 0x0101FF00U;
static constexpr uint32_t kTBPwrCap01CPUSPL            = 0x0102FF00U;
static constexpr uint32_t kTBPwrCap01CPUFPPT           = 0x0103FF00U;
static constexpr uint32_t kTBPwrCap01CPUTempLimit      = 0x0104FF00U;

// ---------------------------------------------------------------------------
// AMD BIOS DPTCi (\_SB.ALIB 0x0C) & CPU Power/Temperature Limit policy (v1.7.0+)
// Clean-room whitelist derived from 21U0 DSDT EC0.SALB + SSDT-1 A032 + WQA5.
// ---------------------------------------------------------------------------
static constexpr uint32_t kTBPowerLimitStatusVersion   = 1;
static constexpr uint32_t kTBALIBFuncDPTCi             = 0x0CU;
static constexpr uint8_t  kTBDPTCiParamTempLimitC      = 0x03U;
static constexpr uint8_t  kTBDPTCiParamSPLmW           = 0x05U;
static constexpr uint8_t  kTBDPTCiParamFPPTmW          = 0x06U;
static constexpr uint8_t  kTBDPTCiParamSPPTmW          = 0x07U;

// Hard safety limits (70°C floor matches Lenovo FNQX Battery Saving Row 1).
static constexpr uint32_t kTBPwrHardMinTempC           = 70;
static constexpr uint32_t kTBPwrHardMaxTempC           = 100;
static constexpr uint32_t kTBPwrHardMinSPLW            = 25;
static constexpr uint32_t kTBPwrHardMaxSPLW            = 125;
static constexpr uint32_t kTBPwrHardMinSPPTW           = 30;
static constexpr uint32_t kTBPwrHardMaxSPPTW           = 145;
static constexpr uint32_t kTBPwrHardMinFPPTW           = 35;
static constexpr uint32_t kTBPwrHardMaxFPPTW           = 155;

// DYTC v5 Custom Mode (function 0x5, mode 0xF, valid 1 -> sets EC0.FCMO = 3 / ODV1 = 3)
static constexpr uint32_t kTBDYTCCustomModeSet         = 0x001F5001U;
static constexpr uint32_t kTBDYTCResetCooling          = 0x000001FFU;
static constexpr uint32_t kTBDYTCSetExtreme            = 0x0012B001U;
static constexpr uint32_t kTBDYTCSetSaving             = 0x0013B001U;

enum TBPowerLimitFlags : uint32_t {
    kTBPwrFlagSupported      = 1U << 0,
    kTBPwrFlagALIBReady      = 1U << 1,
    kTBPwrFlagALIBBlocked    = 1U << 2,
    kTBPwrFlagWMAESupported  = 1U << 3,
    kTBPwrFlagCustomActive   = 1U << 4,
    kTBPwrFlagDYTCCustomMode = 1U << 5,
};

enum TBALIBWrapperState : uint32_t {
    kTBALIBWrapperNotMatched   = 0,
    kTBALIBWrapperAllows0x0C   = 1,
    kTBALIBWrapperBlocks0x0C   = 2,
};

// Fixed 64-byte POD returned by kTBSelectorPowerLimitGetStatus.
struct TBPowerLimitStatus {
    uint32_t version;
    uint32_t flags;
    uint32_t tempMinC;
    uint32_t tempMaxC;
    uint32_t wmaeTempMinC;
    uint32_t splMinW;
    uint32_t splMaxW;
    uint32_t wmaeSPLMinW;
    uint32_t spptMinW;
    uint32_t spptMaxW;
    uint32_t fpptMinW;
    uint32_t fpptMaxW;
    uint32_t appliedTempC;
    uint32_t appliedSPLW;
    uint32_t appliedSPPTW;
    uint32_t appliedFPPTW;
};
static_assert(sizeof(TBPowerLimitStatus) == 64, "TBPowerLimitStatus must remain 64 bytes");

struct TBPowerLimits {
    uint32_t tempC;
    uint32_t splW;
    uint32_t spptW;
    uint32_t fpptW;
};

static inline uint32_t tbClampU32(uint32_t v, uint32_t lo, uint32_t hi) {
    if (hi < lo) return lo;
    if (v < lo) return lo;
    if (v > hi) return hi;
    return v;
}

// Clamps requested CPU temperature & power limits into safe bounds and enforces SPL <= sPPT <= fPPT.
static inline TBPowerLimits sanitizePowerLimits(TBPowerLimits req,
                                                uint32_t maxTempC,
                                                uint32_t maxSPLW,
                                                uint32_t maxSPPTW,
                                                uint32_t maxFPPTW) {
    uint32_t hiTemp = tbClampU32(maxTempC, kTBPwrHardMinTempC, kTBPwrHardMaxTempC);
    uint32_t hiSPL  = tbClampU32(maxSPLW,  kTBPwrHardMinSPLW,  kTBPwrHardMaxSPLW);
    uint32_t hiSPPT = tbClampU32(maxSPPTW, kTBPwrHardMinSPPTW, kTBPwrHardMaxSPPTW);
    uint32_t hiFPPT = tbClampU32(maxFPPTW, kTBPwrHardMinFPPTW, kTBPwrHardMaxFPPTW);
    if (hiSPPT < hiSPL)  hiSPPT = hiSPL;
    if (hiFPPT < hiSPPT) hiFPPT = hiSPPT;

    TBPowerLimits out{};
    out.tempC = tbClampU32(req.tempC, kTBPwrHardMinTempC, hiTemp);
    out.splW  = tbClampU32(req.splW,  kTBPwrHardMinSPLW,  hiSPL);
    out.spptW = tbClampU32(req.spptW, kTBPwrHardMinSPPTW, hiSPPT);
    out.fpptW = tbClampU32(req.fpptW, kTBPwrHardMinFPPTW, hiFPPT);
    if (out.spptW < out.splW)  out.spptW = out.splW;
    if (out.fpptW < out.spptW) out.fpptW = out.spptW;
    // Re-clamp in case promotion exceeded upper bound.
    if (out.spptW > hiSPPT) out.spptW = hiSPPT;
    if (out.splW  > out.spptW) out.splW = out.spptW;
    if (out.fpptW > hiFPPT) out.fpptW = hiFPPT;
    if (out.spptW > out.fpptW) out.spptW = out.fpptW;
    if (out.splW  > out.spptW) out.splW = out.spptW;
    return out;
}

static inline bool isDPTCiParamAllowed(uint8_t paramId) {
    return paramId == kTBDPTCiParamTempLimitC ||
           paramId == kTBDPTCiParamSPLmW ||
           paramId == kTBDPTCiParamFPPTmW ||
           paramId == kTBDPTCiParamSPPTmW;
}

// Encodes a 7-byte AMD DPTCi parameter buffer matching BIOS EC0.SALB:
//   uint16_t size = 7; uint8_t paramId; uint32_t value;
static inline bool buildDPTCiBuffer(uint8_t paramId, uint32_t value, uint8_t out[7]) {
    if (!out || !isDPTCiParamAllowed(paramId)) return false;
    if (paramId == kTBDPTCiParamTempLimitC) {
        if (value < kTBPwrHardMinTempC || value > kTBPwrHardMaxTempC) return false;
    } else if (paramId == kTBDPTCiParamSPLmW) {
        if (value < kTBPwrHardMinSPLW * 1000U || value > kTBPwrHardMaxSPLW * 1000U) return false;
    } else if (paramId == kTBDPTCiParamSPPTmW) {
        if (value < kTBPwrHardMinSPPTW * 1000U || value > kTBPwrHardMaxSPPTW * 1000U) return false;
    } else if (paramId == kTBDPTCiParamFPPTmW) {
        if (value < kTBPwrHardMinFPPTW * 1000U || value > kTBPwrHardMaxFPPTW * 1000U) return false;
    }
    out[0] = 0x07;
    out[1] = 0x00;
    out[2] = paramId;
    out[3] = (uint8_t)(value & 0xFFU);
    out[4] = (uint8_t)((value >> 8) & 0xFFU);
    out[5] = (uint8_t)((value >> 16) & 0xFFU);
    out[6] = (uint8_t)((value >> 24) & 0xFFU);
    return true;
}

static inline uint32_t tbReadLE32(const uint8_t *p) {
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}

static inline bool tbContainsBytes(const uint8_t *hay, uint32_t hayLen,
                                   const uint8_t *needle, uint32_t needleLen) {
    if (!hay || !needle || needleLen == 0 || hayLen < needleLen) return false;
    for (uint32_t i = 0; i + needleLen <= hayLen; i++) {
        bool ok = true;
        for (uint32_t j = 0; j < needleLen; j++) {
            if (hay[i + j] != needle[j]) { ok = false; break; }
        }
        if (ok) return true;
    }
    return false;
}

// Inspects an ACPI SSDT table read-only to detect whether a Darwin ALIB wrapper SSDT
// (e.g. NULMTH ALIBFIX Rev 2 vs Rev 3) blocks or forwards Arg0 == 0x0C (AMD DPTCi).
static inline TBALIBWrapperState analyzeALIBWrapperSSDT(const uint8_t *aml, uint32_t len) {
    if (!aml || len < 48) return kTBALIBWrapperNotMatched;
    if (aml[0] != 'S' || aml[1] != 'S' || aml[2] != 'D' || aml[3] != 'T') return kTBALIBWrapperNotMatched;

    static const uint8_t kALIB[4]    = {'A', 'L', 'I', 'B'};
    static const uint8_t kXLIB[4]    = {'X', 'L', 'I', 'B'};
    static const uint8_t kDarwin[6]  = {'D', 'a', 'r', 'w', 'i', 'n'};
    static const uint8_t kByte0C[2]  = {0x0A, 0x0C};

    // Fast path: explicit NULMTH ALIBFIX table header (OEMID @ 10..15, OEMTableID @ 16..23, OEMRevision @ 24..27).
    bool isNulmthAlibFix =
        aml[10] == 'N' && aml[11] == 'U' && aml[12] == 'L' && aml[13] == 'M' && aml[14] == 'T' && aml[15] == 'H' &&
        aml[16] == 'A' && aml[17] == 'L' && aml[18] == 'I' && aml[19] == 'B' && aml[20] == 'F' && aml[21] == 'I' && aml[22] == 'X';
    if (isNulmthAlibFix) {
        uint32_t oemRev = tbReadLE32(aml + 24);
        if (oemRev >= 3 || tbContainsBytes(aml + 36, len - 36, kByte0C, 2)) {
            return kTBALIBWrapperAllows0x0C;
        }
        return kTBALIBWrapperBlocks0x0C;
    }

    if (!tbContainsBytes(aml + 36, len - 36, kALIB, 4) ||
        !tbContainsBytes(aml + 36, len - 36, kXLIB, 4) ||
        !tbContainsBytes(aml + 36, len - 36, kDarwin, 6)) {
        return kTBALIBWrapperNotMatched;
    }
    return tbContainsBytes(aml + 36, len - 36, kByte0C, 2)
               ? kTBALIBWrapperAllows0x0C
               : kTBALIBWrapperBlocks0x0C;
}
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
    bool hasCapData01 = false;
    char capData01OID[3] = {0, 0, 0};
    uint8_t capData01Instances = 0;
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
    // LENOVO_CAPABILITY_DATA_01: 7A8F5407-CB67-4D6E-B547-39B3BE018154
    static const uint8_t kGuidCap01[16] = {
        0x07, 0x54, 0x8F, 0x7A, 0x67, 0xCB, 0x6E, 0x4D,
        0xB5, 0x47, 0x39, 0xB3, 0xBE, 0x01, 0x81, 0x54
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
        } else if (!(flags & 0x0AU) && inst > 0 && tbGuidEqual(e, kGuidCap01)) {
            out->hasCapData01 = true;
            out->capData01OID[0] = (char)c0;
            out->capData01OID[1] = (char)c1;
            out->capData01OID[2] = '\0';
            out->capData01Instances = inst;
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

// WQA5 layout (LENOVO_CAPABILITY_DATA_01, 24 bytes):
//   uint32_t id, supported, defaultValue, step, minValue, maxValue;
static inline bool parseLenovoCapData01Entry(const uint8_t *bytes, uint32_t len,
                                             uint32_t *id, uint32_t *supported, uint32_t *defaultValue,
                                             uint32_t *step, uint32_t *minValue, uint32_t *maxValue) {
    if (!bytes || len < 24) return false;
    if (id) *id = tbReadLE32(bytes);
    if (supported) *supported = tbReadLE32(bytes + 4);
    if (defaultValue) *defaultValue = tbReadLE32(bytes + 8);
    if (step) *step = tbReadLE32(bytes + 12);
    if (minValue) *minValue = tbReadLE32(bytes + 16);
    if (maxValue) *maxValue = tbReadLE32(bytes + 20);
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
            // MMC (0xB) with balance/perform/low-power, CQL (0x1) toggle, or Custom Mode (0x5)
            if (function == 0xB) return mode == 0x2 || mode == 0x3 || mode == 0xF;
            if (function == 0x1 || function == 0x5) return mode == 0xF;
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
