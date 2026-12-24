import Cocoa
import IOKit

// EC selector 常量（与 MechrevoEC.cpp 一致）
private let kSelGetVersion: UInt32 = 0
private let kSelReadReg: UInt32 = 1
private let kSelSetMode: UInt32 = 2
private let kSelSetBoost: UInt32 = 3
private let kSelSetCurve: UInt32 = 4
private let kSelRestoreAuto: UInt32 = 5

// 读取 IORegistry 属性
private func regInt(_ service: io_object_t, _ key: String) -> Int? {
    guard let cf = IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() else { return nil }
    if let n = cf as? NSNumber { return n.intValue }
    return nil
}
private func regBool(_ service: io_object_t, _ key: String) -> Bool {
    guard let cf = IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() else { return false }
    if let n = cf as? NSNumber { return n.boolValue }
    return false
}

// 生成平滑单调递增的 10 阶曲线（单位 0-200，对应 0%-100% PWM）
private func makeCurve(ceilingPct: Int) -> [UInt8] {
    let c = max(20, min(100, ceilingPct))
    let maxRaw = c * 2
    let factors: [Double] = [0.30, 0.35, 0.40, 0.50, 0.55, 0.60, 0.70, 0.80, 0.90, 1.00]
    var prev = 0
    var out: [UInt8] = []
    for (i, f) in factors.enumerated() {
        var v = Int((Double(maxRaw) * f).rounded())
        v = max(40, min(200, v)) // 最低 20% PWM（40/200），防止压停风扇
        if i == factors.count - 1 { v = maxRaw }
        if v < prev { v = prev }
        out.append(UInt8(v))
        prev = v
    }
    return out
}

class CardView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 12, yRadius: 12)
        NSColor.white.withAlphaComponent(0.07).setFill()
        path.fill()
        NSColor.white.withAlphaComponent(0.10).setStroke()
        path.lineWidth = 1
        path.stroke()
    }

    @discardableResult
    func label(_ text: String, _ frame: NSRect, size: CGFloat = 13, color: NSColor = .white, bold: Bool = false) -> NSTextField {
        let l = NSTextField(labelWithString: text)
        l.font = bold ? NSFont.boldSystemFont(ofSize: size) : NSFont.systemFont(ofSize: size)
        l.textColor = color
        l.frame = frame
        addSubview(l)
        return l
    }
}

class AppDelegate: NSObject, NSApplicationDelegate {
    var window: NSWindow!

    // 驱动连接
    var service: io_object_t = 0
    var conn: io_connect_t = 0
    var driverVersion = 0
    var userClientVerified = false
    var isConnected: Bool { conn != 0 && userClientVerified }

    // UI 控件
    let headerCard = CardView(frame: NSRect(x: 20, y: 592, width: 480, height: 96))
    var modeTitleLabel: NSTextField!
    var connLabel: NSTextField!
    var rawModeLabel: NSTextField!

    let modeCard = CardView(frame: NSRect(x: 20, y: 494, width: 480, height: 88))
    var modeButtons: [NSButton] = []

    let fanCard = CardView(frame: NSRect(x: 20, y: 326, width: 480, height: 158))
    var cpuRpmLabel: NSTextField!
    var gpuRpmLabel: NSTextField!
    var cpuPwmLabel: NSTextField!
    var gpuPwmLabel: NSTextField!
    var cpuBar: NSProgressIndicator!
    var gpuBar: NSProgressIndicator!
    var boostButton: NSButton!
    var tempLabel: NSTextField!

    let curveCard = CardView(frame: NSRect(x: 20, y: 114, width: 480, height: 202))
    var fanAutoButton: NSButton!
    var fanFullButton: NSButton!
    var fanStopBoostButton: NSButton!
    var restoreOnQuitCheck: NSButton!
    let diagCard = CardView(frame: NSRect(x: 20, y: 20, width: 480, height: 84))
    var diagLabel: NSTextField!
    var statusToastLabel: NSTextField!

    var timer: Timer?
    var lastCurve = makeCurve(ceilingPct: 80)
    var boostActive = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.appearance = NSAppearance(named: .darkAqua)
        buildWindow()
        connectDriver()
        refreshFromRegistry()
        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.tick()
        }
    }

    func buildWindow() {
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 708),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "机械革命控制中心"
        window.center()
        window.isReleasedWhenClosed = false
        window.backgroundColor = NSColor(red: 0.11, green: 0.12, blue: 0.15, alpha: 1.0)

        let root = window.contentView!
        [headerCard, modeCard, fanCard, curveCard, diagCard].forEach { root.addSubview($0) }

        // ---- Header ----
        headerCard.label("JIAOLONG 16 Pro · EC 控制中心", NSRect(x: 18, y: 58, width: 320, height: 22), size: 16, bold: true)
        modeTitleLabel = headerCard.label("当前档位：读取中…", NSRect(x: 18, y: 28, width: 320, height: 24), size: 15, color: NSColor(calibratedRed: 0.45, green: 0.85, blue: 1.0, alpha: 1), bold: true)
        connLabel = headerCard.label("驱动连接中", NSRect(x: 18, y: 8, width: 440, height: 18), size: 11, color: .secondaryLabelColor)
        rawModeLabel = headerCard.label("", NSRect(x: 330, y: 58, width: 136, height: 22), size: 11, color: .secondaryLabelColor)
        rawModeLabel.alignment = .right

        // ---- 性能模式 ----
        modeCard.label("性能模式切换", NSRect(x: 16, y: 58, width: 200, height: 20), size: 12, color: .secondaryLabelColor, bold: true)
        let names = ["办公模式", "均衡模式", "狂暴模式"]
        for i in 0..<3 {
            let b = NSButton(frame: NSRect(x: 16 + i * 152, y: 14, width: 140, height: 38))
            b.title = names[i]
            b.bezelStyle = .rounded
            b.tag = i
            b.target = self
            b.action = #selector(onSelectMode(_:))
            modeCard.addSubview(b)
            modeButtons.append(b)
        }

        // ---- 风扇与温度 ----
        fanCard.label("散热与风扇转速", NSRect(x: 16, y: 126, width: 200, height: 20), size: 12, color: .secondaryLabelColor, bold: true)
        cpuRpmLabel = fanCard.label("CPU -- RPM", NSRect(x: 16, y: 92, width: 200, height: 26), size: 20, bold: true)
        cpuPwmLabel = fanCard.label("PWM --%", NSRect(x: 210, y: 96, width: 60, height: 20), size: 12, color: .secondaryLabelColor)
        cpuBar = NSProgressIndicator(frame: NSRect(x: 16, y: 82, width: 250, height: 8))
        cpuBar.minValue = 0; cpuBar.maxValue = 100; cpuBar.isIndeterminate = false
        fanCard.addSubview(cpuBar)

        gpuRpmLabel = fanCard.label("GPU -- RPM", NSRect(x: 16, y: 44, width: 200, height: 26), size: 20, bold: true)
        gpuPwmLabel = fanCard.label("PWM --%", NSRect(x: 210, y: 48, width: 60, height: 20), size: 12, color: .secondaryLabelColor)
        gpuBar = NSProgressIndicator(frame: NSRect(x: 16, y: 34, width: 250, height: 8))
        gpuBar.minValue = 0; gpuBar.maxValue = 100; gpuBar.isIndeterminate = false
        fanCard.addSubview(gpuBar)

        tempLabel = fanCard.label("CPU --℃  GPU --℃", NSRect(x: 286, y: 108, width: 180, height: 20), size: 13, color: NSColor(calibratedRed: 1.0, green: 0.72, blue: 0.35, alpha: 1), bold: true)
        tempLabel.alignment = .right

        boostButton = NSButton(frame: NSRect(x: 284, y: 54, width: 180, height: 40))
        boostButton.title = "一键强冷：关"
        boostButton.bezelStyle = .rounded
        boostButton.target = self
        boostButton.action = #selector(onToggleBoost)
        fanCard.addSubview(boostButton)

        fanCard.label("CPU/GPU 温度来自 EC (0x449 / 0x44F)", NSRect(x: 16, y: 10, width: 440, height: 16), size: 10, color: .secondaryLabelColor)

        // ---- 风扇转速控制（已验证生效的策略） ----
        curveCard.label("风扇转速控制", NSRect(x: 16, y: 172, width: 200, height: 20), size: 13, bold: true)
        curveCard.label("当前 EC 已开放且实测生效的风扇控制方式", NSRect(x: 16, y: 148, width: 440, height: 18), size: 11, color: .secondaryLabelColor)

        fanAutoButton = NSButton(frame: NSRect(x: 16, y: 100, width: 140, height: 38))
        fanAutoButton.title = "自动调速"
        fanAutoButton.bezelStyle = .rounded
        fanAutoButton.target = self
        fanAutoButton.action = #selector(onRestoreAuto)
        curveCard.addSubview(fanAutoButton)

        fanFullButton = NSButton(frame: NSRect(x: 170, y: 100, width: 140, height: 38))
        fanFullButton.title = "全速强冷"
        fanFullButton.bezelStyle = .rounded
        fanFullButton.target = self
        fanFullButton.action = #selector(onFanFullBoost)
        curveCard.addSubview(fanFullButton)

        fanStopBoostButton = NSButton(frame: NSRect(x: 324, y: 100, width: 140, height: 38))
        fanStopBoostButton.title = "退出强冷"
        fanStopBoostButton.bezelStyle = .rounded
        fanStopBoostButton.target = self
        fanStopBoostButton.action = #selector(onFanExitBoost)
        curveCard.addSubview(fanStopBoostButton)

        restoreOnQuitCheck = NSButton(checkboxWithTitle: "退出 App 时恢复自动风扇", target: self, action: nil)
        restoreOnQuitCheck.frame = NSRect(x: 16, y: 68, width: 240, height: 20)
        restoreOnQuitCheck.state = .on
        curveCard.addSubview(restoreOnQuitCheck)

        curveCard.label("提示：上方「办公/均衡/狂暴」档位同时决定风扇调速区间与转速上限；本机固件不支持软件锁定任意百分比转速。", NSRect(x: 16, y: 40, width: 450, height: 16), size: 10, color: .secondaryLabelColor)
        curveCard.label("如需手动全速散热点「全速强冷」，随时可点「自动调速」或「退出强冷」交还固件托管。", NSRect(x: 16, y: 20, width: 450, height: 16), size: 10, color: .secondaryLabelColor)

        // ---- 诊断与状态 ----
        diagLabel = diagCard.label("", NSRect(x: 14, y: 42, width: 452, height: 34), size: 10, color: .secondaryLabelColor)
        statusToastLabel = diagCard.label("", NSRect(x: 14, y: 14, width: 452, height: 24), size: 11, color: NSColor(calibratedRed: 0.55, green: 0.95, blue: 0.65, alpha: 1))
        statusToastLabel.lineBreakMode = .byTruncatingTail

        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    // MARK: - 驱动连接与通信

    func connectDriver() {
        if conn != 0 { IOServiceClose(conn); conn = 0 }
        if service != 0 { IOObjectRelease(service); service = 0 }

        let matching = IOServiceMatching("MechrevoEC")
        service = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        if service == 0 { return }

        var c: io_connect_t = 0
        let kr = IOServiceOpen(service, mach_task_self_, 0, &c)
        if kr == KERN_SUCCESS {
            conn = c
            var out: [UInt64] = [0]
            var count: UInt32 = 1
            let r = IOConnectCallScalarMethod(conn, kSelGetVersion, nil, 0, &out, &count)
            if r == KERN_SUCCESS && out[0] >= 11 {
                driverVersion = Int(out[0])
                userClientVerified = true
            } else {
                userClientVerified = false
            }
        } else {
            conn = 0
        }
    }

    func callScalar(_ sel: UInt32, _ inputs: [UInt64] = []) -> (IOReturn, UInt64) {
        guard isConnected else { return (kIOReturnNotReady, 0) }
        let ins = inputs
        var out: [UInt64] = [0]
        var outCount: UInt32 = 1
        let r: IOReturn = ins.withUnsafeBufferPointer { p in
            IOConnectCallScalarMethod(conn, sel, p.baseAddress, UInt32(ins.count), &out, &outCount)
        }
        return (r, out[0])
    }

    func callFanSpeed(_ cpuPct: Int, _ gpuPct: Int) -> (IOReturn, Bool) {
        guard isConnected else { return (kIOReturnNotReady, false) }
        let (r, verified) = callScalar(kSelSetCurve, [UInt64(cpuPct), UInt64(gpuPct)])
        return (r, verified == 1)
    }

    func refreshFromRegistry() {
        guard service != 0 else { return }
        let regVer = regInt(service, "DriverVersion") ?? 0
        if conn == 0 { userClientVerified = false }
        if regVer >= 11 && !userClientVerified {
            // 重新尝试建立控制连接
            var c: io_connect_t = 0
            if IOServiceOpen(service, mach_task_self_, 0, &c) == KERN_SUCCESS {
                if conn != 0 { IOServiceClose(conn) }
                conn = c
                var out: [UInt64] = [0]
                var count: UInt32 = 1
                let r = IOConnectCallScalarMethod(conn, kSelGetVersion, nil, 0, &out, &count)
                userClientVerified = (r == KERN_SUCCESS && out[0] >= 11)
                driverVersion = userClientVerified ? Int(out[0]) : regVer
            }
        }
        let cpuRpm = regInt(service, "CpuFanRpm") ?? -1
        let gpuRpm = regInt(service, "GpuFanRpm") ?? -1
        let cpuPwmRaw = regInt(service, "CpuFanPwmRaw") ?? -1
        let gpuPwmRaw = regInt(service, "GpuFanPwmRaw") ?? -1

        if cpuRpm >= 0 { cpuRpmLabel.stringValue = "CPU \(cpuRpm) RPM" }
        if gpuRpm >= 0 { gpuRpmLabel.stringValue = "GPU \(gpuRpm) RPM" }
        if cpuPwmRaw >= 0 {
            let pct = Double(cpuPwmRaw) / 2.0
            cpuPwmLabel.stringValue = String(format: "%.0f%%", pct)
            cpuBar.doubleValue = pct
        }
        if gpuPwmRaw >= 0 {
            let pct = Double(gpuPwmRaw) / 2.0
            gpuPwmLabel.stringValue = String(format: "%.0f%%", pct)
            gpuBar.doubleValue = pct
        }

        let tc = regInt(service, "CpuTemp") ?? -1
        let tg = regInt(service, "GpuTemp") ?? -1
        tempLabel.stringValue = "CPU \(tc >= 0 ? "\(tc)" : "--")℃  GPU \(tg >= 0 ? "\(tg)" : "--")℃"

        let modeCode = regInt(service, "PerfModeCode") ?? 100
        let modeName: String
        let accent: NSColor
        switch modeCode {
        case 0: modeName = "办公模式"; accent = NSColor(calibratedRed: 0.45, green: 0.95, blue: 0.55, alpha: 1)
        case 1: modeName = "均衡模式"; accent = NSColor(calibratedRed: 0.45, green: 0.85, blue: 1.0, alpha: 1)
        case 2: modeName = "狂暴模式"; accent = NSColor(calibratedRed: 1.0, green: 0.45, blue: 0.35, alpha: 1)
        case 3: modeName = "静音狂暴"; accent = NSColor(calibratedRed: 0.8, green: 0.65, blue: 1.0, alpha: 1)
        case 4: modeName = "自定义模式"; accent = NSColor(calibratedRed: 1.0, green: 0.8, blue: 0.35, alpha: 1)
        case 5: modeName = "自定义风扇曲线"; accent = NSColor(calibratedRed: 1.0, green: 0.8, blue: 0.35, alpha: 1)
        default: modeName = "未知档位"
            accent = .white
        }
        let boostNow = (regInt(service, "FanBoostActive") ?? 0) == 1
        modeTitleLabel.stringValue = "当前档位：\(modeName)" + (boostNow ? " · 强冷中" : "")
        modeTitleLabel.textColor = accent

        for (i, b) in modeButtons.enumerated() {
            // macOS 下开启选中态用 highlighted / contentTintColor
            let isSel = (modeCode == i)
            b.state = isSel ? .on : .off
            b.contentTintColor = isSel ? accent : nil
        }

        boostActive = (regInt(service, "FanBoostActive") ?? 0) == 1
        boostButton.title = boostActive ? "强冷运行中 · 关闭" : "一键强冷：关"
        boostButton.contentTintColor = boostActive ? NSColor.systemOrange : nil

        let mRaw = regInt(service, "MafanRaw") ?? 0
        let cRaw = regInt(service, "CustomRaw") ?? 0
        let seq = regInt(service, "Seq") ?? 0
        let fails = regInt(service, "Failures") ?? 0
        let apOem = regInt(service, "ApOemRaw") ?? 0
        rawModeLabel.stringValue = String(format: "0x751=0x%02X", mRaw)

        diagLabel.stringValue = String(format: "0x751=0x%02X  0x727=0x%02X  0x741=0x%02X  采样序号=%d  通信失败=%d",
                                       mRaw, cRaw, apOem, seq, fails)

        if !isConnected {
            connLabel.stringValue = (regVer < 11) ? "当前内核仍是旧版驱动（v<11）— 请重启加载 v11 驱动" : "v10 已加载但用户态控制通道未就绪 (kr 异常)，请查看日志"
            connLabel.textColor = NSColor.systemYellow
        } else {
            let ownedCurve = regBool(service, "CurveOwned")
            let ownedBoost = regBool(service, "BoostOwned")
            connLabel.stringValue = "已连接 v11 控制驱动 ✓  (临时曲线接管: \(ownedCurve ? "是" : "否") / 强冷接管: \(ownedBoost ? "是" : "否"))"
            connLabel.textColor = NSColor.systemGreen
        }
    }

    func tick() {
        if conn == 0 {
            connectDriver()
        }
        refreshFromRegistry()
    }

    func flash(_ text: String, ok: Bool = true) {
        statusToastLabel.textColor = ok ? NSColor(calibratedRed: 0.55, green: 0.95, blue: 0.65, alpha: 1) : NSColor.systemRed
        statusToastLabel.stringValue = text
    }

    // MARK: - 按钮事件

    @objc func onSelectMode(_ sender: NSButton) {
        guard isConnected else { flash("控制通道未就绪，请查看底部状态或日志", ok: false); return }
        let (r, rb) = callScalar(kSelSetMode, [UInt64(sender.tag)])
        if r == KERN_SUCCESS {
            let names = ["办公", "均衡", "狂暴"]
            flash("已切换为 \(names[sender.tag]) 模式（0x751=0x\(String(rb, radix: 16, uppercase: true))）")
        } else {
            flash("切换模式失败 (kr=0x\(String(UInt32(bitPattern: r), radix: 16)))", ok: false)
        }
        refreshFromRegistry()
    }

    @objc func onToggleBoost() {
        guard isConnected else { flash("驱动尚未就绪", ok: false); return }
        let target: UInt64 = boostActive ? 0 : 1
        let (r, _) = callScalar(kSelSetBoost, [target])
        if r == KERN_SUCCESS {
            flash(target == 1 ? "一键强冷开启指令已发送（风扇全速运转中）" : "一键强冷关闭指令已发送（正在恢复自动风扇）", ok: true)
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
                guard let self = self else { return }
                self.refreshFromRegistry()
                self.flash(self.boostActive ? "确认：一键强冷正在运行（CPU/GPU 风扇全速）" : "确认：一键强冷已关闭，风扇已恢复自动策略", ok: true)
            }
        } else {
            flash("强冷切换失败 (kr=0x\(String(UInt32(bitPattern: r), radix: 16)))", ok: false)
        }
        refreshFromRegistry()
    }

    @objc func onRestoreAuto() {
        guard isConnected else { flash("驱动尚未就绪", ok: false); return }
        let (r, _) = callScalar(kSelRestoreAuto)
        if r == KERN_SUCCESS {
            flash("已关闭强冷并恢复自动风扇控制")
        } else {
            flash("恢复自动失败 (kr=0x\(String(UInt32(bitPattern: r), radix: 16)))", ok: false)
        }
        refreshFromRegistry()
    }

    @objc func onFanFullBoost() {
        guard isConnected else { flash("驱动尚未就绪", ok: false); return }
        let (r, _) = callScalar(kSelSetBoost, [1])
        if r == KERN_SUCCESS {
            flash("已开启全速强冷（风扇拉满）")
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.refreshFromRegistry() }
        } else { flash("开启强冷失败", ok: false) }
        refreshFromRegistry()
    }

    @objc func onFanExitBoost() {
        guard isConnected else { flash("驱动尚未就绪", ok: false); return }
        let (r, _) = callScalar(kSelSetBoost, [0])
        if r == KERN_SUCCESS {
            flash("已退出强冷，恢复当前档位风扇调速")
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.refreshFromRegistry() }
        } else { flash("关闭强冷失败", ok: false) }
        refreshFromRegistry()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        timer?.invalidate()
        if restoreOnQuitCheck.state == .on && isConnected {
            _ = callScalar(kSelRestoreAuto)
        }
        if conn != 0 { IOServiceClose(conn); conn = 0 }
        if service != 0 { IOObjectRelease(service); service = 0 }
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.regular)
let delegate = AppDelegate()
app.delegate = delegate
app.run()
