#include <stdio.h>
#include <stdint.h>
#include <IOKit/IOKitLib.h>

int main(void) {
    io_object_t service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("MechrevoEC"));
    if (!service) { printf("no service\n"); return 1; }
    io_connect_t conn = 0;
    kern_return_t kr = IOServiceOpen(service, mach_task_self(), 0, &conn);
    printf("IOServiceOpen kr=0x%08x conn=%u\n", kr, conn);
    if (kr != KERN_SUCCESS) return 1;

    // 测试 getVersion (selector 0, 0 in, 1 out)
    uint64_t out[4] = {0}; uint32_t outCnt = 1;
    kr = IOConnectCallScalarMethod(conn, 0, NULL, 0, out, &outCnt);
    printf("sel0 getVersion: kr=0x%08x out=%llu outCnt=%u\n", kr, (unsigned long long)out[0], outCnt);

    // 测试 readReg (selector 1, 1 in, 1 out)
    uint64_t in[2] = {0x751, 0};
    outCnt = 1; out[0] = 0;
    kr = IOConnectCallScalarMethod(conn, 1, in, 1, out, &outCnt);
    printf("sel1 readReg(0x751): kr=0x%08x out=0x%llx outCnt=%u\n", kr, (unsigned long long)out[0], outCnt);

    // 测试显式调用 io_connect_method MIG 的底层参数变体（看 inputCount 传 0/1 的区别）
    IOServiceClose(conn);
    return 0;
}
