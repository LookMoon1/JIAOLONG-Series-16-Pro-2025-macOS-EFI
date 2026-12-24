import Foundation
import IOKit

// mecctl — MechrevoEC v11 命令行工具（需配合 v11 驱动；v9 只读驱动仅支持 status）
// 注意：单次命令结束即关闭 UserClient 连接，会触发驱动「退出兜底」（释放本连接临时接管的强冷/风扇状态）。
//       需要长时间保持强冷或连续切档观察，请使用 GUI 控制中心或 integration_test（长连接）。

func regInt(_ service: io_object_t, _ key: String) -> Int? {
    guard let cf = IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() else { return nil }
    return (cf as? NSNumber)?.intValue
}

let args = CommandLine.arguments
func usage() -> Never {
    print("usage: mecctl status | mode <0|1|2> | boost <0|1> | restore | read <hexAddr>")
    print("  mode: 0=办公 1=均衡 2=狂暴；boost: 1=开启一键强冷 0=关闭强冷")
    exit(2)
}

guard args.count >= 2 else { usage() }

let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("MechrevoEC"))
guard service != 0 else { print("ERROR: MechrevoEC service not found"); exit(1) }
defer { IOObjectRelease(service) }

if args[1] == "status" {
    let drv = regInt(service, "DriverVersion") ?? -1
    print("DriverVersion=\(drv) PerfModeCode=\(regInt(service, "PerfModeCode") ?? -1) MafanRaw=0x\(String(regInt(service, "MafanRaw") ?? 0, radix: 16)) CpuRpm=\(regInt(service, "CpuFanRpm") ?? -1) GpuRpm=\(regInt(service, "GpuFanRpm") ?? -1) CpuPwmRaw=\(regInt(service, "CpuFanPwmRaw") ?? -1) GpuPwmRaw=\(regInt(service, "GpuFanPwmRaw") ?? -1) CpuTemp=\(regInt(service, "CpuTemp") ?? -1) GpuTemp=\(regInt(service, "GpuTemp") ?? -1) BoostActive=\(regInt(service, "FanBoostActive") ?? -1) BoostOwned=\(regInt(service, "BoostOwned") ?? -1) CurveOwned=\(regInt(service, "CurveOwned") ?? -1) Failures=\(regInt(service, "Failures") ?? -1)")
    exit(0)
}

var conn: io_connect_t = 0
let krOpen = IOServiceOpen(service, mach_task_self_, 0, &conn)
guard krOpen == KERN_SUCCESS else { print("ERROR: IOServiceOpen failed kr=0x\(String(UInt32(bitPattern: Int32(krOpen)), radix: 16))"); exit(1) }
defer { IOServiceClose(conn) }

// 校验 UserClient 真实版本，避免 v9 只读驱动下连接“假成功”
var ver: UInt64 = 0
var verCnt: UInt32 = 1
let krVer = IOConnectCallScalarMethod(conn, 0, nil, 0, &ver, &verCnt)
guard krVer == KERN_SUCCESS, ver >= 11 else {
    print("ERROR: control UserClient unavailable or driver < v11 (kr=0x\(String(UInt32(bitPattern: Int32(krVer)), radix: 16)), ver=\(ver)). 只读控制仅支持查询 status。")
    exit(1)
}

func callScalar(_ sel: UInt32, _ ins: [UInt64]) -> (UInt32, UInt64) {
    var out: [UInt64] = [0]
    var cnt: UInt32 = 1
    var r: IOReturn = kIOReturnError
    ins.withUnsafeBufferPointer { p in
        r = IOConnectCallScalarMethod(conn, sel, p.baseAddress, UInt32(ins.count), &out, &cnt)
    }
    return (UInt32(bitPattern: Int32(r)), out[0])
}

let cmd = args[1]
switch cmd {
case "mode":
    guard args.count >= 3, let m = UInt64(args[2]), m <= 2 else { usage() }
    let (r, rb) = callScalar(2, [m])
    print("mode ret=0x\(String(r, radix: 16)) mafanRb=0x\(String(rb, radix: 16))")
    exit(r == 0 ? 0 : 1)
case "boost":
    guard args.count >= 3, let b = UInt64(args[2]), b <= 1 else { usage() }
    let (r, rb) = callScalar(3, [b])
    print("boost ret=0x\(String(r, radix: 16)) activeRb=\(rb)")
    exit(r == 0 ? 0 : 1)
case "restore":
    let (r, _) = callScalar(5, [])
    print("restore ret=0x\(String(r, radix: 16))")
    exit(r == 0 ? 0 : 1)
case "read":
    guard args.count >= 3, let addr = UInt64(args[2], radix: 16), addr <= 0x1FFF else { usage() }
    let (r, rb) = callScalar(1, [addr])
    print(String(format: "ECRR(0x%04X) ret=0x%X value=0x%02X (%llu)", addr, r, rb, rb))
    exit(r == 0 ? 0 : 1)
default:
    usage()
}
