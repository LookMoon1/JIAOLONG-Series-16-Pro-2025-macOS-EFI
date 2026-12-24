//
//  MechrevoEC.cpp — 机械革命蛟龙16Pro EC 监控与控制驱动 v11
//
//  通道：ACPI \_SB.INOU 的 ECRR(addr) / ECRW(addr, val)，底层为 eSPI 共享内存窗口。
//  风扇手动转速实现：官方 OEM MyFanManager / FanTable_Manager1p5（RAM Fan 1.5，16 点表）协议。
//  参考协议来源（许可证归属见项目 README）：
//    - Linux 主线 uniwill-acpi.c（转速/PWM/温度寄存器）
//    - XinLinYu/mechrevo-console（MyFanManager_RamFan1p5 / FanTable_Manager1p5 官方 16 点表与 ApExist 接管/释放序列）
//    - xjyzs/mechrevo-jiaolong-control-panel4linux（9955HX 同机型档位值）
//
//  安全约束：
//    1. 不触碰自定义 SSDT / EC0 端口 / 0x1804 等不稳定寄存器。
//    2. 仅开放白名单操作；写风扇转速时强制下限 20%，并内置 85℃/95℃ 高温安全提速保护。
//    3. 接管期间置位官方 ApExist (0x0741 bit0) 与 RAM Fan (0x0726 bit7)；恢复自动、切换标准档、
//       App 退出/异常断开、驱动停止时，完整清除上述接管标志并交还 EC 固件托管（机身物理键恢复可用）。
//

#include <IOKit/IOService.h>
#include <IOKit/IOUserClient.h>
#include <IOKit/IOLib.h>
#include <IOKit/IOTimerEventSource.h>
#include <IOKit/acpi/IOACPIPlatformDevice.h>
#include <mach/kmod.h>
#include <string.h>

// EC 寄存器地址
#define kRegCpuTemp          0x0449   // CPU 温度（实机满载对拍验证）
#define kRegGpuTemp          0x044F   // GPU 温度
#define kRegCpuRpmHi         0x0464   // CPU 风扇 RPM 高字节
#define kRegCpuRpmLo         0x0465   // CPU 风扇 RPM 低字节
#define kRegGpuRpmHi         0x046C   // GPU 风扇 RPM 高字节
#define kRegGpuRpmLo         0x046D   // GPU 风扇 RPM 低字节

#define kRegCustomEnable     0x0727   // 0x40 自定义模式灯/标志
#define kRegRamFanFlag       0x0726   // bit7 (0x80) = RAM Fan 1.5 自定义风扇表激活（bit3 AC Recovery 保留）
#define kRegSilentTurbo      0x0728   // 静音狂暴标志
#define kRegMafan            0x0751   // 模式控制：0xA0 办公, 0x00 均衡, 0x10 狂暴；bit6 (0x40) = 强冷位
#define kRegCpuDuty          0x075B   // 实时 PWM 占空比（0-200）
#define kRegGpuDuty          0x075C   // 实时 PWM 占空比（0-200）
#define kRegTrigger          0x0767   // bit2 = 一键强冷触发（bit0 Win锁, bit5 RGB 触发保持清零）
#define kRegStatus           0x0768   // bit2 = 一键强冷状态
#define kRegApBiosControl    0x0706   // 自定义模式开关：65(0x41)=Custom ON, 64(0x40)=Normal OFF
#define kRegFanSwitchSpeed   0x0787   // 调速平滑步进：(ms/100) | 0x80
#define kRegIndependentFlag  0x07C5   // bit7 = CPU/GPU 独立风扇控制（低 7 位 RGB 呼吸位需保留）
#define kRegApOem            0x0741   // bit0 = ApExist（官方软件接管风扇表标志）

// 官方 FanTable_Manager1p5 16 点表基址（各 16 字节）
#define kCpuUpTBase          0x0F00
#define kCpuDnTBase          0x0F10
#define kCpuDutyBase         0x0F20
#define kGpuUpTBase          0x0F30
#define kGpuDnTBase          0x0F40
#define kGpuDutyBase         0x0F50

// selector
enum {
    kSelGetVersion = 0,   // 0 in, 1 out (返回 11)
    kSelReadReg    = 1,   // 1 in (addr<=0x1FFF), 1 out (byte value)
    kSelSetMode    = 2,   // 1 in (0=办公,1=均衡,2=狂暴), 1 out (回读 0x751)
    kSelSetBoost   = 3,   // 1 in (0/1), 1 out (实际强冷状态)
    kSelSetFanSpd  = 4,   // 2 in (cpuPct 20..100, gpuPct 20..100), 1 out (1=验证成功)
    kSelRestoreAuto= 5,   // 0 in, 0 out
    kSelectorCount = 6
};

// 官方默认温度阶梯（16 点）
static const uint8_t kTempSteps[16] = { 0, 50, 55, 60, 65, 70, 75, 80, 85, 90, 95, 97, 99, 101, 103, 105 };

class MechrevoEC;

class MechrevoECUserClient : public IOUserClient
{
    OSDeclareDefaultStructors(MechrevoECUserClient)

public:
    virtual bool initWithTask(task_t owningTask, void *securityToken, UInt32 type,
                              OSDictionary *properties) override;
    virtual IOReturn externalMethod(uint32_t selector, IOExternalMethodArguments *arguments,
                                    IOExternalMethodDispatch *dispatch = NULL,
                                    OSObject *target = NULL, void *reference = NULL) override;
    virtual IOReturn clientClose(void) override;
    virtual IOReturn clientDied(void) override;
    virtual void free(void) override;

    bool setOwner(MechrevoEC *owner);
    void detachOwner();

private:
    static IOReturn sGetVersion(OSObject *target, void *ref, IOExternalMethodArguments *args);
    static IOReturn sReadReg(OSObject *target, void *ref, IOExternalMethodArguments *args);
    static IOReturn sSetMode(OSObject *target, void *ref, IOExternalMethodArguments *args);
    static IOReturn sSetBoost(OSObject *target, void *ref, IOExternalMethodArguments *args);
    static IOReturn sSetFanSpd(OSObject *target, void *ref, IOExternalMethodArguments *args);
    static IOReturn sRestoreAuto(OSObject *target, void *ref, IOExternalMethodArguments *args);

    MechrevoEC *fOwner = nullptr;
    bool        fClosed = false;
};

OSDefineMetaClassAndStructors(MechrevoECUserClient, IOUserClient)

class MechrevoEC : public IOService
{
    OSDeclareDefaultStructors(MechrevoEC)

public:
    virtual bool start(IOService *provider) override;
    virtual void stop(IOService *provider) override;
    virtual void free() override;
    virtual IOReturn newUserClient(task_t owningTask, void *securityID, UInt32 type,
                                   OSDictionary *properties, IOUserClient **handler) override;

    void timerFired(OSObject *owner, IOTimerEventSource *sender);

    IOReturn readByte(UInt32 addr, UInt8 *value);
    IOReturn setPerfMode(UInt32 mode, UInt32 *readback);
    IOReturn setFanBoost(bool on, UInt32 *readbackStatus);
    IOReturn setFanSpeed(UInt32 cpuPct, UInt32 gpuPct, UInt32 *verifiedOut);
    IOReturn restoreAuto();
    void restoreOwnedOverridesOnClientExit();

private:
    IOReturn ecReadUnlocked(UInt32 addr, UInt8 *value);
    IOReturn ecWriteUnlocked(UInt32 addr, UInt8 value);
    void sampleSensorsLocked();
    IOReturn restoreOwnedOverridesLocked(bool forceClearAuto); // forceClearAuto=true 时也清理非归属强冷并写回模式
    void releaseRamFanLocked();

    IOACPIPlatformDevice *fDevice    = nullptr;
    IOTimerEventSource   *fTimer     = nullptr;
    IOLock               *fLock      = nullptr;
    UInt32                fPollMs    = 1000;
    UInt64                fSeq       = 0;
    UInt32                fFailures  = 0;
    UInt32                fReadOK    = 0;

    UInt8                 fLastStdMafan = 0x00;
    UInt8                 fLastStdWild  = 0x00;
    bool                  fOwnedBoost   = false;
    bool                  fOwnedCurve   = false;
};

OSDefineMetaClassAndStructors(MechrevoEC, IOService)

// ======================= UserClient =======================

bool MechrevoECUserClient::initWithTask(task_t owningTask, void *securityToken, UInt32 type,
                                        OSDictionary *properties)
{
    return IOUserClient::initWithTask(owningTask, securityToken, type, properties);
}

bool MechrevoECUserClient::setOwner(MechrevoEC *owner)
{
    if (!owner) return false;
    owner->retain();
    fOwner = owner;
    return true;
}

void MechrevoECUserClient::detachOwner()
{
    if (fOwner) {
        fOwner->release();
        fOwner = nullptr;
    }
}

void MechrevoECUserClient::free(void)
{
    detachOwner();
    IOUserClient::free();
}

IOReturn MechrevoECUserClient::clientClose(void)
{
    if (fClosed) return kIOReturnSuccess;
    fClosed = true;
    if (fOwner) {
        fOwner->restoreOwnedOverridesOnClientExit();
        detachOwner();
    }
    terminate();
    return kIOReturnSuccess;
}

IOReturn MechrevoECUserClient::clientDied(void)
{
    return clientClose();
}

IOReturn MechrevoECUserClient::externalMethod(uint32_t selector, IOExternalMethodArguments *arguments,
                                              IOExternalMethodDispatch *dispatch, OSObject *target, void *reference)
{
    if (!fOwner || fClosed || !arguments) return kIOReturnNotReady;
    switch (selector) {
        case kSelGetVersion: return sGetVersion(this, NULL, arguments);
        case kSelReadReg:    return sReadReg(this, NULL, arguments);
        case kSelSetMode:    return sSetMode(this, NULL, arguments);
        case kSelSetBoost:   return sSetBoost(this, NULL, arguments);
        case kSelSetFanSpd:  return sSetFanSpd(this, NULL, arguments);
        case kSelRestoreAuto:return sRestoreAuto(this, NULL, arguments);
        default:             return kIOReturnBadArgument;
    }
}

IOReturn MechrevoECUserClient::sGetVersion(OSObject *target, void *ref, IOExternalMethodArguments *args)
{
    if (!args->scalarOutput) return kIOReturnBadArgument;
    args->scalarOutput[0] = 11;
    return kIOReturnSuccess;
}

IOReturn MechrevoECUserClient::sReadReg(OSObject *target, void *ref, IOExternalMethodArguments *args)
{
    MechrevoEC *owner = ((MechrevoECUserClient *)target)->fOwner;
    if (!owner || !args->scalarInput || !args->scalarOutput) return kIOReturnBadArgument;
    UInt32 addr = (UInt32)args->scalarInput[0];
    if (addr > 0x1FFF) return kIOReturnBadArgument;
    UInt8 v = 0;
    IOReturn ret = owner->readByte(addr, &v);
    if (ret == kIOReturnSuccess) args->scalarOutput[0] = v;
    return ret;
}

IOReturn MechrevoECUserClient::sSetMode(OSObject *target, void *ref, IOExternalMethodArguments *args)
{
    MechrevoEC *owner = ((MechrevoECUserClient *)target)->fOwner;
    if (!owner || !args->scalarInput || !args->scalarOutput) return kIOReturnBadArgument;
    UInt32 mode = (UInt32)args->scalarInput[0];
    UInt32 rb = 0;
    IOReturn ret = owner->setPerfMode(mode, &rb);
    args->scalarOutput[0] = rb;
    return ret;
}

IOReturn MechrevoECUserClient::sSetBoost(OSObject *target, void *ref, IOExternalMethodArguments *args)
{
    MechrevoEC *owner = ((MechrevoECUserClient *)target)->fOwner;
    if (!owner || !args->scalarInput || !args->scalarOutput) return kIOReturnBadArgument;
    UInt64 val = args->scalarInput[0];
    if (val > 1) return kIOReturnBadArgument;
    UInt32 rb = 0;
    IOReturn ret = owner->setFanBoost(val == 1, &rb);
    args->scalarOutput[0] = rb;
    return ret;
}

IOReturn MechrevoECUserClient::sSetFanSpd(OSObject *target, void *ref, IOExternalMethodArguments *args)
{
    MechrevoEC *owner = ((MechrevoECUserClient *)target)->fOwner;
    if (!owner || !args->scalarInput || !args->scalarOutput || args->scalarInputCount < 2) return kIOReturnBadArgument;
    UInt32 cpuPct = (UInt32)args->scalarInput[0];
    UInt32 gpuPct = (UInt32)args->scalarInput[1];
    UInt32 verified = 0;
    IOReturn ret = owner->setFanSpeed(cpuPct, gpuPct, &verified);
    args->scalarOutput[0] = verified;
    return ret;
}

IOReturn MechrevoECUserClient::sRestoreAuto(OSObject *target, void *ref, IOExternalMethodArguments *args)
{
    MechrevoEC *owner = ((MechrevoECUserClient *)target)->fOwner;
    if (!owner) return kIOReturnNotReady;
    return owner->restoreAuto();
}

// ======================= Driver =======================

bool MechrevoEC::start(IOService *provider)
{
    if (!IOService::start(provider)) return false;

    fDevice = static_cast<IOACPIPlatformDevice *>(provider);
    if (!fDevice) { stop(provider); return false; }

    fLock = IOLockAlloc();
    if (!fLock) { stop(provider); return false; }

    IOLockLock(fLock);
    UInt8 v = 0;
    IOReturn r = ecReadUnlocked(0x00, &v);
    setProperty("ProbeOK", (r == kIOReturnSuccess));
    setProperty("ProbeStatus", (UInt32)r, 32);
    setProperty("DriverVersion", (UInt32)11, 32);
    sampleSensorsLocked();
    IOLockUnlock(fLock);

    fTimer = IOTimerEventSource::timerEventSource(this,
                OSMemberFunctionCast(IOTimerEventSource::Action, this, &MechrevoEC::timerFired));
    if (fTimer && getWorkLoop() && getWorkLoop()->addEventSource(fTimer) == kIOReturnSuccess) {
        fTimer->setTimeoutMS(fPollMs);
    }

    registerService();
    return true;
}

void MechrevoEC::stop(IOService *provider)
{
    if (fTimer) {
        fTimer->cancelTimeout();
        if (getWorkLoop()) getWorkLoop()->removeEventSource(fTimer);
        fTimer->release();
        fTimer = nullptr;
    }
    if (fLock) {
        IOLockLock(fLock);
        if (fDevice && (fOwnedCurve || fOwnedBoost)) restoreOwnedOverridesLocked(false);
        IOLockUnlock(fLock);
        IOLockFree(fLock);
        fLock = nullptr;
    }
    fDevice = nullptr;
    IOService::stop(provider);
}

void MechrevoEC::free()
{
    if (fTimer) { fTimer->release(); fTimer = nullptr; }
    if (fLock)  { IOLockFree(fLock); fLock = nullptr; }
    IOService::free();
}

IOReturn MechrevoEC::newUserClient(task_t owningTask, void *securityID, UInt32 type,
                                   OSDictionary *properties, IOUserClient **handler)
{
    if (!handler) return kIOReturnBadArgument;
    *handler = NULL;

    MechrevoECUserClient *client = new MechrevoECUserClient;
    if (!client) return kIOReturnNoMemory;

    if (!client->initWithTask(owningTask, securityID, type, properties) ||
        !client->setOwner(this) ||
        !client->attach(this)) {
        client->release();
        return kIOReturnError;
    }
    client->start(this);
    client->registerService();
    *handler = client;
    return kIOReturnSuccess;
}

// ---------- 底层 ECRR / ECRW（调用前须持锁） ----------

IOReturn MechrevoEC::ecReadUnlocked(UInt32 addr, UInt8 *value)
{
    if (!fDevice || !value) return kIOReturnNotReady;

    OSNumber *p = OSNumber::withNumber((unsigned long long)addr, 32);
    if (!p) return kIOReturnNoMemory;
    OSObject *params[1] = { p };

    UInt32 v = 0xFFFFFFFF;
    IOReturn ret = fDevice->evaluateInteger("ECRR", &v, params, 1);
    p->release();
    IOSleep(2);

    if (ret != kIOReturnSuccess || v > 0xFF) {
        fFailures++;
        return kIOReturnError;
    }
    fReadOK++;
    *value = (UInt8)(v & 0xFF);
    return kIOReturnSuccess;
}

IOReturn MechrevoEC::ecWriteUnlocked(UInt32 addr, UInt8 value)
{
    if (!fDevice) return kIOReturnNotReady;

    OSNumber *pa = OSNumber::withNumber((unsigned long long)addr, 32);
    OSNumber *pv = OSNumber::withNumber((unsigned long long)value, 32);
    if (!pa || !pv) {
        if (pa) pa->release();
        if (pv) pv->release();
        return kIOReturnNoMemory;
    }
    OSObject *params[2] = { pa, pv };

    OSObject *result = nullptr;
    IOReturn ret = fDevice->evaluateObject("ECRW", &result, params, 2);
    if (result) result->release();
    pa->release();
    pv->release();
    IOSleep(5);

    if (ret != kIOReturnSuccess) fFailures++;
    return ret;
}

IOReturn MechrevoEC::readByte(UInt32 addr, UInt8 *value)
{
    if (!fLock || !value) return kIOReturnNotReady;
    IOLockLock(fLock);
    IOReturn r = ecReadUnlocked(addr, value);
    IOLockUnlock(fLock);
    return r;
}

// ---------- 定时采样 ----------

void MechrevoEC::sampleSensorsLocked()
{
    UInt8 tCpu = 0, tGpu = 0, r1h = 0, r1l = 0, r2h = 0, r2l = 0;
    UInt8 d1 = 0, d2 = 0, mafan = 0, custom = 0, wild = 0, status = 0, apoem = 0, ramFan = 0;

    ecReadUnlocked(kRegCpuTemp, &tCpu);
    ecReadUnlocked(kRegGpuTemp, &tGpu);
    ecReadUnlocked(kRegCpuRpmHi, &r1h);
    ecReadUnlocked(kRegCpuRpmLo, &r1l);
    ecReadUnlocked(kRegGpuRpmHi, &r2h);
    ecReadUnlocked(kRegGpuRpmLo, &r2l);
    ecReadUnlocked(kRegCpuDuty, &d1);
    ecReadUnlocked(kRegGpuDuty, &d2);
    ecReadUnlocked(kRegMafan, &mafan);
    ecReadUnlocked(kRegCustomEnable, &custom);
    ecReadUnlocked(kRegSilentTurbo, &wild);
    ecReadUnlocked(kRegStatus, &status);
    ecReadUnlocked(kRegApOem, &apoem);
    ecReadUnlocked(kRegRamFanFlag, &ramFan);

    UInt32 cpuRpm = ((UInt32)r1h << 8) | r1l;
    UInt32 gpuRpm = ((UInt32)r2h << 8) | r2l;
    bool boostOn = ((status & 0x04) != 0) || ((mafan & 0x40) != 0);

    // 按官方 DecodeFanModeByte：看 bit4 (0x10) 与 bit7 (0x80) 判断狂暴/办公/均衡，bit6 (0x40) 为强冷叠加位
    UInt32 modeCode = 100;
    if ((ramFan & 0x80) != 0) modeCode = 5;          // RAM Fan 1.5 手动/自定义风扇转速激活中
    else if (custom == 0x40 && (mafan & 0xB0) == 0) modeCode = 4;
    else {
        UInt8 bm = mafan & 0xB0; // bit7 + bit5 + bit4
        if ((bm & 0x80) && !(bm & 0x10)) modeCode = 0;       // 办公 (0x80 / 0xA0)
        else if ((bm & 0x10) && !(bm & 0x80)) modeCode = (wild == 0x01 && (apoem & 0x01)) ? 3 : 2; // 狂暴
        else modeCode = 1;                                    // 均衡
    }

    if (modeCode <= 3 && (mafan & 0x40) == 0) {
        fLastStdMafan = mafan & ~0x40;
        fLastStdWild  = (modeCode == 2) ? wild : 0x00;
    }

    setProperty("CpuTemp", (UInt32)tCpu, 32);
    setProperty("GpuTemp", (UInt32)tGpu, 32);
    setProperty("CpuFanRpm", cpuRpm, 32);
    setProperty("GpuFanRpm", gpuRpm, 32);
    setProperty("CpuFanPwmRaw", (UInt32)d1, 32);
    setProperty("GpuFanPwmRaw", (UInt32)d2, 32);
    setProperty("PerfModeCode", modeCode, 32);
    setProperty("MafanRaw", (UInt32)mafan, 32);
    setProperty("CustomRaw", (UInt32)custom, 32);
    setProperty("FanBoostActive", (UInt32)(boostOn ? 1 : 0), 32);
    setProperty("ApOemRaw", (UInt32)apoem, 32);
    setProperty("RamFanRaw", (UInt32)ramFan, 32);
    setProperty("BoostOwned", fOwnedBoost);
    setProperty("CurveOwned", fOwnedCurve);

    fSeq++;
    setProperty("Seq", fSeq, 64);
    setProperty("Failures", fFailures, 32);
}

void MechrevoEC::timerFired(OSObject *owner, IOTimerEventSource *sender)
{
    if (fLock) {
        IOLockLock(fLock);
        if (fDevice) sampleSensorsLocked();
        IOLockUnlock(fLock);
    }
    sender->setTimeoutMS(fPollMs);
}

// ---------- 白名单控制命令 ----------

IOReturn MechrevoEC::setPerfMode(UInt32 mode, UInt32 *readback)
{
    if (!fLock || mode > 2) return kIOReturnBadArgument;
    IOLockLock(fLock);
    if (!fDevice) { IOLockUnlock(fLock); return kIOReturnNotReady; }

    // 若之前在自定义风扇转速或强冷状态，先完整释放交还给 EC，再按标准档切换
    restoreOwnedOverridesLocked(false);

    IOReturn r = ecWriteUnlocked(kRegCustomEnable, 0x00);
    UInt8 base = (mode == 0) ? 0xA0 : (mode == 1) ? 0x00 : 0x10;
    if (r == kIOReturnSuccess) r = ecWriteUnlocked(kRegMafan, base);
    if (r == kIOReturnSuccess && mode == 2) r = ecWriteUnlocked(kRegSilentTurbo, 0x00);

    fLastStdMafan = base;
    fLastStdWild  = 0x00;

    UInt8 rb = 0;
    ecReadUnlocked(kRegMafan, &rb);
    if (readback) *readback = rb;
    sampleSensorsLocked();

    IOLockUnlock(fLock);
    if (r != kIOReturnSuccess || (rb & 0xB0) != (base & 0xB0)) return kIOReturnError;
    return kIOReturnSuccess;
}

IOReturn MechrevoEC::setFanBoost(bool on, UInt32 *readbackStatus)
{
    if (!fLock) return kIOReturnNotReady;
    IOLockLock(fLock);
    if (!fDevice) { IOLockUnlock(fLock); return kIOReturnNotReady; }

    // 若自定义风扇转速占用中，先释放它再做强冷（避免两种策略打架）
    if (fOwnedCurve) releaseRamFanLocked();

    UInt8 cur = 0;
    IOReturn r = ecReadUnlocked(kRegTrigger, &cur);
    if (r == kIOReturnSuccess) {
        UInt8 next = (cur & ~0x04 & ~0x21);
        if (on) next |= 0x04;
        r = ecWriteUnlocked(kRegTrigger, next);
    }
    IOSleep(500); // 给 EC 足够锁存时间

    UInt8 st = 0, mf = 0;
    ecReadUnlocked(kRegStatus, &st);
    ecReadUnlocked(kRegMafan, &mf);
    UInt32 active = ((st & 0x04) || (mf & 0x40)) ? 1 : 0;

    if (on) {
        fOwnedBoost = true;
    } else {
        fOwnedBoost = false;
        // 清掉 0x751 的 bit6 强冷位，恢复当前基准模式字节
        UInt8 curMf = mf;
        ecWriteUnlocked(kRegMafan, curMf & ~0x40);
        IOSleep(200);
    }
    sampleSensorsLocked();
    IOLockUnlock(fLock);
    if (readbackStatus) *readbackStatus = active;
    return r;
}

// 释放 RAM Fan 1.5 自定义风扇表并清 ApExist，交还 EC 固件（调用前须持锁）
void MechrevoEC::releaseRamFanLocked()
{
    UInt8 b726 = 0, b7C5 = 0, b741 = 0;
    if (ecReadUnlocked(kRegRamFanFlag, &b726) == kIOReturnSuccess && (b726 & 0x80))
        ecWriteUnlocked(kRegRamFanFlag, b726 & 0x7F);
    ecWriteUnlocked(kRegApBiosControl, 64); // 64 = Custom OFF
    if (ecReadUnlocked(kRegIndependentFlag, &b7C5) == kIOReturnSuccess && (b7C5 & 0x80))
        ecWriteUnlocked(kRegIndependentFlag, b7C5 & 0x7F);

    UInt8 base = (fLastStdMafan == 0xA0 || fLastStdMafan == 0x10) ? fLastStdMafan : (UInt8)(fLastStdMafan & ~0x40);
    ecWriteUnlocked(kRegMafan, base);

    if (ecReadUnlocked(kRegApOem, &b741) == kIOReturnSuccess && (b741 & 0x01))
        ecWriteUnlocked(kRegApOem, b741 & 0xFE); // ClearApExistOnShutdown

    fOwnedCurve = false;
}

IOReturn MechrevoEC::setFanSpeed(UInt32 cpuPct, UInt32 gpuPct, UInt32 *verifiedOut)
{
    if (!fLock) return kIOReturnBadArgument;
    if (cpuPct < 20 || cpuPct > 100 || gpuPct < 20 || gpuPct > 100) return kIOReturnBadArgument;

    IOLockLock(fLock);
    if (!fDevice) { IOLockUnlock(fLock); if (verifiedOut) *verifiedOut = 0; return kIOReturnNotReady; }
    if (verifiedOut) *verifiedOut = 0;

    // 先确保强冷关闭，避免覆盖手动转速
    UInt8 trig = 0;
    if (ecReadUnlocked(kRegTrigger, &trig) == kIOReturnSuccess && (trig & 0x04)) {
        ecWriteUnlocked(kRegTrigger, trig & ~0x04 & ~0x21);
    }
    fOwnedBoost = false;

    // 1. 置位 ApExist (0x0741 bit0)，EC 才开始读取内存 RAM Fan 1.5 表
    UInt8 b741 = 0;
    ecReadUnlocked(kRegApOem, &b741);
    if ((b741 & 0x01) == 0) ecWriteUnlocked(kRegApOem, b741 | 0x01);
    UInt8 rb741 = 0;
    ecReadUnlocked(kRegApOem, &rb741);
    if ((rb741 & 0x01) == 0) { IOLockUnlock(fLock); return kIOReturnError; }

    // 2. ApBiosControl = 65 (Custom ON) + RAM Fan 激活标志 EC[0x0726] bit7
    ecWriteUnlocked(kRegApBiosControl, 65);
    UInt8 baseMf = (fLastStdMafan == 0xA0 || fLastStdMafan == 0x10) ? fLastStdMafan : 0x00;
    ecWriteUnlocked(kRegMafan, baseMf & ~0x40);
    UInt8 b726 = 0;
    ecReadUnlocked(kRegRamFanFlag, &b726);
    ecWriteUnlocked(kRegRamFanFlag, b726 | 0x80);

    // 3. 调速平滑步进 (EC[0x0787]) 300ms -> 3 | 0x80
    ecWriteUnlocked(kRegFanSwitchSpeed, (UInt8)(3 | 0x80));

    // 4. 独立控制标志 bit7（左右不同值时开启，相同时关闭），保留低 7 位 RGB 呼吸位
    bool independent = (cpuPct != gpuPct);
    UInt8 b7C5 = 0;
    ecReadUnlocked(kRegIndependentFlag, &b7C5);
    UInt8 target7C5 = (UInt8)((b7C5 & 0x7F) | (independent ? 0x80 : 0x00));
    ecWriteUnlocked(kRegIndependentFlag, target7C5);

    // 5. 构造两路 16 点 Duty 表（固定目标转速 + 85℃/95℃ 高温安全提速保护，全部单调不减）
    uint8_t dutyL[16], dutyR[16];
    uint32_t baseL = cpuPct * 2, baseR = gpuPct * 2;
    uint8_t prevL = 0, prevR = 0;
    for (int i = 0; i < 16; i++) {
        uint32_t dl = baseL, dr = baseR;
        if (kTempSteps[i] >= 95) { dl = 200; dr = 200; }
        else if (kTempSteps[i] >= 85) { if (dl < 170) dl = 170; if (dr < 170) dr = 170; }
        if (i > 0) { if (dl < prevL) dl = prevL; if (dr < prevR) dr = prevR; }
        dutyL[i] = (uint8_t)dl; dutyR[i] = (uint8_t)dr;
        prevL = dutyL[i]; prevR = dutyR[i];
    }

    IOReturn ret = kIOReturnSuccess;
    const UInt32 upB[2] = { kCpuUpTBase, kGpuUpTBase };
    const UInt32 dnB[2] = { kCpuDnTBase, kGpuDnTBase };
    const UInt32 dtB[2] = { kCpuDutyBase, kGpuDutyBase };
    const uint8_t *dArr[2] = { dutyL, dutyR };

    for (int ch = 0; ch < 2; ch++) {
        for (int i = 0; i < 16; i++) {
            uint8_t upVal = (i < 15) ? kTempSteps[i + 1] : (uint8_t)0xFF;
            if (ecWriteUnlocked(upB[ch] + (UInt32)i, upVal) != kIOReturnSuccess) ret = kIOReturnError;
            if (i < 15) {
                uint8_t dnVal = (i == 0) ? (uint8_t)45 : (uint8_t)(kTempSteps[i] - 4);
                if (ecWriteUnlocked(dnB[ch] + (UInt32)(i + 1), dnVal) != kIOReturnSuccess) ret = kIOReturnError;
            }
            if (ecWriteUnlocked(dtB[ch] + (UInt32)i, dArr[ch][i]) != kIOReturnSuccess) ret = kIOReturnError;
        }
    }

    // 6. 全点位回读校验（16 点 Duty + ApExist + RAM Fan 激活标志 + 独立位）
    bool ok = (ret == kIOReturnSuccess);
    for (int ch = 0; ch < 2 && ok; ch++) {
        for (int i = 0; i < 16; i++) {
            uint8_t rb = 0;
            if (ecReadUnlocked(dtB[ch] + (UInt32)i, &rb) != kIOReturnSuccess || rb != dArr[ch][i]) {
                ok = false; break;
            }
        }
    }
    UInt8 chk726 = 0, chk7C5 = 0;
    ecReadUnlocked(kRegRamFanFlag, &chk726);
    ecReadUnlocked(kRegIndependentFlag, &chk7C5);
    if (!(chk726 & 0x80) || (((chk7C5 & 0x80) != 0) != independent)) ok = false;

    fOwnedCurve = true; // 无论回读是否全通过，退出时都由我们兜底释放接管，确保安全
    sampleSensorsLocked();
    IOLockUnlock(fLock);

    if (verifiedOut) *verifiedOut = ok ? 1 : 0;
    return ok ? kIOReturnSuccess : kIOReturnError;
}

IOReturn MechrevoEC::restoreOwnedOverridesLocked(bool forceClearAuto)
{
    if (fOwnedCurve) releaseRamFanLocked();
    if (fOwnedBoost || forceClearAuto) {
        UInt8 cur = 0, mf = 0;
        if (ecReadUnlocked(kRegTrigger, &cur) == kIOReturnSuccess && (cur & 0x04)) {
            ecWriteUnlocked(kRegTrigger, cur & ~0x04 & ~0x21);
        }
        if (ecReadUnlocked(kRegMafan, &mf) == kIOReturnSuccess && (mf & 0x40)) {
            ecWriteUnlocked(kRegMafan, mf & ~0x40);
        }
        fOwnedBoost = false;
    }
    return kIOReturnSuccess;
}

IOReturn MechrevoEC::restoreAuto()
{
    if (!fLock) return kIOReturnNotReady;
    IOLockLock(fLock);
    IOReturn ret = kIOReturnSuccess;
    if (fDevice) {
        // 恢复自动 = 明确交还全部风扇控制：退出 RAM Fan、清 ApExist、关强冷，回当前基准模式
        restoreOwnedOverridesLocked(true);
        // 即便 fOwnedCurve 为 false 但 EC 残留 RAM Fan 位，也一并清理
        UInt8 b726 = 0, b741 = 0;
        ecReadUnlocked(kRegRamFanFlag, &b726);
        if (b726 & 0x80) { ecWriteUnlocked(kRegRamFanFlag, b726 & 0x7F); ecWriteUnlocked(kRegApBiosControl, 64); }
        ecReadUnlocked(kRegApOem, &b741);
        if (b741 & 0x01) ecWriteUnlocked(kRegApOem, b741 & 0xFE);

        uint8_t cust = 0;
        if (ecReadUnlocked(kRegCustomEnable, &cust) == kIOReturnSuccess && cust == 0x40) {
            ecWriteUnlocked(kRegCustomEnable, 0x00);
        }
        UInt8 target = (fLastStdMafan == 0xA0 || fLastStdMafan == 0x10) ? fLastStdMafan : 0x00;
        ret = ecWriteUnlocked(kRegMafan, target & ~0x40);
        fLastStdMafan = target & ~0x40;
        fOwnedCurve = false;
        fOwnedBoost = false;
        sampleSensorsLocked();
    }
    IOLockUnlock(fLock);
    return ret;
}

void MechrevoEC::restoreOwnedOverridesOnClientExit()
{
    if (!fLock) return;
    IOLockLock(fLock);
    if (fDevice && (fOwnedBoost || fOwnedCurve)) {
        restoreOwnedOverridesLocked(false);
        sampleSensorsLocked();
    }
    IOLockUnlock(fLock);
}

// kext 必须导出 _kmod_info，否则内核集合拒绝链接（项目踩坑第 3 条）
extern "C" {
static kern_return_t mec_kmod_start(struct kmod_info *ki, void *data) { return KERN_SUCCESS; }
static kern_return_t mec_kmod_stop(struct kmod_info *ki, void *data) { return KERN_SUCCESS; }
KMOD_EXPLICIT_DECL(com.local.MechrevoEC, "1.11", mec_kmod_start, mec_kmod_stop)
}
