// 热感 (ThermalWatch) — M5 Max 菜单栏散热监视器
// 由 Claude 制作 (Claude Opus 4.8)
// 数据来源：SMC (风扇/温度/功耗) + host_processor_info (CPU) + IOAccelerator (GPU)，全程无需 sudo。
import SwiftUI
import AppKit
import IOKit
import Combine
import Darwin
import CoreWLAN

// MARK: - 数据模型

struct Fan { var rpm: Double; var min: Double; var max: Double }

// 降频信息：降了百分之多少 + 当前频率 + 满频（取降得最狠的那个簇）
struct FreqDrop {
    var percent: Double     // 相对满频降了 %
    var currentMHz: Double  // 当前活跃频率
    var maxMHz: Double      // 该簇满频
    var currentGHzText: String { String(format: "%.2fGHz", currentMHz / 1000) }
    var maxGHzText: String { String(format: "%.2fGHz", maxMHz / 1000) }
}

struct ProcessHeatRow: Identifiable {
    var id: String { "\(pid)-\(name)" }
    var name: String
    var pid: Int
    var estimatedWatts: Double?
    var sharePercent: Double
    var cpuMSPerSecond: Double
    var gpuMSPerSecond: Double
    var energyImpact: Double
}

struct ProcessHeatSnapshot {
    var rows: [ProcessHeatRow] = []
    var totalWatts: Double?
    var totalEnergyImpact: Double = 0
    var sampledAt: Date?
    var unavailableReason: String?

    static let waiting = ProcessHeatSnapshot(unavailableReason: "等待 powermetrics 进程采样。")
}

struct NetworkByteCounters {
    var received: UInt64
    var sent: UInt64
}

struct NetworkAppRow: Identifiable {
    var id: String { name }
    var name: String
    var receivedBps: Double
    var sentBps: Double
    var receivedBytes: Double
    var sentBytes: Double
    var totalBps: Double { receivedBps + sentBps }
    var totalBytes: Double { receivedBytes + sentBytes }
}

struct WiFiLinkInfo {
    var interfaceName: String?
    var ssid: String?
    var rssi: Int?
    var noise: Int?
    var transmitRateMbps: Double?
    var phyMode: String?
    var channelNumber: Int?
    var band: String?
    var channelWidth: String?
    var sampledAt: Date?

    var snr: Int? {
        guard let rssi, let noise else { return nil }
        return rssi - noise
    }

    var hasLink: Bool {
        rssi != nil || transmitRateMbps != nil || channelNumber != nil
    }

    var qualityText: String {
        guard hasLink else { return "未检测" }
        guard let rssi, let snr else { return "检测中" }
        if rssi >= -55 && snr >= 35 { return "优秀" }
        if rssi >= -67 && snr >= 25 { return "良好" }
        if rssi >= -75 && snr >= 18 { return "偏弱" }
        return "很弱"
    }

    var qualityColor: Color {
        switch qualityText {
        case "优秀", "良好": return .green
        case "偏弱", "检测中", "未检测": return .yellow
        default: return .red
        }
    }

    var compactText: String {
        guard hasLink else { return "未检测" }
        if let rssi, let snr {
            return "\(qualityText) \(rssi)dBm · SNR \(snr)"
        }
        return qualityText
    }

    var detailText: String {
        guard hasLink else { return "未连接 Wi-Fi 或暂时读不到物理链路" }
        var parts: [String] = []
        if let rssi { parts.append("\(rssi)dBm") }
        if let snr { parts.append("SNR \(snr)dB") }
        if let transmitRateMbps { parts.append(String(format: "%.0f Mbps", transmitRateMbps)) }
        return "\(qualityText) · \(parts.joined(separator: " · "))"
    }

    var channelText: String {
        guard hasLink else { return "—" }
        var parts: [String] = []
        if let band { parts.append(band) }
        if let channelNumber { parts.append("Ch \(channelNumber)") }
        if let channelWidth { parts.append(channelWidth) }
        return parts.isEmpty ? "—" : parts.joined(separator: " · ")
    }

    var phyText: String {
        phyMode ?? "—"
    }

    var adviceText: String {
        guard hasLink else { return "如果正在用有线或热点，这里可能没有 Wi-Fi 物理读数。" }
        switch qualityText {
        case "优秀":
            return "物理连接很好；如果仍有丢包，优先看路由器负载或外网。"
        case "良好":
            return "位置基本没问题；若偶发丢包，可避开墙体或减少路由器附近干扰。"
        case "偏弱":
            if band == "5GHz" || band == "6GHz" {
                return "信号偏弱，5/6GHz 穿墙差；靠近路由器或调整摆位会更稳。"
            }
            return "信号偏弱；建议靠近路由器，或换到更干净的 5/6GHz 频段。"
        default:
            return "离路由器偏远或遮挡明显；建议调整路由器位置、减少隔墙，必要时加 Mesh。"
        }
    }
}

struct NetworkStat {
    var time = Date()
    var interfaces: [String] = []
    var downBps = 0.0
    var upBps = 0.0
    var totalDownBytes = 0.0
    var totalUpBytes = 0.0
    var estimatedDownBps = 0.0
    var estimatedUpBps = 0.0
    var latencyMs: Double?
    var packetLossPct: Double?
    var wifi = WiFiLinkInfo()
    var apps: [NetworkAppRow] = []

    var qualityText: String {
        guard let latencyMs else { return "检测中" }
        let loss = packetLossPct ?? 0
        if loss >= 5 { return "丢包" }
        if latencyMs < 45 { return "优秀" }
        if latencyMs < 90 { return "良好" }
        if latencyMs < 160 { return "一般" }
        return "较差"
    }

    var qualityColor: Color {
        switch qualityText {
        case "优秀", "良好": return .green
        case "一般", "检测中": return .yellow
        default: return .red
        }
    }
}

struct NetworkSample: Identifiable {
    var id: TimeInterval { time.timeIntervalSinceReferenceDate }
    var time: Date
    var downBps: Double
    var upBps: Double
    var latencyMs: Double?
}

struct DiskStat {
    var volumeName = "SSD"
    var totalBytes = 0.0
    var usedBytes = 0.0
    var freeBytes = 0.0
    var reclaimableBytes = 0.0
    var opportunisticBytes = 0.0
    var usageRows: [DiskUsageRow] = []
    var usageScannedAt: Date?
    var readAt = Date()

    var availableBytes: Double { freeBytes + reclaimableBytes }
    var usedPct: Double { totalBytes > 0 ? usedBytes / totalBytes * 100 : 0 }
    var availablePct: Double { totalBytes > 0 ? availableBytes / totalBytes * 100 : 0 }
    var freePct: Double { totalBytes > 0 ? freeBytes / totalBytes * 100 : 0 }

    var state: (text: String, level: Int) {
        if availablePct < 8 { return ("紧张", 2) }
        if availablePct < 18 { return ("偏紧", 1) }
        return ("充裕", 0)
    }
}

struct DiskUsageRow: Identifiable {
    var id: String { path }
    var name: String
    var path: String
    var bytes: Double
}

enum PowerPortDirection: String {
    case output = "输出"
    case input = "输入"
    case idle = "空闲"
}

struct USBPowerPort: Identifiable {
    var id: String { "\(kind)-\(index)" }
    var index: Int
    var kind: String
    var label: String
    var connected: Bool = false
    var direction: PowerPortDirection = .idle
    var deviceName: String?
    var actualWatts: Double?
    var voltage: Double?
    var current: Double?
    var negotiatedWatts: Double?
    var negotiatedVoltage: Double?
    var negotiatedCurrent: Double?

    var isUSBC: Bool { kind == "USB-C" }
    var isOutput: Bool { direction == .output }
}

struct PDContractInfo {
    var voltageMV: Double?
    var currentMA: Double?
    var maxPowerMW: Double?

    var voltage: Double? { voltageMV.map { $0 / 1000.0 } }
    var current: Double? { currentMA.map { $0 / 1000.0 } }
    var watts: Double? {
        if let maxPowerMW, maxPowerMW > 0 { return maxPowerMW / 1000.0 }
        guard let voltageMV, let currentMA, voltageMV > 0, currentMA > 0 else { return nil }
        return voltageMV * currentMA / 1_000_000.0
    }
}

struct PowerDetail {
    var adapterPresent = false
    var adapterRatedWatts: Double?
    var adapterNegotiatedWatts: Double?
    var adapterNegotiatedVoltage: Double?
    var adapterNegotiatedCurrent: Double?
    var inputAllocatedWatts: Double?
    var inputAllocatedVoltage: Double?
    var inputAllocatedCurrent: Double?
    var systemInputWatts: Double?
    var systemInputVoltage: Double?
    var systemInputCurrent: Double?
    var ports: [USBPowerPort] = []

    var usbOutputWatts: Double {
        ports
            .filter { $0.isUSBC && $0.isOutput }
            .compactMap { $0.actualWatts }
            .reduce(0, +)
    }

    var displayUSBPorts: [USBPowerPort] {
        let usb = ports.filter { $0.isUSBC }.sorted { $0.index < $1.index }
        if usb.count >= 3 { return Array(usb.prefix(3)) }
        let known = Dictionary(uniqueKeysWithValues: usb.map { ($0.index, $0) })
        return (1...3).map { idx in
            known[idx] ?? USBPowerPort(index: idx, kind: "USB-C", label: "USB-C \(idx)")
        }
    }
}

struct ProcessMemoryRow: Identifiable {
    var id: Int { pid }
    var pid: Int
    var name: String
    var path: String
    var rssBytes: Double
    var icon: NSImage?
    var canTerminate: Bool
}

enum ProcessMemoryReader {
    static func read() -> [ProcessMemoryRow] {
        let user = NSUserName()
        let runningApps = Dictionary(
            uniqueKeysWithValues: NSWorkspace.shared.runningApplications.map { (Int($0.processIdentifier), $0) }
        )
        let text = runText("/bin/ps", ["-axo", "pid=,rss=,user=,comm="]) ?? ""
        let currentPID = Int(ProcessInfo.processInfo.processIdentifier)

        return text.split(separator: "\n").compactMap { line -> ProcessMemoryRow? in
            let parts = line.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: true)
            guard parts.count >= 4,
                  let pid = Int(parts[0]),
                  let rssKB = Double(parts[1]),
                  String(parts[2]) == user,
                  rssKB >= 10_240
            else { return nil }

            let command = String(parts[3])
            let app = runningApps[pid]
            let bundlePath = app?.bundleURL?.path
            let path = bundlePath ?? command
            let rawName = app?.localizedName
                ?? bundlePath.map { URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent }
                ?? URL(fileURLWithPath: command).lastPathComponent
            let name = rawName.isEmpty ? "PID \(pid)" : rawName
            let icon = app?.bundleURL.map { NSWorkspace.shared.icon(forFile: $0.path) }
            let canTerminate = pid != currentPID && !name.isEmpty

            return ProcessMemoryRow(
                pid: pid,
                name: name,
                path: path,
                rssBytes: rssKB * 1024,
                icon: icon,
                canTerminate: canTerminate
            )
        }
        .sorted { $0.rssBytes > $1.rssBytes }
    }

    static func terminate(_ row: ProcessMemoryRow) {
        guard row.canTerminate else { return }
        if let app = NSRunningApplication(processIdentifier: pid_t(row.pid)), app.terminate() {
            return
        }
        kill(pid_t(row.pid), SIGTERM)
    }

    private static func runText(_ executable: String, _ arguments: [String]) -> String? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = Pipe()
        do { try proc.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        return String(data: data, encoding: .utf8)
    }
}

enum UsageMetric: String, Hashable {
    case fan
    case cpu
    case gpu
    case chipPower
    case adapterPower

    var title: String {
        switch self {
        case .fan: return "风扇"
        case .cpu: return "CPU"
        case .gpu: return "GPU"
        case .chipPower: return "芯片功耗"
        case .adapterPower: return "适配器进线"
        }
    }
    var historyTitle: String {
        switch self {
        case .fan: return "风扇转速历史"
        case .cpu, .gpu: return "\(title) 占用历史"
        case .chipPower, .adapterPower: return "\(title)历史"
        }
    }
    var icon: String {
        switch self {
        case .fan: return "fanblades.fill"
        case .cpu: return "cpu"
        case .gpu: return "cpu.fill"
        case .chipPower: return "bolt.fill"
        case .adapterPower: return "powerplug.fill"
        }
    }
    var color: Color {
        switch self {
        case .fan: return .cyan
        case .cpu: return .blue
        case .gpu: return .green
        case .chipPower: return .orange
        case .adapterPower: return Color(red: 0.55, green: 0.95, blue: 0.20)
        }
    }
    var unit: String {
        switch self {
        case .fan: return "RPM"
        case .cpu, .gpu: return "%"
        case .chipPower, .adapterPower: return "W"
        }
    }
    var isPercent: Bool {
        switch self {
        case .fan:
            return false
        case .cpu, .gpu: return true
        case .chipPower, .adapterPower: return false
        }
    }
}

struct UsageSample: Identifiable {
    var id: TimeInterval { time.timeIntervalSinceReferenceDate }
    var time: Date
    var fanRPM: Double
    var fanPercent: Double
    var cpu: Double
    var gpu: Double
    var chipPower: Double?
    var adapterPower: Double?
    var batteryDischargePower: Double?
    var powerSourcePower: Double?
    var powerSourceOnBattery: Bool

    func value(for metric: UsageMetric) -> Double? {
        switch metric {
        case .fan: return fanRPM
        case .cpu: return cpu
        case .gpu: return gpu
        case .chipPower: return chipPower
        case .adapterPower: return powerSourcePower ?? adapterPower
        }
    }
}

struct Snapshot {
    var fans: [Fan] = []
    var temps: [String: Double] = [:]
    var powers: [String: Double] = [:]
    var cpuUsage: Double = 0      // 0–100
    var gpuUsage: Double = 0      // 0–100
    var thermalPressure: String?
    var limitSignals: [String] = []
    var freqDrop: FreqDrop?
    var frequencyDropPercent: Double? { freqDrop?.percent }
    var heatPowerAverage60: Double?
    var processHeat = ProcessHeatSnapshot.waiting
    var mem = MemStat()
    var net = NetworkStat()
    var disk = DiskStat()
    var time = Date()
    var externalPowerConnected: Bool?
    var batteryIsCharging: Bool?
    var batteryFullyCharged: Bool?
    var batteryMinutesToEmpty: Int?
    var batteryMinutesToFull: Int?
    var batteryDischargePower: Double?
    var powerDetail = PowerDetail()

    // 派生
    func maxTemp(prefix: String) -> Double? {
        let vals = temps.filter { $0.key.hasPrefix(prefix) }.map { $0.value }
        return vals.max()
    }
    var cpuTemp: Double? { maxTemp(prefix: "Tp") ?? maxTemp(prefix: "Te") }
    var gpuTemp: Double? { maxTemp(prefix: "Tg") }
    var batteryTemp: Double? { maxTemp(prefix: "TB") }
    // 降频温度上限（M5 Max 估算：实测可稳在 ~97° 不降频，故取 105°；可调）
    static let thermalLimitC: Double = 105
    // CPU / GPU 里更热的那个（最接近极限的那个）
    var coreTemp: Double? { [cpuTemp, gpuTemp].compactMap { $0 }.max() }
    // 距降频极限还差多少度（越小越危险；0 表示已到上限）
    var thermalHeadroom: Double? {
        guard let t = coreTemp else { return nil }
        return max(0, Self.thermalLimitC - t)
    }
    var hottest: (key: String, value: Double)? {
        temps.max { $0.value < $1.value }.map { ($0.key, $0.value) }
    }
    var systemPower: Double? { powers["PSTR"] }
    var socPower: Double? { powers["PPSM"] }
    var adapterPower: Double? { powers["PDTR"] }
    var heatPower: Double? { socPower ?? systemPower }
    var displayedHeatPower: Double? { heatPowerAverage60 ?? heatPower }
    var usingBatteryPower: Bool {
        if let externalPowerConnected { return !externalPowerConnected }
        if let adapterPower { return adapterPower < 0.5 && batteryDischargePower != nil && batteryIsCharging != true }
        return batteryDischargePower != nil && batteryIsCharging != true
    }
    var powerSourcePower: Double? { usingBatteryPower ? batteryDischargePower : adapterPower }
    var powerSourceTitle: String { usingBatteryPower ? "电池放电" : "适配器进线" }
    var powerSourceSub: String { usingBatteryPower ? "整机放电" : "含充电" }
    var powerSourceIcon: String { usingBatteryPower ? "battery.100" : "powerplug.fill" }
    var powerSourceColor: Color { usingBatteryPower ? .yellow : UsageMetric.adapterPower.color }
    var powerSourceTimeText: String? {
        if usingBatteryPower {
            guard let minutes = batteryMinutesToEmpty else { return nil }
            return "剩 \(timeText(minutes))"
        }
        if batteryFullyCharged == true { return "已满" }
        if batteryIsCharging == true, let minutes = batteryMinutesToFull {
            return "满 \(timeText(minutes))"
        }
        return nil
    }
    private func timeText(_ minutes: Int) -> String {
        if minutes < 60 { return "\(minutes)分" }
        let hours = minutes / 60
        let mins = minutes % 60
        return String(format: "%d:%02d", hours, mins)
    }

    var avgFanRPM: Double {
        guard !fans.isEmpty else { return 0 }
        return fans.map { $0.rpm }.reduce(0, +) / Double(fans.count)
    }
    var fanPercent: Double {
        guard !fans.isEmpty else { return 0 }
        let p = fans.map { f -> Double in
            let span = f.max - f.min
            return span > 0 ? max(0, min(1, (f.rpm - f.min) / span)) : 0
        }
        return p.reduce(0, +) / Double(p.count) * 100
    }
    var fanDisplayPercent: Int {
        guard !fans.isEmpty else { return 0 }
        let p = max(0, min(100, fanPercent))
        if avgFanRPM <= 1 || p < 1 { return 0 }
        if p >= 99.5 { return 100 }
        return Int(p.rounded(.down))
    }
    // 风扇是否“真正在转”：苹果风扇怠速时贴着最低转速(本机 ~1350)，永远不会到 0。
    // 只有明显高出最低转速(~500 RPM)才算在主动散热，否则视为怠速/停转，不显示百分比。
    var fanSpinning: Bool {
        guard !fans.isEmpty else { return false }
        let avgMin = fans.map { $0.min }.reduce(0, +) / Double(fans.count)
        return avgFanRPM > avgMin + 500
    }

    // 总体状态：依据全机最热点
    var statusLevel: Int {  // 0 正常, 1 偏热, 2 过热
        let t = hottest?.value ?? 0
        if t > 90 { return 2 }
        if t > 80 { return 1 }
        return 0
    }

    var throttled: Bool {
        if !limitSignals.isEmpty { return true }
        let pressure = thermalPressure?.lowercased() ?? ""
        if pressure.contains("serious") || pressure.contains("critical") { return true }
        let hot = hottest?.value ?? 0
        return thermalPressure == nil && hot >= 96 && fanPercent >= 90 && (cpuUsage >= 70 || gpuUsage >= 70)
    }
    var frequencyDropText: String? {
        guard throttled else { return nil }
        guard let drop = frequencyDropPercent else { return "↓?" }
        let clamped = max(0, min(99, drop))
        return "↓\(Int(clamped.rounded()))%"
    }
}

// MARK: - 内存（移植自「算账」，host_statistics64 + vm.swapusage + 内核压力档位，全程无 sudo）

struct MemStat {
    var total = 0.0        // GB（物理内存）
    var app = 0.0          // 应用内存 GB
    var wired = 0.0        // 联动(系统占用) GB
    var compressed = 0.0   // 已压缩 GB
    var cached = 0.0       // 文件缓存 GB（可回收，算空闲）
    var used = 0.0         // 已用 = 应用+联动+压缩（不含缓存）
    var free = 0.0
    var swapUsed = 0.0     // 交换区已用 GB
    var swapTotal = 0.0
    var pressure = 0.0     // 综合内存压力 0–100
    var level = 1          // 内核压力档位：1正常 / 2警告 / 4危急
    var compressionRatio = 0.0
    // 已用占比%（缓存视为空闲）
    var occupancy: Double { total > 0 ? used / total * 100 : 0 }
    // 空闲+缓存 = 可让出的“剩余”
    var headroomGB: Double { free + cached }
    var headroomPct: Double { total > 0 ? headroomGB / total * 100 : 0 }
    var compressedPct: Double { total > 0 ? compressed / total * 100 : 0 }
    // 只要还有可回收/可用的余量，就把 swap 当成“可回补”，不做紧急报警
    var hasHeadroom: Bool { headroomGB > 0 }
    // 仅“没余量”时，swap 才算真正压力来源（对应你说的“现在有余量就无视SSD外内存”）
    var swapNeedsAttention: Bool { !hasHeadroom && swapUsed > 0 }

    // 三阶段：① 充裕(余) ② 偏紧-压缩硬撑(压) ③ 动用硬盘-swap(换)
    var stage: Int {
        if level == 4 { return 3 }
        if swapNeedsAttention { return 3 }
        if level == 2 && !hasHeadroom { return 2 }
        return 1
    }
}

enum MemoryReader {
    static let pageSize: Double = {
        var ps: vm_size_t = 0
        host_page_size(mach_host_self(), &ps)
        return Double(ps)
    }()

    static func read() -> MemStat {
        var m = MemStat()
        let gb = 1_073_741_824.0
        m.total = Double(ProcessInfo.processInfo.physicalMemory) / gb

        var stats = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        if kr == KERN_SUCCESS {
            let pg = pageSize
            let wired = Double(stats.wire_count) * pg
            let compressed = Double(stats.compressor_page_count) * pg
            let purgeable = Double(stats.purgeable_count) * pg
            let external = Double(stats.external_page_count) * pg   // 文件型(可回收)
            let internalP = Double(stats.internal_page_count) * pg  // 匿名(应用)
            let free = Double(stats.free_count) * pg
            let app = max(0, internalP - purgeable)                 // 应用内存（活动监视器口径）
            let cached = external + purgeable                        // 文件缓存(可回收)
            m.wired = wired / gb
            m.compressed = compressed / gb
            m.app = app / gb
            m.cached = cached / gb
            m.free = free / gb
            m.used = (app + wired + compressed) / gb                 // 缓存不计入“已用”
            let cin = Double(stats.total_uncompressed_pages_in_compressor) * pg
            m.compressionRatio = compressed > 0 ? cin / compressed : 0
        }

        // swap
        var buf = [UInt8](repeating: 0, count: 64)
        var sz = buf.count
        if sysctlbyname("vm.swapusage", &buf, &sz, nil, 0) == 0 {
            func u64(_ off: Int) -> UInt64 {
                var v: UInt64 = 0
                for i in 0..<8 { v |= UInt64(buf[off + i]) << (8 * i) }
                return v
            }
            m.swapTotal = Double(u64(0)) / gb
            m.swapUsed = Double(u64(16)) / gb
        }

        // 内核内存压力档位 1=正常 2=警告 4=危急
        var level: Int32 = 1
        var lsz = MemoryLayout<Int32>.size
        if sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &lsz, nil, 0) != 0 {
            level = 1
        }
        m.level = Int(level)
        m.pressure = pressurePercent(level: level, m: m)
        return m
    }

    // 综合压力 0–100：以内核档位为主，叠加占用率(>70%)、swap 压力与剩余内存不足。
    // 设计目标：避免仅因少量“尚未回收的 SSD 换页”就误判成紧张。
    private static func pressurePercent(level: Int32, m: MemStat) -> Double {
        let occ = m.total > 0 ? m.used / m.total : 0
        var base: Double
        switch level {
        case 4: base = 80
        case 2: base = m.hasHeadroom ? 8 : 28
        default: base = 0
        }
        let occContrib = max(0, (occ - 0.80)) / 0.20 * 20   // 80%→0, 100%→20
        let headroomPenalty = m.hasHeadroom ? 0 : min(20, (1 - m.headroomPct / 100) * 20)
        let swapContrib = (m.swapNeedsAttention && m.swapTotal > 0) ? min(20, m.swapUsed * 2.8) : 0
        return max(0, min(100, max(base, occContrib + headroomPenalty + swapContrib + (level == 1 ? 0 : base))))
    }

    // 状态文案（充裕/偏紧/紧张 → 绿/黄/红）
    static func stateLabel(_ p: Double) -> (text: String, level: Int) {
        if p >= 70 { return ("紧张", 2) }
        if p >= 40 { return ("偏紧", 1) }
        return ("充裕", 0)
    }
}

enum DiskReader {
    private static let usageLock = NSLock()
    private static var cachedUsageRows: [DiskUsageRow] = []
    private static var cachedUsageScannedAt: Date?
    private static var usageScanInFlight = false
    private static var lastUsageAttempt = Date.distantPast
    private static let usageRefreshInterval: TimeInterval = 10 * 60

    static func read() -> DiskStat {
        let url = URL(fileURLWithPath: NSHomeDirectory()).resolvingSymlinksInPath()
        let keys: Set<URLResourceKey> = [
            .volumeNameKey,
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityForOpportunisticUsageKey
        ]

        var disk = DiskStat(readAt: Date())
        var attrTotal = 0.0
        var attrFree = 0.0
        if let attrs = try? FileManager.default.attributesOfFileSystem(forPath: url.path) {
            attrTotal = (attrs[.systemSize] as? NSNumber)?.doubleValue ?? 0
            attrFree = (attrs[.systemFreeSize] as? NSNumber)?.doubleValue ?? 0
        }

        if let values = try? url.resourceValues(forKeys: keys) {
            disk.volumeName = values.volumeName ?? "SSD"
            disk.totalBytes = Double(values.volumeTotalCapacity ?? Int(attrTotal))
            disk.freeBytes = Double(values.volumeAvailableCapacity ?? Int(attrFree))
            let important = Double(values.volumeAvailableCapacityForImportantUsage ?? Int64(disk.freeBytes))
            disk.opportunisticBytes = Double(values.volumeAvailableCapacityForOpportunisticUsage ?? Int64(disk.freeBytes))
            disk.reclaimableBytes = max(0, min(max(0, disk.totalBytes - disk.freeBytes), important - disk.freeBytes))
        } else {
            disk.totalBytes = attrTotal
            disk.freeBytes = attrFree
        }

        if disk.totalBytes <= 0 {
            disk.totalBytes = attrTotal
        }
        disk.freeBytes = max(0, min(disk.totalBytes, disk.freeBytes))
        disk.reclaimableBytes = max(0, min(max(0, disk.totalBytes - disk.freeBytes), disk.reclaimableBytes))
        disk.usedBytes = max(0, disk.totalBytes - disk.freeBytes - disk.reclaimableBytes)
        let cached = cachedUsage()
        disk.usageRows = cached.rows
        disk.usageScannedAt = cached.scannedAt
        scheduleUsageScanIfNeeded()
        return disk
    }

    private static func cachedUsage() -> (rows: [DiskUsageRow], scannedAt: Date?) {
        usageLock.lock()
        defer { usageLock.unlock() }
        return (cachedUsageRows, cachedUsageScannedAt)
    }

    private static func scheduleUsageScanIfNeeded() {
        let now = Date()
        usageLock.lock()
        let shouldScan = !usageScanInFlight && now.timeIntervalSince(lastUsageAttempt) > usageRefreshInterval
        if shouldScan {
            usageScanInFlight = true
            lastUsageAttempt = now
        }
        usageLock.unlock()
        guard shouldScan else { return }

        DispatchQueue.global(qos: .utility).async {
            let rows = scanUsageRows()
            usageLock.lock()
            cachedUsageRows = rows
            cachedUsageScannedAt = Date()
            usageScanInFlight = false
            usageLock.unlock()
        }
    }

    private static func scanUsageRows() -> [DiskUsageRow] {
        let home = NSHomeDirectory()
        let roots = [
            "/Applications",
            "\(home)/Library/Application Support",
            "\(home)/Library/Developer",
            "\(home)/Library/Containers",
            "\(home)/Library/Group Containers",
            "/Users/Shared"
        ]
        var seen = Set<String>()
        var paths: [String] = []
        for root in roots where FileManager.default.fileExists(atPath: root) {
            for path in mdfindLargeItems(in: root, minBytes: 1_073_741_824) {
                let standard = URL(fileURLWithPath: path).standardizedFileURL.path
                if seen.insert(standard).inserted { paths.append(standard) }
                if paths.count >= 160 { break }
            }
        }

        return paths.compactMap { path -> DiskUsageRow? in
            guard let bytes = spotlightSize(path), bytes >= 1_073_741_824 else { return nil }
            return DiskUsageRow(name: displayName(path), path: path, bytes: bytes)
        }
        .sorted { $0.bytes > $1.bytes }
        .prefix(40)
        .map { $0 }
    }

    private static func mdfindLargeItems(in root: String, minBytes: Int64) -> [String] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/mdfind")
        process.arguments = ["-onlyin", root, "kMDItemFSSize > \(minBytes)"]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = Pipe()
        do {
            try process.run()
        } catch {
            return []
        }

        let deadline = Date().addingTimeInterval(5)
        while process.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.08)
        }
        if process.isRunning {
            process.terminate()
            process.waitUntilExit()
        } else {
            process.waitUntilExit()
        }

        let data = output.fileHandleForReading.readDataToEndOfFile()
        guard let text = String(data: data, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").map { String($0) }
    }

    private static func spotlightSize(_ path: String) -> Double? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/mdls")
        process.arguments = ["-raw", "-name", "kMDItemFSSize", path]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = Pipe()
        do {
            try process.run()
        } catch {
            return fileAttributeSize(path)
        }
        process.waitUntilExit()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let text, let value = Double(text), value.isFinite, value > 0 {
            return value
        }
        return fileAttributeSize(path)
    }

    private static func fileAttributeSize(_ path: String) -> Double? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let size = attrs[.size] as? NSNumber else { return nil }
        return size.doubleValue
    }

    private static func displayName(_ path: String) -> String {
        let url = URL(fileURLWithPath: path)
        let name = url.deletingPathExtension().lastPathComponent
        return name.isEmpty ? url.lastPathComponent : name
    }
}

// 内存状态颜色（绿/黄/红）
func memLevelColor(_ level: Int) -> Color {
    switch level { case 2: return .red; case 1: return .yellow; default: return .green }
}
func memLevelNSColor(_ level: Int) -> NSColor {
    switch level { case 2: return .systemRed; case 1: return .systemYellow; default: return .systemGreen }
}

// 最热核温度颜色：正常低调用白色，热了才上色。<90°白 / 90–99°黄 / ≥100°红
func tempNSColor(_ t: Double) -> NSColor {
    if t >= 100 { return .systemRed }
    if t >= 90 { return .systemYellow }
    return .labelColor
}

func formatBytes(_ bytes: Double) -> String {
    let units = ["B", "KB", "MB", "GB", "TB"]
    var value = max(0, bytes)
    var idx = 0
    while value >= 1024 && idx < units.count - 1 {
        value /= 1024
        idx += 1
    }
    if idx == 0 { return "\(Int(value)) \(units[idx])" }
    return value >= 100 ? String(format: "%.0f %@", value, units[idx]) : String(format: "%.1f %@", value, units[idx])
}

func formatRate(_ bytesPerSecond: Double) -> String {
    "\(formatBytes(bytesPerSecond))/s"
}

func formatBandwidth(_ bytesPerSecond: Double) -> String {
    let mbps = max(0, bytesPerSecond) * 8 / 1_000_000
    if mbps >= 100 { return String(format: "%.0f Mbps", mbps) }
    if mbps >= 10 { return String(format: "%.1f Mbps", mbps) }
    return String(format: "%.2f Mbps", mbps)
}

func formatBandwidthCompact(_ bytesPerSecond: Double) -> String {
    let mbps = max(0, bytesPerSecond) * 8 / 1_000_000
    if mbps >= 100 { return String(format: "%.0fM", mbps) }
    if mbps >= 10 { return String(format: "%.1fM", mbps) }
    return String(format: "%.2fM", mbps)
}

// MARK: - 采集器

final class Monitor: ObservableObject {
    private struct PowerPortTopology {
        var type: String
        var number: Int
    }

    @Published var snap = Snapshot()
    @Published var usageHistory: [UsageSample] = []
    @Published var networkHistory: [NetworkSample] = []
    private var timer: Timer?
    private let smcPath: String
    private var prevCPU: (used: Double, total: Double)?
    private let limitLock = NSLock()
    private var lastLimitProbe = Date.distantPast
    private var cachedThermalPressure: String?
    private var cachedLimitSignals: [String] = []
    private var cachedFreqDrop: FreqDrop?
    private var cachedProcessHeat = ProcessHeatSnapshot.waiting
    private let heatPowerLock = NSLock()
    private var heatPowerSamples: [(time: Date, watts: Double)] = []
    private let memLock = NSLock()
    private var memSamples: [(time: Date, mem: MemStat)] = []
    private var prevNetwork: (time: Date, counters: NetworkByteCounters)?
    private var lastNetworkCounters: NetworkByteCounters?
    private var networkResetBase: NetworkByteCounters?
    private var networkPeakDownBps = 0.0
    private var networkPeakUpBps = 0.0
    private var cachedNetworkLatency: Double?
    private var cachedPacketLoss: Double?
    private var lastQualityProbe = Date.distantPast
    private var cachedWiFiLink = WiFiLinkInfo()
    private var lastWiFiLinkProbe = Date.distantPast
    private var cachedNetworkApps: [NetworkAppRow] = []
    private var lastAppProbe = Date.distantPast
    private var prevAppCounters: [String: (time: Date, counters: NetworkByteCounters, name: String)] = [:]
    private var lastAppCounters: [String: (counters: NetworkByteCounters, name: String)] = [:]
    private var appResetBase: [String: NetworkByteCounters] = [:]

    init() {
        // smc_dump 与可执行文件同放在 Resources
        if let p = Bundle.main.path(forResource: "smc_dump", ofType: nil) {
            smcPath = p
        } else {
            smcPath = Bundle.main.bundlePath + "/Contents/Resources/smc_dump"
        }
        let d = UserDefaults.standard
        let rx = d.double(forKey: "ThermalWatchNetworkResetReceived")
        let tx = d.double(forKey: "ThermalWatchNetworkResetSent")
        if rx > 0 || tx > 0 {
            networkResetBase = NetworkByteCounters(received: UInt64(max(0, rx)), sent: UInt64(max(0, tx)))
        }
    }

    func start() {
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            self?.refresh()
        }
    }

    func snapValue(for metric: UsageMetric) -> Double? {
        switch metric {
        case .fan: return snap.avgFanRPM
        case .cpu: return snap.cpuUsage
        case .gpu: return snap.gpuUsage
        case .chipPower: return snap.displayedHeatPower
        case .adapterPower: return snap.powerSourcePower
        }
    }

    func refresh() {
        DispatchQueue.global(qos: .utility).async {
            var s = Snapshot()
            self.readSMC(into: &s)
            self.readBattery(into: &s)
            s.heatPowerAverage60 = self.updateHeatPowerAverage(with: s.heatPower, at: s.time)
            s.cpuUsage = self.cpuUsage()
            s.gpuUsage = self.gpuUsage() ?? 0
            let limits = self.limitStatus(totalWatts: s.displayedHeatPower ?? s.heatPower)
            s.thermalPressure = limits.pressure
            s.limitSignals = limits.signals
            s.freqDrop = limits.freqDrop
            s.processHeat = limits.processHeat
            s.mem = self.smoothedMem(MemoryReader.read(), at: s.time)
            s.net = self.readNetwork(at: s.time)
            s.disk = DiskReader.read()
            DispatchQueue.main.async {
                self.snap = s
                self.appendUsageSample(from: s)
                self.appendNetworkSample(from: s.net)
            }
        }
    }

    func resetNetworkTotals() {
        guard let counters = lastNetworkCounters else { return }
        networkResetBase = counters
        networkPeakDownBps = 0
        networkPeakUpBps = 0
        let d = UserDefaults.standard
        d.set(Double(counters.received), forKey: "ThermalWatchNetworkResetReceived")
        d.set(Double(counters.sent), forKey: "ThermalWatchNetworkResetSent")
        snap.net.totalDownBytes = 0
        snap.net.totalUpBytes = 0
        snap.net.estimatedDownBps = 0
        snap.net.estimatedUpBps = 0
    }

    func resetNetworkHistory() {
        networkHistory.removeAll()
        networkPeakDownBps = 0
        networkPeakUpBps = 0
    }

    func resetNetworkAppTotals() {
        appResetBase = lastAppCounters.mapValues { $0.counters }
        cachedNetworkApps = cachedNetworkApps.map {
            NetworkAppRow(
                name: $0.name,
                receivedBps: $0.receivedBps,
                sentBps: $0.sentBps,
                receivedBytes: 0,
                sentBytes: 0
            )
        }
        snap.net.apps = cachedNetworkApps
    }

    private func appendNetworkSample(from net: NetworkStat) {
        networkHistory.append(NetworkSample(
            time: net.time,
            downBps: net.downBps,
            upBps: net.upBps,
            latencyMs: net.latencyMs
        ))
        let cutoff = net.time.addingTimeInterval(-6 * 60 * 60)
        networkHistory.removeAll { $0.time < cutoff }
    }

    private func readNetwork(at now: Date) -> NetworkStat {
        var n = NetworkStat(time: now)
        guard let read = readNetworkCounters() else {
            n.latencyMs = cachedNetworkLatency
            n.packetLossPct = cachedPacketLoss
            n.wifi = cachedWiFiLink
            n.apps = cachedNetworkApps
            return n
        }

        n.interfaces = read.interfaces
        lastNetworkCounters = read.counters

        if networkResetBase == nil {
            networkResetBase = read.counters
            let d = UserDefaults.standard
            d.set(Double(read.counters.received), forKey: "ThermalWatchNetworkResetReceived")
            d.set(Double(read.counters.sent), forKey: "ThermalWatchNetworkResetSent")
        }

        if let base = networkResetBase {
            n.totalDownBytes = Double(read.counters.received >= base.received ? read.counters.received - base.received : 0)
            n.totalUpBytes = Double(read.counters.sent >= base.sent ? read.counters.sent - base.sent : 0)
        }

        if let prev = prevNetwork {
            let dt = max(0.1, now.timeIntervalSince(prev.time))
            let downDelta = read.counters.received >= prev.counters.received ? read.counters.received - prev.counters.received : 0
            let upDelta = read.counters.sent >= prev.counters.sent ? read.counters.sent - prev.counters.sent : 0
            n.downBps = Double(downDelta) / dt
            n.upBps = Double(upDelta) / dt
        }
        prevNetwork = (now, read.counters)

        networkPeakDownBps = max(networkPeakDownBps, n.downBps)
        networkPeakUpBps = max(networkPeakUpBps, n.upBps)
        n.estimatedDownBps = networkPeakDownBps
        n.estimatedUpBps = networkPeakUpBps

        if now.timeIntervalSince(lastQualityProbe) >= 20 {
            if let q = probeNetworkQuality() {
                cachedNetworkLatency = q.latency
                cachedPacketLoss = q.loss
            }
            lastQualityProbe = now
        }
        n.latencyMs = cachedNetworkLatency
        n.packetLossPct = cachedPacketLoss

        if now.timeIntervalSince(lastWiFiLinkProbe) >= 10 {
            cachedWiFiLink = readWiFiLinkInfo(at: now)
            lastWiFiLinkProbe = now
        }
        n.wifi = cachedWiFiLink

        if now.timeIntervalSince(lastAppProbe) >= 6 {
            cachedNetworkApps = readNetworkApps(at: now)
            lastAppProbe = now
        }
        n.apps = cachedNetworkApps
        return n
    }

    private func readNetworkCounters() -> (counters: NetworkByteCounters, interfaces: [String])? {
        guard let text = runText("/usr/sbin/netstat", ["-ibn"], timeout: 1.5) else { return nil }
        var received: UInt64 = 0
        var sent: UInt64 = 0
        var names: [String] = []

        for line in text.split(separator: "\n") {
            let parts = line.split { $0 == " " || $0 == "\t" }.map(String.init)
            guard parts.count >= 10, parts[2].hasPrefix("<Link#") else { continue }
            let name = parts[0]
            guard includeNetworkInterface(name) else { continue }
            guard
                let inBytes = UInt64(parts[parts.count - 5]),
                let outBytes = UInt64(parts[parts.count - 2]),
                inBytes + outBytes > 0
            else { continue }
            received += inBytes
            sent += outBytes
            names.append(name)
        }

        guard received + sent > 0 else { return nil }
        return (NetworkByteCounters(received: received, sent: sent), Array(Set(names)).sorted())
    }

    private func includeNetworkInterface(_ name: String) -> Bool {
        if name == "lo0" { return false }
        if name.hasPrefix("awdl") || name.hasPrefix("llw") || name.hasPrefix("bridge") { return false }
        if name.hasPrefix("anpi") || name.hasPrefix("ap") || name.hasPrefix("p2p") { return false }
        if name.hasPrefix("gif") || name.hasPrefix("stf") { return false }
        return name.hasPrefix("en")
    }

    private func probeNetworkQuality() -> (latency: Double, loss: Double)? {
        guard let text = runText("/sbin/ping", ["-c", "3", "-q", "-t", "2", "1.1.1.1"], timeout: 4) else { return nil }
        var loss = 0.0
        var latency: Double?

        if let lossRange = text.range(of: "% packet loss") {
            let prefix = text[..<lossRange.lowerBound]
            if let token = prefix.split(separator: " ").last {
                loss = Double(token) ?? 0
            }
        }

        if let line = text.split(separator: "\n").first(where: { $0.contains("round-trip") || $0.contains("min/avg/max") }),
           let eq = line.firstIndex(of: "=") {
            let tail = line[line.index(after: eq)...]
            let values = tail.split(separator: "/")
            if values.count >= 2 {
                latency = Double(values[1].trimmingCharacters(in: .whitespaces))
            }
        }

        guard let latency else { return nil }
        return (latency, loss)
    }

    private func readWiFiLinkInfo(at now: Date) -> WiFiLinkInfo {
        guard let iface = CWWiFiClient.shared().interface() else {
            return WiFiLinkInfo(sampledAt: now)
        }

        let rssi = iface.rssiValue()
        let noise = iface.noiseMeasurement()
        let rate = iface.transmitRate()
        let channel = iface.wlanChannel()

        return WiFiLinkInfo(
            interfaceName: iface.interfaceName,
            ssid: iface.ssid(),
            rssi: rssi == 0 ? nil : rssi,
            noise: noise == 0 ? nil : noise,
            transmitRateMbps: rate > 0 ? rate : nil,
            phyMode: phyModeText(iface.activePHYMode().rawValue),
            channelNumber: channel?.channelNumber,
            band: channel.flatMap { channelBandText($0.channelBand.rawValue) },
            channelWidth: channel.flatMap { channelWidthText($0.channelWidth.rawValue) },
            sampledAt: now
        )
    }

    private func phyModeText(_ raw: Int) -> String? {
        switch raw {
        case 1: return "802.11a"
        case 2: return "802.11b"
        case 3: return "802.11g"
        case 4: return "802.11n"
        case 5: return "802.11ac"
        case 6: return "802.11ax"
        case 7: return "802.11be"
        default: return nil
        }
    }

    private func channelBandText(_ raw: Int) -> String? {
        switch raw {
        case 1: return "2.4GHz"
        case 2: return "5GHz"
        case 3: return "6GHz"
        default: return nil
        }
    }

    private func channelWidthText(_ raw: Int) -> String? {
        switch raw {
        case 1: return "20MHz"
        case 2: return "40MHz"
        case 3: return "80MHz"
        case 4: return "160MHz"
        default: return nil
        }
    }

    private func readNetworkApps(at now: Date) -> [NetworkAppRow] {
        guard let text = runText("/usr/bin/nettop", ["-P", "-L", "1", "-n", "-J", "bytes_in,bytes_out"], timeout: 4) else {
            return cachedNetworkApps
        }

        var current: [String: (name: String, counters: NetworkByteCounters)] = [:]
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
            guard parts.count >= 3, !parts[0].isEmpty else { continue }
            guard let rx = UInt64(parts[1]), let tx = UInt64(parts[2]), rx + tx > 0 else { continue }
            let id = parts[0]
            current[id] = (appName(from: id), NetworkByteCounters(received: rx, sent: tx))
        }

        var grouped: [String: (receivedBps: Double, sentBps: Double, receivedBytes: Double, sentBytes: Double)] = [:]
        for (id, item) in current {
            let prev = prevAppCounters[id]
            let prevCounters = prev?.counters ?? item.counters
            let dt = max(0.1, now.timeIntervalSince(prev?.time ?? now))
            let rxDelta = item.counters.received >= prevCounters.received ? item.counters.received - prevCounters.received : 0
            let txDelta = item.counters.sent >= prevCounters.sent ? item.counters.sent - prevCounters.sent : 0
            let base = appResetBase[id] ?? NetworkByteCounters(received: 0, sent: 0)
            let rxTotal = item.counters.received >= base.received ? item.counters.received - base.received : 0
            let txTotal = item.counters.sent >= base.sent ? item.counters.sent - base.sent : 0

            var g = grouped[item.name] ?? (0, 0, 0, 0)
            g.receivedBps += Double(rxDelta) / dt
            g.sentBps += Double(txDelta) / dt
            g.receivedBytes += Double(rxTotal)
            g.sentBytes += Double(txTotal)
            grouped[item.name] = g
        }

        prevAppCounters = current.mapValues { (now, $0.counters, $0.name) }
        lastAppCounters = current.mapValues { ($0.counters, $0.name) }

        return grouped.map { name, g in
            NetworkAppRow(
                name: name,
                receivedBps: g.receivedBps,
                sentBps: g.sentBps,
                receivedBytes: g.receivedBytes,
                sentBytes: g.sentBytes
            )
        }
        .sorted {
            if abs($0.totalBps - $1.totalBps) > 1 { return $0.totalBps > $1.totalBps }
            return $0.totalBytes > $1.totalBytes
        }
        .prefix(12)
        .map { $0 }
    }

    private func appName(from nettopID: String) -> String {
        let parts = nettopID.split(separator: ".")
        if let last = parts.last, Int(last) != nil, parts.count > 1 {
            return parts.dropLast().joined(separator: ".")
        }
        return nettopID
    }

    private func appendUsageSample(from snapshot: Snapshot) {
        usageHistory.append(UsageSample(
            time: snapshot.time,
            fanRPM: snapshot.avgFanRPM,
            fanPercent: Double(snapshot.fanDisplayPercent),
            cpu: snapshot.cpuUsage,
            gpu: snapshot.gpuUsage,
            chipPower: snapshot.displayedHeatPower,
            adapterPower: snapshot.adapterPower,
            batteryDischargePower: snapshot.batteryDischargePower,
            powerSourcePower: snapshot.powerSourcePower,
            powerSourceOnBattery: snapshot.usingBatteryPower
        ))
        let cutoff = snapshot.time.addingTimeInterval(-6 * 60 * 60)
        usageHistory.removeAll { $0.time < cutoff }
    }

    private func readBattery(into s: inout Snapshot) {
        guard let dict = iokitProperties(matchingClass: "AppleSmartBattery").first else { return }

        s.externalPowerConnected = boolValue(dict["ExternalConnected"])
        s.batteryIsCharging = boolValue(dict["IsCharging"])
        s.batteryFullyCharged = boolValue(dict["FullyCharged"])
        s.batteryMinutesToEmpty = minuteValue(dict["AvgTimeToEmpty"]) ?? minuteValue(dict["TimeRemaining"])
        s.batteryMinutesToFull = minuteValue(dict["AvgTimeToFull"])
        s.powerDetail = readPowerDetail(from: dict)

        let voltageMV = doubleValue(dict["AppleRawBatteryVoltage"]) ?? doubleValue(dict["Voltage"])
        let amperageMA = signedValue(dict["InstantAmperage"]) ?? signedValue(dict["Amperage"])
        guard let voltageMV, let amperageMA, amperageMA < 0 else { return }

        let watts = Double(-amperageMA) * voltageMV / 1_000_000.0
        if watts.isFinite && watts > 0 {
            s.batteryDischargePower = watts
        }
    }

    private func readPowerDetail(from battery: [String: Any]) -> PowerDetail {
        var detail = PowerDetail()
        detail.adapterPresent = boolValue(battery["ExternalConnected"]) ?? false

        if let adapter = dictValue(battery["AdapterDetails"]) {
            let voltageMV = doubleValue(adapter["AdapterVoltage"]) ?? doubleValue(adapter["Voltage"])
            let currentMA = doubleValue(adapter["Current"])
            detail.adapterRatedWatts = positiveWatts(doubleValue(adapter["Watts"]))
            detail.adapterNegotiatedVoltage = voltsFromMilli(voltageMV)
            detail.adapterNegotiatedCurrent = ampsFromMilli(currentMA)
            detail.adapterNegotiatedWatts = productWatts(voltageMV: voltageMV, currentMA: currentMA)
                ?? detail.adapterRatedWatts
        }

        if let distribution = dictValue(battery["PowerDistribution"]) {
            detail.inputAllocatedWatts = wattsFromMilli(distribution["IPDInputPower"])
            detail.inputAllocatedVoltage = voltsFromMilli(distribution["IPDInputVoltage"])
            detail.inputAllocatedCurrent = ampsFromMilli(distribution["IPDInputCurrent"])
        }

        if let telemetry = dictValue(battery["PowerTelemetryData"]) {
            detail.systemInputWatts = wattsFromMilli(telemetry["SystemPowerIn"])
            detail.systemInputVoltage = voltsFromMilli(telemetry["SystemVoltageIn"])
            detail.systemInputCurrent = ampsFromMilli(telemetry["SystemCurrentIn"])
        }

        detail.ports = buildPowerPorts(battery: battery, detail: detail)
        return detail
    }

    private func buildPowerPorts(battery: [String: Any], detail: PowerDetail) -> [USBPowerPort] {
        let topology = powerPortTopologies()
        let connection = portConnectionState()
        let devices = deviceNamesByPort()
        let powerOut = powerOutByIndex(battery)
        let inputSources = inputSourcesByPort()
        let hasExplicitInputSource = !inputSources.isEmpty

        return topology.map { topo -> USBPowerPort in
            let isMagSafe = topo.type.contains("MagSafe")
            let kind = isMagSafe ? "MagSafe" : "USB-C"
            let key = "\(topo.type)#\(topo.number)"
            var port = USBPowerPort(
                index: topo.number,
                kind: kind,
                label: isMagSafe ? "MagSafe" : "USB-C \(topo.number)",
                connected: connection[key] ?? false,
                direction: .idle,
                deviceName: isMagSafe ? nil : devices[topo.number]
            )

            if !isMagSafe, let out = powerOut[topo.number] {
                port.connected = true
                port.direction = .output
                port.actualWatts = wattsFromMilli(out["Watts"])
                port.voltage = voltsFromMilli(out["AdapterVoltage"])
                port.current = ampsFromMilli(out["Current"])
                port.negotiatedVoltage = voltsFromMilli(out["ConfiguredVoltage"])
                port.negotiatedCurrent = ampsFromMilli(out["ConfiguredCurrent"])
                port.negotiatedWatts = wattsFromMilli(out["PDPowermW"])
                    ?? productWatts(voltageMV: doubleValue(out["ConfiguredVoltage"]),
                                    currentMA: doubleValue(out["ConfiguredCurrent"]))
            }

            if let input = inputSources[key], detail.adapterPresent {
                applyInputPower(to: &port, contract: input, detail: detail)
            } else if !hasExplicitInputSource, isMagSafe, detail.adapterPresent {
                applyInputPower(to: &port, contract: nil, detail: detail)
            } else if port.connected {
                port.direction = port.direction == .idle ? .idle : port.direction
            }

            return port
        }
        .sorted { lhs, rhs in
            let lr = lhs.kind == "MagSafe" ? 1 : 0
            let rr = rhs.kind == "MagSafe" ? 1 : 0
            if lr != rr { return lr < rr }
            return lhs.index < rhs.index
        }
    }

    private func applyInputPower(to port: inout USBPowerPort, contract: PDContractInfo?, detail: PowerDetail) {
        port.connected = true
        port.direction = .input
        port.actualWatts = detail.systemInputWatts ?? detail.inputAllocatedWatts ?? detail.adapterNegotiatedWatts
        port.voltage = detail.systemInputVoltage ?? detail.inputAllocatedVoltage ?? detail.adapterNegotiatedVoltage ?? contract?.voltage
        port.current = detail.systemInputCurrent ?? detail.inputAllocatedCurrent ?? detail.adapterNegotiatedCurrent ?? contract?.current
        port.negotiatedWatts = contract?.watts ?? detail.adapterNegotiatedWatts ?? detail.adapterRatedWatts
        port.negotiatedVoltage = contract?.voltage ?? detail.adapterNegotiatedVoltage
        port.negotiatedCurrent = contract?.current ?? detail.adapterNegotiatedCurrent
        if port.deviceName == nil {
            port.deviceName = detail.adapterRatedWatts.map { String(format: "适配器 %.0fW", $0) } ?? "适配器"
        }
    }

    private func powerPortTopologies() -> [PowerPortTopology] {
        var seen = Set<String>()
        var list: [PowerPortTopology] = []
        for props in iokitProperties(matchingClass: "IOPortFeaturePowerIn") {
            guard let number = intValue(props["ParentBuiltInPortNumber"]) else { continue }
            let type = stringValue(props["ParentPortTypeDescription"]) ?? "USB-C"
            let key = "\(type)#\(number)"
            if seen.insert(key).inserted {
                list.append(PowerPortTopology(type: type, number: number))
            }
        }
        if list.isEmpty {
            return (1...3).map { PowerPortTopology(type: "USB-C", number: $0) }
        }
        return list.sorted {
            let lhsRank = $0.type.contains("MagSafe") ? 1 : 0
            let rhsRank = $1.type.contains("MagSafe") ? 1 : 0
            if lhsRank != rhsRank { return lhsRank < rhsRank }
            return $0.number < $1.number
        }
    }

    private func portConnectionState() -> [String: Bool] {
        var map: [String: Bool] = [:]
        for props in iokitProperties(matchingClass: "IOPortTransportStateCC") {
            guard let number = intValue(props["ParentBuiltInPortNumber"]) else { continue }
            let type = stringValue(props["ParentPortTypeDescription"]) ?? "USB-C"
            let key = "\(type)#\(number)"
            map[key] = (map[key] ?? false) || (boolValue(props["Active"]) ?? false)
        }
        return map
    }

    private func deviceNamesByPort() -> [Int: String] {
        var map: [Int: String] = [:]
        for dev in iokitProperties(matchingClass: "IOUSBHostDevice") {
            let name = stringValue(dev["USB Product Name"])
                ?? stringValue(dev["kUSBProductString"])
                ?? stringValue(dev["USB Vendor Name"])
            guard let name,
                  let location = intValue(dev["locationID"]) else { continue }
            let port = (location >> 24) & 0xff
            if port > 0 { map[port] = name }
        }
        return map
    }

    private func powerOutByIndex(_ battery: [String: Any]) -> [Int: [String: Any]] {
        var map: [Int: [String: Any]] = [:]
        for detail in dictArrayValue(battery["PowerOutDetails"]) {
            if let index = intValue(detail["PortIndex"]) {
                map[index] = detail
            }
        }
        return map
    }

    private func inputSourcesByPort() -> [String: PDContractInfo] {
        var map: [String: PDContractInfo] = [:]
        for source in iokitProperties(matchingClass: "IOPortFeaturePowerSource") {
            guard let option = dictValue(source["WinningPowerSourceOption"]),
                  let number = intValue(source["ParentBuiltInPortNumber"]) else { continue }
            let type = stringValue(source["ParentPortTypeDescription"]) ?? "USB-C"
            map["\(type)#\(number)"] = PDContractInfo(
                voltageMV: doubleValue(option["Voltage (mV)"]),
                currentMA: doubleValue(option["Max Current (mA)"]),
                maxPowerMW: doubleValue(option["Max Power (mW)"])
            )
        }
        return map
    }

    private func iokitProperties(matchingClass className: String) -> [[String: Any]] {
        guard let matching = IOServiceMatching(className) else { return [] }
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iterator) }

        var result: [[String: Any]] = []
        var service = IOIteratorNext(iterator)
        while service != 0 {
            var props: Unmanaged<CFMutableDictionary>?
            if IORegistryEntryCreateCFProperties(service, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS,
               let dict = props?.takeRetainedValue() as? [String: Any] {
                result.append(dict)
            }
            IOObjectRelease(service)
            service = IOIteratorNext(iterator)
        }
        return result
    }

    private func boolValue(_ value: Any?) -> Bool? {
        if let value = value as? Bool { return value }
        if let value = value as? NSNumber { return value.boolValue }
        return nil
    }

    private func intValue(_ value: Any?) -> Int? {
        guard let value = doubleValue(value), value.isFinite else { return nil }
        return Int(value)
    }

    private func stringValue(_ value: Any?) -> String? {
        if let value = value as? String { return value }
        if let value = value as? Data { return String(data: value, encoding: .utf8) }
        if let value = value as? NSString { return value as String }
        return nil
    }

    private func dictValue(_ value: Any?) -> [String: Any]? {
        if let value = value as? [String: Any] { return value }
        if let value = value as? NSDictionary { return value as? [String: Any] }
        return nil
    }

    private func dictArrayValue(_ value: Any?) -> [[String: Any]] {
        if let value = value as? [[String: Any]] { return value }
        if let value = value as? [NSDictionary] { return value.compactMap { $0 as? [String: Any] } }
        if let value = value as? [Any] { return value.compactMap { dictValue($0) } }
        return []
    }

    private func doubleValue(_ value: Any?) -> Double? {
        if let value = value as? Double { return value }
        if let value = value as? Int { return Double(value) }
        if let value = value as? Int64 { return Double(value) }
        if let value = value as? UInt64 { return Double(value) }
        if let value = value as? NSNumber { return value.doubleValue }
        return nil
    }

    private func positiveWatts(_ value: Double?) -> Double? {
        guard let value, value.isFinite, value > 0 else { return nil }
        return value
    }

    private func wattsFromMilli(_ value: Any?) -> Double? {
        guard let raw = doubleValue(value), raw.isFinite, raw > 0 else { return nil }
        return raw / 1000.0
    }

    private func voltsFromMilli(_ value: Any?) -> Double? {
        guard let raw = doubleValue(value), raw.isFinite, raw > 0 else { return nil }
        return raw / 1000.0
    }

    private func ampsFromMilli(_ value: Any?) -> Double? {
        guard let raw = doubleValue(value), raw.isFinite, raw > 0 else { return nil }
        return raw / 1000.0
    }

    private func voltsFromMilli(_ value: Double?) -> Double? {
        guard let value, value.isFinite, value > 0 else { return nil }
        return value / 1000.0
    }

    private func ampsFromMilli(_ value: Double?) -> Double? {
        guard let value, value.isFinite, value > 0 else { return nil }
        return value / 1000.0
    }

    private func productWatts(voltageMV: Double?, currentMA: Double?) -> Double? {
        guard let voltageMV, let currentMA, voltageMV > 0, currentMA > 0 else { return nil }
        return voltageMV * currentMA / 1_000_000.0
    }

    private func minuteValue(_ value: Any?) -> Int? {
        guard let raw = doubleValue(value), raw.isFinite else { return nil }
        let minutes = Int(raw.rounded())
        guard minutes > 0 && minutes < 65535 else { return nil }
        return minutes
    }

    private func signedValue(_ value: Any?) -> Int64? {
        if let value = value as? Int64 { return value }
        if let value = value as? Int { return Int64(value) }
        if let value = value as? UInt64 { return Int64(bitPattern: value) }
        if let value = value as? NSNumber {
            let raw = value.uint64Value
            return raw > UInt64(Int64.max) ? Int64(bitPattern: raw) : value.int64Value
        }
        return nil
    }

    // 调用 smc_dump 解析输出
    private func readSMC(into s: inout Snapshot) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: smcPath)
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = Pipe()
        do { try proc.run() } catch { return }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        guard let out = String(data: data, encoding: .utf8) else { return }

        var fanRPM: [Int: Double] = [:], fanMin: [Int: Double] = [:], fanMax: [Int: Double] = [:]
        var nfan = 0
        for line in out.split(separator: "\n") {
            let str = String(line)
            if str.hasPrefix("FANS=") { nfan = Int(str.dropFirst(5)) ?? 0 }
            else if str.hasPrefix("FAN"), let eq = str.firstIndex(of: "=") {
                let key = String(str[str.startIndex..<eq])     // FAN0_RPM
                let val = Double(str[str.index(after: eq)...]) ?? 0
                let comps = key.dropFirst(3)                   // 0_RPM
                if let usc = comps.firstIndex(of: "_") {
                    let idx = Int(comps[comps.startIndex..<usc]) ?? 0
                    let kind = String(comps[comps.index(after: usc)...])
                    if kind == "RPM" { fanRPM[idx] = val }
                    if kind == "MIN" { fanMin[idx] = val }
                    if kind == "MAX" { fanMax[idx] = val }
                }
            } else if str.hasPrefix("T "), let eq = str.firstIndex(of: "=") {
                let key = String(str[str.index(str.startIndex, offsetBy: 2)..<eq])
                s.temps[key] = Double(str[str.index(after: eq)...]) ?? 0
            } else if str.hasPrefix("P "), let eq = str.firstIndex(of: "=") {
                let key = String(str[str.index(str.startIndex, offsetBy: 2)..<eq])
                s.powers[key] = Double(str[str.index(after: eq)...]) ?? 0
            }
        }
        for i in 0..<max(nfan, fanRPM.count) {
            s.fans.append(Fan(rpm: fanRPM[i] ?? 0, min: fanMin[i] ?? 0, max: fanMax[i] ?? 0))
        }
    }

    private func updateHeatPowerAverage(with watts: Double?, at now: Date) -> Double? {
        heatPowerLock.lock()
        defer { heatPowerLock.unlock() }
        if let watts {
            heatPowerSamples.append((time: now, watts: watts))
        }
        heatPowerSamples.removeAll { now.timeIntervalSince($0.time) > 60 }
        guard !heatPowerSamples.isEmpty else { return nil }
        let total = heatPowerSamples.map(\.watts).reduce(0, +)
        return total / Double(heatPowerSamples.count)
    }

    // 内存读数抖动大（缓存不停涨落），用最近 3 分钟滚动平均把“大小类”字段抹平；
    // 档位/压力/总量取最新值（要对内存压力快速反应，不能被平均拖慢）。
    private func smoothedMem(_ latest: MemStat, at now: Date) -> MemStat {
        memLock.lock()
        defer { memLock.unlock() }
        memSamples.append((time: now, mem: latest))
        memSamples.removeAll { now.timeIntervalSince($0.time) > 180 }
        let n = Double(memSamples.count)
        guard n > 0 else { return latest }
        func avg(_ f: (MemStat) -> Double) -> Double { memSamples.map { f($0.mem) }.reduce(0, +) / n }
        var m = latest   // 保留最新的 total / level / pressure
        m.app = avg { $0.app }
        m.wired = avg { $0.wired }
        m.compressed = avg { $0.compressed }
        m.cached = avg { $0.cached }
        m.free = avg { $0.free }
        m.used = avg { $0.used }
        m.swapUsed = avg { $0.swapUsed }
        return m
    }

    // CPU 占用：host_processor_info 总量增量
    private func cpuUsage() -> Double {
        var count: mach_msg_type_number_t = 0
        var info: processor_info_array_t?
        var ncpu: natural_t = 0
        let kr = host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &ncpu, &info, &count)
        guard kr == KERN_SUCCESS, let info = info else { return prevCPU == nil ? 0 : snap.cpuUsage }
        var used = 0.0, total = 0.0
        for i in 0..<Int(ncpu) {
            let base = i * Int(CPU_STATE_MAX)
            let u = Double(info[base + Int(CPU_STATE_USER)])
            let sy = Double(info[base + Int(CPU_STATE_SYSTEM)])
            let n = Double(info[base + Int(CPU_STATE_NICE)])
            let idle = Double(info[base + Int(CPU_STATE_IDLE)])
            used += u + sy + n
            total += u + sy + n + idle
        }
        let sz = vm_size_t(count) * vm_size_t(MemoryLayout<integer_t>.stride)
        vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), sz)
        defer { prevCPU = (used, total) }
        guard let prev = prevCPU else { return 0 }
        let dUsed = used - prev.used, dTotal = total - prev.total
        return dTotal > 0 ? max(0, min(100, dUsed / dTotal * 100)) : 0
    }

    // GPU 占用：IOAccelerator PerformanceStatistics
    private func gpuUsage() -> Double? {
        guard let matching = IOServiceMatching("IOAccelerator") else { return nil }
        var iter: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iter) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iter) }
        var svc = IOIteratorNext(iter)
        var result: Double?
        while svc != 0 {
            var props: Unmanaged<CFMutableDictionary>?
            if IORegistryEntryCreateCFProperties(svc, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS,
               let dict = props?.takeRetainedValue() as? [String: Any],
               let perf = dict["PerformanceStatistics"] as? [String: Any],
               let util = perf["Device Utilization %"] as? Int {
                result = Double(util)
            }
            IOObjectRelease(svc)
            if result != nil { break }
            svc = IOIteratorNext(iter)
        }
        return result
    }

    private func limitStatus(totalWatts: Double?) -> (pressure: String?, signals: [String], freqDrop: FreqDrop?, processHeat: ProcessHeatSnapshot) {
        limitLock.lock()
        let cached = (
            pressure: cachedThermalPressure,
            signals: cachedLimitSignals,
            freqDrop: cachedFreqDrop,
            processHeat: cachedProcessHeat
        )
        let shouldProbe = Date().timeIntervalSince(lastLimitProbe) >= 15
        if shouldProbe { lastLimitProbe = Date() }
        limitLock.unlock()

        guard shouldProbe else { return cached }
        guard let text = runText(
            "/usr/bin/sudo",
            [
                "-n", "/usr/bin/powermetrics",
                "--samplers", "tasks,thermal,sfi,cpu_power,gpu_power",
                "-n", "1",
                "-i", "1000",
                "--show-plimits",
                "--show-extra-power-info",
                "--show-process-energy",
                "--show-process-gpu",
                "--show-process-samp-norm",
                "--handle-invalid-values",
            ],
            timeout: 6
        ) else {
            var unavailable = cached.processHeat
            if unavailable.rows.isEmpty {
                unavailable.unavailableReason = "powermetrics 暂不可用；终端 sudo -v 后会自动补。"
            }
            return (cached.pressure, cached.signals, cached.freqDrop, unavailable)
        }

        let pressure = firstMatch(in: text, pattern: #"Current pressure level:\s*(.+)"#)
        let freqDrop = Self.freqDrop(in: text)
        let processHeat = Self.processHeatSnapshot(in: text, totalWatts: totalWatts)
        let signals = text
            .split(separator: "\n")
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { line in
                let lower = line.lowercased()
                if line.isEmpty || line.hasPrefix("****") { return false }
                if lower.contains("current pressure level") { return false }
                return lower.contains("throttl")
                    || lower.contains("thermal limit")
                    || lower.contains("power limit")
                    || lower.contains("frequency limit")
                    || lower.contains("performance limit")
                    || lower.contains("limiting")
                    || lower.contains("forced idle")
                    || lower.contains("plimit")
            }

        limitLock.lock()
        cachedThermalPressure = pressure
        cachedLimitSignals = signals
        cachedFreqDrop = freqDrop
        cachedProcessHeat = processHeat
        limitLock.unlock()
        return (pressure, signals, freqDrop, processHeat)
    }

    // 取“降得最狠”的簇：只在簇活跃≥50%（真在干活）且当前频率<满频时才算降频
    private static func freqDrop(in text: String) -> FreqDrop? {
        let lines = text.split(separator: "\n").map(String.init)
        guard lines.count > 1 else { return nil }

        var best: FreqDrop?
        for i in 0..<(lines.count - 1) {
            let line = lines[i]
            let next = lines[i + 1]
            let current: Double?
            if line.range(of: #"^(P\d-Cluster|S-Cluster) HW active frequency:"#, options: .regularExpression) != nil {
                current = Self.firstNumber(in: line, pattern: #"HW active frequency:\s*([0-9.]+)\s*MHz"#)
            } else if line.hasPrefix("GPU HW active frequency:") {
                current = Self.firstNumber(in: line, pattern: #"GPU HW active frequency:\s*([0-9.]+)\s*MHz"#)
            } else {
                current = nil
            }

            guard
                let current,
                let active = Self.firstNumber(in: next, pattern: #"active residency:\s*([0-9.]+)%"#),
                active >= 50,
                let maxClock = Self.maxClockMHz(in: next),
                maxClock > current
            else { continue }

            let pct = (maxClock - current) / maxClock * 100
            if best == nil || pct > best!.percent {
                best = FreqDrop(percent: pct, currentMHz: current, maxMHz: maxClock)
            }
        }
        return best
    }

    private static func firstNumber(in text: String, pattern: String) -> Double? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, range: range),
              match.numberOfRanges > 1,
              let outputRange = Range(match.range(at: 1), in: text) else { return nil }
        var raw = String(text[outputRange])
        if raw.hasPrefix(".") { raw = "0" + raw }
        return Double(raw)
    }

    private static func maxClockMHz(in text: String) -> Double? {
        guard let regex = try? NSRegularExpression(pattern: #"([0-9.]+)\s*MHz:"#) else { return nil }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        let matches = regex.matches(in: text, range: range)
        let values = matches.compactMap { match -> Double? in
            guard match.numberOfRanges > 1,
                  let outputRange = Range(match.range(at: 1), in: text) else { return nil }
            var raw = String(text[outputRange])
            if raw.hasPrefix(".") { raw = "0" + raw }
            return Double(raw)
        }
        return values.max()
    }

    private static func processHeatSnapshot(in text: String, totalWatts: Double?) -> ProcessHeatSnapshot {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var inTasks = false
        var sawHeader = false
        var rows: [ProcessHeatRow] = []
        var allTasksEnergy: Double?

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed == "*** Running tasks ***" {
                inTasks = true
                continue
            }
            guard inTasks else { continue }
            if trimmed.hasPrefix("Name") && trimmed.contains("Energy Impact") {
                sawHeader = true
                continue
            }
            guard sawHeader else { continue }
            if trimmed.hasPrefix("****") { break }
            guard let parsed = parseProcessHeatLine(line) else { continue }

            if parsed.name == "ALL_TASKS" {
                allTasksEnergy = parsed.energyImpact
                continue
            }
            if parsed.pid < 0 { continue }
            if parsed.energyImpact <= 0.01 { continue }
            if parsed.name == "powermetrics" || parsed.name == "sudo" { continue }
            rows.append(parsed)
        }

        let includedEnergy = rows.map(\.energyImpact).reduce(0, +)
        let denominator = max(allTasksEnergy ?? includedEnergy, includedEnergy)
        guard denominator > 0 else {
            return ProcessHeatSnapshot(totalWatts: totalWatts, sampledAt: Date(), unavailableReason: "没有读到进程能耗表。")
        }

        rows = rows.map { row in
            var updated = row
            updated.sharePercent = row.energyImpact / denominator * 100
            updated.estimatedWatts = totalWatts.map { $0 * row.energyImpact / denominator }
            return updated
        }
        rows.sort {
            ($0.estimatedWatts ?? $0.energyImpact) > ($1.estimatedWatts ?? $1.energyImpact)
        }

        let shown = Array(rows.prefix(18))
        let shownEnergy = shown.map(\.energyImpact).reduce(0, +)
        let residualEnergy = max(0, denominator - shownEnergy)
        var finalRows = shown
        if residualEnergy / denominator >= 0.01 {
            finalRows.append(ProcessHeatRow(
                name: "其他/刚退出进程",
                pid: -3,
                estimatedWatts: totalWatts.map { $0 * residualEnergy / denominator },
                sharePercent: residualEnergy / denominator * 100,
                cpuMSPerSecond: 0,
                gpuMSPerSecond: 0,
                energyImpact: residualEnergy
            ))
        }

        return ProcessHeatSnapshot(
            rows: finalRows,
            totalWatts: totalWatts,
            totalEnergyImpact: denominator,
            sampledAt: Date(),
            unavailableReason: finalRows.isEmpty ? "没有进程超过显示阈值。" : nil
        )
    }

    private static func parseProcessHeatLine(_ line: String) -> ProcessHeatRow? {
        guard let regex = try? NSRegularExpression(pattern: #"^(.+?)\s+(-?\d+)\s+(.+)$"#) else { return nil }
        let range = NSRange(line.startIndex..<line.endIndex, in: line)
        guard
            let match = regex.firstMatch(in: line, range: range),
            match.numberOfRanges == 4,
            let nameRange = Range(match.range(at: 1), in: line),
            let pidRange = Range(match.range(at: 2), in: line),
            let restRange = Range(match.range(at: 3), in: line),
            let pid = Int(line[pidRange])
        else { return nil }

        let name = String(line[nameRange]).trimmingCharacters(in: .whitespacesAndNewlines)
        let tokens = line[restRange].split { $0 == " " || $0 == "\t" }
        guard tokens.count >= 9 else { return nil }
        guard
            let cpuMS = doubleValue(tokens[0]),
            let gpuMS = doubleValue(tokens[7]),
            let energyImpact = tokens.last.flatMap(doubleValue)
        else { return nil }

        return ProcessHeatRow(
            name: name,
            pid: pid,
            estimatedWatts: nil,
            sharePercent: 0,
            cpuMSPerSecond: cpuMS,
            gpuMSPerSecond: gpuMS,
            energyImpact: energyImpact
        )
    }

    private static func doubleValue(_ token: Substring) -> Double? {
        var raw = String(token)
        if raw.hasPrefix(".") { raw = "0" + raw }
        return Double(raw)
    }

    private func runText(_ executable: String, _ arguments: [String], timeout: TimeInterval) -> String? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments
        let url = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("thermalwatch-\(UUID().uuidString).log")
        FileManager.default.createFile(atPath: url.path, contents: nil)
        guard let handle = try? FileHandle(forWritingTo: url) else { return nil }
        proc.standardOutput = handle
        proc.standardError = handle
        defer { try? FileManager.default.removeItem(at: url) }
        do { try proc.run() } catch { return nil }

        let deadline = Date().addingTimeInterval(timeout)
        while proc.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.04)
        }
        if proc.isRunning {
            proc.terminate()
            proc.waitUntilExit()
            try? handle.close()
            return nil
        }
        try? handle.close()
        guard proc.terminationStatus == 0 else { return nil }
        guard let data = try? Data(contentsOf: url) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

// MARK: - 视图

struct Palette {
    static func heat(_ c: Double) -> Color {
        switch c {
        case ..<50: return .green
        case ..<70: return Color(red: 0.6, green: 0.8, blue: 0.2)
        case ..<80: return .yellow
        case ..<90: return .orange
        default: return .red
        }
    }
}

struct MemoryPalette {
    static let used = Color(red: 0.47, green: 0.52, blue: 0.68)
}

struct MiniSparkline: View {
    var values: [Double]
    var tint: Color
    var fixedMin: Double? = nil
    var fixedMax: Double? = nil
    var smoothWindow: Int = 1

    var body: some View {
        GeometryReader { geo in
            Canvas { ctx, size in
                let rect = CGRect(origin: .zero, size: size)
                let bg = Path(roundedRect: rect, cornerRadius: 4)
                ctx.fill(bg, with: .color(Color.gray.opacity(0.13)))

                let clean = values.filter { $0.isFinite }
                guard clean.count >= 2 else { return }
                let prepared = downsample(smoothed(clean, window: smoothWindow), maxCount: max(18, Int(size.width / 2)))
                guard prepared.count >= 2 else { return }

                let rawMin = fixedMin ?? (prepared.min() ?? 0)
                let rawMax = fixedMax ?? (prepared.max() ?? 1)
                let span = max(1, rawMax - rawMin)
                let paddedMin = fixedMin ?? (rawMin - span * 0.12)
                let paddedMax = fixedMax ?? (rawMax + span * 0.12)
                let denom = max(1, paddedMax - paddedMin)

                var path = Path()
                for (index, value) in prepared.enumerated() {
                    let x = rect.minX + rect.width * CGFloat(Double(index) / Double(prepared.count - 1))
                    let yFrac = max(0, min(1, (value - paddedMin) / denom))
                    let y = rect.maxY - rect.height * CGFloat(yFrac)
                    let point = CGPoint(x: x, y: y)
                    index == 0 ? path.move(to: point) : path.addLine(to: point)
                }
                ctx.stroke(path, with: .color(tint), lineWidth: 1.7)

                if let last = prepared.last {
                    let yFrac = max(0, min(1, (last - paddedMin) / denom))
                    let dot = CGRect(
                        x: rect.maxX - 3,
                        y: rect.maxY - rect.height * CGFloat(yFrac) - 3,
                        width: 6,
                        height: 6
                    )
                    ctx.fill(Path(ellipseIn: dot), with: .color(tint))
                }
            }
        }
        .frame(height: 18)
    }

    func smoothed(_ input: [Double], window: Int) -> [Double] {
        let w = max(1, window)
        guard w > 1, input.count > 2 else { return input }
        let radius = w / 2
        return input.indices.map { index in
            let start = max(input.startIndex, index - radius)
            let end = min(input.endIndex - 1, index + radius)
            let slice = input[start...end]
            return slice.reduce(0, +) / Double(slice.count)
        }
    }

    func downsample(_ input: [Double], maxCount: Int) -> [Double] {
        let limit = max(2, maxCount)
        guard input.count > limit else { return input }
        let bucket = Double(input.count) / Double(limit)
        var output: [Double] = []
        output.reserveCapacity(limit)
        for i in 0..<limit {
            let start = Int(Double(i) * bucket)
            let end = min(input.count, max(start + 1, Int(Double(i + 1) * bucket)))
            let slice = input[start..<end]
            output.append(slice.reduce(0, +) / Double(slice.count))
        }
        if let last = input.last, !output.isEmpty {
            output[output.count - 1] = last
        }
        return output
    }
}

struct StatCard: View {
    var icon: String, title: String, value: String, sub: String, tint: Color
    var badge: String? = nil
    var sparkValues: [Double] = []
    var sparkMin: Double? = nil
    var sparkMax: Double? = nil
    var sparkSmoothWindow: Int = 1
    var onClick: (() -> Void)? = nil
    @State private var hovering = false

    var body: some View {
        Group {
            if let onClick {
                Button(action: onClick) { cardContent }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(title)历史")
                    .help("打开\(title)历史")
            } else {
                cardContent
            }
        }
    }

    var cardContent: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                Image(systemName: icon).font(.system(size: 11, weight: .semibold)).foregroundColor(tint)
                Text(title).font(.system(size: 11, weight: .medium)).foregroundColor(.secondary)
                Spacer(minLength: 4)
                if let badge {
                    Text(badge)
                        .font(.system(size: 9, weight: .bold, design: .rounded))
                        .foregroundColor(tint)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(Capsule().fill(tint.opacity(0.14)))
                        .layoutPriority(1)
                }
            }
            Text(value).font(.system(size: 21, weight: .bold, design: .rounded)).foregroundColor(.primary)
            Text(sub).font(.system(size: 10)).foregroundColor(.secondary)
            MiniSparkline(values: sparkValues, tint: tint, fixedMin: sparkMin, fixedMax: sparkMax, smoothWindow: sparkSmoothWindow)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(NSColor.controlBackgroundColor)))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(hovering && onClick != nil ? tint.opacity(0.55) : Color.clear, lineWidth: 1)
        )
        .contentShape(RoundedRectangle(cornerRadius: 10))
        .onHover { hovering = $0 }
    }
}

// CPU / GPU 卡片：占用% 和温度都用大字，占用一眼可见，底部再配一根占用条
struct UsageStatCard: View {
    var icon: String, title: String, temp: String, usage: Double, tint: Color, usageTint: Color
    var sparkValues: [Double] = []
    var onClick: (() -> Void)? = nil
    @State private var hovering = false

    var body: some View {
        Group {
            if let onClick {
                Button(action: onClick) { cardContent }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(title) 占用历史")
                    .help("打开\(title)占用历史")
            } else {
                cardContent
            }
        }
    }

    var cardContent: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                Image(systemName: icon).font(.system(size: 11, weight: .semibold)).foregroundColor(tint)
                Text(title).font(.system(size: 11, weight: .medium)).foregroundColor(.secondary)
            }
            HStack(alignment: .lastTextBaseline) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(String(format: "%.0f%%", usage))
                        .font(.system(size: 21, weight: .bold, design: .rounded)).foregroundColor(usageTint)
                    Text("占用").font(.system(size: 9)).foregroundColor(.secondary)
                }
                Spacer(minLength: 4)
                VStack(alignment: .trailing, spacing: 1) {
                    Text(temp)
                        .font(.system(size: 21, weight: .bold, design: .rounded)).foregroundColor(.primary)
                    Text("温度").font(.system(size: 9)).foregroundColor(.secondary)
                }
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.gray.opacity(0.18))
                    Capsule().fill(usageTint)
                        .frame(width: geo.size.width * CGFloat(max(0, min(1, usage / 100))))
                }
            }.frame(height: 4)
            MiniSparkline(values: sparkValues, tint: usageTint, fixedMin: 0, fixedMax: 100, smoothWindow: 9)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(NSColor.controlBackgroundColor)))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(hovering && onClick != nil ? usageTint.opacity(0.55) : Color.clear, lineWidth: 1)
        )
        .contentShape(RoundedRectangle(cornerRadius: 10))
        .onHover { hovering = $0 }
    }
}

struct NetworkCard: View {
    @ObservedObject var mon: Monitor
    var net: NetworkStat
    @State private var hovering = false

    var recentDown: [Double] { recentValues { $0.downBps } }
    var recentUp: [Double] { recentValues { $0.upBps } }

    var body: some View {
        Button(action: { (NSApp.delegate as? AppDelegate)?.showNetworkWindow() }) {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 6) {
                    Image(systemName: "network").font(.system(size: 11, weight: .semibold)).foregroundColor(.cyan)
                    Text("网络").font(.system(size: 12, weight: .semibold))
                    if !net.interfaces.isEmpty {
                        Text(net.interfaces.joined(separator: "+"))
                            .font(.system(size: 9, weight: .medium))
                            .foregroundColor(.secondary)
                    }
                    Spacer()
                    Text(net.qualityText)
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(net.qualityColor)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(net.qualityColor.opacity(0.16)))
                }

                HStack(spacing: 10) {
                    metric("下行", formatRate(net.downBps), .cyan, "arrow.down")
                    metric("上行", formatRate(net.upBps), .pink, "arrow.up")
                    metric("峰值", peakSummaryText, .secondary, "speedometer")
                }

                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4), spacing: 6) {
                    networkDetail("实测下行", formatBandwidthCompact(net.estimatedDownBps), .cyan, "arrow.down.circle")
                    networkDetail("实测上行", formatBandwidthCompact(net.estimatedUpBps), .pink, "arrow.up.circle")
                    networkDetail("延迟", latencyText, latencyColor, "timer")
                    networkDetail("Ping通率", pingSuccessText, pingColor, "checkmark.circle")
                }

                HStack(spacing: 6) {
                    Image(systemName: "wifi")
                        .font(.system(size: 9, weight: .semibold))
                    Text("物理 \(net.wifi.compactText)")
                        .lineLimit(1)
                        .minimumScaleFactor(0.72)
                    Spacer(minLength: 0)
                    Text(net.wifi.channelText)
                        .lineLimit(1)
                        .minimumScaleFactor(0.72)
                }
                .font(.system(size: 9, weight: .semibold))
                .foregroundColor(net.wifi.qualityColor)
                .padding(.horizontal, 7)
                .padding(.vertical, 4)
                .background(RoundedRectangle(cornerRadius: 7).fill(net.wifi.qualityColor.opacity(0.12)))

                HStack(spacing: 8) {
                    MiniSparkline(values: recentDown, tint: .cyan)
                    MiniSparkline(values: recentUp, tint: .pink)
                }

                HStack(spacing: 10) {
                    Text("累计 ↓ \(formatBytes(net.totalDownBytes))")
                    Text("↑ \(formatBytes(net.totalUpBytes))")
                    Spacer(minLength: 0)
                    Text("延迟 \(latencyText)")
                    Text("Ping \(pingSuccessText)")
                }
                .font(.system(size: 9, weight: .medium))
                .foregroundColor(.secondary)
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color(NSColor.controlBackgroundColor)))
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(hovering ? Color.cyan.opacity(0.55) : Color.clear, lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .help("打开网络历史和应用流量")
        .onHover { hovering = $0 }
    }

    var peakSummaryText: String {
        "↓\(formatBandwidthCompact(net.estimatedDownBps)) ↑\(formatBandwidthCompact(net.estimatedUpBps))"
    }

    var latencyText: String {
        guard let latency = net.latencyMs else { return "检测中" }
        return String(format: "%.0fms", latency)
    }

    var latencyColor: Color {
        guard let latency = net.latencyMs else { return .yellow }
        if latency < 90 { return .green }
        if latency < 160 { return .yellow }
        return .red
    }

    var pingSuccessText: String {
        guard let loss = net.packetLossPct else { return "检测中" }
        return String(format: "%.0f%%", max(0, min(100, 100 - loss)))
    }

    var pingColor: Color {
        guard let loss = net.packetLossPct else { return .yellow }
        if loss < 1 { return .green }
        if loss < 5 { return .yellow }
        return .red
    }

    func metric(_ title: String, _ value: String, _ color: Color, _ icon: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 3) {
                Image(systemName: icon).font(.system(size: 8, weight: .semibold))
                Text(title).font(.system(size: 8, weight: .semibold))
            }
            .foregroundColor(.secondary)
            Text(value)
                .font(.system(size: 12, weight: .bold, design: .rounded))
                .foregroundColor(title == "峰值" ? .primary : color)
                .lineLimit(1)
                .minimumScaleFactor(0.65)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    func networkDetail(_ title: String, _ value: String, _ color: Color, _ icon: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 3) {
                Image(systemName: icon)
                    .font(.system(size: 8, weight: .semibold))
                Text(title)
                    .font(.system(size: 8, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)
            }
            .foregroundColor(.secondary)
            Text(value)
                .font(.system(size: 10, weight: .bold, design: .rounded))
                .foregroundColor(color)
                .lineLimit(1)
                .minimumScaleFactor(0.62)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 6)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 7).fill(Color.black.opacity(0.13)))
    }

    func recentValues(_ pick: (NetworkSample) -> Double) -> [Double] {
        let end = mon.networkHistory.last?.time ?? net.time
        let cutoff = end.addingTimeInterval(-15 * 60)
        let values = mon.networkHistory.filter { $0.time >= cutoff }.map(pick)
        if values.count >= 2 { return values }
        let current = pick(NetworkSample(time: net.time, downBps: net.downBps, upBps: net.upBps, latencyMs: net.latencyMs))
        return [current, current]
    }
}

// 内存卡片：一条物理内存线；分界线左边是已占用，右边是真空闲+缓存。
struct MemoryCard: View {
    var m: MemStat
    var onClick: (() -> Void)? = nil
    @State private var hovering = false
    var usedColor: Color { MemoryPalette.used }
    var compressedColor: Color { Color(red: 0.96, green: 0.72, blue: 0.12) }
    var headroomColor: Color { .green }
    var freeColor: Color { .green }
    var cacheColor: Color { Color(red: 0.10, green: 0.72, blue: 0.85) }
    var shownSwapUsed: Double { m.swapUsed }
    var swapColor: Color { shownSwapUsed > 0.05 ? .red : Color.gray.opacity(0.35) }

    var body: some View {
        Group {
            if let onClick {
                Button(action: onClick) {
                    cardContent
                }
                .buttonStyle(.plain)
                .help("查看应用内存")
            } else {
                cardContent
            }
        }
    }

    var cardContent: some View {
        VStack(spacing: 6) {
            HStack {
                Image(systemName: "memorychip").foregroundColor(usedColor)
                Text("内存").font(.system(size: 12, weight: .semibold))
                Spacer()
                Text(String(format: "%.1f / %.0f GB", m.used, m.total))
                    .font(.system(size: 14, weight: .bold, design: .rounded))
                let lv = m.stage - 1   // 0/1/2 → 绿/黄/红
                Text(["充裕", "偏紧", "紧张"][lv]).font(.system(size: 10, weight: .bold)).foregroundColor(memLevelColor(lv))
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Capsule().fill(memLevelColor(lv).opacity(0.18)))
            }
            GeometryReader { geo in
                let t = max(1, m.total)
                let boundary = max(0, min(1, m.used / t))
                let boundaryX = geo.size.width * CGFloat(boundary)
                let barHeight: CGFloat = 10
                let dividerWidth: CGFloat = 9
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.gray.opacity(0.16))
                        .frame(height: barHeight)
                    HStack(spacing: 1) {
                        seg(geo, (m.app + m.wired) / t, usedColor)
                        seg(geo, m.compressed / t, compressedColor)
                        seg(geo, m.free / t, freeColor)
                        seg(geo, m.cached / t, cacheColor)
                        Spacer(minLength: 0)
                    }
                    .frame(height: barHeight)
                    .clipShape(Capsule())
                    ZStack {
                        RoundedRectangle(cornerRadius: 2)
                            .fill(Color.black.opacity(0.82))
                            .frame(width: dividerWidth, height: 30)
                        RoundedRectangle(cornerRadius: 1)
                            .fill(Color.white.opacity(0.96))
                            .frame(width: 3, height: 26)
                    }
                    .shadow(color: .black.opacity(0.70), radius: 2, x: 0, y: 0)
                    .offset(x: max(0, min(geo.size.width - dividerWidth, boundaryX - dividerWidth / 2)))
                    .zIndex(1)
                }
            }
            .frame(height: 24)
            if shownSwapUsed > 0.05 {
                VStack(spacing: 3) {
                    HStack(spacing: 6) {
                        Circle().fill(swapColor).frame(width: 6, height: 6)
                        Text("搬到硬盘")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundColor(.secondary)
                        Spacer(minLength: 0)
                        Text(String(format: "%.1fGB / %.0fGB", shownSwapUsed, m.total))
                            .font(.system(size: 9, weight: .semibold, design: .rounded))
                            .foregroundColor(swapColor)
                    }
                    GeometryReader { geo in
                        let t = max(1, m.total)
                        let width = geo.size.width * CGFloat(max(0, min(1, shownSwapUsed / t)))
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.gray.opacity(0.16))
                            Capsule().fill(swapColor).frame(width: width)
                        }
                    }
                    .frame(height: 7)
                }
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    dot(usedColor, "应用+联动 \(gb(m.app + m.wired))GB")
                    dot(compressedColor, "压缩 \(gb(m.compressed))GB")
                    dot(headroomColor, "空闲+缓存 \(gb(m.headroomGB))GB")
                    Spacer(minLength: 0)
                }
                HStack(spacing: 8) {
                    dot(freeColor, "真空闲 \(gb(m.free))GB")
                    dot(cacheColor, "缓存 \(gb(m.cached))GB")
                    dot(swapColor, "搬到硬盘 \(gb(shownSwapUsed))GB")
                    Spacer(minLength: 0)
                }
            }
            .font(.system(size: 9))
            .foregroundColor(.secondary)
            // 当前阶段解读（与菜单栏「余/压/换」一致）
            HStack(spacing: 5) {
                Circle().fill(memLevelColor(m.stage - 1)).frame(width: 7, height: 7)
                Text(stageExplain(m)).font(.system(size: 9)).foregroundColor(.secondary)
                Spacer(minLength: 0)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(NSColor.controlBackgroundColor)))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(hovering && onClick != nil ? usedColor.opacity(0.65) : Color.clear, lineWidth: 1.2)
        )
        .contentShape(RoundedRectangle(cornerRadius: 10))
        .onHover { hovering = $0 }
    }
    func seg(_ g: GeometryProxy, _ frac: Double, _ c: Color, minimum: CGFloat = 0) -> some View {
        let width = g.size.width * CGFloat(max(0, min(1, frac)))
        return Rectangle().fill(c).frame(width: max(minimum, width))
    }
    func dot(_ c: Color, _ t: String) -> some View {
        HStack(spacing: 3) { Circle().fill(c).frame(width: 6, height: 6); Text(t) }
    }
    func gb(_ v: Double) -> String { String(format: "%.1f", v) }
    func stageExplain(_ m: MemStat) -> String {
        switch m.stage {
        case 3:
            return String(format: "③ 动用硬盘：已用 %.1fGB swap（把内存挪到硬盘），重负载会卡", m.swapUsed)
        case 2:
            return String(format: "② 偏紧：已压缩 %.1fGB（占 %.0f%%）在硬撑，还没动硬盘", m.compressed, m.compressedPct)
        default:
            return String(format: "① 充裕：空闲+缓存还剩 %.1fGB（%.0f%%），完全够用", m.headroomGB, m.headroomPct)
        }
    }
}

struct DiskCard: View {
    var disk: DiskStat
    var usedColor: Color { Color(red: 0.48, green: 0.54, blue: 0.66) }
    var reclaimableColor: Color { Color(red: 0.12, green: 0.68, blue: 0.90) }
    var freeColor: Color { .green }
    var stateColor: Color { memLevelColor(disk.state.level) }

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "internaldrive.fill").foregroundColor(freeColor)
                Text("SSD").font(.system(size: 12, weight: .semibold))
                Text(disk.volumeName)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text("可用 \(formatBytes(disk.availableBytes))")
                    .font(.system(size: 14, weight: .bold, design: .rounded))
                    .lineLimit(1)
                    .minimumScaleFactor(0.66)
                Text(disk.state.text)
                    .font(.system(size: 10, weight: .bold))
                    .foregroundColor(stateColor)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(stateColor.opacity(0.18)))
            }

            GeometryReader { geo in
                let t = max(1, disk.totalBytes)
                let boundary = max(0, min(1, disk.usedBytes / t))
                let boundaryX = geo.size.width * CGFloat(boundary)
                let barHeight: CGFloat = 10
                let dividerWidth: CGFloat = 9
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.gray.opacity(0.16))
                        .frame(height: barHeight)
                    HStack(spacing: 1) {
                        seg(geo, disk.usedBytes / t, usedColor)
                        seg(geo, disk.reclaimableBytes / t, reclaimableColor)
                        seg(geo, disk.freeBytes / t, freeColor)
                        Spacer(minLength: 0)
                    }
                    .frame(height: barHeight)
                    .clipShape(Capsule())
                    ZStack {
                        RoundedRectangle(cornerRadius: 2)
                            .fill(Color.black.opacity(0.82))
                            .frame(width: dividerWidth, height: 30)
                        RoundedRectangle(cornerRadius: 1)
                            .fill(Color.white.opacity(0.96))
                            .frame(width: 3, height: 26)
                    }
                    .shadow(color: .black.opacity(0.70), radius: 2, x: 0, y: 0)
                    .offset(x: max(0, min(geo.size.width - dividerWidth, boundaryX - dividerWidth / 2)))
                    .zIndex(1)
                }
            }
            .frame(height: 24)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    dot(usedColor, "已用 \(formatBytes(disk.usedBytes))")
                    dot(reclaimableColor, "可清理 \(formatBytes(disk.reclaimableBytes))")
                    Spacer(minLength: 0)
                }
                HStack(spacing: 8) {
                    dot(freeColor, "真空闲 \(formatBytes(disk.freeBytes))")
                    dot(.secondary, "总容量 \(formatBytes(disk.totalBytes))")
                    Spacer(minLength: 0)
                }
            }
            .font(.system(size: 9))
            .foregroundColor(.secondary)

            HStack(spacing: 5) {
                Circle().fill(stateColor).frame(width: 7, height: 7)
                Text(summaryText)
                    .font(.system(size: 9))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                Spacer(minLength: 0)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(NSColor.controlBackgroundColor)))
    }

    var summaryText: String {
        if disk.totalBytes <= 0 { return "等待 SSD 空间读数。" }
        return String(format: "可用 %.0f%%：真空闲 + 可清理空间，系统需要时可释放", disk.availablePct)
    }

    func seg(_ g: GeometryProxy, _ frac: Double, _ color: Color) -> some View {
        Rectangle()
            .fill(color)
            .frame(width: g.size.width * CGFloat(max(0, min(1, frac))))
    }

    func dot(_ color: Color, _ text: String) -> some View {
        HStack(spacing: 3) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(text)
                .lineLimit(1)
                .minimumScaleFactor(0.72)
        }
    }
}

struct DiskTopUsageCard: View {
    var rows: [DiskUsageRow]
    var totalUsedBytes: Double
    var scannedAt: Date?
    var onClick: (() -> Void)? = nil
    @State private var hovering = false
    private let colors: [Color] = [
        Color(red: 0.48, green: 0.54, blue: 0.66),
        Color(red: 0.12, green: 0.68, blue: 0.90),
        Color(red: 0.20, green: 0.82, blue: 0.36),
        Color(red: 0.96, green: 0.72, blue: 0.12),
        .orange,
        .pink
    ]

    var body: some View {
        Group {
            if let onClick {
                Button(action: onClick) { cardContent }
                    .buttonStyle(.plain)
                    .accessibilityLabel("SSD 占用详情")
                    .help("打开 SSD 占用详情")
            } else {
                cardContent
            }
        }
        .onHover { hovering = $0 }
    }

    var cardContent: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "chart.bar.xaxis")
                    .foregroundColor(.green)
                Text("SSD 占用前几")
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                if onClick != nil {
                    Image(systemName: "arrow.up.forward.square")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundColor(.secondary)
                }
                Text(scanText)
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundColor(.secondary)
            }

            if rows.isEmpty {
                Text("正在统计常见大目录。")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 42, alignment: .center)
            } else {
                VStack(spacing: 5) {
                    ForEach(Array(rows.prefix(5).enumerated()), id: \.element.id) { index, row in
                        usageRow(row, color: colors[index % colors.count])
                    }
                }
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(NSColor.controlBackgroundColor)))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(hovering && onClick != nil ? Color.green.opacity(0.55) : Color.clear, lineWidth: 1)
        )
        .contentShape(RoundedRectangle(cornerRadius: 10))
    }

    var maxBytes: Double {
        max(1, rows.map(\.bytes).max() ?? 1)
    }

    var scanText: String {
        guard let scannedAt else { return "统计中" }
        let seconds = max(0, Date().timeIntervalSince(scannedAt))
        if seconds < 90 { return "刚刚" }
        return "\(Int(seconds / 60))分钟前"
    }

    func usageRow(_ row: DiskUsageRow, color: Color) -> some View {
        VStack(spacing: 4) {
            HStack(spacing: 6) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(row.name)
                        .font(.system(size: 9, weight: .bold))
                        .lineLimit(1)
                    Text(shortPath(row.path))
                        .font(.system(size: 7, weight: .medium))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 1) {
                    Text(formatBytes(row.bytes))
                        .font(.system(size: 9, weight: .bold, design: .rounded))
                        .foregroundColor(color)
                    Text(percentText(row.bytes))
                        .font(.system(size: 7, weight: .medium))
                        .foregroundColor(.secondary)
                }
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.gray.opacity(0.16))
                    Capsule()
                        .fill(color)
                        .frame(width: geo.size.width * CGFloat(max(0.02, min(1, row.bytes / maxBytes))))
                }
            }
            .frame(height: 4)
        }
    }

    func percentText(_ bytes: Double) -> String {
        guard totalUsedBytes > 0 else { return "" }
        return String(format: "%.0f%% 已用", bytes / totalUsedBytes * 100)
    }

    func shortPath(_ path: String) -> String {
        let home = NSHomeDirectory()
        if path == home { return "~" }
        if path.hasPrefix(home + "/") {
            return "~/" + path.dropFirst(home.count + 1)
        }
        return path
    }
}

struct DiskUsageDetailView: View {
    @ObservedObject var mon: Monitor
    private let colors: [Color] = [
        Color(red: 0.48, green: 0.54, blue: 0.66),
        Color(red: 0.12, green: 0.68, blue: 0.90),
        Color(red: 0.20, green: 0.82, blue: 0.36),
        Color(red: 0.96, green: 0.72, blue: 0.12),
        .orange,
        .pink
    ]

    var disk: DiskStat { mon.snap.disk }
    var rows: [DiskUsageRow] { disk.usageRows }
    var maxBytes: Double { max(1, rows.map(\.bytes).max() ?? 1) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Label("SSD 占用详情", systemImage: "internaldrive.fill")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundColor(.green)
                Text(disk.volumeName)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.secondary)
                Spacer()
                Text(scanText)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.secondary)
            }

            HStack(spacing: 8) {
                summaryBox("已用", formatBytes(disk.usedBytes), Color(red: 0.48, green: 0.54, blue: 0.66))
                summaryBox("可用", formatBytes(disk.availableBytes), .green)
                summaryBox("可清理", formatBytes(disk.reclaimableBytes), Color(red: 0.12, green: 0.68, blue: 0.90))
                summaryBox("真空闲", formatBytes(disk.freeBytes), .green)
            }

            HStack {
                Text("排行")
                    .font(.system(size: 12, weight: .bold))
                Spacer()
                Text("\(rows.count) 项 · ≥ 1 GB")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(.secondary)
            }

            ScrollView {
                LazyVStack(spacing: 0) {
                    if rows.isEmpty {
                        Text("正在统计。")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(.secondary)
                            .frame(maxWidth: .infinity, minHeight: 140, alignment: .center)
                    } else {
                        ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                            detailRow(row, index: index)
                            if index < rows.count - 1 { Divider().opacity(0.55) }
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
            }
            .background(RoundedRectangle(cornerRadius: 8).fill(Color(NSColor.controlBackgroundColor)))
        }
        .padding(16)
        .frame(width: 900, height: 660)
    }

    func summaryBox(_ title: String, _ value: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.system(size: 10, weight: .semibold))
                .foregroundColor(.secondary)
            Text(value)
                .font(.system(size: 18, weight: .bold, design: .rounded))
                .foregroundColor(color)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(NSColor.controlBackgroundColor)))
    }

    func detailRow(_ row: DiskUsageRow, index: Int) -> some View {
        let color = colors[index % colors.count]
        return VStack(spacing: 6) {
            HStack(spacing: 10) {
                Image(systemName: icon(for: row.path))
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(color)
                    .frame(width: 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.name)
                        .font(.system(size: 12, weight: .bold))
                        .lineLimit(1)
                    Text(shortPath(row.path))
                        .font(.system(size: 10, weight: .medium))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 10)
                VStack(alignment: .trailing, spacing: 2) {
                    Text(formatBytes(row.bytes))
                        .font(.system(size: 12, weight: .bold, design: .rounded))
                        .foregroundColor(color)
                    Text(percentText(row.bytes))
                        .font(.system(size: 10, weight: .medium))
                        .foregroundColor(.secondary)
                }
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.gray.opacity(0.16))
                    Capsule()
                        .fill(color)
                        .frame(width: geo.size.width * CGFloat(max(0.015, min(1, row.bytes / maxBytes))))
                }
            }
            .frame(height: 6)
        }
        .padding(.vertical, 9)
    }

    var scanText: String {
        guard let scannedAt = disk.usageScannedAt else { return "统计中" }
        let seconds = max(0, Date().timeIntervalSince(scannedAt))
        if seconds < 90 { return "刚刚扫描" }
        return "\(Int(seconds / 60))分钟前扫描"
    }

    func percentText(_ bytes: Double) -> String {
        guard disk.usedBytes > 0 else { return "" }
        return String(format: "%.1f%% 已用", bytes / disk.usedBytes * 100)
    }

    func shortPath(_ path: String) -> String {
        let home = NSHomeDirectory()
        if path == home { return "~" }
        if path.hasPrefix(home + "/") {
            return "~/" + path.dropFirst(home.count + 1)
        }
        return path
    }

    func icon(for path: String) -> String {
        if path.hasSuffix(".app") { return "app.fill" }
        let ext = URL(fileURLWithPath: path).pathExtension.lowercased()
        if ["mov", "mp4", "avi", "mkv", "360"].contains(ext) { return "film.fill" }
        if ["sqlite", "db"].contains(ext) { return "cylinder.split.1x2.fill" }
        if ["zip", "dmg", "pkg", "jar"].contains(ext) { return "archivebox.fill" }
        return "doc.fill"
    }
}

struct UsageHistoryView: View {
    @ObservedObject var mon: Monitor
    var metric: UsageMetric
    @State private var visibleSeconds: Double = 15 * 60

    var samples: [UsageSample] {
        let end = mon.usageHistory.last?.time ?? mon.snap.time
        let start = end.addingTimeInterval(-visibleSeconds)
        return mon.usageHistory.filter { $0.time >= start && $0.time <= end }
    }
    var values: [Double] { samples.compactMap { $0.value(for: metric) } }

    var current: Double { samples.reversed().compactMap { $0.value(for: metric) }.first ?? mon.snapValue(for: metric) ?? 0 }
    var average: Double {
        guard !values.isEmpty else { return current }
        return values.reduce(0, +) / Double(values.count)
    }
    var peak: Double { values.max() ?? current }
    var displayTitle: String {
        metric == .adapterPower && mon.snap.usingBatteryPower ? "电池放电历史" : metric.historyTitle
    }
    var displayIcon: String {
        metric == .adapterPower && mon.snap.usingBatteryPower ? mon.snap.powerSourceIcon : metric.icon
    }
    var displayColor: Color {
        metric == .adapterPower && mon.snap.usingBatteryPower ? mon.snap.powerSourceColor : metric.color
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Label(displayTitle, systemImage: displayIcon)
                    .font(.system(size: 16, weight: .bold))
                    .foregroundColor(displayColor)
                Spacer()
                Text("最近 \(rangeText(visibleSeconds))")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.secondary)
            }

            HStack(spacing: 10) {
                statBox("当前", current)
                statBox("平均", average)
                statBox("峰值", peak)
            }

            if metric == .adapterPower {
                AdapterPowerDetailView(detail: mon.snap.powerDetail, tint: displayColor)
            }

            UsageLineChart(samples: samples, metric: metric, visibleSeconds: visibleSeconds, tint: displayColor)
                .frame(minHeight: 230)
                .gesture(
                    MagnificationGesture().onEnded { value in
                        guard value > 0 else { return }
                        visibleSeconds = clamped(visibleSeconds / Double(value))
                    }
                )
                .onTapGesture(count: 2) { visibleSeconds = 15 * 60 }

            HStack(spacing: 10) {
                Button(action: { visibleSeconds = clamped(visibleSeconds * 1.4) }) {
                    Image(systemName: "minus.magnifyingglass")
                }
                .buttonStyle(.borderless)

                Slider(value: $visibleSeconds, in: 5 * 60...6 * 60 * 60)

                Button(action: { visibleSeconds = clamped(visibleSeconds / 1.4) }) {
                    Image(systemName: "plus.magnifyingglass")
                }
                .buttonStyle(.borderless)

                Button("15分钟") { visibleSeconds = 15 * 60 }
                    .buttonStyle(.borderless)
            }
            .font(.system(size: 11, weight: .medium))

            Text(values.isEmpty ? "等待历史采样。" : "双击图表回到 15 分钟；触控板捏合或拖动滑杆可缩放时间范围。")
                .font(.system(size: 10))
                .foregroundColor(.secondary)
        }
        .padding(16)
        .frame(minWidth: metric == .adapterPower ? 760 : 620,
               minHeight: metric == .adapterPower ? 510 : 390)
    }

    func statBox(_ title: String, _ value: Double) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.system(size: 10)).foregroundColor(.secondary)
            Text(formattedValue(value))
                .font(.system(size: 20, weight: .bold, design: .rounded))
                .foregroundColor(displayColor)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 9).fill(Color(NSColor.controlBackgroundColor)))
    }

    func clamped(_ seconds: Double) -> Double {
        max(5 * 60, min(6 * 60 * 60, seconds))
    }

    func formattedValue(_ value: Double) -> String {
        switch metric {
        case .fan:
            return "\(Int(value.rounded())) RPM"
        case .cpu, .gpu:
            return String(format: "%.0f%%", value)
        case .chipPower, .adapterPower:
            return String(format: "%.0f W", value)
        }
    }

    func rangeText(_ seconds: Double) -> String {
        if seconds < 60 * 60 { return "\(Int((seconds / 60).rounded()))分钟" }
        let hours = seconds / 3600
        return hours < 2 ? "1小时" : String(format: "%.1f小时", hours)
    }
}

struct AdapterPowerDetailView: View {
    var detail: PowerDetail
    var tint: Color
    private let outputColor = Color(red: 1.0, green: 0.58, blue: 0.18)

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 8) {
                infoBox("适配器能力",
                        wattsText(detail.adapterRatedWatts),
                        detail.adapterPresent ? "已插入" : "未连接",
                        tint)
                infoBox("协商档位",
                        wattsText(detail.adapterNegotiatedWatts),
                        voltageCurrentText(volts: detail.adapterNegotiatedVoltage, amps: detail.adapterNegotiatedCurrent) ?? "等待读数",
                        tint)
                infoBox("实际进线",
                        wattsText(detail.systemInputWatts),
                        inputLimitText,
                        tint)
                infoBox("USB-C 外供",
                        wattsText(detail.usbOutputWatts),
                        outputSummaryText,
                        outputColor)
            }

            HStack(spacing: 8) {
                ForEach(detail.displayUSBPorts) { port in
                    portBox(port)
                }
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(Color(NSColor.controlBackgroundColor).opacity(0.72))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color.white.opacity(0.06), lineWidth: 1)
        )
    }

    var inputLimitText: String {
        if let allocated = detail.inputAllocatedWatts {
            return "分配上限 \(wattsText(allocated))"
        }
        if let text = voltageCurrentText(volts: detail.systemInputVoltage, amps: detail.systemInputCurrent) {
            return text
        }
        return "等待读数"
    }

    var outputSummaryText: String {
        let active = detail.displayUSBPorts.filter { $0.direction == .output && ($0.actualWatts ?? 0) > 0.05 }.count
        return active > 0 ? "\(active) 个口在外供" : "暂无外供"
    }

    func infoBox(_ title: String, _ value: String, _ subtitle: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.system(size: 10, weight: .semibold))
                .foregroundColor(.secondary)
                .lineLimit(1)
            Text(value)
                .font(.system(size: 18, weight: .bold, design: .rounded))
                .foregroundColor(color)
                .lineLimit(1)
                .minimumScaleFactor(0.72)
            Text(subtitle)
                .font(.system(size: 9, weight: .medium))
                .foregroundColor(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 8)
        .padding(.horizontal, 9)
        .background(RoundedRectangle(cornerRadius: 7).fill(Color.black.opacity(0.16)))
    }

    func portBox(_ port: USBPowerPort) -> some View {
        let color = portColor(port)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(port.label)
                    .font(.system(size: 10, weight: .bold))
                    .foregroundColor(.primary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(portBadgeText(port))
                    .font(.system(size: 9, weight: .bold))
                    .foregroundColor(color)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(color.opacity(0.16)))
            }

            Text(portValueText(port))
                .font(.system(size: 16, weight: .bold, design: .rounded))
                .foregroundColor(color)
                .lineLimit(1)
                .minimumScaleFactor(0.72)

            Text(portSubtitle(port))
                .font(.system(size: 9, weight: .medium))
                .foregroundColor(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.72)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(9)
        .background(RoundedRectangle(cornerRadius: 7).fill(Color.black.opacity(0.14)))
    }

    func portBadgeText(_ port: USBPowerPort) -> String {
        switch port.direction {
        case .output: return "外供"
        case .input: return "输入"
        case .idle: return port.connected ? "已连" : "空闲"
        }
    }

    func portValueText(_ port: USBPowerPort) -> String {
        switch port.direction {
        case .output:
            return wattsText(port.actualWatts ?? port.negotiatedWatts ?? 0)
        case .input:
            if let actual = port.actualWatts { return "进 \(wattsText(actual))" }
            return "输入"
        case .idle:
            return port.connected ? "0 W" : "—"
        }
    }

    func portSubtitle(_ port: USBPowerPort) -> String {
        switch port.direction {
        case .output:
            if let text = voltageCurrentText(volts: port.voltage, amps: port.current) { return text }
            if let text = contractText(port) { return text }
            return port.deviceName ?? "外供中"
        case .input:
            let contract = contractText(port) ?? "协商中"
            return port.deviceName.map { "\($0) · \(contract)" } ?? contract
        case .idle:
            if port.connected { return port.deviceName.map { "\($0) · 未外供" } ?? "已连接，未外供" }
            return "未连接"
        }
    }

    func contractText(_ port: USBPowerPort) -> String? {
        if let watts = port.negotiatedWatts {
            if let text = voltageCurrentText(volts: port.negotiatedVoltage, amps: port.negotiatedCurrent) {
                return "协商 \(wattsText(watts)) · \(text)"
            }
            return "协商 \(wattsText(watts))"
        }
        return voltageCurrentText(volts: port.negotiatedVoltage, amps: port.negotiatedCurrent)
    }

    func portColor(_ port: USBPowerPort) -> Color {
        switch port.direction {
        case .output: return outputColor
        case .input: return tint
        case .idle: return port.connected ? .secondary : Color.white.opacity(0.38)
        }
    }

    func wattsText(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "—" }
        if value >= 100 { return String(format: "%.0f W", value) }
        if value >= 10 { return String(format: "%.1f W", value) }
        return String(format: "%.2f W", max(0, value))
    }

    func wattsText(_ value: Double) -> String {
        wattsText(Optional(value))
    }

    func voltageCurrentText(volts: Double?, amps: Double?) -> String? {
        guard let volts, let amps, volts.isFinite, amps.isFinite, volts > 0, amps > 0 else { return nil }
        return String(format: "%.1fV × %.2fA", volts, amps)
    }
}

struct SensorOverviewView: View {
    @ObservedObject var mon: Monitor
    @State private var visibleSeconds: Double = 15 * 60
    private let metrics: [UsageMetric] = [.fan, .cpu, .gpu, .chipPower, .adapterPower]

    var samples: [UsageSample] {
        let end = mon.usageHistory.last?.time ?? mon.snap.time
        let start = end.addingTimeInterval(-visibleSeconds)
        return mon.usageHistory.filter { $0.time >= start && $0.time <= end }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Label("五项传感器历史", systemImage: "waveform.path.ecg")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundColor(.cyan)
                Spacer()
                Text("最近 \(rangeText(visibleSeconds))")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.secondary)
            }

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: metrics.count), spacing: 8) {
                ForEach(metrics, id: \.self) { metric in
                    metricChip(metric)
                }
            }

            SensorOverviewChart(
                samples: samples,
                metrics: metrics,
                visibleSeconds: visibleSeconds,
                scaleForMetric: scaleForMetric,
                titleForMetric: displayTitle,
                colorForMetric: displayColor
            )
                .frame(minHeight: 260)
                .gesture(
                    MagnificationGesture().onEnded { value in
                        guard value > 0 else { return }
                        visibleSeconds = clamped(visibleSeconds / Double(value))
                    }
                )
                .onTapGesture(count: 2) { visibleSeconds = 15 * 60 }

            HStack(spacing: 10) {
                Button(action: { visibleSeconds = clamped(visibleSeconds * 1.4) }) {
                    Image(systemName: "minus.magnifyingglass")
                }
                .buttonStyle(.borderless)

                Slider(value: $visibleSeconds, in: 5 * 60...6 * 60 * 60)

                Button(action: { visibleSeconds = clamped(visibleSeconds / 1.4) }) {
                    Image(systemName: "plus.magnifyingglass")
                }
                .buttonStyle(.borderless)

                Button("15分钟") { visibleSeconds = 15 * 60 }
                    .buttonStyle(.borderless)
            }
            .font(.system(size: 11, weight: .medium))

            Text(samples.count < 2 ? "等待历史采样。" : "双击图表回到 15 分钟；触控板捏合或拖动滑杆可缩放时间范围。")
                .font(.system(size: 10))
                .foregroundColor(.secondary)
        }
        .padding(16)
        .frame(minWidth: 760, minHeight: 470)
    }

    func metricChip(_ metric: UsageMetric) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Image(systemName: displayIcon(for: metric))
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(displayColor(for: metric))
                Text(displayTitle(for: metric))
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
            Text(currentText(for: metric))
                .font(.system(size: 16, weight: .bold, design: .rounded))
                .foregroundColor(displayColor(for: metric))
                .lineLimit(1)
                .minimumScaleFactor(0.72)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(9)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(NSColor.controlBackgroundColor)))
    }

    func currentText(for metric: UsageMetric) -> String {
        switch metric {
        case .fan:
            let rpm = samples.last?.fanRPM ?? mon.snap.avgFanRPM
            return "\(Int(rpm)) RPM"
        case .cpu, .gpu:
            let value = samples.reversed().compactMap { $0.value(for: metric) }.first ?? mon.snapValue(for: metric) ?? 0
            return String(format: "%.0f%%", value)
        case .chipPower, .adapterPower:
            let value = samples.reversed().compactMap { $0.value(for: metric) }.first ?? mon.snapValue(for: metric) ?? 0
            return String(format: "%.0f W", value)
        }
    }

    func displayTitle(for metric: UsageMetric) -> String {
        metric == .adapterPower ? mon.snap.powerSourceTitle : metric.title
    }

    func displayIcon(for metric: UsageMetric) -> String {
        metric == .adapterPower ? mon.snap.powerSourceIcon : metric.icon
    }

    func displayColor(for metric: UsageMetric) -> Color {
        metric == .adapterPower ? mon.snap.powerSourceColor : metric.color
    }

    func scaleForMetric(_ metric: UsageMetric) -> Double {
        switch metric {
        case .fan, .cpu, .gpu:
            return 100
        case .chipPower, .adapterPower:
            let peak = samples.compactMap { $0.value(for: metric) }.max() ?? mon.snapValue(for: metric) ?? 0
            return niceCeiling(max(20, peak * 1.15))
        }
    }

    func clamped(_ seconds: Double) -> Double {
        max(5 * 60, min(6 * 60 * 60, seconds))
    }

    func rangeText(_ seconds: Double) -> String {
        if seconds < 60 * 60 { return "\(Int((seconds / 60).rounded()))分钟" }
        let hours = seconds / 3600
        return hours < 2 ? "1小时" : String(format: "%.1f小时", hours)
    }

    func niceCeiling(_ value: Double) -> Double {
        guard value > 0 else { return 10 }
        let exponent = floor(log10(value))
        let base = pow(10, exponent)
        let scaled = value / base
        let nice: Double
        switch scaled {
        case ...1: nice = 1
        case ...2: nice = 2
        case ...5: nice = 5
        default: nice = 10
        }
        return nice * base
    }
}

struct SensorOverviewChart: View {
    var samples: [UsageSample]
    var metrics: [UsageMetric]
    var visibleSeconds: Double
    var scaleForMetric: (UsageMetric) -> Double
    var titleForMetric: (UsageMetric) -> String = { $0.title }
    var colorForMetric: (UsageMetric) -> Color = { $0.color }

    var body: some View {
        GeometryReader { geo in
            let end = samples.last?.time ?? Date()
            let start = end.addingTimeInterval(-visibleSeconds)
            let plot = CGRect(x: 38, y: 16, width: max(10, geo.size.width - 54), height: max(10, geo.size.height - 48))

            ZStack(alignment: .topLeading) {
                Canvas { ctx, _ in
                    let bg = Path(roundedRect: plot, cornerRadius: 8)
                    ctx.fill(bg, with: .color(Color(NSColor.controlBackgroundColor).opacity(0.75)))

                    for tick in [0.0, 0.25, 0.5, 0.75, 1.0] {
                        let y = plot.maxY - plot.height * CGFloat(tick)
                        var line = Path()
                        line.move(to: CGPoint(x: plot.minX, y: y))
                        line.addLine(to: CGPoint(x: plot.maxX, y: y))
                        ctx.stroke(line, with: .color(Color.white.opacity(tick == 0 ? 0.20 : 0.12)), lineWidth: 1)
                    }

                    guard samples.count >= 2 else { return }
                    for metric in metrics {
                        var path = Path()
                        var started = false
                        for sample in samples {
                            guard let yValue = normalized(sample, metric: metric) else {
                                started = false
                                continue
                            }
                            let xFrac = max(0, min(1, sample.time.timeIntervalSince(start) / visibleSeconds))
                            let point = CGPoint(
                                x: plot.minX + plot.width * CGFloat(xFrac),
                                y: plot.maxY - plot.height * CGFloat(max(0, min(1, yValue)))
                            )
                            if started {
                                path.addLine(to: point)
                            } else {
                                path.move(to: point)
                                started = true
                            }
                        }
                        ctx.stroke(path, with: .color(colorForMetric(metric)), lineWidth: metric == .adapterPower ? 1.8 : 2.2)
                    }
                }

                yLabels(in: plot)
                xLabels(start: start, end: end, plot: plot)
                legend(in: plot)
            }
        }
    }

    func normalized(_ sample: UsageSample, metric: UsageMetric) -> Double? {
        switch metric {
        case .fan:
            return sample.fanPercent / 100
        case .cpu, .gpu:
            guard let value = sample.value(for: metric) else { return nil }
            return value / 100
        case .chipPower, .adapterPower:
            guard let value = sample.value(for: metric) else { return nil }
            return value / max(1, scaleForMetric(metric))
        }
    }

    func yLabels(in plot: CGRect) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach([0, 25, 50, 75, 100], id: \.self) { tick in
                Text("\(tick)")
                    .font(.system(size: 9, design: .rounded))
                    .foregroundColor(.secondary)
                    .frame(width: 30, alignment: .trailing)
                    .position(x: plot.minX - 20, y: plot.maxY - plot.height * CGFloat(Double(tick) / 100))
            }
        }
    }

    func xLabels(start: Date, end: Date, plot: CGRect) -> some View {
        ZStack(alignment: .topLeading) {
            Text(timeText(start))
                .font(.system(size: 9, design: .rounded))
                .foregroundColor(.secondary)
                .position(x: plot.minX + 25, y: plot.maxY + 18)
            Text(timeText(end))
                .font(.system(size: 9, design: .rounded))
                .foregroundColor(.secondary)
                .position(x: plot.maxX - 25, y: plot.maxY + 18)
            Text("相对")
                .font(.system(size: 9, weight: .bold))
                .foregroundColor(.secondary)
                .position(x: plot.minX - 18, y: plot.minY - 2)
        }
    }

    func legend(in plot: CGRect) -> some View {
        HStack(spacing: 10) {
            ForEach(metrics, id: \.self) { metric in
                HStack(spacing: 4) {
                    Circle().fill(colorForMetric(metric)).frame(width: 6, height: 6)
                    Text(titleForMetric(metric))
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundColor(.secondary)
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(Capsule().fill(Color.black.opacity(0.24)))
        .position(x: plot.midX, y: plot.minY + 15)
    }

    func timeText(_ date: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f.string(from: date)
    }
}

struct NetworkHistoryView: View {
    @ObservedObject var mon: Monitor
    @State private var visibleSeconds: Double = 15 * 60

    var net: NetworkStat { mon.snap.net }
    var samples: [NetworkSample] {
        let end = mon.networkHistory.last?.time ?? net.time
        let start = end.addingTimeInterval(-visibleSeconds)
        return mon.networkHistory.filter { $0.time >= start && $0.time <= end }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Label("网络", systemImage: "network")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundColor(.cyan)
                if !net.interfaces.isEmpty {
                    Text(net.interfaces.joined(separator: "+"))
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(.secondary)
                }
                Spacer()
                Text("最近 \(rangeText(visibleSeconds))")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.secondary)
            }

            HStack(spacing: 8) {
                statBox("下行", formatRate(net.downBps), .cyan)
                statBox("上行", formatRate(net.upBps), .pink)
                statBox("连接质量", qualityText, net.qualityColor)
                statBox("物理连接", net.wifi.compactText, net.wifi.qualityColor)
                statBox("带宽估计", "↓\(formatBandwidth(net.estimatedDownBps)) ↑\(formatBandwidth(net.estimatedUpBps))", .primary)
            }

            wifiLinkPanel

            NetworkSpeedChart(samples: samples, visibleSeconds: visibleSeconds)
                .frame(minHeight: 210)
                .gesture(
                    MagnificationGesture().onEnded { value in
                        guard value > 0 else { return }
                        visibleSeconds = clamped(visibleSeconds / Double(value))
                    }
                )
                .onTapGesture(count: 2) { visibleSeconds = 15 * 60 }

            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("累计流量").font(.system(size: 10, weight: .bold)).foregroundColor(.secondary)
                    Text("↓ \(formatBytes(net.totalDownBytes))   ↑ \(formatBytes(net.totalUpBytes))")
                        .font(.system(size: 14, weight: .bold, design: .rounded))
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("连接质量").font(.system(size: 10, weight: .bold)).foregroundColor(.secondary)
                    Text(qualityText)
                        .font(.system(size: 12, weight: .bold, design: .rounded))
                        .foregroundColor(net.qualityColor)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("物理连接").font(.system(size: 10, weight: .bold)).foregroundColor(.secondary)
                    Text(net.wifi.compactText)
                        .font(.system(size: 12, weight: .bold, design: .rounded))
                        .foregroundColor(net.wifi.qualityColor)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("带宽估计").font(.system(size: 10, weight: .bold)).foregroundColor(.secondary)
                    Text("↓\(formatBandwidth(net.estimatedDownBps))  ↑\(formatBandwidth(net.estimatedUpBps))")
                        .font(.system(size: 12, weight: .bold, design: .rounded))
                        .foregroundColor(.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
                Spacer()
                Button("重置累计") { mon.resetNetworkTotals() }.buttonStyle(.borderless)
                Button("重置历史") { mon.resetNetworkHistory() }.buttonStyle(.borderless)
                Button("重置应用表") { mon.resetNetworkAppTotals() }.buttonStyle(.borderless)
            }
            .font(.system(size: 11, weight: .medium))

            HStack(alignment: .firstTextBaseline) {
                Text("应用流量排行")
                    .font(.system(size: 12, weight: .bold))
                Spacer()
                Text("速度 / 累计")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(.secondary)
            }

            appTable
        }
        .padding(16)
        .padding(.top, 26)
        .frame(minWidth: 1040, minHeight: 800)
    }

    var qualityText: String {
        if let latency = net.latencyMs {
            let loss = net.packetLossPct ?? 0
            return String(format: "%@ · %.0fms · %.0f%%丢包", net.qualityText, latency, loss)
        }
        return net.qualityText
    }

    var wifiLinkPanel: some View {
        HStack(alignment: .center, spacing: 10) {
            Label("物理链路", systemImage: "wifi")
                .font(.system(size: 11, weight: .bold))
                .foregroundColor(net.wifi.qualityColor)
                .frame(width: 78, alignment: .leading)

            Text(net.wifi.adviceText)
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(.primary)
                .lineLimit(2)
                .minimumScaleFactor(0.82)

            Spacer(minLength: 8)

            wifiMetric("RSSI", net.wifi.rssi.map { "\($0)dBm" } ?? "—")
            wifiMetric("SNR", net.wifi.snr.map { "\($0)dB" } ?? "—")
            wifiMetric("协商", net.wifi.transmitRateMbps.map { String(format: "%.0fM", $0) } ?? "—")
            wifiMetric("信道", net.wifi.channelText)
            wifiMetric("PHY", net.wifi.phyText)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 8).fill(net.wifi.qualityColor.opacity(0.10)))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(net.wifi.qualityColor.opacity(0.25), lineWidth: 1)
        )
    }

    var appTable: some View {
        let maxTotal = max(1, net.apps.map(\.totalBytes).max() ?? 1)
        return VStack(spacing: 0) {
            if net.apps.isEmpty {
                Text("等待应用流量采样。")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 64, alignment: .center)
            } else {
                ForEach(Array(net.apps.prefix(9))) { app in
                    VStack(spacing: 5) {
                        HStack(spacing: 8) {
                            Text(app.name)
                                .font(.system(size: 11, weight: .semibold))
                                .lineLimit(1)
                            Spacer(minLength: 8)
                            Text("↓ \(formatRate(app.receivedBps))")
                                .foregroundColor(.cyan)
                            Text("↑ \(formatRate(app.sentBps))")
                                .foregroundColor(.pink)
                            Text("Σ \(formatBytes(app.totalBytes))")
                                .foregroundColor(.secondary)
                        }
                        .font(.system(size: 10, weight: .medium, design: .rounded))
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.gray.opacity(0.14))
                                Capsule().fill(Color.cyan.opacity(0.65))
                                    .frame(width: geo.size.width * CGFloat(min(1, app.totalBytes / maxTotal)))
                            }
                        }
                        .frame(height: 4)
                    }
                    .padding(.vertical, 7)
                    Divider().opacity(app.id == net.apps.last?.id ? 0 : 1)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(NSColor.controlBackgroundColor)))
    }

    func wifiMetric(_ title: String, _ value: String) -> some View {
        VStack(alignment: .trailing, spacing: 2) {
            Text(title)
                .font(.system(size: 8, weight: .semibold))
                .foregroundColor(.secondary)
            Text(value)
                .font(.system(size: 10, weight: .bold, design: .rounded))
                .foregroundColor(net.wifi.qualityColor)
                .lineLimit(1)
                .minimumScaleFactor(0.65)
        }
        .frame(minWidth: 54, alignment: .trailing)
    }

    func statBox(_ title: String, _ value: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.system(size: 10, weight: .semibold)).foregroundColor(.secondary)
            Text(value)
                .font(.system(size: 15, weight: .bold, design: .rounded))
                .foregroundColor(color)
                .lineLimit(1)
                .minimumScaleFactor(0.62)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(NSColor.controlBackgroundColor)))
    }

    func clamped(_ seconds: Double) -> Double {
        max(5 * 60, min(6 * 60 * 60, seconds))
    }

    func rangeText(_ seconds: Double) -> String {
        if seconds < 60 * 60 { return "\(Int((seconds / 60).rounded()))分钟" }
        let hours = seconds / 3600
        return hours < 2 ? "1小时" : String(format: "%.1f小时", hours)
    }
}

struct NetworkSpeedChart: View {
    var samples: [NetworkSample]
    var visibleSeconds: Double

    var maxBps: Double {
        let peak = samples.flatMap { [$0.downBps, $0.upBps] }.max() ?? 1
        return max(1024, peak * 1.18)
    }

    var body: some View {
        GeometryReader { geo in
            let end = samples.last?.time ?? Date()
            let start = end.addingTimeInterval(-visibleSeconds)
            let plot = CGRect(x: 46, y: 14, width: max(10, geo.size.width - 62), height: max(10, geo.size.height - 44))

            ZStack(alignment: .topLeading) {
                Canvas { ctx, _ in
                    let bg = Path(roundedRect: plot, cornerRadius: 8)
                    ctx.fill(bg, with: .color(Color(NSColor.controlBackgroundColor).opacity(0.75)))
                    for tick in [0.0, 0.25, 0.5, 0.75, 1.0] {
                        let y = plot.maxY - plot.height * CGFloat(tick)
                        var line = Path()
                        line.move(to: CGPoint(x: plot.minX, y: y))
                        line.addLine(to: CGPoint(x: plot.maxX, y: y))
                        ctx.stroke(line, with: .color(Color.white.opacity(tick == 0 ? 0.20 : 0.12)), lineWidth: 1)
                    }
                    drawLine(in: &ctx, plot: plot, start: start, pick: { $0.downBps }, color: .cyan)
                    drawLine(in: &ctx, plot: plot, start: start, pick: { $0.upBps }, color: .pink)
                }

                yLabels(in: plot)
                xLabels(start: start, end: end, plot: plot)
                legend(in: plot)
            }
        }
    }

    func drawLine(in ctx: inout GraphicsContext, plot: CGRect, start: Date, pick: (NetworkSample) -> Double, color: Color) {
        guard samples.count >= 2 else { return }
        var path = Path()
        for (index, sample) in samples.enumerated() {
            let xFrac = max(0, min(1, sample.time.timeIntervalSince(start) / visibleSeconds))
            let yFrac = max(0, min(1, pick(sample) / maxBps))
            let point = CGPoint(
                x: plot.minX + plot.width * CGFloat(xFrac),
                y: plot.maxY - plot.height * CGFloat(yFrac)
            )
            index == 0 ? path.move(to: point) : path.addLine(to: point)
        }
        ctx.stroke(path, with: .color(color), lineWidth: 2.2)
    }

    func yLabels(in plot: CGRect) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach([0.0, 0.5, 1.0], id: \.self) { tick in
                Text(formatRate(maxBps * tick))
                    .font(.system(size: 9, design: .rounded))
                    .foregroundColor(.secondary)
                    .frame(width: 42, alignment: .trailing)
                    .position(x: plot.minX - 24, y: plot.maxY - plot.height * CGFloat(tick))
            }
        }
    }

    func xLabels(start: Date, end: Date, plot: CGRect) -> some View {
        ZStack(alignment: .topLeading) {
            Text(timeText(start))
                .font(.system(size: 9, design: .rounded))
                .foregroundColor(.secondary)
                .position(x: plot.minX + 25, y: plot.maxY + 18)
            Text(timeText(end))
                .font(.system(size: 9, design: .rounded))
                .foregroundColor(.secondary)
                .position(x: plot.maxX - 25, y: plot.maxY + 18)
        }
    }

    func legend(in plot: CGRect) -> some View {
        HStack(spacing: 10) {
            HStack(spacing: 4) { Circle().fill(Color.cyan).frame(width: 6, height: 6); Text("下行") }
            HStack(spacing: 4) { Circle().fill(Color.pink).frame(width: 6, height: 6); Text("上行") }
        }
        .font(.system(size: 9, weight: .semibold))
        .foregroundColor(.secondary)
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(Capsule().fill(Color.black.opacity(0.24)))
        .position(x: plot.midX, y: plot.minY + 15)
    }

    func timeText(_ date: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f.string(from: date)
    }
}

struct MemoryAppsView: View {
    @State private var rows: [ProcessMemoryRow] = []
    @State private var lastAction = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Label("应用内存", systemImage: "memorychip")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundColor(MemoryPalette.used)
                Spacer()
                Text("\(rows.count) 个用户进程")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(.secondary)
                Button(action: refresh) {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .help("刷新")
            }

            HStack(spacing: 10) {
                summaryBox("合计", formatBytes(rows.map(\.rssBytes).reduce(0, +)), .primary)
                summaryBox("最大", rows.first.map { formatBytes($0.rssBytes) } ?? "—", MemoryPalette.used)
                summaryBox("操作", lastAction.isEmpty ? "点 × 结束" : lastAction, .secondary)
            }

            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(rows) { row in
                        processRow(row)
                        Divider()
                    }
                }
            }
            .background(RoundedRectangle(cornerRadius: 8).fill(Color(NSColor.controlBackgroundColor)))
        }
        .padding(16)
        .frame(minWidth: 760, minHeight: 620)
        .onAppear(perform: refresh)
    }

    func processRow(_ row: ProcessMemoryRow) -> some View {
        HStack(spacing: 10) {
            if let icon = row.icon {
                Image(nsImage: icon)
                    .resizable()
                    .frame(width: 26, height: 26)
                    .cornerRadius(5)
            } else {
                Image(systemName: "app.dashed")
                    .font(.system(size: 19))
                    .foregroundColor(.secondary)
                    .frame(width: 26, height: 26)
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(row.name)
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1)
                    Text("#\(row.pid)")
                        .font(.system(size: 9, design: .monospaced))
                        .foregroundColor(.secondary)
                }
                Text(row.path)
                    .font(.system(size: 9))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 10)

            Text(formatBytes(row.rssBytes))
                .font(.system(size: 12, weight: .bold, design: .rounded))
                .foregroundColor(MemoryPalette.used)
                .frame(width: 82, alignment: .trailing)

            Button(action: { terminate(row) }) {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundColor(row.canTerminate ? .red : .secondary)
            }
            .buttonStyle(.plain)
            .disabled(!row.canTerminate)
            .help(row.canTerminate ? "结束 \(row.name)" : "不能结束")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    func summaryBox(_ title: String, _ value: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.system(size: 10, weight: .semibold))
                .foregroundColor(.secondary)
            Text(value)
                .font(.system(size: 15, weight: .bold, design: .rounded))
                .foregroundColor(color)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(NSColor.controlBackgroundColor)))
    }

    func refresh() {
        rows = ProcessMemoryReader.read()
    }

    func terminate(_ row: ProcessMemoryRow) {
        ProcessMemoryReader.terminate(row)
        lastAction = "已请求结束 \(row.name)"
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            refresh()
        }
    }
}

struct UsageLineChart: View {
    var samples: [UsageSample]
    var metric: UsageMetric
    var visibleSeconds: Double
    var tint: Color? = nil
    var values: [Double] { samples.compactMap { $0.value(for: metric) } }
    var axisMax: Double {
        if metric.isPercent { return 100 }
        let raw = max(10, (values.max() ?? 10) * 1.15)
        return niceCeiling(raw)
    }
    var yTicks: [Double] {
        let step = axisMax / 4
        return (0...4).map { Double($0) * step }
    }

    var body: some View {
        GeometryReader { geo in
            let end = samples.last?.time ?? Date()
            let start = end.addingTimeInterval(-visibleSeconds)
            let plot = CGRect(x: 34, y: 12, width: max(10, geo.size.width - 48), height: max(10, geo.size.height - 42))
            let maxYValue = axisMax

            ZStack(alignment: .topLeading) {
                Canvas { ctx, size in
                    let bg = Path(roundedRect: plot, cornerRadius: 8)
                    ctx.fill(bg, with: .color(Color(NSColor.controlBackgroundColor).opacity(0.75)))

                    for tick in yTicks {
                        let y = plot.maxY - plot.height * CGFloat(tick / maxYValue)
                        var line = Path()
                        line.move(to: CGPoint(x: plot.minX, y: y))
                        line.addLine(to: CGPoint(x: plot.maxX, y: y))
                        ctx.stroke(line, with: .color(Color.white.opacity(tick == 0 ? 0.20 : 0.12)), lineWidth: 1)
                    }

                    guard values.count >= 2 else { return }
                    var path = Path()
                    var started = false
                    for sample in samples {
                        guard let value = sample.value(for: metric) else {
                            started = false
                            continue
                        }
                        let xFrac = max(0, min(1, sample.time.timeIntervalSince(start) / visibleSeconds))
                        let yFrac = max(0, min(1, value / maxYValue))
                        let point = CGPoint(
                            x: plot.minX + plot.width * CGFloat(xFrac),
                            y: plot.maxY - plot.height * CGFloat(yFrac)
                        )
                        if started {
                            path.addLine(to: point)
                        } else {
                            path.move(to: point)
                            started = true
                        }
                    }
                    ctx.stroke(path, with: .color(tint ?? metric.color), lineWidth: 2.2)
                }

                yLabels(in: plot)
                xLabels(start: start, end: end, plot: plot)
            }
        }
    }

    func yLabels(in plot: CGRect) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(yTicks.reversed(), id: \.self) { tick in
                Text(axisText(tick))
                    .font(.system(size: 9, design: .rounded))
                    .foregroundColor(.secondary)
                    .frame(width: 28, alignment: .trailing)
                    .position(x: plot.minX - 18, y: plot.maxY - plot.height * CGFloat(tick / axisMax))
            }
        }
    }

    func xLabels(start: Date, end: Date, plot: CGRect) -> some View {
        ZStack(alignment: .topLeading) {
            Text(timeText(start))
                .font(.system(size: 9, design: .rounded))
                .foregroundColor(.secondary)
                .position(x: plot.minX + 25, y: plot.maxY + 18)
            Text(timeText(end))
                .font(.system(size: 9, design: .rounded))
                .foregroundColor(.secondary)
                .position(x: plot.maxX - 25, y: plot.maxY + 18)
            Text(metric.unit)
                .font(.system(size: 9, weight: .bold))
                .foregroundColor(.secondary)
                .position(x: plot.minX - 18, y: plot.minY - 2)
        }
    }

    func timeText(_ date: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f.string(from: date)
    }

    func axisText(_ value: Double) -> String {
        if metric.isPercent { return "\(Int(value.rounded()))" }
        return "\(Int(value.rounded()))"
    }

    func niceCeiling(_ value: Double) -> Double {
        guard value > 0 else { return 10 }
        let exponent = floor(log10(value))
        let base = pow(10, exponent)
        let scaled = value / base
        let nice: Double
        switch scaled {
        case ...1: nice = 1
        case ...2: nice = 2
        case ...5: nice = 5
        default: nice = 10
        }
        return nice * base
    }
}

struct ProcessHeatCard: View {
    var heat: ProcessHeatSnapshot

    var maxShare: Double {
        max(1, heat.rows.map(\.sharePercent).max() ?? 1)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 5) {
                Image(systemName: "flame.fill").font(.system(size: 10, weight: .semibold)).foregroundColor(.orange)
                Text("进程热功率估算").font(.system(size: 11, weight: .bold)).foregroundColor(.secondary)
                Spacer()
                if let watts = heat.totalWatts {
                    Text(String(format: "SoC %.0f W", watts))
                        .font(.system(size: 10, weight: .semibold, design: .rounded))
                        .foregroundColor(.orange)
                }
            }

            if let reason = heat.unavailableReason, heat.rows.isEmpty {
                Text(reason)
                    .font(.system(size: 10))
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                ForEach(heat.rows) { row in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            VStack(alignment: .leading, spacing: 1) {
                                HStack(spacing: 4) {
                                    Text(row.name)
                                        .font(.system(size: 11, weight: .semibold))
                                        .lineLimit(1)
                                    if row.pid >= 0 {
                                        Text("#\(row.pid)")
                                            .font(.system(size: 9, design: .monospaced))
                                            .foregroundColor(.secondary)
                                    }
                                }
                                Text(String(format: "CPU %.1f核 · GPU %.0fms/s · EI %.0f", row.cpuMSPerSecond / 1000, row.gpuMSPerSecond, row.energyImpact))
                                    .font(.system(size: 9))
                                    .foregroundColor(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 4)
                            VStack(alignment: .trailing, spacing: 1) {
                                Text(row.estimatedWatts.map { String(format: "%.1f W", $0) } ?? "— W")
                                    .font(.system(size: 12, weight: .bold, design: .rounded))
                                    .foregroundColor(.orange)
                                Text(String(format: "%.1f%%", row.sharePercent))
                                    .font(.system(size: 9, design: .rounded))
                                    .foregroundColor(.secondary)
                            }
                        }
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.gray.opacity(0.16))
                                Capsule().fill(Color.orange.opacity(0.75))
                                    .frame(width: geo.size.width * CGFloat(max(0, min(1, row.sharePercent / maxShare))))
                            }
                        }
                        .frame(height: 4)
                    }
                    .padding(.vertical, 2)
                }

                HStack {
                    Text("估算 · powermetrics")
                    Spacer()
                    if let sampled = heat.sampledAt {
                        Text("\(max(0, Int(Date().timeIntervalSince(sampled))))秒前")
                    }
                }
                .font(.system(size: 9))
                .foregroundColor(.secondary)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(NSColor.controlBackgroundColor)))
    }
}

struct SummaryView: View {
    @EnvironmentObject var mon: Monitor
    @Binding var page: Int
    @State private var fanHovering = false
    var s: Snapshot { mon.snap }

    // 徽章只讲降频（不讲温度）：绿=全功率，红=已降频（含降了多少%）
    var statusText: String {
        guard s.throttled else { return "全功率" }
        if let fd = s.freqDrop { return String(format: "降频 −%.0f%%", fd.percent) }
        return "降频"
    }
    var statusColor: Color { s.throttled ? .red : .green }
    // 降频详情：降到多少 GHz / 满频多少（只在降频且拿到频率时有）
    var throttleDetail: String? {
        guard s.throttled, let fd = s.freqDrop else { return nil }
        return "从满频 \(fd.maxGHzText) 降到 \(fd.currentGHzText)"
    }

    func f(_ v: Double?, _ unit: String, _ fmt: String = "%.0f") -> String {
        guard let v = v else { return "—" }
        return String(format: fmt, v) + unit
    }

    func sparkValues(for metric: UsageMetric) -> [Double] {
        let end = mon.usageHistory.last?.time ?? s.time
        let cutoff = end.addingTimeInterval(-15 * 60)
        let values = mon.usageHistory
            .filter { $0.time >= cutoff }
            .compactMap { $0.value(for: metric) }
        if values.count >= 2 { return values }
        let current = mon.snapValue(for: metric) ?? 0
        return [current, current]
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 12) {
            // 标题栏
            HStack {
                Image(systemName: s.throttled ? "bolt.slash.fill" : "bolt.fill").foregroundColor(statusColor)
                Text("热感").font(.system(size: 15, weight: .bold))
                Text("M5 Max").font(.system(size: 11)).foregroundColor(.secondary)
                Spacer()
                Text(statusText)
                    .font(.system(size: 11, weight: .bold))
                    .padding(.horizontal, 9).padding(.vertical, 3)
                    .background(Capsule().fill(statusColor.opacity(0.18)))
                    .foregroundColor(statusColor)
            }
            // 降频详情（只在降频时出现）：降到多少 GHz
            if let detail = throttleDetail {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.down.right.circle.fill").font(.system(size: 10)).foregroundColor(.red)
                    Text(detail).font(.system(size: 10, weight: .medium)).foregroundColor(.red)
                    Spacer(minLength: 0)
                }
            }

            // 风扇大条
            Button(action: { (NSApp.delegate as? AppDelegate)?.showSensorOverviewHistory() }) {
                VStack(spacing: 6) {
                    HStack {
                        Image(systemName: "fanblades.fill").foregroundColor(.cyan)
                            .rotationEffect(.degrees(s.avgFanRPM > 100 ? 360 : 0))
                        Text("风扇").font(.system(size: 12, weight: .semibold))
                        Spacer()
                        Text("\(Int(s.avgFanRPM)) RPM").font(.system(size: 14, weight: .bold, design: .rounded))
                        if s.fanSpinning {
                            Text("(\(s.fanDisplayPercent)%)").font(.system(size: 11)).foregroundColor(.secondary)
                        }
                    }
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.gray.opacity(0.18))
                            Capsule().fill(LinearGradient(colors: [.cyan, .blue], startPoint: .leading, endPoint: .trailing))
                                .frame(width: geo.size.width * CGFloat(Double(s.fanDisplayPercent) / 100))
                        }
                    }.frame(height: 6)
                    if s.fans.count > 1 {
                        HStack {
                            ForEach(Array(s.fans.enumerated()), id: \.offset) { i, fan in
                                Text("风扇\(i+1): \(Int(fan.rpm))").font(.system(size: 10)).foregroundColor(.secondary)
                                if i < s.fans.count - 1 { Spacer() }
                            }
                        }
                    }
                    MiniSparkline(values: sparkValues(for: .fan), tint: .cyan)
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color(NSColor.controlBackgroundColor)))
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .stroke(fanHovering ? Color.cyan.opacity(0.55) : Color.clear, lineWidth: 1)
                )
                .contentShape(RoundedRectangle(cornerRadius: 10))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("五项传感器历史")
            .help("打开五项传感器历史")
            .onHover { fanHovering = $0 }

            // 四宫格：CPU/GPU 占用% 与温度都是大字（占用蓝/绿，与菜单栏柱子同色）
            HStack(spacing: 8) {
                UsageStatCard(icon: "cpu", title: "CPU", temp: f(s.cpuTemp, "°"),
                              usage: s.cpuUsage, tint: Palette.heat(s.cpuTemp ?? 0), usageTint: .blue,
                              sparkValues: sparkValues(for: .cpu),
                              onClick: { (NSApp.delegate as? AppDelegate)?.showUsageHistory(metric: .cpu) })
                UsageStatCard(icon: "cpu.fill", title: "GPU", temp: f(s.gpuTemp, "°"),
                              usage: s.gpuUsage, tint: Palette.heat(s.gpuTemp ?? 0), usageTint: .green,
                              sparkValues: sparkValues(for: .gpu),
                              onClick: { (NSApp.delegate as? AppDelegate)?.showUsageHistory(metric: .gpu) })
            }
            HStack(spacing: 8) {
                StatCard(icon: "bolt.fill", title: "芯片功耗", value: f(s.displayedHeatPower, " W"),
                         sub: s.systemPower.map { String(format: "60秒均值 · 整机 %.0f W", $0) } ?? "60秒均值 · 整机 —",
                         tint: .orange,
                         sparkValues: sparkValues(for: .chipPower),
                         onClick: { (NSApp.delegate as? AppDelegate)?.showUsageHistory(metric: .chipPower) })
                StatCard(icon: s.powerSourceIcon, title: s.powerSourceTitle, value: f(s.powerSourcePower, " W"),
                         sub: s.powerSourceSub,
                         tint: s.powerSourceColor,
                         badge: s.powerSourceTimeText,
                         sparkValues: sparkValues(for: .adapterPower),
                         sparkMin: 0,
                         sparkSmoothWindow: 11,
                         onClick: { (NSApp.delegate as? AppDelegate)?.showUsageHistory(metric: .adapterPower) })
            }

            // 网络
            NetworkCard(mon: mon, net: s.net)

            // 内存
            MemoryCard(m: s.mem, onClick: { (NSApp.delegate as? AppDelegate)?.showMemoryAppsWindow() })

            // SSD
            DiskCard(disk: s.disk)

            DiskTopUsageCard(rows: s.disk.usageRows,
                             totalUsedBytes: s.disk.usedBytes,
                             scannedAt: s.disk.usageScannedAt,
                             onClick: { (NSApp.delegate as? AppDelegate)?.showDiskUsageWindow() })

            Divider()

            // 底部
            HStack {
                Button(action: { page = 1 }) {
                    HStack(spacing: 4) {
                        Text("全部传感器").font(.system(size: 12, weight: .medium))
                        Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold))
                    }
                }.buttonStyle(.plain).foregroundColor(.accentColor)
                Spacer()
                Button(action: { NSApp.terminate(nil) }) {
                    Image(systemName: "power").font(.system(size: 12))
                }.buttonStyle(.plain).foregroundColor(.secondary)
            }
            Text("由 Claude 制作").font(.system(size: 9)).foregroundColor(Color.secondary.opacity(0.6))
                .frame(maxWidth: .infinity, alignment: .center)
        }
        .padding(14)
        .frame(width: 410)
    }

    var body: some View {
        ScrollView {
            content
        }
        .frame(width: 410, height: 1120)
    }
}

func firstMatch(in text: String, pattern: String) -> String? {
    guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
    let range = NSRange(text.startIndex..<text.endIndex, in: text)
    guard let match = regex.firstMatch(in: text, range: range), match.numberOfRanges > 1,
          let outputRange = Range(match.range(at: 1), in: text) else { return nil }
    return String(text[outputRange]).trimmingCharacters(in: .whitespacesAndNewlines)
}

// 传感器键 → 中文标签
func label(for key: String) -> String {
    if key.hasPrefix("Tp") { return "CPU 性能核 \(key)" }
    if key.hasPrefix("Te") { return "CPU 能效核 \(key)" }
    if key.hasPrefix("Tg") { return "GPU \(key)" }
    if key.hasPrefix("TB") { return "电池 \(key)" }
    if key.hasPrefix("TVD") || key.hasPrefix("Tf") || key.hasPrefix("TS") { return "供电/电压 \(key)" }
    if key.hasPrefix("TC") { return "CPU 区 \(key)" }
    if key.hasPrefix("TD") { return "二极管 \(key)" }
    return key
}

struct DetailView: View {
    @EnvironmentObject var mon: Monitor
    @Binding var page: Int
    var s: Snapshot { mon.snap }

    struct Group { var title: String; var icon: String; var keys: [(String, Double)] }

    var groups: [Group] {
        func pick(_ pred: (String) -> Bool) -> [(String, Double)] {
            s.temps.filter { pred($0.key) }.sorted { $0.value > $1.value }.map { ($0.key, $0.value) }
        }
        var used = Set<String>()
        func take(_ pred: (String) -> Bool) -> [(String, Double)] {
            let r = pick { pred($0) && !used.contains($0) }
            r.forEach { used.insert($0.0) }
            return r
        }
        return [
            Group(title: "CPU 核心", icon: "cpu", keys: take { $0.hasPrefix("Tp") || $0.hasPrefix("Te") }),
            Group(title: "GPU", icon: "cpu.fill", keys: take { $0.hasPrefix("Tg") }),
            Group(title: "供电 / 电压", icon: "bolt.fill", keys: take { $0.hasPrefix("TVD") || $0.hasPrefix("Tf") || $0.hasPrefix("TS") }),
            Group(title: "电池", icon: "battery.100", keys: take { $0.hasPrefix("TB") }),
            Group(title: "其他", icon: "thermometer", keys: take { _ in true }),
        ].filter { !$0.keys.isEmpty }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Button(action: { page = 0 }) {
                    HStack(spacing: 3) {
                        Image(systemName: "chevron.left").font(.system(size: 10, weight: .bold))
                        Text("返回").font(.system(size: 12))
                    }
                }.buttonStyle(.plain).foregroundColor(.accentColor)
                Spacer()
                Text("全部传感器 · \(s.temps.count)").font(.system(size: 12, weight: .semibold)).foregroundColor(.secondary)
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ProcessHeatCard(heat: s.processHeat)

                    ForEach(Array(groups.enumerated()), id: \.offset) { _, g in
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 5) {
                                Image(systemName: g.icon).font(.system(size: 10, weight: .semibold)).foregroundColor(.secondary)
                                Text(g.title).font(.system(size: 11, weight: .bold)).foregroundColor(.secondary)
                                Spacer()
                                if let mx = g.keys.map({ $0.1 }).max() {
                                    Text(String(format: "峰值 %.0f°", mx)).font(.system(size: 10)).foregroundColor(Palette.heat(mx))
                                }
                            }
                            ForEach(g.keys.prefix(40), id: \.0) { key, val in
                                HStack {
                                    Text(key).font(.system(size: 11, design: .monospaced)).foregroundColor(.secondary)
                                    Spacer()
                                    Text(String(format: "%.1f°", val))
                                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                                        .foregroundColor(Palette.heat(val))
                                }
                            }
                        }
                        .padding(10)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Color(NSColor.controlBackgroundColor)))
                    }

                    // 功耗明细
                    if !s.powers.isEmpty {
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 5) {
                                Image(systemName: "bolt.fill").font(.system(size: 10, weight: .semibold)).foregroundColor(.secondary)
                                Text("功耗通道 (W)").font(.system(size: 11, weight: .bold)).foregroundColor(.secondary)
                            }
                            ForEach(s.powers.sorted { $0.value > $1.value }.prefix(12), id: \.key) { key, val in
                                HStack {
                                    Text(key).font(.system(size: 11, design: .monospaced)).foregroundColor(.secondary)
                                    Spacer()
                                    Text(String(format: "%.2f W", val)).font(.system(size: 11, weight: .semibold, design: .rounded)).foregroundColor(.orange)
                                }
                            }
                        }
                        .padding(10)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Color(NSColor.controlBackgroundColor)))
                    }
                }
                .padding(14)
            }
            .frame(height: 560)
        }
        .frame(width: 340)
    }
}

struct RootView: View {
    @State private var page = 0
    var body: some View {
        Group {
            if page == 0 { SummaryView(page: $page) }
            else { DetailView(page: $page) }
        }
    }
}

// 降频提示条内容
struct ThrottleBanner: View {
    var title: String
    var sub: String
    var body: some View {
        HStack(spacing: 11) {
            Image(systemName: "bolt.slash.fill")
                .font(.system(size: 22, weight: .bold))
                .foregroundColor(.red)
            VStack(alignment: .leading, spacing: 2) {
                Text("热感 · 降频提醒").font(.system(size: 10, weight: .bold)).foregroundColor(.secondary)
                Text(title).font(.system(size: 13, weight: .bold)).foregroundColor(.primary)
                if !sub.isEmpty {
                    Text(sub).font(.system(size: 10)).foregroundColor(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 13).padding(.vertical, 9)
        .frame(width: 300, height: 76, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 13).fill(Color(NSColor.windowBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 13).stroke(Color.red.opacity(0.55), lineWidth: 1.2))
        .preferredColorScheme(.dark)
    }
}

// MARK: - App 入口

class AppDelegate: NSObject, NSApplicationDelegate {
    var statusItem: NSStatusItem!
    var dashboardWindow: NSWindow?
    var usageHistoryWindows: [UsageMetric: NSWindow] = [:]
    var sensorOverviewWindow: NSWindow?
    var networkWindow: NSWindow?
    var memoryAppsWindow: NSWindow?
    var diskUsageWindow: NSWindow?
    let monitor = Monitor()
    // 降频弹窗提醒：只在“刚开始降频”那一下弹一次，带防抖
    private var wasThrottled = false
    private var lastThrottleNotify = Date.distantPast
    private var throttleBanner: NSWindow?
    private let statusItemAutosaveName = "ThermalWatchMain"

    func applicationDidFinishLaunching(_ n: Notification) {
        monitor.start()
        // Keep the monitor next to the system items, where a notched display is
        // least likely to hide it behind the camera housing or app menus.
        UserDefaults.standard.set(40, forKey: "NSStatusItem Preferred Position \(statusItemAutosaveName)")
        UserDefaults.standard.set(true, forKey: "NSStatusItem Visible \(statusItemAutosaveName)")
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.autosaveName = statusItemAutosaveName
        statusItem.behavior = []
        statusItem.isVisible = true
        if let btn = statusItem.button {
            btn.action = #selector(toggle)
            btn.target = self
            btn.toolTip = "热感：点击打开监控面板"
        }
        // 菜单栏文字随温度更新
        Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            self?.updateTitle()
        }
        updateTitle()
        if UserDefaults.standard.bool(forKey: "ThermalWatchOpenSensorOverview") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                self?.showSensorOverviewHistory()
            }
        }
        if UserDefaults.standard.bool(forKey: "ThermalWatchOpenNetwork") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { [weak self] in
                self?.showNetworkWindow()
            }
        }
        if UserDefaults.standard.bool(forKey: "ThermalWatchOpenMemoryApps") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { [weak self] in
                self?.showMemoryAppsWindow()
            }
        }
        if UserDefaults.standard.bool(forKey: "ThermalWatchOpenAdapterHistory") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { [weak self] in
                self?.showUsageHistory(metric: .adapterPower)
            }
        }
    }

    func updateTitle() {
        guard let btn = statusItem.button else { return }
        statusItem.isVisible = true
        let s = monitor.snap
        // 降频上升沿 → 弹窗提醒（防抖：至少间隔 90s）
        if s.throttled && !wasThrottled && Date().timeIntervalSince(lastThrottleNotify) > 90 {
            showThrottleBanner(s)
            lastThrottleNotify = Date()
        }
        wasThrottled = s.throttled
        btn.imagePosition = .imageLeading
        btn.imageHugsTitle = true
        btn.imageScaling = .scaleProportionallyDown
        let titleFont = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
        btn.font = titleFont
        statusItem.length = NSStatusItem.variableLength

        // 标题拼装：中文标签用小字号(不占地方)、数字正常字号；段间可内联图片(柱子)
        let labelFont = NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .semibold)
        func appendSeg(_ full: NSMutableAttributedString, label: String, value: String, color: NSColor) {
            if full.length > 0 { full.append(NSAttributedString(string: " ", attributes: [.font: labelFont])) }
            if !label.isEmpty {
                full.append(NSAttributedString(string: label, attributes: [.font: labelFont, .foregroundColor: color]))
            }
            full.append(NSAttributedString(string: value, attributes: [.font: titleFont, .foregroundColor: color]))
        }
        func appendInlineImage(_ full: NSMutableAttributedString, _ image: NSImage) {
            if full.length > 0 { full.append(NSAttributedString(string: " ", attributes: [.font: labelFont])) }
            let attach = NSTextAttachment()
            attach.image = image
            attach.bounds = CGRect(x: 0, y: -3, width: image.size.width, height: image.size.height)
            full.append(NSAttributedString(attachment: attach))
        }
        // 内存三阶段：数字 + 颜色，方向统一(越大越吃紧)。① 充裕=占用%白色(低调)
        //   ② 压(黄)=压缩占比 ③ 换(红)=swap落盘量(GB)——只有出状况才上色+小标签
        func memStageParts() -> (label: String, value: String, color: NSColor) {
            let m = s.mem
            switch m.stage {
            case 3: return ("换", String(format: "%.1fG", m.swapUsed), .systemRed)
            case 2: return ("压", String(format: "%.0f%%", m.compressedPct), .systemYellow)
            default: return ("", String(format: "%.0f%%", m.occupancy), .labelColor)
            }
        }
        // 风扇没真正在转(怠速/停转)时不拼百分比，菜单栏只留温度/功耗等
        let fanPercentStr: String? = (!s.fans.isEmpty && s.fanSpinning) ? "\(s.fanDisplayPercent)%" : nil
        let heatPowerStr = s.displayedHeatPower.map { String(format: "%.0fW", $0) }

        let bars = AppDelegate.barsImage([
            (s.cpuUsage / 100, .systemBlue),
            (s.gpuUsage / 100, .systemGreen),
        ])
        let isNotchedDisplay = (btn.window?.screen ?? NSScreen.main)?.safeAreaInsets.top ?? 0 > 0

        // 14-inch/16-inch built-in displays have much less usable menu-bar width.
        // Keep the essential summary there so the whole status item stays visible.
        if isNotchedDisplay {
            if let icon = NSImage(systemSymbolName: "thermometer.medium", accessibilityDescription: "热感") {
                icon.isTemplate = true
                btn.image = icon
            }
            let compact = NSMutableAttributedString()
            let mem = memStageParts()
            appendSeg(compact, label: mem.label, value: mem.value, color: mem.color)
            appendInlineImage(compact, bars)
            if let p = heatPowerStr { appendSeg(compact, label: "", value: p, color: .labelColor) }
            if s.throttled { appendSeg(compact, label: "", value: "!", color: .systemRed) }
            btn.attributedTitle = compact
            return
        }

        // 菜单栏固定「综合」样式：内存%(最左) | CPU/GPU柱子(分隔) | 功耗 + 风扇% + 最热核温度
        btn.image = nil   // 柱子内联进标题、放中间当分隔
        let full = NSMutableAttributedString()
        // 1) 内存最左（绿=充裕=剩余量）
        let mem = memStageParts()
        appendSeg(full, label: mem.label, value: mem.value, color: mem.color)
        // 2) CPU 蓝 / GPU 绿 两根柱子，天然把左右两组隔开
        appendInlineImage(full, bars)
        // 3) 右组：功耗 / 风扇%(黄，满速时→紫色大写F) / 降频 / 最热核温度
        if let p = heatPowerStr { appendSeg(full, label: "", value: p, color: .labelColor) }
        if let f = fanPercentStr {
            if s.fanDisplayPercent >= 100 {
                appendSeg(full, label: "", value: "F", color: .systemPurple)   // 风扇满速
            } else {
                appendSeg(full, label: "", value: f, color: .systemYellow)
            }
        }
        if let d = s.frequencyDropText { appendSeg(full, label: "", value: d, color: .systemRed) }
        // 风扇在转(机器在发热)时才显示最热核温度；风扇不转=凉着，温度和风扇%一起省掉
        if s.fanSpinning, let t = s.coreTemp {
            let hotIsCPU = (s.cpuTemp ?? -1) >= (s.gpuTemp ?? -1)
            appendSeg(full, label: hotIsCPU ? "CPU" : "GPU", value: String(format: "%.0f°", t), color: tempNSColor(t))
        }
        btn.attributedTitle = full
    }

    // 降频时右上角弹出提示条（自绘悬浮窗，无需通知权限；不抢焦点、6秒自动消失）
    func showThrottleBanner(_ s: Snapshot) {
        var line = "已被降频（性能被限制）"
        if let fd = s.freqDrop {
            line = String(format: "已被降频 −%.0f%%，降到 %.2fGHz", fd.percent, fd.currentMHz / 1000)
        }
        let sub = s.coreTemp.map { String(format: "最热核 %.0f°（%@）", $0, (s.cpuTemp ?? -1) >= (s.gpuTemp ?? -1) ? "CPU" : "GPU") } ?? ""
        let hosting = NSHostingView(rootView: ThrottleBanner(title: line, sub: sub))
        hosting.frame = NSRect(x: 0, y: 0, width: 300, height: 76)
        let panel = NSPanel(contentRect: hosting.frame,
                            styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.contentView = hosting
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        if let screen = NSScreen.main {
            let vf = screen.visibleFrame
            panel.setFrameOrigin(NSPoint(x: vf.maxX - 300 - 14, y: vf.maxY - 76 - 10))
        }
        throttleBanner?.orderOut(nil)
        panel.orderFrontRegardless()
        throttleBanner = panel
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak panel] in
            panel?.orderOut(nil)
        }
    }

    // 画柱图：每个 (值0~1, 颜色) 一根柱子，柱高=值，背景留淡轨道作高低参照
    static func barsImage(_ bars: [(Double, NSColor)]) -> NSImage {
        let barW: CGFloat = 3.5, gap: CGFloat = 2.0, h: CGFloat = 15
        let w = CGFloat(bars.count) * barW + CGFloat(max(0, bars.count - 1)) * gap
        let img = NSImage(size: NSSize(width: w, height: h))
        img.lockFocus()
        for (i, b) in bars.enumerated() {
            let x = CGFloat(i) * (barW + gap)
            // 轨道（淡）
            NSColor.tertiaryLabelColor.withAlphaComponent(0.3).setFill()
            NSBezierPath(roundedRect: CGRect(x: x, y: 0, width: barW, height: h), xRadius: 1.2, yRadius: 1.2).fill()
            // 数值柱；0 就真的不画彩色柱，非零值才保留一点可见高度。
            let raw = max(0, min(1, b.0))
            let v = raw == 0 ? 0 : max(0.06, raw)
            b.1.setFill()
            NSBezierPath(roundedRect: CGRect(x: x, y: 0, width: barW, height: h * CGFloat(v)), xRadius: 1.2, yRadius: 1.2).fill()
        }
        img.unlockFocus()
        img.isTemplate = false
        return img
    }

    @objc func toggle() {
        if let window = dashboardWindow, window.isVisible {
            window.orderOut(nil)
        } else {
            showDashboardWindow()
        }
    }

    func showDashboardWindow() {
        monitor.refresh()

        if dashboardWindow == nil {
            let hosting = NSHostingController(rootView: RootView().environmentObject(monitor))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 430, height: 1180),
                                  styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
                                  backing: .buffered,
                                  defer: false)
            window.title = "热感"
            window.contentViewController = hosting
            window.isReleasedWhenClosed = false
            window.titlebarAppearsTransparent = true
            window.level = .floating
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            dashboardWindow = window
        }

        if let window = dashboardWindow, !window.isVisible {
            placeDashboardWindow(window)
        }
        NSApp.activate(ignoringOtherApps: true)
        dashboardWindow?.makeKeyAndOrderFront(nil)
        dashboardWindow?.orderFrontRegardless()
    }

    func showUsageHistory(metric: UsageMetric) {
        monitor.refresh()
        let historyTitle = metric == .adapterPower && monitor.snap.usingBatteryPower ? "电池放电历史" : metric.historyTitle

        if usageHistoryWindows[metric] == nil {
            let hosting = NSHostingController(rootView: UsageHistoryView(mon: monitor, metric: metric))
            let size = usageHistoryWindowSize(for: metric)
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: size.width, height: size.height),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                  backing: .buffered,
                                  defer: false)
            window.title = historyTitle
            window.contentViewController = hosting
            window.isReleasedWhenClosed = false
            window.minSize = metric == .adapterPower ? NSSize(width: 720, height: 500) : NSSize(width: 540, height: 340)
            window.level = .floating
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            usageHistoryWindows[metric] = window
        }

        if let window = usageHistoryWindows[metric], !window.isVisible {
            placeUsageHistoryWindow(window, metric: metric)
        }
        usageHistoryWindows[metric]?.title = historyTitle
        NSApp.activate(ignoringOtherApps: true)
        usageHistoryWindows[metric]?.makeKeyAndOrderFront(nil)
        usageHistoryWindows[metric]?.orderFrontRegardless()
    }

    func showSensorOverviewHistory() {
        monitor.refresh()

        if sensorOverviewWindow == nil {
            let hosting = NSHostingController(rootView: SensorOverviewView(mon: monitor))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 520),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                  backing: .buffered,
                                  defer: false)
            window.title = "五项传感器历史"
            window.contentViewController = hosting
            window.isReleasedWhenClosed = false
            window.minSize = NSSize(width: 680, height: 430)
            window.level = .floating
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            sensorOverviewWindow = window
        }

        if let window = sensorOverviewWindow, !window.isVisible {
            placeSensorOverviewWindow(window)
        }
        NSApp.activate(ignoringOtherApps: true)
        sensorOverviewWindow?.makeKeyAndOrderFront(nil)
        sensorOverviewWindow?.orderFrontRegardless()
    }

    func showNetworkWindow() {
        monitor.refresh()

        if networkWindow == nil {
            let hosting = NSHostingController(rootView: NetworkHistoryView(mon: monitor))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1120, height: 880),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                  backing: .buffered,
                                  defer: false)
            window.title = "网络"
            window.contentViewController = hosting
            window.isReleasedWhenClosed = false
            window.minSize = NSSize(width: 960, height: 720)
            window.level = .floating
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            networkWindow = window
        }

        if let window = networkWindow, !window.isVisible {
            placeNetworkWindow(window)
        }
        NSApp.activate(ignoringOtherApps: true)
        networkWindow?.makeKeyAndOrderFront(nil)
        networkWindow?.orderFrontRegardless()
    }

    func showMemoryAppsWindow() {
        monitor.refresh()

        if memoryAppsWindow == nil {
            let hosting = NSHostingController(rootView: MemoryAppsView())
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 820, height: 680),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                  backing: .buffered,
                                  defer: false)
            window.title = "应用内存"
            window.contentViewController = hosting
            window.isReleasedWhenClosed = false
            window.minSize = NSSize(width: 700, height: 520)
            window.level = .floating
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            memoryAppsWindow = window
        }

        if let window = memoryAppsWindow, !window.isVisible {
            placeMemoryAppsWindow(window)
        }
        if memoryAppsWindow?.isMiniaturized == true {
            memoryAppsWindow?.deminiaturize(nil)
        }
        NSApp.activate(ignoringOtherApps: true)
        memoryAppsWindow?.makeKeyAndOrderFront(nil)
        memoryAppsWindow?.orderFrontRegardless()
    }

    func showDiskUsageWindow() {
        monitor.refresh()

        if diskUsageWindow == nil {
            let hosting = NSHostingController(rootView: DiskUsageDetailView(mon: monitor))
            hosting.view.frame = NSRect(x: 0, y: 0, width: 900, height: 660)
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 940, height: 700),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                  backing: .buffered,
                                  defer: false)
            window.title = "SSD 占用详情"
            window.contentViewController = hosting
            window.isReleasedWhenClosed = false
            window.minSize = NSSize(width: 760, height: 520)
            window.maxSize = NSSize(width: 1180, height: 820)
            window.level = .floating
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            diskUsageWindow = window
        }

        if let window = diskUsageWindow {
            placeDiskUsageWindow(window)
        }
        if diskUsageWindow?.isMiniaturized == true {
            diskUsageWindow?.deminiaturize(nil)
        }
        NSApp.activate(ignoringOtherApps: true)
        diskUsageWindow?.makeKeyAndOrderFront(nil)
        diskUsageWindow?.orderFrontRegardless()
        if let window = diskUsageWindow {
            placeDiskUsageWindow(window)
        }
    }

    func placeUsageHistoryWindow(_ window: NSWindow, metric: UsageMetric) {
        let screen = NSScreen.main ?? screenContainingMouse() ?? statusItem.button?.window?.screen
        guard let vf = screen?.visibleFrame else {
            window.center()
            return
        }
        let size = usageHistoryWindowSize(for: metric)
        let margin: CGFloat = 26
        let stagger: CGFloat = metric == .cpu ? 0 : 34
        let x = max(vf.minX + margin, vf.maxX - size.width - margin - stagger)
        let y = max(vf.minY + margin, vf.maxY - size.height - margin - stagger)
        window.setFrame(NSRect(origin: NSPoint(x: x, y: y), size: size), display: true)
    }

    func usageHistoryWindowSize(for metric: UsageMetric) -> NSSize {
        metric == .adapterPower ? NSSize(width: 820, height: 560) : NSSize(width: 680, height: 430)
    }

    func placeSensorOverviewWindow(_ window: NSWindow) {
        let screen = NSScreen.main ?? screenContainingMouse() ?? statusItem.button?.window?.screen
        guard let vf = screen?.visibleFrame else {
            window.center()
            return
        }
        let size = NSSize(width: 800, height: 520)
        let margin: CGFloat = 26
        let x = max(vf.minX + margin, vf.maxX - size.width - margin)
        let y = max(vf.minY + margin, vf.maxY - size.height - margin)
        window.setFrame(NSRect(origin: NSPoint(x: x, y: y), size: size), display: true)
    }

    func placeNetworkWindow(_ window: NSWindow) {
        let screen = NSScreen.main ?? screenContainingMouse() ?? statusItem.button?.window?.screen
        guard let vf = screen?.visibleFrame else {
            window.center()
            return
        }
        let size = NSSize(width: 1120, height: 880)
        let margin: CGFloat = 26
        let x = max(vf.minX + margin, vf.maxX - size.width - margin)
        let y = max(vf.minY + margin, vf.maxY - size.height - margin)
        window.setFrame(NSRect(origin: NSPoint(x: x, y: y), size: size), display: true)
    }

    func placeMemoryAppsWindow(_ window: NSWindow) {
        let screen = NSScreen.main ?? screenContainingMouse() ?? statusItem.button?.window?.screen
        guard let vf = screen?.visibleFrame else {
            window.center()
            return
        }
        let size = NSSize(width: 820, height: 680)
        let margin: CGFloat = 26
        let x = max(vf.minX + margin, vf.maxX - size.width - margin)
        let y = max(vf.minY + margin, vf.maxY - size.height - margin)
        window.setFrame(NSRect(origin: NSPoint(x: x, y: y), size: size), display: true)
    }

    func placeDiskUsageWindow(_ window: NSWindow) {
        let screen = NSScreen.main ?? screenContainingMouse() ?? statusItem.button?.window?.screen
        guard let vf = screen?.visibleFrame else {
            window.center()
            return
        }
        let margin: CGFloat = 26
        let size = NSSize(width: min(940, max(760, vf.width - margin * 2)),
                          height: min(700, max(520, vf.height - margin * 2)))
        let x = max(vf.minX + margin, vf.maxX - size.width - margin)
        let y = max(vf.minY + margin, vf.maxY - size.height - margin)
        window.setFrame(NSRect(origin: NSPoint(x: x, y: y), size: size), display: true)
    }

    func placeDashboardWindow(_ window: NSWindow) {
        let screen = NSScreen.main ?? screenContainingMouse() ?? statusItem.button?.window?.screen
        guard let vf = screen?.visibleFrame else {
            window.center()
            return
        }
        let margin: CGFloat = 8
        let size = NSSize(width: 430, height: min(1180, max(840, vf.height - margin * 2)))
        let x = max(vf.minX + margin, vf.maxX - size.width - margin)
        let y = max(vf.minY + margin, vf.maxY - size.height - margin)
        window.setFrame(NSRect(origin: NSPoint(x: x, y: y), size: size), display: true)
    }

    func screenContainingMouse() -> NSScreen? {
        let p = NSEvent.mouseLocation
        return NSScreen.screens.first { $0.frame.contains(p) }
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
