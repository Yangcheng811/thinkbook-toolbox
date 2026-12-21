// ThinkBookVPC — tiny bridge from user space to the Lenovo VPC2004 ACPI device.
//
// It only evaluates a fixed whitelist of VPC methods with a fixed whitelist of
// arguments, so the user-space app can never call arbitrary ACPI code.
#pragma once

#include <IOKit/IOService.h>
#include <IOKit/IOUserClient.h>
#include <IOKit/IOLib.h>
#include <IOKit/acpi/IOACPIPlatformDevice.h>
#include <IOKit/acpi/IOACPITypes.h>
#include <sys/kauth.h>

#include "ThinkBookVPCPolicy.hpp"


enum TBVPCSelector : uint32_t {
    kTBSelectorEvaluate = 0,   // in: method, arg   out: result
    kTBSelectorHasMethod = 1,  // in: method        out: 1/0
    kTBSelectorReadEC = 2,     // out: struct, kTBECSize bytes of EC RAM (read-only)
    kTBSelectorCount
};

// The ThinkBook 16p Gen 4 EC exposes its RAM as SystemMemory (DSDT: OperationRegion ERAX,
// SystemMemory, 0xFE0B0400, 0xFF under \_SB.PC00.LPCB.EC0). Temperatures and fan values live
// there but no ACPI method reads them, so the driver offers a read-only copy of the block.
// Before first use it checks the mapping against an EC field read through ACPI (B1DC, the
// battery design capacity at 0xCA), so on a machine with a different layout it refuses.
#define kTBECBase 0xFE0B0400ULL
#define kTBECSize 0x100
#define kTBECCheckField "B1DC"
#define kTBECCheckOffset 0xCA
// ThinkBook 16p G6 ADR (AMD): no EC RAM at that address, so the driver reads these EC0 fields
// through ACPI instead (CPU/GPU temperature in °C, fan speeds in rpm/100) and places them at the
// G4 offsets (0xB0, 0xB4, 0x06, 0xFE). Only these exact names are ever evaluated.
#define kTBECFieldCPU "CPUT"
#define kTBECFieldGPU "GPUT"
#define kTBECFieldFan1 "FANS"
#define kTBECFieldFan2 "FA2S"

class local_thinkbook_VPC : public IOService {
    OSDeclareDefaultStructors(local_thinkbook_VPC)

public:
    bool start(IOService *provider) override;
    void stop(IOService *provider) override;

    IOReturn evaluate(uint32_t method, uint32_t arg, uint32_t *result);
    bool hasMethod(uint32_t method);
    // Firmware notifications on VPC0 (hotkeys such as Fn+Q). Records EC0.WEID, the event id the
    // firmware stored, and forwards it to user-space clients as kTBMessageVPCEvent.
    IOReturn message(UInt32 type, IOService *provider, void *argument) override;
    IOReturn readEC(uint8_t *out, uint32_t size);

private:
    IOACPIPlatformDevice *vpc = nullptr;
    IOACPIPlatformDevice *wmiu = nullptr;   // \_SB.WMIU, for WMSK (found lazily)
    IOLock *lock = nullptr;
    IOACPIPlatformDevice *findWMIU();
    IOACPIPlatformDevice *findEC();
    IOACPIPlatformDevice *ec = nullptr;      // EC0 (G4: \_SB.PC00.LPCB, G6: \_SB.PCI0.LPC0), found lazily
    uint32_t vpcEventCount = 0;
    void publishState();
    bool readVPCData(uint32_t cmd, uint32_t *out);   // VPC mailbox, event registers only

    // EC RAM (mapped lazily, read-only, uncached)
    IOMemoryDescriptor *ecDesc = nullptr;
    IOMemoryMap *ecMap = nullptr;
    int ecState = 0;   // 0 untested, 1 EC RAM mapped (G4), 2 ACPI fields (G6 ADR), -1 none
    bool ecHasField[4] = {false, false, false, false};   // CPUT, GPUT, FANS, FA2S
    IOReturn mapEC();
    IOReturn mapECMemory(IOACPIPlatformDevice *dev);
    void copyEC(uint8_t *out, uint32_t size);
};

// Message sent to user-space interest clients of local_thinkbook_WMIU on each Lenovo
// special-key event (WMIU Notify 0xD0). The argument is the key code from _WED(0xD0).
#define kTBMessageSpecialKey iokit_vendor_specific_msg(0x54)
// VPC0 notification; argument = EC0.WEID (e.g. 0xF4 from EC query _Q44, 0xF5/0xF6 brightness).
// When WEID is 0 (G6 ADR: _Q44 can't set it), kext 1.5.0+ sends the EC's VPC event bits
// (VPC2 << 8 | VPC1) in the upper 16 bits instead, with the lower 16 bits 0.
#define kTBMessageVPCEvent iokit_vendor_specific_msg(0x55)
// IdeaPad VPC mailbox commands (read) for the event registers.
#define kTBVPCCmdReadVPC1 0x10
#define kTBVPCCmdReadVPC2 0x1A
// GameZone WMI (\_SB.GZFD, _UID "GMZN") notification; argument = the notify code. Recorded only:
// the driver never calls GZFD._WED, which can change power settings by itself.
#define kTBMessageGameZoneEvent iokit_vendor_specific_msg(0x56)

// Attaches to the Lenovo "Super Hotkey" WMI device (\_SB.WMIU, PNP0C14, _UID "LSK20").
class local_thinkbook_WMIU : public IOService {
    OSDeclareDefaultStructors(local_thinkbook_WMIU)

public:
    IOService *probe(IOService *provider, SInt32 *score) override;
    bool start(IOService *provider) override;
    void stop(IOService *provider) override;
    IOReturn message(UInt32 type, IOService *provider, void *argument) override;

private:
    IOACPIPlatformDevice *wmi = nullptr;
    uint32_t eventCount = 0;
    bool gameZone = false;          // attached to GZFD (record only) instead of WMIU
};

class local_thinkbook_VPCUserClient : public IOUserClient {
    OSDeclareDefaultStructors(local_thinkbook_VPCUserClient)

public:
    bool initWithTask(task_t owningTask, void *securityID, UInt32 type) override;
    bool start(IOService *provider) override;
    IOReturn clientClose() override;
    IOReturn externalMethod(uint32_t selector, IOExternalMethodArguments *args,
                            IOExternalMethodDispatch *dispatch, OSObject *target,
                            void *reference) override;

private:
    local_thinkbook_VPC *owner = nullptr;
    task_t task = nullptr;
};
