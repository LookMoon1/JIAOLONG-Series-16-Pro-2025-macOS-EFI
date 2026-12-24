import Cocoa
import IOKit
import SwiftUI

// ==================== IOKit 控制通道（与实测通过的版本完全一致） ====================

private let kSelGetVersion: UInt32 = 0
private let kSelSetMode: UInt32 = 2
private let kSelSetBoost: UInt32 = 3
private let kSelRestoreAuto: UInt32 = 5

private func regInt(_ service: io_object_t, _ key: String) -> Int? {
    guard let cf = IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() else { return nil }
    return (cf as? NSNumber)?.intValue
}

private func regBool(_ service: io_object_t, _ key: String) -> Bool {
    guard let cf = IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() else { return false }
    return (cf as? NSNumber)?.boolValue ?? false
}

final class ECModel: ObservableObject {
    @Published var modeCode: Int = -1          // 0办公 1均衡 2狂暴 3静音狂暴 4自定义 5自定义风扇
    @Published var boostActive: Bool = false
    @Published var cpuRpm: Int = -1
    @Published var gpuRpm: Int = -1
    @Published var cpuPwm: Double = 0
    @Published var gpuPwm: Double = 0
    @Published var cpuTemp: Int = -1
    @Published var gpuTemp: Int = -1
    @Published var connected: Bool = false
    @Published var mafanRaw: Int = 0
    @Published var failures: Int = 0
    @Published var seq: Int = 0
    @Published var toast: String = ""
    @Published var toastOK: Bool = true
    @Published var quitRestore: Bool = true

    private var service: io_object_t = 0
    private var conn: io_connect_t = 0
    private var userClientVerified = false
    private var timer: Timer?
    private var toastWork: DispatchWorkItem?

    init() {
        connectDriver()
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.tick()
        }
    }

    deinit {
        timer?.invalidate()
        closeConn()
        if service != 0 { IOObjectRelease(service) }
    }

    private func closeConn() {
        if conn != 0 { IOServiceClose(conn); conn = 0 }
    }

    func connectDriver() {
        if service == 0 {
            service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("MechrevoEC"))
        }
        guard service != 0 else { return }

        if !userClientVerified {
            closeConn()
            var c: io_connect_t = 0
            if IOServiceOpen(service, mach_task_self_, 0, &c) == KERN_SUCCESS {
                conn = c
                var out: [UInt64] = [0]
                var count: UInt32 = 1
                let r = IOConnectCallScalarMethod(conn, kSelGetVersion, nil, 0, &out, &count)
                userClientVerified = (r == KERN_SUCCESS && out[0] >= 11)
            }
        }
    }

    func callScalar(_ sel: UInt32, _ inputs: [UInt64] = []) -> (IOReturn, UInt64) {
        guard connected else { return (kIOReturnNotReady, 0) }
        let ins = inputs
        var out: [UInt64] = [0]
        var outCount: UInt32 = 1
        let r = ins.withUnsafeBufferPointer { p in
            IOConnectCallScalarMethod(conn, sel, p.baseAddress, UInt32(ins.count), &out, &outCount)
        }
        return (r, out[0])
    }

    func refresh() {
        if service == 0 { connectDriver(); return }
        if conn == 0 || !userClientVerified { connectDriver() }

        connected = userClientVerified && conn != 0
        let modeCodeVal = regInt(service, "PerfModeCode") ?? 100
        modeCode = modeCodeVal
        boostActive = (regInt(service, "FanBoostActive") ?? 0) == 1
        cpuRpm = regInt(service, "CpuFanRpm") ?? -1
        gpuRpm = regInt(service, "GpuFanRpm") ?? -1
        cpuPwm = Double(regInt(service, "CpuFanPwmRaw") ?? 0) / 2.0
        gpuPwm = Double(regInt(service, "GpuFanPwmRaw") ?? 0) / 2.0
        cpuTemp = regInt(service, "CpuTemp") ?? -1
        gpuTemp = regInt(service, "GpuTemp") ?? -1
        mafanRaw = regInt(service, "MafanRaw") ?? 0
        failures = regInt(service, "Failures") ?? 0
        seq = regInt(service, "Seq") ?? 0
        _ = regBool(service, "ProbeOK")
    }

    private func tick() {
        refresh()
    }

    private func flash(_ text: String, ok: Bool = true, autoClear: Bool = false) {
        toastWork?.cancel()
        toast = text
        toastOK = ok
        if autoClear {
            let work = DispatchWorkItem { [weak self] in
                self?.toast = ""
            }
            toastWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 5.0, execute: work)
        }
    }

    func setMode(_ m: Int) {
        guard connected else { flash("控制通道未就绪，请稍候重试", ok: false); return }
        let (r, _) = callScalar(kSelSetMode, [UInt64(m)])
        let names = ["办公", "均衡", "狂暴"]
        if r == KERN_SUCCESS {
            flash("已切换至「\(names[m])」模式", ok: true, autoClear: true)
        } else {
            flash("模式切换失败 (0x\(String(UInt32(bitPattern: r), radix: 16)))", ok: false)
        }
        refresh()
    }

    func setBoost(_ on: Bool) {
        guard connected else { flash("控制通道未就绪，请稍候重试", ok: false); return }
        let (r, _) = callScalar(kSelSetBoost, [on ? 1 : 0])
        if r == KERN_SUCCESS {
            flash(on ? "强冷开启指令已发送，风扇正在加速至全速" : "已退出强冷，正在恢复原档位风扇曲线", ok: true, autoClear: true)
        } else {
            flash("强冷指令失败 (0x\(String(UInt32(bitPattern: r), radix: 16)))", ok: false)
        }
        refresh()
    }

    func restoreAuto() {
        guard connected else { flash("控制通道未就绪", ok: false); return }
        let (r, _) = callScalar(kSelRestoreAuto)
        if r == KERN_SUCCESS {
            flash("已关闭强冷并恢复 EC 自动风扇调速", ok: true, autoClear: true)
        } else {
            flash("恢复自动失败 (0x\(String(UInt32(bitPattern: r), radix: 16)))", ok: false)
        }
        refresh()
    }

    func cleanupOnQuit() {
        timer?.invalidate()
        if quitRestore && connected {
            _ = callScalar(kSelRestoreAuto)
        }
        closeConn()
        if service != 0 { IOObjectRelease(service); service = 0 }
    }
}

// ==================== 主题色与视觉组件 ====================

private extension Color {
    static let bgTop    = Color(red: 0.055, green: 0.065, blue: 0.095)
    static let bgBottom = Color(red: 0.09,  green: 0.105, blue: 0.155)
    static let cardBg   = Color.white.opacity(0.045)
    static let office   = Color(red: 0.20, green: 0.83, blue: 0.60)  // 清新绿
    static let balanced = Color(red: 0.25, green: 0.75, blue: 1.00)  // 冰蓝
    static let rage     = Color(red: 1.00, green: 0.38, blue: 0.32)  // 活力红橙
    static let boost    = Color(red: 1.00, green: 0.55, blue: 0.20)  // 琥珀橙
    static let subText  = Color(red: 0.60, green: 0.64, blue: 0.72)
}

struct GlassCard<Content: View>: View {
    let content: Content
    init(@ViewBuilder _ c: () -> Content) { self.content = c() }

    var body: some View {
        content
            .padding(18)
            .background(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(Color.white.opacity(0.045))
                    .background(
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .fill(Color(red: 0.11, green: 0.13, blue: 0.19).opacity(0.75))
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .stroke(
                        LinearGradient(colors: [Color.white.opacity(0.14), Color.white.opacity(0.03)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing),
                        lineWidth: 1
                    )
            )
            .shadow(color: Color.black.opacity(0.28), radius: 14, x: 0, y: 8)
    }
}

struct ModeButtonStyle: ViewModifier {
    let selected: Bool
    let color: Color
    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity)
            .frame(height: 72)
            .background(
                RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .fill(selected ? LinearGradient(colors: [color.opacity(0.32), color.opacity(0.14)], startPoint: .topLeading, endPoint: .bottomTrailing) : LinearGradient(colors: [Color.white.opacity(0.04), Color.white.opacity(0.03)], startPoint: .top, endPoint: .bottom))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .stroke(selected ? color.opacity(0.85) : Color.white.opacity(0.08), lineWidth: selected ? 1.5 : 1)
            )
            .shadow(color: selected ? color.opacity(0.25) : .clear, radius: 12, x: 0, y: 4)
            .contentShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
    }
}

struct FanGaugeCard: View {
    let title: String
    let rpm: Int
    let pwm: Double
    let accentA: Color
    let accentB: Color

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.white.opacity(0.88))
                Spacer()
                Text(String(format: "PWM %.0f%%", pwm))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(.subText)
            }

            ZStack {
                Circle()
                    .stroke(Color.white.opacity(0.07), lineWidth: 10)
                Circle()
                    .trim(from: 0, to: CGFloat(max(0, min(100, pwm))) / 100.0)
                    .stroke(AngularGradient(gradient: Gradient(colors: [accentA, accentB, accentA]), center: .center),
                            style: StrokeStyle(lineWidth: 10, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.easeOut(duration: 0.6), value: pwm)

                VStack(spacing: 1) {
                    Text(rpm >= 0 ? "\(rpm)" : "--")
                        .font(.system(size: 23, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundColor(.white)
                    Text("RPM")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(.subText)
                        .tracking(1.5)
                }
            }
            .frame(width: 118, height: 118)
            .padding(.vertical, 2)

            // 线性占空比小条
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.07))
                    Capsule()
                        .fill(LinearGradient(colors: [accentA, accentB], startPoint: .leading, endPoint: .trailing))
                        .frame(width: geo.size.width * CGFloat(max(0, min(100, pwm))) / 100.0)
                }
            }
            .frame(height: 5)
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color.white.opacity(0.035))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Color.white.opacity(0.06), lineWidth: 1)
        )
    }
}

// ==================== 主界面 ====================

struct ContentView: View {
    @ObservedObject var model: ECModel

    private var accent: Color {
        if model.boostActive { return .boost }
        switch model.modeCode {
        case 0: return .office
        case 2, 3: return .rage
        default: return .balanced
        }
    }

    private var modeTitle: String {
        switch model.modeCode {
        case 0: return "办公模式"
        case 1: return "均衡模式"
        case 2: return "狂暴模式"
        case 3: return "静音狂暴"
        case 4: return "自定义模式"
        case 5: return "自定义风道"
        default: return "读取中…"
        }
    }

    private var modeDesc: String {
        var base = ""
        switch model.modeCode {
        case 0: base = "静音优先 · 日常轻办公"
        case 1: base = "均衡调度 · 性能与噪音平衡"
        case 2: base = "满血释放 · 高性能散热风道"
        case 3: base = "低噪高性能 · 静音狂暴策略"
        default: base = "EC 自定义策略生效中"
        }
        return base
    }

    private var modeItems: [(title: String, sub: String, icon: String, color: Color)] {
        [("办公", "静音低噪", "leaf.fill", .office),
         ("均衡", "日常使用", "speedometer", .balanced),
         ("狂暴", "满血性能", "bolt.fill", .rage)]
    }

    var body: some View {
        ZStack {
            LinearGradient(colors: [.bgTop, .bgBottom], startPoint: .top, endPoint: .bottom)
            // 顶部随档位色变化的氛围光晕（背景层内嵌渐变，不产生越界溢出）
            Color.clear
                .background(
                    RadialGradient(gradient: Gradient(colors: [accent.opacity(0.24), .clear]),
                                   center: UnitPoint(x: 0.55, y: -0.05), startRadius: 10, endRadius: 430)
                )
                .animation(.easeInOut(duration: 0.6), value: accent)

            VStack(spacing: 14) {
                // 顶部标题栏（留出左上角红绿灯位置）
                HStack(alignment: .center, spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(LinearGradient(colors: [accent, accent.opacity(0.6)], startPoint: .topLeading, endPoint: .bottomTrailing))
                            .frame(width: 40, height: 40)
                            .shadow(color: accent.opacity(0.4), radius: 10, x: 0, y: 4)
                        Image(systemName: "fanblades.fill")
                            .font(.system(size: 20, weight: .bold))
                            .foregroundColor(.white)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text("机械革命控制中心")
                            .font(.system(size: 19, weight: .bold))
                            .foregroundColor(.white)
                        Text("JIAOLONG 16 Pro  ·  EC CONTROL CENTER")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundColor(.subText)
                            .tracking(0.8)
                    }
                    Spacer()
                    HStack(spacing: 6) {
                        Circle()
                            .fill(model.connected ? Color.green : Color.yellow)
                            .frame(width: 7, height: 7)
                            .shadow(color: (model.connected ? Color.green : Color.yellow).opacity(0.8), radius: 5)
                        Text(model.connected ? "v11 已连接" : "未连接")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(model.connected ? Color.green : Color.yellow)
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(Color.white.opacity(0.06)))
                    .overlay(Capsule().stroke((model.connected ? Color.green : Color.yellow).opacity(0.3), lineWidth: 1))
                }
                .padding(.top, 22)
                .padding(.horizontal, 4)

                // 性能模式卡片
                GlassCard {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack(alignment: .firstTextBaseline) {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 8) {
                                    Text("当前档位")
                                        .font(.system(size: 12, weight: .medium))
                                        .foregroundColor(.subText)
                                    if model.boostActive {
                                        Text("强冷运行中")
                                            .font(.system(size: 10, weight: .bold))
                                            .foregroundColor(.white)
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 2)
                                            .background(Capsule().fill(Color.boost))
                                    }
                                }
                                HStack(alignment: .firstTextBaseline, spacing: 10) {
                                    Text(modeTitle)
                                        .font(.system(size: 25, weight: .heavy))
                                        .foregroundColor(accent)
                                    Text(modeDesc)
                                        .font(.system(size: 12))
                                        .foregroundColor(.subText)
                                }
                            }
                            Spacer()
                            VStack(alignment: .trailing, spacing: 2) {
                                Text("0x751")
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundColor(.subText)
                                Text(String(format: "0x%02X", model.mafanRaw))
                                    .font(.system(size: 15, weight: .semibold, design: .monospaced))
                                    .foregroundColor(.white.opacity(0.85))
                            }
                        }

                        HStack(spacing: 11) {
                            ForEach(0..<3, id: \.self) { i in
                                let item = modeItems[i]
                                Button(action: { model.setMode(i) }) {
                                    VStack(spacing: 4) {
                                        Image(systemName: item.icon)
                                            .font(.system(size: 19, weight: .bold))
                                        Text(item.title)
                                            .font(.system(size: 14, weight: .bold))
                                        Text(item.sub)
                                            .font(.system(size: 10))
                                            .foregroundColor(model.modeCode == i && !model.boostActive ? Color.white.opacity(0.85) : .subText)
                                    }
                                    .foregroundColor(model.modeCode == i && !model.boostActive ? item.color : Color.white.opacity(0.82))
                                }
                                .buttonStyle(.plain)
                                .modifier(ModeButtonStyle(selected: model.modeCode == i && !model.boostActive, color: item.color))
                            }
                        }
                    }
                }

                // 散热与风扇监控卡片
                GlassCard {
                    VStack(spacing: 14) {
                        HStack {
                            Label("散热与风扇转速", systemImage: "wind")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundColor(.white.opacity(0.88))
                            Spacer()
                            HStack(spacing: 10) {
                                HStack(spacing: 4) {
                                    Image(systemName: "thermometer.medium")
                                        .font(.system(size: 12, weight: .bold))
                                    Text(model.cpuTemp >= 0 ? "\(model.cpuTemp)°C" : "--°")
                                        .font(.system(size: 13, weight: .bold, design: .rounded))
                                        .monospacedDigit()
                                }
                                .foregroundColor(.orange)
                                .padding(.horizontal, 10).padding(.vertical, 5)
                                .background(Capsule().fill(Color.orange.opacity(0.12)))

                                HStack(spacing: 4) {
                                    Image(systemName: "cpu")
                                        .font(.system(size: 11, weight: .bold))
                                    Text(model.gpuTemp >= 0 ? "\(model.gpuTemp)°C" : "--°")
                                        .font(.system(size: 13, weight: .bold, design: .rounded))
                                        .monospacedDigit()
                                }
                                .foregroundColor(.red.opacity(0.9))
                                .padding(.horizontal, 10).padding(.vertical, 5)
                                .background(Capsule().fill(Color.red.opacity(0.12)))
                            }
                        }

                        HStack(spacing: 12) {
                            FanGaugeCard(title: "CPU 风扇", rpm: model.cpuRpm, pwm: model.cpuPwm, accentA: .balanced, accentB: Color.indigo.opacity(0.85))
                            FanGaugeCard(title: "GPU 风扇", rpm: model.gpuRpm, pwm: model.gpuPwm, accentA: .office, accentB: .balanced)
                        }

                        // 一键强冷大按钮
                        Button(action: { model.setBoost(!model.boostActive) }) {
                            HStack(spacing: 10) {
                                Image(systemName: "fanblades.fill")
                                    .font(.system(size: 18, weight: .bold))
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(model.boostActive ? "强冷运行中 · 点击关闭" : "一键强冷")
                                        .font(.system(size: 14, weight: .bold))
                                    Text(model.boostActive ? "双风扇全速运转中" : "双风扇瞬间拉满，快速排出积热")
                                        .font(.system(size: 10, weight: .medium))
                                        .foregroundColor(model.boostActive ? Color.white.opacity(0.88) : .subText)
                                }
                                Spacer()
                                Text(model.boostActive ? "ON" : "OFF")
                                    .font(.system(size: 11, weight: .heavy, design: .monospaced))
                                    .padding(.horizontal, 9).padding(.vertical, 4)
                                    .background(Capsule().fill(model.boostActive ? Color.white.opacity(0.22) : Color.white.opacity(0.07)))
                            }
                            .foregroundColor(.white)
                            .padding(.horizontal, 16)
                            .frame(height: 54)
                            .background(
                                RoundedRectangle(cornerRadius: 15, style: .continuous)
                                    .fill(model.boostActive
                                          ? LinearGradient(colors: [.boost, Color(red: 0.93, green: 0.32, blue: 0.25)], startPoint: .leading, endPoint: .trailing)
                                          : LinearGradient(colors: [Color.white.opacity(0.07), Color.white.opacity(0.045)], startPoint: .top, endPoint: .bottom))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 15, style: .continuous)
                                    .stroke(model.boostActive ? Color.boost.opacity(0.9) : Color.white.opacity(0.1), lineWidth: 1)
                            )
                            .shadow(color: model.boostActive ? Color.boost.opacity(0.35) : .clear, radius: 12, x: 0, y: 4)
                            .contentShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }

                // 底部快捷操作卡片
                GlassCard {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 12) {
                            Button(action: { model.restoreAuto() }) {
                                HStack(spacing: 6) {
                                    Image(systemName: "arrow.clockwise")
                                        .font(.system(size: 13, weight: .bold))
                                    Text("恢复自动风扇")
                                        .font(.system(size: 13, weight: .semibold))
                                }
                                .foregroundColor(.white)
                                .frame(maxWidth: .infinity)
                                .frame(height: 38)
                                .background(RoundedRectangle(cornerRadius: 11).fill(Color.white.opacity(0.08)))
                                .overlay(RoundedRectangle(cornerRadius: 11).stroke(Color.white.opacity(0.12), lineWidth: 1))
                            }
                            .buttonStyle(.plain)

                            Toggle("退出 App 时恢复自动", isOn: $model.quitRestore)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundColor(.white.opacity(0.9))
                                .toggleStyle(.switch)
                                .tint(.balanced)
                                .frame(width: 200)
                                .padding(.leading, 4)
                        }

                        Text("「办公 / 均衡 / 狂暴」同时调整风扇调速区间；本机固件不支持软件锁定任意百分比转速。恢复自动会交还固件托管，机身物理性能键始终可用。")
                            .font(.system(size: 10.5))
                            .foregroundColor(.subText)
                            .lineSpacing(3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                // 底部状态栏
                HStack(spacing: 8) {
                    if !model.toast.isEmpty {
                        Image(systemName: model.toastOK ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .font(.system(size: 12, weight: .semibold))
                        Text(model.toast)
                            .font(.system(size: 11.5, weight: .medium))
                            .lineLimit(1)
                    } else {
                        Text("监控正常 · 每 1 秒自动刷新")
                            .font(.system(size: 11))
                    }
                    Spacer()
                    Text("采样 #\(model.seq)  ·  失败 \(model.failures)")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundColor(.subText)
                }
                .foregroundColor(model.toast.isEmpty ? .subText : (model.toastOK ? .green : Color.red))
                .padding(.horizontal, 6)
                .padding(.bottom, 14)
            }
            .padding(.horizontal, 18)
        }
        .frame(width: 560, height: 760)
        .preferredColorScheme(.dark)
    }
}

// ==================== App 启动 ====================

final class AppDelegate: NSObject, NSApplicationDelegate {
    var window: NSWindow!
    let model = ECModel()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.appearance = NSAppearance(named: .darkAqua)

        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 560, height: 760),
            styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "机械革命控制中心"
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.backgroundColor = NSColor(red: 0.06, green: 0.07, blue: 0.10, alpha: 1.0)
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: ContentView(model: model))
        window.setContentSize(NSSize(width: 560, height: 760))
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        model.cleanupOnQuit()
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.regular)
let delegate = AppDelegate()
app.delegate = delegate
app.run()
