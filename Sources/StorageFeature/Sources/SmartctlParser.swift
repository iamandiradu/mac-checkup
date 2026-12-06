import Foundation

/// Pure parser for `smartctl -a -j` JSON (smartmontools 7.x): NVMe health log and ATA attribute tables.
public enum SmartctlParser {

    public static func parse(_ json: Data) -> SmartData? {
        guard let root = try? JSONSerialization.jsonObject(with: json) as? [String: Any] else { return nil }
        let nvmeLog = root["nvme_smart_health_information_log"] as? [String: Any]
        let ataTable = (root["ata_smart_attributes"] as? [String: Any])?["table"] as? [[String: Any]]
        let passed = (root["smart_status"] as? [String: Any])?["passed"] as? Bool
        if nvmeLog == nil && ataTable == nil && passed == nil {
            return nil
        }
        var s = SmartData(source: .smartctl)
        let proto = ((root["device"] as? [String: Any])?["protocol"] as? String ?? "").lowercased()
        s.isNVMe = nvmeLog != nil || proto == "nvme"
        s.overallOK = passed
        s.model = root["model_name"] as? String
        s.serial = root["serial_number"] as? String
        s.firmware = root["firmware_version"] as? String
        s.nvmeVersion = (root["nvme_version"] as? [String: Any])?["string"] as? String
        if let t = (root["temperature"] as? [String: Any])?["current"].flatMap(num) { s.temperatureC = t }
        if let h = (root["power_on_time"] as? [String: Any])?["hours"].flatMap(num) { s.powerOnHours = h }
        if let c = root["power_cycle_count"].flatMap(num) { s.powerCycles = c }

        if let n = nvmeLog {
            s.criticalWarning = n["critical_warning"].flatMap(num).map { Int($0) }
            if let t = n["temperature"].flatMap(num) { s.temperatureC = t }
            s.availableSparePercent = n["available_spare"].flatMap(num)
            s.spareThresholdPercent = n["available_spare_threshold"].flatMap(num)
            s.percentageUsed = n["percentage_used"].flatMap(num)
            s.dataReadBytes = n["data_units_read"].flatMap(num).map { $0 * 512_000 }
            s.dataWrittenBytes = n["data_units_written"].flatMap(num).map { $0 * 512_000 }
            s.hostReadCommands = n["host_reads"].flatMap(num)
            s.hostWriteCommands = n["host_writes"].flatMap(num)
            s.controllerBusyMinutes = n["controller_busy_time"].flatMap(num)
            s.powerCycles = n["power_cycles"].flatMap(num) ?? s.powerCycles
            s.powerOnHours = n["power_on_hours"].flatMap(num) ?? s.powerOnHours
            s.unsafeShutdowns = n["unsafe_shutdowns"].flatMap(num)
            s.mediaErrors = n["media_errors"].flatMap(num)
            s.errorLogEntries = n["num_err_log_entries"].flatMap(num)
            s.warningTempMinutes = n["warning_temp_time"].flatMap(num)
            s.criticalTempMinutes = n["critical_comp_time"].flatMap(num)
            if let tc = n["thermal_temp1_transition_count"].flatMap(num) { s.throttleLightCount = tc }
            if let tc = n["thermal_temp2_transition_count"].flatMap(num) { s.throttleHeavyCount = tc }
        }
        if let table = (root["nvme_error_information_log"] as? [String: Any])?["table"] as? [[String: Any]] {
            let entries: [NVMeErrorEntry] = table.compactMap { e in
                guard let count = e["error_count"].flatMap(num), count > 0 else { return nil }
                let st = e["status_field"] as? [String: Any]
                let lba = (e["lba"] as? [String: Any])?["value"].flatMap(num) ?? e["lba"].flatMap(num)
                let ns = e["nsid"].flatMap(num)
                return NVMeErrorEntry(errorCount: UInt64(count), submissionQueue: Int(e["submission_queue_id"].flatMap(num) ?? 0),
                                      commandID: Int(e["command_id"].flatMap(num) ?? 0),
                                      statusCodeType: Int(st?["status_code_type"].flatMap(num) ?? 0), statusCode: Int(st?["status_code"].flatMap(num) ?? 0),
                                      lba: lba.flatMap { $0 > 0 ? UInt64($0) : nil }, namespace: ns.flatMap { $0 > 0 && $0 < 0xFFFF_FFFF ? Int($0) : nil })
            }
            s.errorLog = entries.sorted { $0.errorCount > $1.errorCount }
        }
        if let table = ataTable {
            s.attributes = table.compactMap { a in
                guard let id = a["id"].flatMap(num) else { return nil }
                let raw = a["raw"] as? [String: Any]
                let wf = a["when_failed"] as? String
                return SmartAttribute(id: Int(id), name: a["name"] as? String ?? "Unknown_Attribute",
                                      value: a["value"].flatMap(num).map { Int($0) }, worst: a["worst"].flatMap(num).map { Int($0) },
                                      threshold: a["thresh"].flatMap(num).map { Int($0) }, raw: Int64(raw?["value"].flatMap(num) ?? 0),
                                      rawString: raw?["string"] as? String, whenFailed: (wf?.isEmpty ?? true) ? nil : wf)
            }
            if s.temperatureC == nil, let t = s.attribute(0xC2) ?? s.attribute(0xBE) { s.temperatureC = Double(t.raw & 0xFF) }
            if s.powerOnHours == nil, let p = s.attribute(9) { s.powerOnHours = Double(p.raw) }
            if s.powerCycles == nil, let p = s.attribute(12) { s.powerCycles = Double(p.raw) }
            // Data written: LBAs written (0xF1) × logical sector size
            let sector = (root["logical_block_size"].flatMap(num)) ?? 512
            if let w = s.attribute(0xF1) { s.dataWrittenBytes = Double(w.raw) * sector }
            if let r = s.attribute(0xF2) { s.dataReadBytes = Double(r.raw) * sector }
            // SSD life left: 0xE7 / 0xB1 / 0xAD normalized value
            if let wear = s.attribute(0xE7) ?? s.attribute(0xB1) ?? s.attribute(0xAD), let v = wear.value, v > 0, v <= 100 {
                s.percentageUsed = Double(100 - v)
            }
        }
        s.selfTest = selfTest(root, nvme: s.isNVMe)
        if let msgs = (root["smartctl"] as? [String: Any])?["messages"] as? [[String: Any]] {
            let errs = msgs.filter { ($0["severity"] as? String) == "error" }.compactMap { $0["string"] as? String }
            if !errs.isEmpty { s.limitation = errs.joined(separator: " ") }
        }
        return s
    }

    /// Message smartctl gives when it cannot read the device (shown to the user verbatim behind a disclosure).
    public static func failureMessage(_ json: Data) -> String? {
        guard let root = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
              let msgs = (root["smartctl"] as? [String: Any])?["messages"] as? [[String: Any]] else { return nil }
        let s = msgs.compactMap { $0["string"] as? String }.joined(separator: " ")
        return s.isEmpty ? nil : s
    }

    static func selfTest(_ root: [String: Any], nvme: Bool) -> SelfTestInfo? {
        if nvme {
            let oacs = root["nvme_optional_admin_commands"] as? [String: Any]
            let log = root["nvme_self_test_log"] as? [String: Any]
            let supported = (oacs?["self_test"] as? Bool) ?? (log != nil)
            var info = SelfTestInfo(supported: supported)
            if let log {
                let op = (log["current_self_test_operation"] as? [String: Any])?["value"].flatMap(num) ?? 0
                info.running = op != 0
                if let pc = log["current_self_test_completion_percent"].flatMap(num) { info.percentRemaining = 100 - Int(pc) }
                if let first = (log["table"] as? [[String: Any]])?.first {
                    let r = first["self_test_result"] as? [String: Any]
                    info.lastResult = r?["string"] as? String
                    info.lastResultPassed = r?["value"].flatMap(num).map { $0 == 0 }
                    info.lastResultHours = first["power_on_hours"].flatMap(num).map { Int($0) }
                }
            }
            return info
        }
        guard let data = root["ata_smart_data"] as? [String: Any] else { return nil }
        let caps = data["capabilities"] as? [String: Any]
        var info = SelfTestInfo(supported: (caps?["self_tests_supported"] as? Bool) ?? false)
        if let st = (data["self_test"] as? [String: Any])?["status"] as? [String: Any] {
            let v = st["value"].flatMap(num) ?? 0
            info.running = Int(v) >> 4 == 0xF
            info.percentRemaining = st["remaining_percent"].flatMap(num).map { Int($0) }
        }
        if let first = ((root["ata_smart_self_test_log"] as? [String: Any])?["standard"] as? [String: Any])?["table"] as? [[String: Any]],
           let e = first.first {
            let st = e["status"] as? [String: Any]
            info.lastResult = st?["string"] as? String
            info.lastResultPassed = st?["passed"] as? Bool
            info.lastResultHours = e["lifetime_hours"].flatMap(num).map { Int($0) }
        }
        return info
    }

    static func num(_ v: Any) -> Double? {
        switch v {
        case let n as NSNumber: return n.doubleValue
        case let s as String: return Double(s)
        case let d as [String: Any]: return d["value"].flatMap(num)   // {"value": …, "string": …}
        default: return nil
        }
    }
}
