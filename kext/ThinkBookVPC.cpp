#include "ThinkBookVPC.hpp"

#define LOG(fmt, ...) IOLog("ThinkBookVPC: " fmt "\n", ##__VA_ARGS__)

static const char *kMethodNames[kTBMethodCount] = {
    "GBMD", "SBMC", "HALS", "SALS", "DYTC", "KBLC", "WMSK",
};

static bool isLenovoUtilityWMI(IOService *dev) {
    OSString *uid = OSDynamicCast(OSString, dev->getProperty("_UID"));
    return uid && uid->isEqualTo("LSK20");
}

static bool isGameZoneWMI(IOService *dev) {
    OSString *uid = OSDynamicCast(OSString, dev->getProperty("_UID"));
    return uid && uid->isEqualTo("GMZN");
}

// ===========================================================================
// local_thinkbook_VPC
// ===========================================================================
OSDefineMetaClassAndStructors(local_thinkbook_VPC, IOService)

bool local_thinkbook_VPC::start(IOService *provider) {
    if (!IOService::start(provider)) return false;

    vpc = OSDynamicCast(IOACPIPlatformDevice, provider);
    if (!vpc) {
        LOG("provider is not an ACPI device");
        return false;
    }
    vpc->retain();

    lock = IOLockAlloc();
    if (!lock) {
        OSSafeReleaseNULL(vpc);
        return false;
    }

    for (uint32_t m = 0; m < kTBMethodCount; m++) {
        LOG("%s %s", kMethodNames[m], hasMethod(m) ? "present" : "missing");
    }

    publishState();

    // Fan control work loop, gate, and watchdog timer (v1.6.0+).
    fanWorkLoop = IOWorkLoop::workLoop();
    if (fanWorkLoop) {
        fanGate = IOCommandGate::commandGate(this);
        fanTimer = IOTimerEventSource::timerEventSource(this, &local_thinkbook_VPC::fanWatchdogFired);
        if (fanGate && fanTimer &&
            fanWorkLoop->addEventSource(fanGate) == kIOReturnSuccess &&
            fanWorkLoop->addEventSource(fanTimer) == kIOReturnSuccess) {
            // Probe GZFD capabilities read-only without touching EC0 (EC0 may register later during boot).
            fanGate->runAction(&local_thinkbook_VPC::fanActionProbe);
        } else {
            if (fanTimer) { fanWorkLoop->removeEventSource(fanTimer); OSSafeReleaseNULL(fanTimer); }
            if (fanGate)  { fanWorkLoop->removeEventSource(fanGate);  OSSafeReleaseNULL(fanGate); }
            OSSafeReleaseNULL(fanWorkLoop);
        }
    }

    static IOPMPowerState kTBPowerStates[2] = {
        { kIOPMPowerStateVersion1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 },
        { kIOPMPowerStateVersion1, kIOPMPowerOn | kIOPMDeviceUsable, kIOPMPowerOn, kIOPMPowerOn, 0, 0, 0, 0, 0, 0, 0, 0 }
    };
    PMinit();
    provider->joinPMtree(this);
    if (registerPowerDriver(this, kTBPowerStates, 2) == kIOReturnSuccess) {
        pmRegistered = true;
    }

    setProperty("IOUserClientClass", "local_thinkbook_VPCUserClient");
    // Present from the start, so user space can find this service before the first hotkey.
    setProperty("VPCEvents", 0ULL, 32);
    registerService();
    LOG("started on %s", provider->getName());
    return true;
}

bool local_thinkbook_VPC::willTerminate(IOService *provider, IOOptionBits options) {
    fanRelease(kTBFanReleaseShutdown);
    return IOService::willTerminate(provider, options);
}

IOReturn local_thinkbook_VPC::setPowerState(unsigned long powerStateOrdinal, IOService *whatDevice) {
    if (powerStateOrdinal == 0) {
        // Entering sleep or powering down: synchronously return fan control to EC
        // and clear cached custom power-limit flag (re-applied by user space after wake).
        fanRelease(kTBFanReleaseSleep);
        if (fanGate) fanGate->runAction(&local_thinkbook_VPC::pwrActionClearCustomFlag);
    }
    return kIOPMAckImplied;
}

// The EC device: \_SB.PC00.LPCB.EC0 on the G4 (Intel), \_SB.PCI0.LPC0.EC0 on the G6 ADR (AMD).
// Prefers the one with WEID (VPC hotkey events); otherwise one with the EC sensor fields.
// Called from message() without the lock, so the cached pointer is set with a compare-and-swap.
IOACPIPlatformDevice *local_thinkbook_VPC::findEC() {
    if (ec) return ec;
    IOACPIPlatformDevice *found = nullptr, *fallback = nullptr;
    if (OSDictionary *match = IOService::nameMatching("EC0")) {
        if (OSIterator *it = IOService::getMatchingServices(match)) {
            while (OSObject *o = it->getNextObject()) {
                IOACPIPlatformDevice *d = OSDynamicCast(IOACPIPlatformDevice, o);
                if (!d) continue;
                if (d->validateObject("WEID") == kIOReturnSuccess) { found = d; break; }
                if (!fallback && (d->validateObject(kTBECCheckField) == kIOReturnSuccess ||
                                  d->validateObject(kTBECFieldCPU) == kIOReturnSuccess)) fallback = d;
            }
            if (!found) found = fallback;
            if (found) found->retain();
            it->release();
        }
        match->release();
    }
    if (found && !OSCompareAndSwapPtr(nullptr, found, &ec)) found->release();
    return ec;
}

IOReturn local_thinkbook_VPC::message(UInt32 type, IOService *provider, void *argument) {
    if (type != kIOACPIMessageDeviceNotification || provider != vpc)
        return IOService::message(type, provider, argument);
    UInt32 notify = argument ? *(UInt32 *)argument : 0;
    UInt32 weid = 0;
    if (IOACPIPlatformDevice *e = findEC()) e->evaluateInteger("WEID", &weid);

    // The G4 IRH firmware stores the event id in EC0.WEID (0xF4 for Fn+Q). The G6 ADR's _Q44 only
    // does that when \_SB.WM00 exists, and it doesn't there, so WEID stays 0. Then read the EC's
    // VPC event registers instead, as Lenovo's Windows driver and Linux ideapad-laptop do:
    // bits = VPC2 << 8 | VPC1. Sent in the upper 16 bits so an older app ignores it.
    UInt32 code = weid;
    if (weid == 0) {
        uint32_t vpc1 = 0, vpc2 = 0;
        bool ok1 = readVPCData(kTBVPCCmdReadVPC1, &vpc1);
        bool ok2 = readVPCData(kTBVPCCmdReadVPC2, &vpc2);
        uint32_t bits = ((vpc2 & 0xFF) << 8) | (vpc1 & 0xFF);
        setProperty("LastVPCBits", bits, 32);
        setProperty("VPCMailbox", ok1 && ok2);
        code = bits << 16;
        LOG("VPC notify 0x%x WEID 0 VPC bits 0x%04x (%s)", notify, bits, ok1 && ok2 ? "ok" : "mailbox failed");
    } else {
        LOG("VPC notify 0x%x WEID 0x%x", notify, weid);
    }
    vpcEventCount++;
    setProperty("VPCEvents", vpcEventCount, 32);
    setProperty("LastVPCEvent", weid, 32);
    setProperty("LastVPCNotify", notify, 32);
    messageClients(kTBMessageVPCEvent, (void *)(uintptr_t)code);
    return kIOReturnSuccess;
}

// IdeaPad VPC mailbox, read only (Linux ideapad-laptop read_ec_data): VPCW(1, cmd) starts the
// command, VPCR(1) reads back 0 when the EC has finished, then VPCR(0) is the data byte.
// Only the two event-register reads above use it; user space can't reach it.
bool local_thinkbook_VPC::readVPCData(uint32_t cmd, uint32_t *out) {
    if (!vpc || vpc->validateObject("VPCW") != kIOReturnSuccess ||
        vpc->validateObject("VPCR") != kIOReturnSuccess) return false;
    if (cmd != kTBVPCCmdReadVPC1 && cmd != kTBVPCCmdReadVPC2) return false;
    OSNumber *one = OSNumber::withNumber(1ULL, 32), *zero = OSNumber::withNumber(0ULL, 32),
             *c = OSNumber::withNumber(cmd, 32);
    bool done = false;
    // Try the lock instead of waiting on it: if a notification were ever delivered while a
    // user-space call holds it, waiting would deadlock. Missing one event read is harmless.
    bool locked = false;
    for (int i = 0; i < 25 && !locked; i++) {
        locked = IOLockTryLock(lock);
        if (!locked) IOSleep(2);
    }
    if (one && zero && c && locked) {
        OSObject *w[2] = {one, c};
        if (vpc->evaluateObject("VPCW", nullptr, w, 2) == kIOReturnSuccess) {
            for (int i = 0; i < 50 && !done; i++) {          // up to ~100 ms
                UInt32 busy = 1;
                OSObject *r[1] = {one};
                if (vpc->evaluateInteger("VPCR", &busy, r, 1) != kIOReturnSuccess) break;
                if (busy == 0) {
                    UInt32 v = 0;
                    OSObject *d[1] = {zero};
                    done = vpc->evaluateInteger("VPCR", &v, d, 1) == kIOReturnSuccess;
                    *out = v;
                } else {
                    IOSleep(2);
                }
            }
        }
    }
    if (locked) IOLockUnlock(lock);
    OSSafeReleaseNULL(one); OSSafeReleaseNULL(zero); OSSafeReleaseNULL(c);
    return done;
}

void local_thinkbook_VPC::stop(IOService *provider) {
    fanRelease(kTBFanReleaseShutdown);
    if (pmRegistered) {
        PMstop();
        pmRegistered = false;
    }
    if (fanWorkLoop) {
        if (fanTimer) {
            fanTimer->cancelTimeout();
            fanWorkLoop->removeEventSource(fanTimer);
            OSSafeReleaseNULL(fanTimer);
        }
        if (fanGate) {
            fanWorkLoop->removeEventSource(fanGate);
            OSSafeReleaseNULL(fanGate);
        }
        OSSafeReleaseNULL(fanWorkLoop);
    }
    OSSafeReleaseNULL(gzfd);
    OSSafeReleaseNULL(ec);
    OSSafeReleaseNULL(ecMap);
    OSSafeReleaseNULL(ecDesc);
    OSSafeReleaseNULL(wmiu);
    if (lock) {
        IOLockFree(lock);
        lock = nullptr;
    }
    OSSafeReleaseNULL(vpc);
    IOService::stop(provider);
}

IOACPIPlatformDevice *local_thinkbook_VPC::findWMIU() {
    if (wmiu) return wmiu;
    OSDictionary *match = IOService::nameMatching("WMIU");
    if (!match) return nullptr;
    OSIterator *it = IOService::getMatchingServices(match);
    match->release();
    if (!it) return nullptr;
    while (OSObject *o = it->getNextObject()) {
        IOACPIPlatformDevice *d = OSDynamicCast(IOACPIPlatformDevice, o);
        if (d && isLenovoUtilityWMI(d) && d->validateObject("WMSK") == kIOReturnSuccess) {
            d->retain();
            wmiu = d;
            break;
        }
    }
    it->release();
    return wmiu;
}

bool local_thinkbook_VPC::hasMethod(uint32_t method) {
    if (method >= kTBMethodCount || !vpc) return false;
    if (method == kTBMethodWMSK) return findWMIU() != nullptr;
    return vpc->validateObject(kMethodNames[method]) == kIOReturnSuccess;
}

IOReturn local_thinkbook_VPC::evaluate(uint32_t method, uint32_t arg, uint32_t *result) {
    if (method >= kTBMethodCount || !result) return kIOReturnBadArgument;
    if (!argumentAllowed(method, arg)) {
        LOG("refused %s(0x%x)", kMethodNames[method], arg);
        return kIOReturnBadArgument;
    }
    if (!hasMethod(method)) return kIOReturnUnsupported;

    bool takesArg = method != kTBMethodGBMD && method != kTBMethodHALS;
    IOReturn ret;
    UInt32 out = 0;

    IOLockLock(lock);
    if (method == kTBMethodWMSK) {
        // WMI method call: WMSK(instance 0, method id 2 = set feature, data = arg)
        OSNumber *a0 = OSNumber::withNumber(0ULL, 32), *a1 = OSNumber::withNumber(2ULL, 32),
                 *a2 = OSNumber::withNumber(arg, 32);
        if (!a0 || !a1 || !a2) {
            OSSafeReleaseNULL(a0); OSSafeReleaseNULL(a1); OSSafeReleaseNULL(a2);
            IOLockUnlock(lock);
            return kIOReturnNoMemory;
        }
        OSObject *params[3] = {a0, a1, a2};
        ret = wmiu->evaluateInteger("WMSK", &out, params, 3);
        a0->release(); a1->release(); a2->release();
    } else if (takesArg) {
        OSNumber *num = OSNumber::withNumber(arg, 32);
        if (!num) {
            IOLockUnlock(lock);
            return kIOReturnNoMemory;
        }
        OSObject *params[1] = {num};
        ret = vpc->evaluateInteger(kMethodNames[method], &out, params, 1);
        num->release();
    } else {
        ret = vpc->evaluateInteger(kMethodNames[method], &out);
    }
    IOLockUnlock(lock);

    if (ret != kIOReturnSuccess) {
        LOG("%s(0x%x) failed 0x%x", kMethodNames[method], arg, ret);
        return ret;
    }
    *result = out;
    if (takesArg && method != kTBMethodDYTC && method != kTBMethodKBLC && method != kTBMethodWMSK) publishState();
    // Switching to a stock DYTC mode (reset or MMC) hands power/temp limits back to BIOS FNQX.
    if (method == kTBMethodDYTC && fanGate) {
        uint32_t cmd = arg & 0x1FFU;
        uint32_t fn = (arg >> 12) & 0xFU;
        if (arg == kTBDYTCResetCooling || (cmd == 1 && fn == 0xBU)) {
            fanGate->runAction(&local_thinkbook_VPC::pwrActionClearCustomFlag);
        }
    }
    return kIOReturnSuccess;
}

// ---------------------------------------------------------------------------
// EC RAM, read-only
// ---------------------------------------------------------------------------
// Fan fields hold rpm/100 on the G4; a value above 255 is taken as rpm and scaled to match.
static uint8_t fanByte(UInt32 raw) {
    if (raw <= 255) return (uint8_t)raw;
    UInt32 v = (raw + 50) / 100;
    return v > 255 ? 255 : (uint8_t)v;
}

void local_thinkbook_VPC::copyEC(uint8_t *out, uint32_t size) {
    if (ecState == 2) {
        // ACPI fallback: only the four named EC fields, placed at their G4 offsets so the app
        // reads both layouts the same way. Everything else stays 0.
        bzero(out, size);
        IOACPIPlatformDevice *dev = findEC();
        if (!dev) return;
        UInt32 v = 0;
        if (ecHasField[0] && dev->evaluateInteger(kTBECFieldCPU, &v) == kIOReturnSuccess) out[0xB0] = (uint8_t)v;
        if (ecHasField[1] && dev->evaluateInteger(kTBECFieldGPU, &v) == kIOReturnSuccess) out[0xB4] = (uint8_t)v;
        if (ecHasField[2] && dev->evaluateInteger(kTBECFieldFan1, &v) == kIOReturnSuccess) out[0x06] = fanByte(v);
        if (ecHasField[3] && dev->evaluateInteger(kTBECFieldFan2, &v) == kIOReturnSuccess) out[0xFE] = fanByte(v);
        return;
    }
    // The ACPI field is ByteAcc, so read it a byte at a time like the firmware does.
    volatile const uint8_t *p = (volatile const uint8_t *)ecMap->getVirtualAddress();
    for (uint32_t i = 0; i < size; i++) out[i] = p[i];
}

IOReturn local_thinkbook_VPC::mapEC() {
    if (ecState == 1 || ecState == 2) return kIOReturnSuccess;
    if (ecState == -1) return kIOReturnUnsupported;

    IOACPIPlatformDevice *dev = findEC();
    if (!dev) {
        // EC0 may not be registered in IOKit yet during early boot; keep ecState = 0 so later reads retry.
        return kIOReturnNotReady;
    }
    if (IOReturn r = mapECMemory(dev); r == kIOReturnSuccess) {
        setProperty("ECSource", "mmio");
        ecState = 1;
        return kIOReturnSuccess;
    }

    // Fallback (ThinkBook 16p G6 ADR, AMD): its EC RAM is not at the G4 address, but the same
    // sensors are named fields of EC0. Only these exact names are used, never guessed ones: an
    // unknown name could be a method, and evaluating it would run firmware code.
    const char *names[4] = {kTBECFieldCPU, kTBECFieldGPU, kTBECFieldFan1, kTBECFieldFan2};
    for (int i = 0; i < 4; i++) ecHasField[i] = dev->validateObject(names[i]) == kIOReturnSuccess;
    if (ecHasField[0]) {
        LOG("EC: using ACPI fields (%s%s%s%s)", ecHasField[0] ? "CPUT " : "", ecHasField[1] ? "GPUT " : "",
            ecHasField[2] ? "FANS " : "", ecHasField[3] ? "FA2S" : "");
        setProperty("ECSource", "acpi");
        ecState = 2;
        return kIOReturnSuccess;
    }
    LOG("EC: no usable sensor source");
    setProperty("ECSource", "none");
    ecState = -1;
    return kIOReturnUnsupported;
}

// G4 path: maps the EC RAM block, after checking it against B1DC read through ACPI.
IOReturn local_thinkbook_VPC::mapECMemory(IOACPIPlatformDevice *dev) {
    UInt32 expected = 0;
    if (!dev || dev->evaluateInteger(kTBECCheckField, &expected) != kIOReturnSuccess || expected == 0) {
        LOG("EC RAM: no %s field to check against; not mapping", kTBECCheckField);
        return kIOReturnUnsupported;
    }

    ecDesc = IOMemoryDescriptor::withPhysicalAddress(kTBECBase, kTBECSize, kIODirectionIn);
    if (ecDesc) ecMap = ecDesc->map(kIOMapReadOnly | kIOMapInhibitCache);
    if (!ecMap) {
        OSSafeReleaseNULL(ecDesc);
        LOG("EC RAM: map failed");
        return kIOReturnNoMemory;
    }

    uint8_t buf[kTBECSize];
    volatile const uint8_t *p = (volatile const uint8_t *)ecMap->getVirtualAddress();
    for (uint32_t i = 0; i < kTBECSize; i++) buf[i] = p[i];
    UInt32 got = (UInt32)buf[kTBECCheckOffset] | ((UInt32)buf[kTBECCheckOffset + 1] << 8);
    if (got != (expected & 0xFFFF)) {
        LOG("EC RAM: layout check failed (%s ACPI=0x%x mapped=0x%x); not using it",
            kTBECCheckField, expected, got);
        OSSafeReleaseNULL(ecMap);
        OSSafeReleaseNULL(ecDesc);
        return kIOReturnUnsupported;
    }
    LOG("EC RAM: mapped 0x%llx (+0x%x), check %s=0x%x ok", kTBECBase, kTBECSize, kTBECCheckField, got);
    return kIOReturnSuccess;
}

IOReturn local_thinkbook_VPC::readEC(uint8_t *out, uint32_t size) {
    if (!out || size < kTBECSize) return kIOReturnBadArgument;
    IOLockLock(lock);
    IOReturn r = mapEC();
    if (r == kIOReturnSuccess) copyEC(out, kTBECSize);
    IOLockUnlock(lock);
    return r;
}

// Mirror the raw getters into the IORegistry so `ioreg -c local_thinkbook_VPC` is useful
// for debugging even without the app.
void local_thinkbook_VPC::publishState() {
    UInt32 v = 0;
    if (hasMethod(kTBMethodGBMD) && vpc->evaluateInteger("GBMD", &v) == kIOReturnSuccess)
        setProperty("GBMD", v, 32);
    if (hasMethod(kTBMethodHALS) && vpc->evaluateInteger("HALS", &v) == kIOReturnSuccess)
        setProperty("HALS", v, 32);
}

// ---------------------------------------------------------------------------
// Lenovo WMI "Other Mode" fan control + kernel lease watchdog (v1.6.0+)
// Only calls BIOS ACPI WMI methods on GZFD (_UID "GMZN"); never writes EC I/O ports directly.
// ---------------------------------------------------------------------------
uint64_t local_thinkbook_VPC::monotonicNowNS() {
    uint64_t absTime = 0, ns = 0;
    clock_get_uptime(&absTime);
    absolutetime_to_nanoseconds(absTime, &ns);
    return ns;
}

IOACPIPlatformDevice *local_thinkbook_VPC::findGameZoneWMI() {
    if (gzfd) return gzfd;
    OSDictionary *match = IOService::serviceMatching("IOACPIPlatformDevice");
    if (!match) return nullptr;
    OSIterator *it = IOService::getMatchingServices(match);
    match->release();
    if (!it) return nullptr;
    while (OSObject *o = it->getNextObject()) {
        IOACPIPlatformDevice *d = OSDynamicCast(IOACPIPlatformDevice, o);
        if (d && isGameZoneWMI(d) && d->validateObject("_WDG") == kIOReturnSuccess) {
            d->retain();
            gzfd = d;
            break;
        }
    }
    it->release();
    return gzfd;
}

void local_thinkbook_VPC::readECSensorsForGuard(uint32_t *cpuTempC, uint32_t *gpuTempC,
                                                uint32_t *fan1RPM, uint32_t *fan2RPM) {
    uint32_t cpu = 0, gpu = 0, f1 = 0, f2 = 0;
    uint8_t buf[kTBECSize];
    if (readEC(buf, kTBECSize) == kIOReturnSuccess) {
        uint32_t c = buf[0xB0];
        uint32_t g = buf[0xB4];
        if (c >= 1 && c <= 120) cpu = c;
        if (g >= 1 && g <= 120) gpu = g;
        f1 = (uint32_t)buf[0x06] * 100U;
        f2 = (uint32_t)buf[0xFE] * 100U;
    }

    // Secondary read-only fallback via GZFD.WMAE (0x05040000 CPUT / 0x05050000 GPUT) so the
    // kernel overheat emergency guard remains protected even if EC0 is temporarily unavailable.
    if (fanProbeState == 1) {
        uint32_t v = 0;
        if (cpu == 0 && fanWMAECPUTempReadable && wmaeGetLocked(kTBFanAttrCPUTemp, &v) == kIOReturnSuccess &&
            v >= 1 && v <= 120) {
            cpu = v;
        }
        if (gpu == 0 && fanWMAEGPUTempReadable && wmaeGetLocked(kTBFanAttrGPUTemp, &v) == kIOReturnSuccess &&
            v >= 1 && v <= 120) {
            gpu = v;
        }
    }

    if (cpuTempC) *cpuTempC = cpu;
    if (gpuTempC) *gpuTempC = gpu;
    if (fan1RPM)  *fan1RPM  = f1;
    if (fan2RPM)  *fan2RPM  = f2;
}

void local_thinkbook_VPC::publishFanPropertiesLocked() {
    setProperty("FanControlSupported", fanProbeState == 1);
    setProperty("Fan1Writable", fan1Writable);
    setProperty("Fan2Writable", fan2Writable);
    setProperty("FanFullSpeedSupported", fanFullSpeedWritable);
    setProperty("Fan1MinRPM", fan1MinRPM, 32);
    setProperty("Fan1MaxRPM", fan1MaxRPM, 32);
    setProperty("Fan2MinRPM", fan2MinRPM, 32);
    setProperty("Fan2MaxRPM", fan2MaxRPM, 32);
    setProperty("FanLeaseActive", fanLeaseActive);
    setProperty("FanEmergencyOverheat", fanEmergencyOverheat);
    setProperty("FanLastReleaseReason", fanLastReleaseReason, 32);
}

bool local_thinkbook_VPC::probeFanCapabilitiesLocked() {
    if (fanProbeState == 1) return true;
    if (fanProbeState == -1) return false;

    IOACPIPlatformDevice *dev = findGameZoneWMI();
    if (!dev) {
        // GZFD may not be attached yet during early boot; leave untested so a later call retries.
        return false;
    }

    // 1. Evaluate _WDG read-only and verify official Lenovo WMI GUIDs.
    OSObject *wdgObj = nullptr;
    if (dev->evaluateObject("_WDG", &wdgObj) != kIOReturnSuccess || !wdgObj) {
        fanProbeState = -1;
        publishFanPropertiesLocked();
        return false;
    }
    OSData *wdgData = OSDynamicCast(OSData, wdgObj);
    TBFanWDGInfo wdg{};
    bool wdgOk = wdgData && parseLenovoWDG((const uint8_t *)wdgData->getBytesNoCopy(),
                                           wdgData->getLength(), &wdg);
    wdgObj->release();
    if (!wdgOk) {
        LOG("fan WMI: target Lenovo Other/CapData00/FanTest GUIDs not present in GZFD._WDG");
        fanProbeState = -1;
        publishFanPropertiesLocked();
        return false;
    }

    char wmaeName[5] = {'W', 'M', wdg.otherMethodOID[0], wdg.otherMethodOID[1], '\0'};
    char wqa9Name[5] = {'W', 'Q', wdg.capData00OID[0],   wdg.capData00OID[1],   '\0'};
    char wqabName[5] = {'W', 'Q', wdg.fanTestDataOID[0], wdg.fanTestDataOID[1], '\0'};
    if (dev->validateObject(wmaeName) != kIOReturnSuccess ||
        dev->validateObject(wqa9Name) != kIOReturnSuccess ||
        dev->validateObject(wqabName) != kIOReturnSuccess) {
        LOG("fan WMI: methods %s/%s/%s missing on GZFD", wmaeName, wqa9Name, wqabName);
        fanProbeState = -1;
        publishFanPropertiesLocked();
        return false;
    }

    // 2. Evaluate WQAB(0) read-only for Fan 1 / Fan 2 safe [minRPM, maxRPM] ranges.
    TBFanTestRanges ranges{};
    OSNumber *zero = OSNumber::withNumber(0ULL, 32);
    if (!zero) return false;
    OSObject *wqabParam[1] = {zero};
    OSObject *wqabObj = nullptr;
    bool wqabOk = false;
    if (dev->evaluateObject(wqabName, &wqabObj, wqabParam, 1) == kIOReturnSuccess && wqabObj) {
        OSData *d = OSDynamicCast(OSData, wqabObj);
        if (d) wqabOk = parseLenovoFanTestData((const uint8_t *)d->getBytesNoCopy(), d->getLength(), &ranges);
        wqabObj->release();
    }
    zero->release();

    // 3. Evaluate WQA9(0..N-1) read-only to verify GET|SET capability flags for Fan1, Fan2, FullSpeed,
    // plus read-only GET capability for WMAE CPUT/GPUT fallback temperatures.
    bool capFan1RW = false, capFan2RW = false, capFullSpeedRW = false;
    bool capCPUTempRO = false, capGPUTempRO = false;
    uint32_t maxInst = wdg.capData00Instances;
    if (maxInst > 128) maxInst = 128;
    for (uint32_t i = 0; i < maxInst; i++) {
        OSNumber *idx = OSNumber::withNumber((uint64_t)i, 32);
        if (!idx) break;
        OSObject *p[1] = {idx};
        OSObject *capObj = nullptr;
        if (dev->evaluateObject(wqa9Name, &capObj, p, 1) == kIOReturnSuccess && capObj) {
            OSData *d = OSDynamicCast(OSData, capObj);
            uint32_t id = 0, sup = 0, defv = 0;
            if (d && parseLenovoCapData00Entry((const uint8_t *)d->getBytesNoCopy(), d->getLength(), &id, &sup, &defv)) {
                bool rw = (sup & (kTBFanCapSupportGet | kTBFanCapSupportSet)) ==
                          (kTBFanCapSupportGet | kTBFanCapSupportSet);
                bool ro = (sup & kTBFanCapSupportGet) != 0;
                if (id == kTBFanAttrFan1RPM && rw)     capFan1RW = true;
                if (id == kTBFanAttrFan2RPM && rw)     capFan2RW = true;
                if (id == kTBFanAttrFullSpeed && rw)   capFullSpeedRW = true;
                if (id == kTBFanAttrCPUTemp && ro)     capCPUTempRO = true;
                if (id == kTBFanAttrGPUTemp && ro)     capGPUTempRO = true;
            }
            capObj->release();
        }
        idx->release();
    }

    memcpy(fanWMAEName, wmaeName, sizeof(fanWMAEName));
    fan1MinRPM = ranges.hasFan1 ? ranges.fan1MinRPM : 0;
    fan1MaxRPM = ranges.hasFan1 ? ranges.fan1MaxRPM : 0;
    fan2MinRPM = ranges.hasFan2 ? ranges.fan2MinRPM : 0;
    fan2MaxRPM = ranges.hasFan2 ? ranges.fan2MaxRPM : 0;
    fan1Writable = wqabOk && ranges.hasFan1 && capFan1RW;
    fan2Writable = wqabOk && ranges.hasFan2 && capFan2RW;
    fanFullSpeedWritable = capFullSpeedRW;
    fanWMAECPUTempReadable = capCPUTempRO;
    fanWMAEGPUTempReadable = capGPUTempRO;

    if (!fan1Writable && !fan2Writable && !fanFullSpeedWritable) {
        LOG("fan WMI: firmware did not grant R/W fan attributes");
        fanProbeState = -1;
        publishFanPropertiesLocked();
        return false;
    }

    fanProbeState = 1;
    publishFanPropertiesLocked();
    LOG("fan WMI ready (%s): Fan1 %s [%u..%u], Fan2 %s [%u..%u], FullSpeed %s",
        fanWMAEName,
        fan1Writable ? "RW" : "RO", fan1MinRPM, fan1MaxRPM,
        fan2Writable ? "RW" : "RO", fan2MinRPM, fan2MaxRPM,
        fanFullSpeedWritable ? "RW" : "RO");
    return true;
}

IOReturn local_thinkbook_VPC::wmaeGetLocked(uint32_t attrId, uint32_t *outVal) {
    if (!gzfd || !fanWMAEName[0] || !outVal) return kIOReturnUnsupported;
    uint8_t buf[4] = {
        (uint8_t)(attrId & 0xFF), (uint8_t)((attrId >> 8) & 0xFF),
        (uint8_t)((attrId >> 16) & 0xFF), (uint8_t)((attrId >> 24) & 0xFF),
    };
    OSNumber *a0 = OSNumber::withNumber(0ULL, 32);
    OSNumber *a1 = OSNumber::withNumber((uint64_t)kTBFanWMAEMethodGet, 32);
    OSData   *a2 = OSData::withBytes(buf, sizeof(buf));
    if (!a0 || !a1 || !a2) {
        OSSafeReleaseNULL(a0); OSSafeReleaseNULL(a1); OSSafeReleaseNULL(a2);
        return kIOReturnNoMemory;
    }
    OSObject *params[3] = {a0, a1, a2};
    OSObject *retObj = nullptr;
    IOReturn r = gzfd->evaluateObject(fanWMAEName, &retObj, params, 3);
    a0->release(); a1->release(); a2->release();
    if (r != kIOReturnSuccess) {
        OSSafeReleaseNULL(retObj);
        return r;
    }
    if (OSNumber *n = OSDynamicCast(OSNumber, retObj)) {
        *outVal = n->unsigned32BitValue();
    } else if (OSData *d = OSDynamicCast(OSData, retObj); d && d->getLength() >= 4) {
        *outVal = tbReadLE32((const uint8_t *)d->getBytesNoCopy());
    } else {
        r = kIOReturnInvalid;
    }
    OSSafeReleaseNULL(retObj);
    return r;
}

IOReturn local_thinkbook_VPC::wmaeSetLocked(uint32_t attrId, uint32_t value) {
    if (!gzfd || !fanWMAEName[0]) return kIOReturnUnsupported;
    // Strict whitelist: only Fan 1/2 RPM, FullSpeed, and CPU power/temp limit attributes may be written.
    if (attrId != kTBFanAttrFan1RPM && attrId != kTBFanAttrFan2RPM && attrId != kTBFanAttrFullSpeed &&
        attrId != kTBPwrAttrCPUSPPT && attrId != kTBPwrAttrCPUSPL &&
        attrId != kTBPwrAttrCPUFPPT && attrId != kTBPwrAttrCPUTempLimit) {
        return kIOReturnBadArgument;
    }
    uint8_t buf[8] = {
        (uint8_t)(attrId & 0xFF), (uint8_t)((attrId >> 8) & 0xFF),
        (uint8_t)((attrId >> 16) & 0xFF), (uint8_t)((attrId >> 24) & 0xFF),
        (uint8_t)(value & 0xFF), (uint8_t)((value >> 8) & 0xFF),
        (uint8_t)((value >> 16) & 0xFF), (uint8_t)((value >> 24) & 0xFF),
    };
    OSNumber *a0 = OSNumber::withNumber(0ULL, 32);
    OSNumber *a1 = OSNumber::withNumber((uint64_t)kTBFanWMAEMethodSet, 32);
    OSData   *a2 = OSData::withBytes(buf, sizeof(buf));
    if (!a0 || !a1 || !a2) {
        OSSafeReleaseNULL(a0); OSSafeReleaseNULL(a1); OSSafeReleaseNULL(a2);
        return kIOReturnNoMemory;
    }
    OSObject *params[3] = {a0, a1, a2};
    OSObject *retObj = nullptr;
    IOReturn r = gzfd->evaluateObject(fanWMAEName, &retObj, params, 3);
    a0->release(); a1->release(); a2->release();
    OSSafeReleaseNULL(retObj);
    return r;
}

void local_thinkbook_VPC::scheduleWatchdogLocked() {
    if (!fanTimer) return;
    if (!fanLeaseActive) {
        fanTimer->cancelTimeout();
        return;
    }
    uint64_t now = monotonicNowNS();
    uint64_t remMS = (fanLeaseDeadlineNS > now) ? ((fanLeaseDeadlineNS - now + 999999ULL) / 1000000ULL) : 1ULL;
    if (remMS > 1000ULL) remMS = 1000ULL;
    if (remMS == 0) remMS = 1;
    fanTimer->setTimeoutMS((UInt32)remMS);
}

void local_thinkbook_VPC::restoreECAutoLocked(uint32_t reason, bool forceClearFullSpeed) {
    if (fanTimer) fanTimer->cancelTimeout();

    bool hadLease = fanLeaseActive || fanTarget1RPM != 0 || fanTarget2RPM != 0 || fanFullSpeedLeaseHeld;
    if (fanProbeState == 1) {
        if (fan1Writable && (hadLease || reason == kTBFanReleaseManual || reason == kTBFanReleaseSleep || reason == kTBFanReleaseShutdown)) {
            wmaeSetLocked(kTBFanAttrFan1RPM, 0);
        }
        if (fan2Writable && (hadLease || reason == kTBFanReleaseManual || reason == kTBFanReleaseSleep || reason == kTBFanReleaseShutdown)) {
            wmaeSetLocked(kTBFanAttrFan2RPM, 0);
        }
        if (fanFullSpeedWritable && (forceClearFullSpeed || fanFullSpeedLeaseHeld || fanEmergencyOverheat)) {
            wmaeSetLocked(kTBFanAttrFullSpeed, 0);
        }
    }

    fanLeaseActive = false;
    fanFullSpeedLeaseHeld = false;
    fanTarget1RPM = 0;
    fanTarget2RPM = 0;
    fanLeaseTTLSeconds = 0;
    fanLeaseDeadlineNS = 0;
    fanLeaseOwner = nullptr;
    if (hadLease || reason == kTBFanReleaseOverheat || reason == kTBFanReleaseManual) {
        fanLastReleaseReason = reason;
    }
    publishFanPropertiesLocked();
}

void local_thinkbook_VPC::onFanWatchdogLocked() {
    if (!fanLeaseActive) return;

    // 1. Hard lease expiry always takes priority to preserve zero-lockup safety.
    uint64_t now = monotonicNowNS();
    if (now >= fanLeaseDeadlineNS) {
        LOG("fan watchdog lease expired (%us): returning fans to EC auto", fanLeaseTTLSeconds);
        restoreECAutoLocked(kTBFanReleaseTimeout, true);
        return;
    }

    // 2. Overheat emergency guard (CPU >= 100°C or GPU >= 87°C):
    // Boost both fans to maxRPM (5500) instead of handing back to a slower EC curve.
    uint32_t cpu = 0, gpu = 0;
    readECSensorsForGuard(&cpu, &gpu, nullptr, nullptr);
    if (isOverheatEmergency(cpu, gpu)) {
        uint32_t max1 = fan1Writable ? maxSafeFanRPM(fan1MinRPM, fan1MaxRPM) : 0;
        uint32_t max2 = fan2Writable ? maxSafeFanRPM(fan2MinRPM, fan2MaxRPM) : 0;
        bool needBoost = !fanEmergencyOverheat ||
                         (fan1Writable && fanTarget1RPM < max1) ||
                         (fan2Writable && fanTarget2RPM < max2);
        fanEmergencyOverheat = true;
        if (needBoost) {
            LOG("fan watchdog OVERHEAT EMERGENCY (CPU=%uC GPU=%uC): boosting fans to max RPM (%u/%u)",
                cpu, gpu, max1, max2);
            if (fanFullSpeedWritable) wmaeSetLocked(kTBFanAttrFullSpeed, 1);
            if (fan1Writable) { wmaeSetLocked(kTBFanAttrFan1RPM, max1); fanTarget1RPM = max1; }
            if (fan2Writable) { wmaeSetLocked(kTBFanAttrFan2RPM, max2); fanTarget2RPM = max2; }
            publishFanPropertiesLocked();
        }
    } else if (fanEmergencyOverheat && isOverheatCleared(cpu, gpu)) {
        fanEmergencyOverheat = false;
        if (fanFullSpeedWritable && !fanFullSpeedLeaseHeld) {
            wmaeSetLocked(kTBFanAttrFullSpeed, 0);
        }
        publishFanPropertiesLocked();
    }

    scheduleWatchdogLocked();
}

void local_thinkbook_VPC::fanWatchdogFired(OSObject *owner, IOTimerEventSource *) {
    if (auto *self = OSDynamicCast(local_thinkbook_VPC, owner)) {
        self->onFanWatchdogLocked();
    }
}

struct FanSetTargetsArgs {
    local_thinkbook_VPCUserClient *client;
    uint32_t fan1RPM;
    uint32_t fan2RPM;
    uint32_t ttlSeconds;
    uint32_t flags;
    uint32_t applied1;
    uint32_t applied2;
};

struct FanSetFullSpeedArgs {
    local_thinkbook_VPCUserClient *client;
    uint32_t enable;
    uint32_t ttlSeconds;
    uint32_t flags;
    uint32_t applied;
};

IOReturn local_thinkbook_VPC::fanActionProbe(OSObject *owner, void *, void *, void *, void *) {
    if (auto *self = OSDynamicCast(local_thinkbook_VPC, owner)) {
        self->probeFanCapabilitiesLocked();
        self->probePowerLimitCapabilitiesLocked();
    }
    return kIOReturnSuccess;
}

// ---------------------------------------------------------------------------
// Official BIOS ALIB(0x0C) DPTCi + DYTC Custom Mode + WQA5/WMAE CPU limits (v1.7.0+)
// Zero bare-metal SMN/PCI poking; all SMU writes pass through BIOS's \_SB.ALIB(0x0C).
// ---------------------------------------------------------------------------
void local_thinkbook_VPC::publishPowerLimitPropertiesLocked() {
    setProperty("PowerLimitSupported", pwrProbeState == 1 && (pwrALIBPresent || pwrWMAETempWritable || pwrWMAESPLWritable));
    setProperty("ALIB0x0CReady", pwrALIBReady);
    setProperty("ALIBBlockedBySSDT", pwrALIBBlocked);
    setProperty("PowerLimitCustomActive", pwrCustomActive);
    setProperty("PowerLimitTempC", pwrApplied.tempC, 32);
    setProperty("PowerLimitSPLW", pwrApplied.splW, 32);
    setProperty("PowerLimitSPPTW", pwrApplied.spptW, 32);
    setProperty("PowerLimitFPPTW", pwrApplied.fpptW, 32);
}

void local_thinkbook_VPC::probePowerLimitCapabilitiesLocked() {
    if (pwrProbeState == 1 || pwrProbeState == -1) return;

    // 1. Check whether \_SB.ALIB exists in ACPI and inspect loaded SSDT tables read-only
    //    to detect whether a Darwin ALIB wrapper (e.g. NULMTH ALIBFIX Rev 2 vs Rev 3) blocks 0x0C.
    pwrALIBPresent = vpc && (vpc->validateObject("\\_SB.ALIB") == kIOReturnSuccess);
    pwrALIBBlocked = false;
    pwrALIBReady = pwrALIBPresent;

    if (pwrALIBPresent) {
        if (OSDictionary *match = IOService::serviceMatching("AppleACPIPlatformExpert")) {
            if (OSIterator *it = IOService::getMatchingServices(match)) {
                while (OSObject *o = it->getNextObject()) {
                    IOService *ape = OSDynamicCast(IOService, o);
                    if (!ape) continue;
                    OSObject *tablesObj = ape->copyProperty("ACPI Tables");
                    OSDictionary *tables = OSDynamicCast(OSDictionary, tablesObj);
                    if (tables) {
                        if (OSCollectionIterator *cit = OSCollectionIterator::withCollection(tables)) {
                            while (OSSymbol *key = OSDynamicCast(OSSymbol, cit->getNextObject())) {
                                OSData *aml = OSDynamicCast(OSData, tables->getObject(key));
                                if (!aml) continue;
                                TBALIBWrapperState st = analyzeALIBWrapperSSDT(
                                    (const uint8_t *)aml->getBytesNoCopy(), aml->getLength());
                                if (st == kTBALIBWrapperBlocks0x0C) {
                                    pwrALIBBlocked = true;
                                    pwrALIBReady = false;
                                } else if (st == kTBALIBWrapperAllows0x0C) {
                                    pwrALIBBlocked = false;
                                    pwrALIBReady = true;
                                    break;
                                }
                            }
                            cit->release();
                        }
                    }
                    OSSafeReleaseNULL(tablesObj);
                    break;
                }
                it->release();
            }
            match->release();
        }
    }

    // 2. Read-only probe of GZFD WQA5 (LENOVO_CAPABILITY_DATA_01) to learn this SKU's
    //    exact upper power/temp limits and official WMAE bounds.
    probeFanCapabilitiesLocked();
    if (IOACPIPlatformDevice *dev = findGameZoneWMI()) {
        OSObject *wdgObj = nullptr;
        TBFanWDGInfo wdg{};
        if (dev->evaluateObject("_WDG", &wdgObj) == kIOReturnSuccess && wdgObj) {
            if (OSData *wdgData = OSDynamicCast(OSData, wdgObj)) {
                parseLenovoWDG((const uint8_t *)wdgData->getBytesNoCopy(), wdgData->getLength(), &wdg);
            }
            wdgObj->release();
        }
        if (wdg.hasCapData01 && wdg.hasOtherMethod) {
            char wqa5Name[5] = {'W', 'Q', wdg.capData01OID[0], wdg.capData01OID[1], '\0'};
            if (dev->validateObject(wqa5Name) == kIOReturnSuccess) {
                uint32_t maxInst = wdg.capData01Instances;
                if (maxInst > 128) maxInst = 128;
                for (uint32_t i = 0; i < maxInst; i++) {
                    OSNumber *idx = OSNumber::withNumber((uint64_t)i, 32);
                    if (!idx) break;
                    OSObject *p[1] = {idx};
                    OSObject *capObj = nullptr;
                    if (dev->evaluateObject(wqa5Name, &capObj, p, 1) == kIOReturnSuccess && capObj) {
                        OSData *d = OSDynamicCast(OSData, capObj);
                        uint32_t id = 0, sup = 0, defv = 0, step = 0, minv = 0, maxv = 0;
                        if (d && parseLenovoCapData01Entry((const uint8_t *)d->getBytesNoCopy(), d->getLength(),
                                                           &id, &sup, &defv, &step, &minv, &maxv)) {
                            bool rw = (sup & (kTBFanCapSupportGet | kTBFanCapSupportSet)) ==
                                      (kTBFanCapSupportGet | kTBFanCapSupportSet);
                            if (rw && maxv >= minv && maxv > 0) {
                                if (id == kTBPwrCap01CPUTempLimit) {
                                    pwrWMAETempWritable = true;
                                    pwrWMAETempMinC = tbClampU32(minv, kTBPwrHardMinTempC, kTBPwrHardMaxTempC);
                                    pwrTempMaxC = tbClampU32(maxv, kTBPwrHardMinTempC, kTBPwrHardMaxTempC);
                                } else if (id == kTBPwrCap01CPUSPL) {
                                    pwrWMAESPLWritable = true;
                                    pwrWMAESPLMinW = tbClampU32(minv, kTBPwrHardMinSPLW, kTBPwrHardMaxSPLW);
                                    pwrSPLMaxW = tbClampU32(maxv, kTBPwrHardMinSPLW, kTBPwrHardMaxSPLW);
                                } else if (id == kTBPwrCap01CPUSPPT) {
                                    pwrWMAESPPTWritable = true;
                                    pwrWMAESPPTMinW = tbClampU32(minv, kTBPwrHardMinSPPTW, kTBPwrHardMaxSPPTW);
                                    pwrSPPTMaxW = tbClampU32(maxv, kTBPwrHardMinSPPTW, kTBPwrHardMaxSPPTW);
                                } else if (id == kTBPwrCap01CPUFPPT) {
                                    pwrWMAEFPPTWritable = true;
                                    pwrWMAEFPPTMinW = tbClampU32(minv, kTBPwrHardMinFPPTW, kTBPwrHardMaxFPPTW);
                                    pwrFPPTMaxW = tbClampU32(maxv, kTBPwrHardMinFPPTW, kTBPwrHardMaxFPPTW);
                                }
                            }
                        }
                        capObj->release();
                    }
                    idx->release();
                }
            }
        }
    }

    if (!pwrALIBPresent && !pwrWMAETempWritable && !pwrWMAESPLWritable) {
        pwrProbeState = -1;
    } else {
        pwrProbeState = 1;
    }
    publishPowerLimitPropertiesLocked();
    LOG("CPU power-limit probe: ALIB=%s ready=%s blocked=%s WMAE=%s T=[%u..%uC] SPL=[%u..%uW] sPPT=[%u..%uW] fPPT=[%u..%uW]",
        pwrALIBPresent ? "yes" : "no", pwrALIBReady ? "yes" : "no", pwrALIBBlocked ? "yes" : "no",
        (pwrWMAETempWritable || pwrWMAESPLWritable) ? "yes" : "no",
        kTBPwrHardMinTempC, pwrTempMaxC,
        kTBPwrHardMinSPLW, pwrSPLMaxW,
        kTBPwrHardMinSPPTW, pwrSPPTMaxW,
        kTBPwrHardMinFPPTW, pwrFPPTMaxW);
}

IOReturn local_thinkbook_VPC::callBIOSAlibDPTCiLocked(uint8_t paramId, uint32_t value) {
    if (!vpc || !pwrALIBReady) return kIOReturnNotReady;
    uint8_t buf[7];
    if (!buildDPTCiBuffer(paramId, value, buf)) return kIOReturnBadArgument;

    OSNumber *func = OSNumber::withNumber((uint64_t)kTBALIBFuncDPTCi, 32);
    OSData   *data = OSData::withBytes(buf, sizeof(buf));
    if (!func || !data) {
        OSSafeReleaseNULL(func); OSSafeReleaseNULL(data);
        return kIOReturnNoMemory;
    }
    OSObject *params[2] = {func, data};
    OSObject *retObj = nullptr;
    IOReturn r = vpc->evaluateObject("\\_SB.ALIB", &retObj, params, 2);
    func->release(); data->release();
    OSSafeReleaseNULL(retObj);
    return r;
}

struct PowerLimitSetArgs {
    TBPowerLimits req;
    TBPowerLimits applied;
};

IOReturn local_thinkbook_VPC::pwrActionGetStatus(OSObject *owner, void *a0, void *, void *, void *) {
    auto *self = OSDynamicCast(local_thinkbook_VPC, owner);
    auto *st = (TBPowerLimitStatus *)a0;
    if (!self || !st) return kIOReturnBadArgument;
    bzero(st, sizeof(*st));
    st->version = kTBPowerLimitStatusVersion;

    self->probePowerLimitCapabilitiesLocked();
    if (self->pwrProbeState != 1) return kIOReturnSuccess;

    uint32_t flags = kTBPwrFlagSupported;
    if (self->pwrALIBReady)   flags |= kTBPwrFlagALIBReady;
    if (self->pwrALIBBlocked) flags |= kTBPwrFlagALIBBlocked;
    if (self->pwrWMAETempWritable || self->pwrWMAESPLWritable) flags |= kTBPwrFlagWMAESupported;
    if (self->pwrCustomActive) flags |= kTBPwrFlagCustomActive;

    // Check current DYTC mode read-only to see if EC0.FCMO is in Custom Mode (CFI2 == 0x5).
    uint32_t dytcVal = 0;
    if (self->evaluate(kTBMethodDYTC, 2, &dytcVal) == kIOReturnSuccess) {
        if (((dytcVal >> 8) & 0xFU) == 0x5U) {
            flags |= kTBPwrFlagDYTCCustomMode;
        }
    }

    st->flags        = flags;
    st->tempMinC     = kTBPwrHardMinTempC;
    st->tempMaxC     = self->pwrTempMaxC;
    st->wmaeTempMinC = self->pwrWMAETempMinC;
    st->splMinW      = kTBPwrHardMinSPLW;
    st->splMaxW      = self->pwrSPLMaxW;
    st->wmaeSPLMinW  = self->pwrWMAESPLMinW;
    st->spptMinW     = kTBPwrHardMinSPPTW;
    st->spptMaxW     = self->pwrSPPTMaxW;
    st->fpptMinW     = kTBPwrHardMinFPPTW;
    st->fpptMaxW     = self->pwrFPPTMaxW;

    if (self->pwrCustomActive) {
        st->appliedTempC = self->pwrApplied.tempC;
        st->appliedSPLW  = self->pwrApplied.splW;
        st->appliedSPPTW = self->pwrApplied.spptW;
        st->appliedFPPTW = self->pwrApplied.fpptW;
    } else if (self->fanProbeState == 1) {
        uint32_t v = 0;
        if (self->pwrWMAETempWritable && self->wmaeGetLocked(kTBPwrAttrCPUTempLimit, &v) == kIOReturnSuccess)
            st->appliedTempC = v;
        if (self->pwrWMAESPLWritable && self->wmaeGetLocked(kTBPwrAttrCPUSPL, &v) == kIOReturnSuccess)
            st->appliedSPLW = v;
        if (self->pwrWMAESPPTWritable && self->wmaeGetLocked(kTBPwrAttrCPUSPPT, &v) == kIOReturnSuccess)
            st->appliedSPPTW = v;
        if (self->pwrWMAEFPPTWritable && self->wmaeGetLocked(kTBPwrAttrCPUFPPT, &v) == kIOReturnSuccess)
            st->appliedFPPTW = v;
    }
    return kIOReturnSuccess;
}

IOReturn local_thinkbook_VPC::pwrActionSet(OSObject *owner, void *a0, void *, void *, void *) {
    auto *self = OSDynamicCast(local_thinkbook_VPC, owner);
    auto *args = (PowerLimitSetArgs *)a0;
    if (!self || !args) return kIOReturnBadArgument;

    self->probePowerLimitCapabilitiesLocked();
    if (self->pwrProbeState != 1) return kIOReturnUnsupported;
    if (!self->pwrALIBReady) {
        // Blocked by older SSDT-ALIBFix Rev 2 (or \_SB.ALIB absent): refuse clearly instead of silent no-op.
        LOG("CPU power-limit set refused: ALIB(0x0C) not ready (blocked=%d)", self->pwrALIBBlocked);
        return kIOReturnNotReady;
    }

    TBPowerLimits lim = sanitizePowerLimits(args->req, self->pwrTempMaxC, self->pwrSPLMaxW,
                                            self->pwrSPPTMaxW, self->pwrFPPTMaxW);

    // 1. Switch DYTC into Custom Mode (0x1F5001 -> EC0.FCMO=3, ODV1=3) so WMAE forwards to FNQT/SALB
    //    and EC does not overwrite our limits with a stock Balanced/Performance FNQX table.
    uint32_t dytcOut = 0;
    (void)self->evaluate(kTBMethodDYTC, kTBDYTCCustomModeSet, &dytcOut);

    // 2. Apply via official GZFD.WMAE when inside WQA5 range, and via BIOS \_SB.ALIB(0x0C) DPTCi
    //    when extending down into the 70-84°C / 25-49W quiet envelope (same BIOS AM00 mutex path).
    IOReturn r = kIOReturnSuccess;
    if (self->pwrWMAETempWritable && lim.tempC >= self->pwrWMAETempMinC) {
        r = self->wmaeSetLocked(kTBPwrAttrCPUTempLimit, lim.tempC);
    } else {
        if (self->pwrWMAETempWritable) (void)self->wmaeSetLocked(kTBPwrAttrCPUTempLimit, self->pwrWMAETempMinC);
        r = self->callBIOSAlibDPTCiLocked(kTBDPTCiParamTempLimitC, lim.tempC);
    }
    if (r != kIOReturnSuccess) return r;

    if (self->pwrWMAESPLWritable && lim.splW >= self->pwrWMAESPLMinW) {
        r = self->wmaeSetLocked(kTBPwrAttrCPUSPL, lim.splW);
    } else {
        if (self->pwrWMAESPLWritable) (void)self->wmaeSetLocked(kTBPwrAttrCPUSPL, self->pwrWMAESPLMinW);
        r = self->callBIOSAlibDPTCiLocked(kTBDPTCiParamSPLmW, lim.splW * 1000U);
    }
    if (r != kIOReturnSuccess) return r;

    if (self->pwrWMAESPPTWritable && lim.spptW >= self->pwrWMAESPPTMinW) {
        r = self->wmaeSetLocked(kTBPwrAttrCPUSPPT, lim.spptW);
    } else {
        if (self->pwrWMAESPPTWritable) (void)self->wmaeSetLocked(kTBPwrAttrCPUSPPT, self->pwrWMAESPPTMinW);
        r = self->callBIOSAlibDPTCiLocked(kTBDPTCiParamSPPTmW, lim.spptW * 1000U);
    }
    if (r != kIOReturnSuccess) return r;

    if (self->pwrWMAEFPPTWritable && lim.fpptW >= self->pwrWMAEFPPTMinW) {
        r = self->wmaeSetLocked(kTBPwrAttrCPUFPPT, lim.fpptW);
    } else {
        if (self->pwrWMAEFPPTWritable) (void)self->wmaeSetLocked(kTBPwrAttrCPUFPPT, self->pwrWMAEFPPTMinW);
        r = self->callBIOSAlibDPTCiLocked(kTBDPTCiParamFPPTmW, lim.fpptW * 1000U);
    }
    if (r != kIOReturnSuccess) return r;

    self->pwrCustomActive = true;
    self->pwrApplied = lim;
    self->publishPowerLimitPropertiesLocked();
    args->applied = lim;
    LOG("CPU power limits applied: T=%uC SPL=%uW sPPT=%uW fPPT=%uW", lim.tempC, lim.splW, lim.spptW, lim.fpptW);
    return kIOReturnSuccess;
}

IOReturn local_thinkbook_VPC::pwrActionReset(OSObject *owner, void *a0, void *, void *, void *) {
    auto *self = OSDynamicCast(local_thinkbook_VPC, owner);
    if (!self) return kIOReturnBadArgument;
    uint32_t mode = (uint32_t)(uintptr_t)a0;
    uint32_t dytcArg = kTBDYTCResetCooling;
    if (mode == 1) dytcArg = kTBDYTCSetExtreme;
    else if (mode == 2) dytcArg = kTBDYTCSetSaving;

    self->pwrCustomActive = false;
    self->pwrApplied = TBPowerLimits{0, 0, 0, 0};
    self->publishPowerLimitPropertiesLocked();

    uint32_t out = 0;
    IOReturn r = self->evaluate(kTBMethodDYTC, dytcArg, &out);
    LOG("CPU power limits reset to stock DYTC (mode=%u, r=0x%x)", mode, r);
    return r;
}

IOReturn local_thinkbook_VPC::pwrActionClearCustomFlag(OSObject *owner, void *, void *, void *, void *) {
    auto *self = OSDynamicCast(local_thinkbook_VPC, owner);
    if (!self) return kIOReturnSuccess;
    if (self->pwrCustomActive) {
        self->pwrCustomActive = false;
        self->pwrApplied = TBPowerLimits{0, 0, 0, 0};
        self->publishPowerLimitPropertiesLocked();
    }
    return kIOReturnSuccess;
}

IOReturn local_thinkbook_VPC::powerLimitGetStatus(TBPowerLimitStatus *outStatus) {
    if (!outStatus) return kIOReturnBadArgument;
    if (!fanGate) return kIOReturnNotReady;
    return fanGate->runAction(&local_thinkbook_VPC::pwrActionGetStatus, outStatus);
}

IOReturn local_thinkbook_VPC::powerLimitSet(uint32_t tempC, uint32_t splW, uint32_t spptW, uint32_t fpptW,
                                            TBPowerLimits *appliedOut) {
    if (!fanGate) return kIOReturnNotReady;
    PowerLimitSetArgs args{{tempC, splW, spptW, fpptW}, {0, 0, 0, 0}};
    IOReturn r = fanGate->runAction(&local_thinkbook_VPC::pwrActionSet, &args);
    if (r == kIOReturnSuccess && appliedOut) *appliedOut = args.applied;
    return r;
}

IOReturn local_thinkbook_VPC::powerLimitReset(uint32_t dytcMode) {
    if (!fanGate) return kIOReturnNotReady;
    return fanGate->runAction(&local_thinkbook_VPC::pwrActionReset, (void *)(uintptr_t)dytcMode);
}

IOReturn local_thinkbook_VPC::fanActionGetStatus(OSObject *owner, void *a0, void *, void *, void *) {
    auto *self = OSDynamicCast(local_thinkbook_VPC, owner);
    auto *st = (TBFanStatus *)a0;
    if (!self || !st) return kIOReturnBadArgument;
    bzero(st, sizeof(*st));
    st->version = kTBFanStatusVersion;

    bool supported = self->probeFanCapabilitiesLocked();
    uint32_t cpu = 0, gpu = 0, ecFan1 = 0, ecFan2 = 0;
    self->readECSensorsForGuard(&cpu, &gpu, &ecFan1, &ecFan2);

    // Auto-clear overheat emergency boost once temperatures drop below cooldown threshold.
    if (self->fanEmergencyOverheat && isOverheatCleared(cpu, gpu)) {
        self->fanEmergencyOverheat = false;
        if (self->fanFullSpeedWritable && !self->fanFullSpeedLeaseHeld) {
            self->wmaeSetLocked(kTBFanAttrFullSpeed, 0);
        }
        self->publishFanPropertiesLocked();
    }

    st->cpuTempC = cpu;
    st->gpuTempC = gpu;
    st->fan1ActualRPM = ecFan1;
    st->fan2ActualRPM = ecFan2;
    st->lastReleaseReason = self->fanLastReleaseReason;

    if (!supported) return kIOReturnSuccess;

    uint32_t flags = kTBFanFlagSupported;
    if (self->fan1Writable)         flags |= kTBFanFlagFan1Writable;
    if (self->fan2Writable)         flags |= kTBFanFlagFan2Writable;
    if (self->fanFullSpeedWritable) flags |= kTBFanFlagFullSpeedWritable;
    if (self->fanLeaseActive)       flags |= kTBFanFlagLeaseActive;
    if (self->fanEmergencyOverheat) flags |= kTBFanFlagEmergencyOverheat;
    if (self->fanLeaseOwner)        flags |= kTBFanFlagLeaseBoundToClient;
    if (self->fanFullSpeedLeaseHeld) flags |= kTBFanFlagFullSpeedLeaseHeld;
    st->flags = flags;

    st->fan1MinRPM = self->fan1MinRPM;
    st->fan1MaxRPM = self->fan1MaxRPM;
    st->fan2MinRPM = self->fan2MinRPM;
    st->fan2MaxRPM = self->fan2MaxRPM;
    st->fan1TargetRPM = self->fanTarget1RPM;
    st->fan2TargetRPM = self->fanTarget2RPM;
    st->leaseTTLSeconds = self->fanLeaseTTLSeconds;

    if (self->fanLeaseActive) {
        uint64_t now = monotonicNowNS();
        if (self->fanLeaseDeadlineNS > now) {
            st->leaseRemainingMS = (uint32_t)((self->fanLeaseDeadlineNS - now) / 1000000ULL);
        }
    }

    uint32_t v = 0;
    if (self->fan1Writable && self->wmaeGetLocked(kTBFanAttrFan1RPM, &v) == kIOReturnSuccess)
        st->fan1ActualRPM = v;
    if (self->fan2Writable && self->wmaeGetLocked(kTBFanAttrFan2RPM, &v) == kIOReturnSuccess)
        st->fan2ActualRPM = v;
    if (self->fanFullSpeedLeaseHeld) {
        st->fullSpeed = 1;
    } else if (self->fanFullSpeedWritable && self->wmaeGetLocked(kTBFanAttrFullSpeed, &v) == kIOReturnSuccess) {
        st->fullSpeed = v ? 1 : 0;
    }

    return kIOReturnSuccess;
}

IOReturn local_thinkbook_VPC::fanActionSetTargets(OSObject *owner, void *a0, void *, void *, void *) {
    auto *self = OSDynamicCast(local_thinkbook_VPC, owner);
    auto *req = (FanSetTargetsArgs *)a0;
    if (!self || !req) return kIOReturnBadArgument;
    if (!self->probeFanCapabilitiesLocked()) return kIOReturnUnsupported;

    // Requesting (0, 0) always returns control cleanly to EC auto.
    if (req->fan1RPM == 0 && req->fan2RPM == 0) {
        self->restoreECAutoLocked(kTBFanReleaseManual, true);
        req->applied1 = 0;
        req->applied2 = 0;
        return kIOReturnSuccess;
    }

    if ((req->fan1RPM != 0 && !self->fan1Writable) || (req->fan2RPM != 0 && !self->fan2Writable)) {
        return kIOReturnUnsupported;
    }

    uint32_t t1 = self->fan1Writable ? sanitizeFanRPM(req->fan1RPM, self->fan1MinRPM, self->fan1MaxRPM) : 0;
    uint32_t t2 = self->fan2Writable ? sanitizeFanRPM(req->fan2RPM, self->fan2MinRPM, self->fan2MaxRPM) : 0;
    uint32_t ttl = clampFanLeaseTTL(req->ttlSeconds);

    uint32_t max1 = self->fan1Writable ? maxSafeFanRPM(self->fan1MinRPM, self->fan1MaxRPM) : 0;
    uint32_t max2 = self->fan2Writable ? maxSafeFanRPM(self->fan2MinRPM, self->fan2MaxRPM) : 0;
    uint32_t floor1 = self->fan1Writable ? emergencyMinFanRPM(self->fan1MinRPM, self->fan1MaxRPM) : 0;
    uint32_t floor2 = self->fan2Writable ? emergencyMinFanRPM(self->fan2MinRPM, self->fan2MaxRPM) : 0;

    uint32_t cpu = 0, gpu = 0;
    self->readECSensorsForGuard(&cpu, &gpu, nullptr, nullptr);
    bool emergencyBoosted = false;
    if (isOverheatEmergency(cpu, gpu)) {
        // Active overheat (CPU >= 100°C or GPU >= 87°C): force maxRPM cooling rather than slow EC.
        self->fanEmergencyOverheat = true;
        t1 = max1;
        t2 = max2;
        emergencyBoosted = true;
        LOG("fan overheat emergency (CPU=%uC GPU=%uC): boosting targets to max RPM (%u/%u)", cpu, gpu, t1, t2);
    } else if (self->fanEmergencyOverheat) {
        if (isOverheatCleared(cpu, gpu)) {
            self->fanEmergencyOverheat = false;
        } else if ((self->fan1Writable && t1 < floor1) || (self->fan2Writable && t2 < floor2)) {
            // During cooldown (above 93°C CPU / 80°C GPU), forbid low-speed lock (< 80% maxRPM) and boost to maxRPM.
            t1 = max1;
            t2 = max2;
            emergencyBoosted = true;
            LOG("fan overheat cooldown (CPU=%uC GPU=%uC): low-speed request boosted to max RPM (%u/%u)", cpu, gpu, t1, t2);
        }
    }

    // Set FullSpeed flag during emergency boost; otherwise clear stale FullSpeed so EC honors RPM targets.
    if (self->fanFullSpeedWritable) {
        uint32_t fs = 0;
        if (emergencyBoosted) {
            self->wmaeSetLocked(kTBFanAttrFullSpeed, 1);
        } else if (self->wmaeGetLocked(kTBFanAttrFullSpeed, &fs) == kIOReturnSuccess && fs != 0) {
            self->wmaeSetLocked(kTBFanAttrFullSpeed, 0);
        }
    }

    IOReturn r1 = self->fan1Writable ? self->wmaeSetLocked(kTBFanAttrFan1RPM, t1) : kIOReturnSuccess;
    IOReturn r2 = (r1 == kIOReturnSuccess && self->fan2Writable)
                      ? self->wmaeSetLocked(kTBFanAttrFan2RPM, t2)
                      : r1;
    if (r1 != kIOReturnSuccess || r2 != kIOReturnSuccess) {
        LOG("fan WMAE set failed (r1=0x%x r2=0x%x): restoring EC auto", r1, r2);
        self->restoreECAutoLocked(kTBFanReleaseManual, true);
        return r1 != kIOReturnSuccess ? r1 : r2;
    }

    self->fanTarget1RPM = t1;
    self->fanTarget2RPM = t2;
    self->fanFullSpeedLeaseHeld = false;
    self->fanLeaseActive = true;
    self->fanLeaseTTLSeconds = ttl;
    self->fanLeaseDeadlineNS = monotonicNowNS() + (uint64_t)ttl * 1000000000ULL;
    self->fanLeaseOwner = (req->flags & kTBFanSetBindToClient) ? req->client : nullptr;
    self->publishFanPropertiesLocked();
    self->scheduleWatchdogLocked();

    req->applied1 = t1;
    req->applied2 = t2;
    return kIOReturnSuccess;
}

IOReturn local_thinkbook_VPC::fanActionSetFullSpeed(OSObject *owner, void *a0, void *, void *, void *) {
    auto *self = OSDynamicCast(local_thinkbook_VPC, owner);
    auto *req = (FanSetFullSpeedArgs *)a0;
    if (!self || !req) return kIOReturnBadArgument;
    if (!self->probeFanCapabilitiesLocked()) return kIOReturnUnsupported;
    if (!self->fanFullSpeedWritable && !self->fan1Writable && !self->fan2Writable) return kIOReturnUnsupported;

    uint32_t enable = req->enable ? 1U : 0U;
    if (enable) {
        // FullSpeed is never blocked by overheat protection (it IS maximum cooling).
        // On 21U0 in Intelligent Cooling mode, WMAE 0x04020000 (EC0.FNST=1) alone is ignored by
        // the EC, so also drive Fan 1 & Fan 2 explicitly to WQAB maxRPM under the watchdog lease.
        uint32_t max1 = self->fan1Writable ? maxSafeFanRPM(self->fan1MinRPM, self->fan1MaxRPM) : 0;
        uint32_t max2 = self->fan2Writable ? maxSafeFanRPM(self->fan2MinRPM, self->fan2MaxRPM) : 0;
        uint32_t ttl = clampFanLeaseTTL(req->ttlSeconds > 0 ? req->ttlSeconds : kTBFanMaxTTLSeconds);

        if (self->fanFullSpeedWritable) {
            self->wmaeSetLocked(kTBFanAttrFullSpeed, 1);
        }
        IOReturn r1 = self->fan1Writable ? self->wmaeSetLocked(kTBFanAttrFan1RPM, max1) : kIOReturnSuccess;
        IOReturn r2 = (r1 == kIOReturnSuccess && self->fan2Writable)
                          ? self->wmaeSetLocked(kTBFanAttrFan2RPM, max2)
                          : r1;
        if (r1 != kIOReturnSuccess || r2 != kIOReturnSuccess) {
            LOG("fan FullSpeed WMAE set failed (r1=0x%x r2=0x%x): restoring EC auto", r1, r2);
            self->restoreECAutoLocked(kTBFanReleaseManual, true);
            return r1 != kIOReturnSuccess ? r1 : r2;
        }

        self->fanTarget1RPM = max1;
        self->fanTarget2RPM = max2;
        self->fanLeaseActive = true;
        self->fanFullSpeedLeaseHeld = true;
        self->fanLeaseTTLSeconds = ttl;
        self->fanLeaseDeadlineNS = monotonicNowNS() + (uint64_t)ttl * 1000000000ULL;
        self->fanLeaseOwner = (req->flags & kTBFanSetBindToClient) ? req->client : nullptr;
        self->publishFanPropertiesLocked();
        self->scheduleWatchdogLocked();
        req->applied = 1;
        return kIOReturnSuccess;
    }

    // Disabling FullSpeed writes 0 to Fan 1, Fan 2, and FullSpeed to cleanly return control to EC.
    self->restoreECAutoLocked(kTBFanReleaseManual, true);
    req->applied = 0;
    return kIOReturnSuccess;
}

IOReturn local_thinkbook_VPC::fanActionRelease(OSObject *owner, void *a0, void *, void *, void *) {
    auto *self = OSDynamicCast(local_thinkbook_VPC, owner);
    if (!self) return kIOReturnBadArgument;
    uint32_t reason = (uint32_t)(uintptr_t)a0;
    bool clearFS = (reason == kTBFanReleaseManual || reason == kTBFanReleaseSleep || reason == kTBFanReleaseShutdown);
    self->restoreECAutoLocked(reason, clearFS);
    // If temperatures are safe on explicit manual release, clear emergency indicator.
    if (reason == kTBFanReleaseManual && self->fanEmergencyOverheat) {
        uint32_t cpu = 0, gpu = 0;
        self->readECSensorsForGuard(&cpu, &gpu, nullptr, nullptr);
        if (isOverheatCleared(cpu, gpu)) {
            self->fanEmergencyOverheat = false;
            self->publishFanPropertiesLocked();
        }
    }
    return kIOReturnSuccess;
}

IOReturn local_thinkbook_VPC::fanActionClientClose(OSObject *owner, void *a0, void *, void *, void *) {
    auto *self = OSDynamicCast(local_thinkbook_VPC, owner);
    auto *client = (local_thinkbook_VPCUserClient *)a0;
    if (!self || !client) return kIOReturnSuccess;
    if (self->fanLeaseActive && self->fanLeaseOwner == client) {
        LOG("fan lease holder disconnected: returning fans to EC auto immediately");
        self->restoreECAutoLocked(kTBFanReleaseClientClose, false);
    }
    return kIOReturnSuccess;
}

IOReturn local_thinkbook_VPC::fanGetStatus(TBFanStatus *outStatus) {
    if (!outStatus) return kIOReturnBadArgument;
    if (!fanGate) return kIOReturnNotReady;
    return fanGate->runAction(&local_thinkbook_VPC::fanActionGetStatus, outStatus);
}

IOReturn local_thinkbook_VPC::fanSetTargets(local_thinkbook_VPCUserClient *client,
                                            uint32_t fan1RPM, uint32_t fan2RPM,
                                            uint32_t ttlSeconds, uint32_t flags,
                                            uint32_t *appliedFan1, uint32_t *appliedFan2) {
    if (!fanGate) return kIOReturnNotReady;
    FanSetTargetsArgs args{client, fan1RPM, fan2RPM, ttlSeconds, flags, 0, 0};
    IOReturn r = fanGate->runAction(&local_thinkbook_VPC::fanActionSetTargets, &args);
    if (r == kIOReturnSuccess) {
        if (appliedFan1) *appliedFan1 = args.applied1;
        if (appliedFan2) *appliedFan2 = args.applied2;
    }
    return r;
}

IOReturn local_thinkbook_VPC::fanSetFullSpeed(local_thinkbook_VPCUserClient *client,
                                              uint32_t enable, uint32_t ttlSeconds,
                                              uint32_t flags, uint32_t *appliedFullSpeed) {
    if (!fanGate) return kIOReturnNotReady;
    FanSetFullSpeedArgs args{client, enable, ttlSeconds, flags, 0};
    IOReturn r = fanGate->runAction(&local_thinkbook_VPC::fanActionSetFullSpeed, &args);
    if (r == kIOReturnSuccess && appliedFullSpeed) *appliedFullSpeed = args.applied;
    return r;
}

IOReturn local_thinkbook_VPC::fanRelease(uint32_t reason) {
    if (!fanGate) return kIOReturnSuccess;
    return fanGate->runAction(&local_thinkbook_VPC::fanActionRelease, (void *)(uintptr_t)reason);
}

void local_thinkbook_VPC::releaseFanLeaseForClient(local_thinkbook_VPCUserClient *client) {
    if (!fanGate || !client) return;
    fanGate->runAction(&local_thinkbook_VPC::fanActionClientClose, client);
}

// ===========================================================================
// local_thinkbook_WMIU — Lenovo special keys (speaker mute, mic mute, …)
// ===========================================================================
OSDefineMetaClassAndStructors(local_thinkbook_WMIU, IOService)

IOService *local_thinkbook_WMIU::probe(IOService *provider, SInt32 *score) {
    IOACPIPlatformDevice *d = OSDynamicCast(IOACPIPlatformDevice, provider);
    if (!d) return nullptr;
    if (isGameZoneWMI(d)) return IOService::probe(provider, score);   // record events only
    if (!isLenovoUtilityWMI(d)) return nullptr;
    if (d->validateObject("_WED") != kIOReturnSuccess) return nullptr;
    return IOService::probe(provider, score);
}

bool local_thinkbook_WMIU::start(IOService *provider) {
    if (!IOService::start(provider)) return false;
    wmi = OSDynamicCast(IOACPIPlatformDevice, provider);
    if (!wmi) return false;
    wmi->retain();
    gameZone = isGameZoneWMI(wmi);
    setProperty(gameZone ? "GameZoneEvents" : "SpecialKeyEvents", 0ULL, 32);
    registerService();
    LOG("%s: attached to %s", gameZone ? "gamezone events" : "special keys", provider->getName());
    return true;
}

void local_thinkbook_WMIU::stop(IOService *provider) {
    OSSafeReleaseNULL(wmi);
    IOService::stop(provider);
}

IOReturn local_thinkbook_WMIU::message(UInt32 type, IOService *provider, void *argument) {
    if (type != kIOACPIMessageDeviceNotification || !argument || !wmi)
        return IOService::message(type, provider, argument);
    UInt32 event = *(UInt32 *)argument;
    if (gameZone) {
        eventCount++;
        setProperty("GameZoneEvents", eventCount, 32);
        setProperty("LastGameZoneEvent", event, 32);
        LOG("gamezone notify 0x%x", event);
        messageClients(kTBMessageGameZoneEvent, (void *)(uintptr_t)event);
        return kIOReturnSuccess;
    }
    if (event != 0xD0) {
        LOG("special keys: ignored notify 0x%x", event);
        return kIOReturnSuccess;
    }
    // _WED(0xD0) returns the key code the EC stored for this press.
    OSNumber *arg = OSNumber::withNumber(0xD0ULL, 32);
    if (!arg) return kIOReturnNoMemory;
    OSObject *params[1] = {arg};
    UInt32 code = 0;
    IOReturn r = wmi->evaluateInteger("_WED", &code, params, 1);
    arg->release();
    if (r != kIOReturnSuccess) {
        LOG("special keys: _WED failed 0x%x", r);
        return kIOReturnSuccess;
    }
    eventCount++;
    setProperty("SpecialKeyEvents", eventCount, 32);
    setProperty("LastSpecialKey", code, 32);
    LOG("special key 0x%x", code);
    messageClients(kTBMessageSpecialKey, (void *)(uintptr_t)code);
    return kIOReturnSuccess;
}

// ===========================================================================
// local_thinkbook_VPCUserClient
// ===========================================================================
OSDefineMetaClassAndStructors(local_thinkbook_VPCUserClient, IOUserClient)

// kIOClientPrivilegeAdministrator only passes for root, so the menu-bar app (running as the
// logged-in user) would always be refused. Accept root, or a member of the "admin" group (gid 80).
// initWithTask runs in the opening process's context, so kauth_cred_get() is the caller's credential.
static bool callerIsAdmin(task_t owningTask) {
    if (IOUserClient::clientHasPrivilege(owningTask, kIOClientPrivilegeAdministrator) == kIOReturnSuccess)
        return true;
    kauth_cred_t cred = kauth_cred_get();
    if (!cred) return false;
    int member = 0;
    return kauth_cred_ismember_gid(cred, 80 /* admin */, &member) == 0 && member;
}

bool local_thinkbook_VPCUserClient::initWithTask(task_t owningTask, void *securityID, UInt32 type) {
    if (!IOUserClient::initWithTask(owningTask, securityID, type)) return false;
    // Only admin users may talk to the firmware.
    if (!callerIsAdmin(owningTask)) {
        LOG("refused non-admin client");
        return false;
    }
    task = owningTask;
    return true;
}

bool local_thinkbook_VPCUserClient::start(IOService *provider) {
    owner = OSDynamicCast(local_thinkbook_VPC, provider);
    if (!owner) return false;
    return IOUserClient::start(provider);
}

IOReturn local_thinkbook_VPCUserClient::clientClose() {
    if (owner) owner->releaseFanLeaseForClient(this);
    if (!isInactive()) terminate();
    return kIOReturnSuccess;
}

IOReturn local_thinkbook_VPCUserClient::externalMethod(uint32_t selector, IOExternalMethodArguments *args,
                                                       IOExternalMethodDispatch *, OSObject *, void *) {
    if (!owner || !args) return kIOReturnNotAttached;

    switch (selector) {
    case kTBSelectorEvaluate: {
        if (args->scalarInputCount != 2 || args->scalarOutputCount != 1) return kIOReturnBadArgument;
        uint32_t result = 0;
        IOReturn r = owner->evaluate((uint32_t)args->scalarInput[0], (uint32_t)args->scalarInput[1], &result);
        if (r == kIOReturnSuccess) args->scalarOutput[0] = result;
        return r;
    }
    case kTBSelectorHasMethod: {
        if (args->scalarInputCount != 1 || args->scalarOutputCount != 1) return kIOReturnBadArgument;
        args->scalarOutput[0] = owner->hasMethod((uint32_t)args->scalarInput[0]) ? 1 : 0;
        return kIOReturnSuccess;
    }
    case kTBSelectorReadEC: {
        if (args->scalarInputCount != 0 || !args->structureOutput || args->structureOutputSize < kTBECSize)
            return kIOReturnBadArgument;
        IOReturn r = owner->readEC((uint8_t *)args->structureOutput, args->structureOutputSize);
        if (r == kIOReturnSuccess) args->structureOutputSize = kTBECSize;
        return r;
    }
    case kTBSelectorFanGetStatus: {
        if (args->scalarInputCount != 0 || !args->structureOutput || args->structureOutputSize < sizeof(TBFanStatus))
            return kIOReturnBadArgument;
        TBFanStatus st{};
        IOReturn r = owner->fanGetStatus(&st);
        if (r == kIOReturnSuccess) {
            memcpy(args->structureOutput, &st, sizeof(st));
            args->structureOutputSize = sizeof(st);
        }
        return r;
    }
    case kTBSelectorFanSetTargets: {
        if (args->scalarInputCount != 4 || args->scalarOutputCount != 2) return kIOReturnBadArgument;
        uint32_t out1 = 0, out2 = 0;
        IOReturn r = owner->fanSetTargets(this,
                                          (uint32_t)args->scalarInput[0],
                                          (uint32_t)args->scalarInput[1],
                                          (uint32_t)args->scalarInput[2],
                                          (uint32_t)args->scalarInput[3],
                                          &out1, &out2);
        if (r == kIOReturnSuccess) {
            args->scalarOutput[0] = out1;
            args->scalarOutput[1] = out2;
        }
        return r;
    }
    case kTBSelectorFanSetFullSpeed: {
        if (args->scalarInputCount != 3 || args->scalarOutputCount != 1) return kIOReturnBadArgument;
        uint32_t applied = 0;
        IOReturn r = owner->fanSetFullSpeed(this,
                                            (uint32_t)args->scalarInput[0],
                                            (uint32_t)args->scalarInput[1],
                                            (uint32_t)args->scalarInput[2],
                                            &applied);
        if (r == kIOReturnSuccess) args->scalarOutput[0] = applied;
        return r;
    }
    case kTBSelectorFanRelease: {
        if (args->scalarInputCount != 0 || args->scalarOutputCount != 0) return kIOReturnBadArgument;
        return owner->fanRelease(kTBFanReleaseManual);
    }
    case kTBSelectorPowerLimitGetStatus: {
        if (args->scalarInputCount != 0 || !args->structureOutput || args->structureOutputSize < sizeof(TBPowerLimitStatus))
            return kIOReturnBadArgument;
        TBPowerLimitStatus st{};
        IOReturn r = owner->powerLimitGetStatus(&st);
        if (r == kIOReturnSuccess) {
            memcpy(args->structureOutput, &st, sizeof(st));
            args->structureOutputSize = sizeof(st);
        }
        return r;
    }
    case kTBSelectorPowerLimitSet: {
        if (args->scalarInputCount != 4 || args->scalarOutputCount != 4) return kIOReturnBadArgument;
        TBPowerLimits applied{};
        IOReturn r = owner->powerLimitSet((uint32_t)args->scalarInput[0],
                                          (uint32_t)args->scalarInput[1],
                                          (uint32_t)args->scalarInput[2],
                                          (uint32_t)args->scalarInput[3],
                                          &applied);
        if (r == kIOReturnSuccess) {
            args->scalarOutput[0] = applied.tempC;
            args->scalarOutput[1] = applied.splW;
            args->scalarOutput[2] = applied.spptW;
            args->scalarOutput[3] = applied.fpptW;
        }
        return r;
    }
    case kTBSelectorPowerLimitReset: {
        if (args->scalarInputCount != 1 || args->scalarOutputCount != 0) return kIOReturnBadArgument;
        return owner->powerLimitReset((uint32_t)args->scalarInput[0]);
    }
    }
    return kIOReturnUnsupported;
}
