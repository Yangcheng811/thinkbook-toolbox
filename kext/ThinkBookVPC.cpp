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
    setProperty("IOUserClientClass", "local_thinkbook_VPCUserClient");
    // Present from the start, so user space can find this service before the first hotkey.
    setProperty("VPCEvents", 0ULL, 32);
    registerService();
    LOG("started on %s", provider->getName());
    return true;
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
    if (IOReturn r = mapECMemory(dev); r == kIOReturnSuccess) {
        setProperty("ECSource", "mmio");
        ecState = 1;
        return kIOReturnSuccess;
    }

    // Fallback (ThinkBook 16p G6 ADR, AMD): its EC RAM is not at the G4 address, but the same
    // sensors are named fields of EC0. Only these exact names are used, never guessed ones: an
    // unknown name could be a method, and evaluating it would run firmware code.
    if (dev) {
        const char *names[4] = {kTBECFieldCPU, kTBECFieldGPU, kTBECFieldFan1, kTBECFieldFan2};
        for (int i = 0; i < 4; i++) ecHasField[i] = dev->validateObject(names[i]) == kIOReturnSuccess;
    }
    if (dev && ecHasField[0]) {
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
    }
    return kIOReturnUnsupported;
}
