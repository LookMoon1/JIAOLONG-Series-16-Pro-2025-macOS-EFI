// integration_test — 长连接集成测试（避免单次命令关闭连接触发退出兜底）
// 用法: ./integration_test [--test-pwm]
//   默认只测试本机已验证生效的功能：只读回读、三档切换、一键强冷开关、恢复自动。
//   加 --test-pwm 才会额外测试 selector 4 的固定百分比风扇转速（注意：本机 EC ProjectId=0x1A 固件不采纳该写入）。
#include <CoreFoundation/CoreFoundation.h>
#include <stdio.h>
#include <string.h>
#include <stdint.h>
#include <unistd.h>
#include <IOKit/IOKitLib.h>

static io_object_t service = 0;
static io_connect_t conn = 0;

int rInt(const char *key, int def) {
    CFNumberRef ref = IORegistryEntryCreateCFProperty(service, CFStringCreateWithCString(NULL, key, kCFStringEncodingUTF8), kCFAllocatorDefault, 0);
    if (!ref) return def;
    int v = def;
    CFNumberGetValue(ref, kCFNumberIntType, &v);
    CFRelease(ref);
    return v;
}

void statusLine(const char *tag) {
    printf("[%s] modeCode=%d mafan=0x%X  CPU=%dRPM(%.0f%%) GPU=%dRPM(%.0f%%)  Temp=%d/%dC  Boost=%d OwnBoost=%d OwnCurve=%d Fail=%d\n",
        tag, rInt("PerfModeCode", -1), rInt("MafanRaw", 0),
        rInt("CpuFanRpm", -1), rInt("CpuFanPwmRaw", -1) / 2.0,
        rInt("GpuFanRpm", -1), rInt("GpuFanPwmRaw", -1) / 2.0,
        rInt("CpuTemp", -1), rInt("GpuTemp", -1),
        rInt("FanBoostActive", -1), rInt("BoostOwned", -1), rInt("CurveOwned", -1), rInt("Failures", -1));
    fflush(stdout);
}

int main(int argc, char **argv) {
    int testPwm = (argc > 1 && strcmp(argv[1], "--test-pwm") == 0);

    service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("MechrevoEC"));
    if (!service) { printf("NO SERVICE\n"); return 1; }
    if (IOServiceOpen(service, mach_task_self(), 0, &conn) != KERN_SUCCESS) { printf("OPEN FAIL\n"); return 1; }

    uint64_t out = 0;
    uint32_t oc = 1;
    kern_return_t kr = IOConnectCallScalarMethod(conn, 0, NULL, 0, &out, &oc);
    printf("UserClient getVersion: kr=0x%x version=%llu, reg DriverVersion=%d\n", kr, (unsigned long long)out, rInt("DriverVersion", 0));
    if (kr != KERN_SUCCESS || out < 11) { printf("EXPECTED DRIVER VERSION >= 11\n"); return 2; }
    statusLine("初始");

    if (testPwm) {
        printf("\n==> [可选] 固定百分比风扇转速测试（本机固件已知不采纳）\n");
        kr = IOConnectCallScalarMethod(conn, 4, (uint64_t[]){40, 40}, 2, &out, &oc);
        printf("设定固定 40%%: kr=0x%x verified=%llu\n", kr, (unsigned long long)out);
        for (int i = 1; i <= 4; i++) { sleep(3); char t[32]; snprintf(t, 32, "40%% t+%ds", i * 3); statusLine(t); }
        kr = IOConnectCallScalarMethod(conn, 5, NULL, 0, NULL, NULL);
        printf("恢复自动: kr=0x%x\n", kr);
    }

    printf("\n==> 切档测试：办公 -> 均衡 -> 狂暴\n");
    for (int m = 0; m <= 2; m++) {
        uint64_t rb = 0;
        kr = IOConnectCallScalarMethod(conn, 2, (uint64_t[]){m}, 1, &rb, &oc);
        sleep(6);
        printf("setPerfMode(%d): kr=0x%x rb=0x%llx\n", m, kr, (unsigned long long)rb);
        statusLine("切档");
    }

    printf("\n==> 一键强冷：开 -> 关\n");
    kr = IOConnectCallScalarMethod(conn, 3, (uint64_t[]){1}, 1, &out, &oc);
    sleep(5);
    printf("boost ON: kr=0x%x statusRb=%llu\n", kr, (unsigned long long)out);
    statusLine("强冷中");

    kr = IOConnectCallScalarMethod(conn, 3, (uint64_t[]){0}, 1, &out, &oc);
    sleep(8);
    printf("boost OFF: kr=0x%x statusRb=%llu\n", kr, (unsigned long long)out);
    statusLine("强冷关闭");

    kr = IOConnectCallScalarMethod(conn, 5, NULL, 0, NULL, NULL);
    printf("\nrestoreAuto: kr=0x%x\n", kr);
    IOServiceClose(conn);
    return 0;
}
