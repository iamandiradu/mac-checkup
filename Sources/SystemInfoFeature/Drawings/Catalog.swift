import Foundation
import CoreGraphics
import CheckupCore

/// Original generic line-art drawings of Mac hardware (no Apple product imagery or logos).
/// Every drawing has a stable key used by the page, the report, the gallery and the tests.
public enum Catalog {
    public static let chipKey = "chip.m-series"
    public static let memoryKey = "memory.unified"
    public static let ssdKey = "ssd.apple-nand"
    public static let usbDiskKey = "disk.usb"
    public static let thunderboltDiskKey = "disk.thunderbolt"
    public static let displayBuiltInKey = "display.builtin"
    public static let displayExternalKey = "display.external"
    public static let batteryKey = "battery"
    public static let macKeys = ["mac.macbook-air", "mac.macbook-pro", "mac.mini", "mac.imac", "mac.studio", "mac.pro"]
    public static let peripheralKeys = ["peripheral.headphones", "peripheral.keyboard", "peripheral.mouse", "peripheral.camera"]

    public static var allKeys: [String] {
        macKeys + [chipKey, memoryKey, ssdKey, usbDiskKey, thunderboltDiskKey, displayBuiltInKey, displayExternalKey, batteryKey] + peripheralKeys
    }

    /// Computer drawing for a form factor (MachineInfo.FormFactor raw value).
    public static func machineKey(formFactor: String?) -> String {
        switch formFactor {
        case "macBookAir": return "mac.macbook-air"
        case "macBookPro": return "mac.macbook-pro"
        case "macMini": return "mac.mini"
        case "iMac": return "mac.imac"
        case "macStudio": return "mac.studio"
        case "macPro": return "mac.pro"
        default: return "mac.mini"
        }
    }

    /// Builds a drawing; the inventory personalises it (chip name, core counts, memory size, battery level).
    public static func illustration(_ key: String, inventory inv: HardwareInventory? = nil) -> Illustration {
        switch key {
        case "mac.macbook-air": return laptop(key: key, notch: false, thin: true)
        case "mac.macbook-pro": return laptop(key: key, notch: true, thin: false)
        case "mac.mini": return mini(key: key)
        case "mac.imac": return imac(key: key)
        case "mac.studio": return studio(key: key)
        case "mac.pro": return tower(key: key)
        case chipKey:
            let name = inv?.chip.name ?? MachineInfo.current.chipName
            return chip(name: ChipFacts.shortName(name), p: inv?.chip.performanceCores ?? MachineInfo.current.performanceCores,
                        e: inv?.chip.efficiencyCores ?? MachineInfo.current.efficiencyCores, gpu: inv?.chip.gpuCores ?? 10)
        case memoryKey:
            return memory(label: inv?.memory.totalBytes.map { Format.bytes($0) } ?? Format.bytes(MachineInfo.current.physicalMemoryBytes))
        case ssdKey: return ssd(key: key, label: "NAND", connector: nil)
        case usbDiskKey: return ssd(key: key, label: "USB", connector: .muted)
        case thunderboltDiskKey: return ssd(key: key, label: "TB", connector: .accent)
        case displayBuiltInKey: return display(key: key, builtIn: true)
        case displayExternalKey: return display(key: key, builtIn: false)
        case batteryKey:
            let health = inv?.battery?.healthPercent
            let role: Role = (inv?.battery?.needsService ?? false) || (health ?? 100) < 80 ? .warn : .ok
            return battery(level: (inv?.battery?.percent ?? 75) / 100, role: role)
        case "peripheral.headphones": return headphones()
        case "peripheral.keyboard": return keyboard()
        case "peripheral.mouse": return mouse()
        case "peripheral.camera": return camera()
        default: return Illustration(key: key, size: CGSize(width: 10, height: 10), shapes: [.rect(CGRect(x: 0, y: 0, width: 10, height: 10), radius: 2, fill: .muted)])
        }
    }

    // MARK: computers

    static func laptop(key: String, notch: Bool, thin: Bool) -> Illustration {
        var s: [ArtShape] = []
        // lid with screen
        s.append(.rect(CGRect(x: 30, y: 6, width: 180, height: 116), radius: 8, fill: .body, stroke: .edge))
        s.append(.rect(CGRect(x: 36, y: 12, width: 168, height: 104), radius: 4, fill: .screen))
        s.append(.rect(CGRect(x: 44, y: 22, width: 70, height: 6), radius: 3, fill: .screenGlow))
        s.append(.rect(CGRect(x: 44, y: 34, width: 110, height: 4), radius: 2, fill: .muted))
        s.append(.rect(CGRect(x: 44, y: 44, width: 90, height: 4), radius: 2, fill: .muted))
        if notch { s.append(.rect(CGRect(x: 110, y: 10, width: 20, height: 7), radius: 3, fill: .bodyDark)) }
        else { s.append(.ellipse(CGRect(x: 118, y: 13, width: 4, height: 4), fill: .bodyDark)) }
        // base
        let baseH: CGFloat = thin ? 7 : 10
        s.append(.polygon([CGPoint(x: 14, y: 122), CGPoint(x: 226, y: 122), CGPoint(x: 236, y: 122 + baseH), CGPoint(x: 4, y: 122 + baseH)], fill: .body, stroke: .edge))
        s.append(.rect(CGRect(x: 100, y: 122, width: 40, height: 3), radius: 1.5, fill: .bodyDark))
        return Illustration(key: key, size: CGSize(width: 240, height: 136), shapes: s)
    }

    static func mini(key: String) -> Illustration {
        var s: [ArtShape] = []
        s.append(.rect(CGRect(x: 20, y: 50, width: 200, height: 56), radius: 14, fill: .body, stroke: .edge))
        s.append(.rect(CGRect(x: 20, y: 98, width: 200, height: 8), radius: 4, fill: .bodyDark))
        s.append(.ellipse(CGRect(x: 40, y: 72, width: 5, height: 5), fill: .ok))
        for i in 0..<2 { s.append(.rect(CGRect(x: 150 + CGFloat(i) * 14, y: 70, width: 9, height: 9), radius: 2, fill: .bodyDark)) }
        s.append(.ellipse(CGRect(x: 184, y: 70, width: 9, height: 9), fill: .bodyDark))
        return Illustration(key: key, size: CGSize(width: 240, height: 120), shapes: s)
    }

    static func studio(key: String) -> Illustration {
        var s: [ArtShape] = []
        s.append(.rect(CGRect(x: 50, y: 20, width: 140, height: 96), radius: 16, fill: .body, stroke: .edge))
        s.append(.rect(CGRect(x: 50, y: 108, width: 140, height: 8), radius: 4, fill: .bodyDark))
        for i in 0..<2 { s.append(.rect(CGRect(x: 72 + CGFloat(i) * 16, y: 72, width: 10, height: 6), radius: 2, fill: .bodyDark)) }
        s.append(.rect(CGRect(x: 120, y: 72, width: 30, height: 4), radius: 2, fill: .bodyDark))
        s.append(.ellipse(CGRect(x: 166, y: 72, width: 5, height: 5), fill: .ok))
        return Illustration(key: key, size: CGSize(width: 240, height: 130), shapes: s)
    }

    static func imac(key: String) -> Illustration {
        var s: [ArtShape] = []
        s.append(.rect(CGRect(x: 30, y: 4, width: 180, height: 118), radius: 8, fill: .body, stroke: .edge))
        s.append(.rect(CGRect(x: 38, y: 10, width: 164, height: 92), radius: 3, fill: .screen))
        s.append(.rect(CGRect(x: 46, y: 20, width: 80, height: 6), radius: 3, fill: .screenGlow))
        s.append(.rect(CGRect(x: 46, y: 32, width: 120, height: 4), radius: 2, fill: .muted))
        s.append(.rect(CGRect(x: 30, y: 104, width: 180, height: 18), radius: 6, fill: .accent))
        s.append(.polygon([CGPoint(x: 104, y: 122), CGPoint(x: 136, y: 122), CGPoint(x: 140, y: 144), CGPoint(x: 100, y: 144)], fill: .bodyDark))
        s.append(.rect(CGRect(x: 88, y: 144, width: 64, height: 4), radius: 2, fill: .edge))
        return Illustration(key: key, size: CGSize(width: 240, height: 150), shapes: s)
    }

    static func tower(key: String) -> Illustration {
        var s: [ArtShape] = []
        s.append(.rect(CGRect(x: 70, y: 8, width: 100, height: 134), radius: 6, fill: .body, stroke: .edge))
        s.append(.rect(CGRect(x: 78, y: 4, width: 84, height: 8), radius: 4, fill: .bodyDark))
        for row in 0..<10 {
            for col in 0..<7 {
                s.append(.ellipse(CGRect(x: 82 + CGFloat(col) * 11.5, y: 20 + CGFloat(row) * 11.5, width: 6, height: 6), fill: .bodyDark))
            }
        }
        s.append(.rect(CGRect(x: 76, y: 142, width: 10, height: 6), radius: 2, fill: .edge))
        s.append(.rect(CGRect(x: 154, y: 142, width: 10, height: 6), radius: 2, fill: .edge))
        return Illustration(key: key, size: CGSize(width: 240, height: 150), shapes: s)
    }

    // MARK: chip

    /// SoC: substrate, lid, die with P-core and E-core clusters and a GPU area, memory packages beside it.
    static func chip(name: String, p: Int, e: Int, gpu: Int) -> Illustration {
        var s: [ArtShape] = []
        s.append(.rect(CGRect(x: 4, y: 4, width: 232, height: 152), radius: 10, fill: .substrate))
        // gold contacts along the edges
        for i in 0..<14 { s.append(.rect(CGRect(x: 14 + CGFloat(i) * 15.5, y: 148, width: 8, height: 4), radius: 1, fill: .gold)) }
        // memory packages on both sides
        for (x, y) in [(12.0, 22.0), (12.0, 88.0), (184.0, 22.0), (184.0, 88.0)] {
            s.append(.rect(CGRect(x: x, y: y, width: 44, height: 50), radius: 4, fill: .memoryChip, stroke: .edge, lineWidth: 0.5))
            s.append(.rect(CGRect(x: x + 6, y: y + 6, width: 32, height: 3), radius: 1, fill: .muted))
        }
        // die
        let die = CGRect(x: 64, y: 16, width: 112, height: 124)
        s.append(.rect(die, radius: 6, fill: .die, stroke: .lid, lineWidth: 1.5))
        // P cores (blue) on top, E cores (teal) below, GPU (violet) at the bottom
        func blocks(_ count: Int, role: Role, top: CGFloat, height: CGFloat) {
            guard count > 0 else { return }
            let cols = min(count, 6)
            let rows = Int(ceil(Double(count) / Double(cols)))
            let gap: CGFloat = 3
            let w = (die.width - 16 - CGFloat(cols - 1) * gap) / CGFloat(cols)
            let h = (height - CGFloat(rows - 1) * gap) / CGFloat(rows)
            for i in 0..<count {
                let r = i / cols, c = i % cols
                s.append(.rect(CGRect(x: die.minX + 8 + CGFloat(c) * (w + gap), y: top + CGFloat(r) * (h + gap), width: w, height: h), radius: 2, fill: role))
            }
        }
        blocks(max(p, 1), role: .dieCore, top: die.minY + 8, height: 36)
        blocks(e, role: .dieCoreE, top: die.minY + 50, height: 16)
        blocks(min(max(gpu, 1), 40), role: .gpu, top: die.minY + 72, height: 28)
        s.append(.text(name, center: CGPoint(x: die.midX, y: die.maxY - 12), size: 12, role: .labelOnDark, bold: true))
        return Illustration(key: chipKey, size: CGSize(width: 240, height: 160), shapes: s)
    }

    // MARK: memory, storage

    static func memory(label: String) -> Illustration {
        var s: [ArtShape] = []
        s.append(.rect(CGRect(x: 10, y: 20, width: 220, height: 80), radius: 8, fill: .substrate))
        for i in 0..<4 {
            s.append(.rect(CGRect(x: 22 + CGFloat(i) * 52, y: 32, width: 42, height: 56), radius: 4, fill: .memoryChip, stroke: .edge, lineWidth: 0.5))
        }
        s.append(.rect(CGRect(x: 80, y: 50, width: 80, height: 20), radius: 4, fill: .die))
        s.append(.text(label, center: CGPoint(x: 120, y: 60), size: 11, role: .labelOnDark, bold: true))
        return Illustration(key: memoryKey, size: CGSize(width: 240, height: 120), shapes: s)
    }

    static func ssd(key: String, label: String, connector: Role?) -> Illustration {
        var s: [ArtShape] = []
        if let connector {
            // external enclosure with cable
            s.append(.rect(CGRect(x: 40, y: 24, width: 150, height: 72), radius: 12, fill: .body, stroke: .edge))
            s.append(.rect(CGRect(x: 190, y: 54, width: 20, height: 12), radius: 3, fill: connector))
            s.append(.line(CGPoint(x: 210, y: 60), CGPoint(x: 236, y: 60), stroke: .edge, lineWidth: 3))
            s.append(.ellipse(CGRect(x: 54, y: 56, width: 6, height: 6), fill: .ok))
            s.append(.text(label, center: CGPoint(x: 120, y: 60), size: 14, role: .label, bold: true))
        } else {
            s.append(.rect(CGRect(x: 10, y: 36, width: 220, height: 48), radius: 4, fill: .substrate))
            for i in 0..<3 { s.append(.rect(CGRect(x: 60 + CGFloat(i) * 52, y: 44, width: 44, height: 32), radius: 3, fill: .memoryChip)) }
            s.append(.rect(CGRect(x: 18, y: 46, width: 34, height: 28), radius: 3, fill: .die))
            s.append(.text(label, center: CGPoint(x: 112, y: 60), size: 9, role: .labelOnDark, bold: true))
        }
        return Illustration(key: key, size: CGSize(width: 240, height: 120), shapes: s)
    }

    // MARK: displays, battery

    static func display(key: String, builtIn: Bool) -> Illustration {
        var s: [ArtShape] = []
        if builtIn {
            s.append(.rect(CGRect(x: 30, y: 10, width: 180, height: 110), radius: 8, fill: .body, stroke: .edge))
            s.append(.rect(CGRect(x: 36, y: 16, width: 168, height: 98), radius: 4, fill: .screen))
            s.append(.rect(CGRect(x: 110, y: 14, width: 20, height: 6), radius: 3, fill: .bodyDark))
        } else {
            s.append(.rect(CGRect(x: 20, y: 6, width: 200, height: 112), radius: 5, fill: .bodyDark, stroke: .edge))
            s.append(.rect(CGRect(x: 25, y: 11, width: 190, height: 102), radius: 2, fill: .screen))
            s.append(.rect(CGRect(x: 112, y: 118, width: 16, height: 18), fill: .edge))
            s.append(.rect(CGRect(x: 84, y: 134, width: 72, height: 5), radius: 2, fill: .edge))
        }
        s.append(.rect(CGRect(x: 50, y: 30, width: 80, height: 6), radius: 3, fill: .screenGlow))
        s.append(.rect(CGRect(x: 50, y: 44, width: 120, height: 4), radius: 2, fill: .muted))
        return Illustration(key: key, size: CGSize(width: 240, height: 140), shapes: s)
    }

    static func battery(level: Double, role: Role) -> Illustration {
        var s: [ArtShape] = []
        s.append(.rect(CGRect(x: 20, y: 30, width: 186, height: 70), radius: 12, fill: nil, stroke: .edge, lineWidth: 4))
        s.append(.rect(CGRect(x: 208, y: 52, width: 12, height: 26), radius: 4, fill: .edge))
        let w = max(6, 172 * CGFloat(min(1, max(0, level))))
        s.append(.rect(CGRect(x: 27, y: 37, width: w, height: 56), radius: 7, fill: role))
        return Illustration(key: batteryKey, size: CGSize(width: 240, height: 130), shapes: s)
    }

    // MARK: peripherals

    static func headphones() -> Illustration {
        var s: [ArtShape] = []
        s.append(.polygon([CGPoint(x: 60, y: 90), CGPoint(x: 62, y: 46), CGPoint(x: 90, y: 20), CGPoint(x: 150, y: 20), CGPoint(x: 178, y: 46), CGPoint(x: 180, y: 90)], fill: nil, stroke: .edge, lineWidth: 6))
        s.append(.rect(CGRect(x: 46, y: 80, width: 34, height: 46), radius: 12, fill: .body, stroke: .edge))
        s.append(.rect(CGRect(x: 160, y: 80, width: 34, height: 46), radius: 12, fill: .body, stroke: .edge))
        return Illustration(key: "peripheral.headphones", size: CGSize(width: 240, height: 140), shapes: s)
    }

    static func keyboard() -> Illustration {
        var s: [ArtShape] = [.rect(CGRect(x: 10, y: 30, width: 220, height: 80), radius: 8, fill: .body, stroke: .edge)]
        for row in 0..<4 {
            for col in 0..<12 {
                s.append(.rect(CGRect(x: 18 + CGFloat(col) * 17.5, y: 38 + CGFloat(row) * 16, width: 14, height: 12), radius: 2, fill: .bodyDark))
            }
        }
        return Illustration(key: "peripheral.keyboard", size: CGSize(width: 240, height: 140), shapes: s)
    }

    static func mouse() -> Illustration {
        let s: [ArtShape] = [
            .rect(CGRect(x: 90, y: 16, width: 60, height: 108), radius: 30, fill: .body, stroke: .edge),
            .line(CGPoint(x: 120, y: 18), CGPoint(x: 120, y: 56), stroke: .edge),
        ]
        return Illustration(key: "peripheral.mouse", size: CGSize(width: 240, height: 140), shapes: s)
    }

    static func camera() -> Illustration {
        let s: [ArtShape] = [
            .rect(CGRect(x: 70, y: 30, width: 100, height: 60), radius: 20, fill: .body, stroke: .edge),
            .ellipse(CGRect(x: 100, y: 40, width: 40, height: 40), fill: .screen, stroke: .edge),
            .ellipse(CGRect(x: 112, y: 52, width: 16, height: 16), fill: .screenGlow),
            .rect(CGRect(x: 112, y: 90, width: 16, height: 20), fill: .edge),
            .rect(CGRect(x: 90, y: 108, width: 60, height: 6), radius: 3, fill: .edge),
        ]
        return Illustration(key: "peripheral.camera", size: CGSize(width: 240, height: 130), shapes: s)
    }
}
