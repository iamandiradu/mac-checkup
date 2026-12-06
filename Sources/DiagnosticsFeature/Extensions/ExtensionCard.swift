import SwiftUI
import AppKit
import CheckupCore

/// Detail card for one extension.
struct ExtensionCard: View {
    var item: ExtensionItem
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        SectionCard(item.name) {
            VStack(alignment: .leading, spacing: 8) {
                HStack { StatusDot(item.severity); Text(item.statusText).font(.callout.weight(.medium)).fixedSize(horizontal: false, vertical: true) }
                    .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Palette.current(scheme).color(for: item.severity).opacity(0.12)))
                FactRow(L.s("diag.ext.type", "Type"), item.kindLabel)
                FactRow(L.s("diag.ext.bundle", "Identifier"), item.bundleID)
                FactRow(L.s("diag.ext.version", "Version"), item.version)
                FactRow(L.s("diag.ext.vendor", "Vendor"), [item.signer, item.teamID.map { "(\($0))" }].compactMap { $0 }.joined(separator: " "))
                FactRow(L.s("diag.ext.arch", "Made for"), item.architectures.isEmpty ? nil : item.architectures.joined(separator: ", "))
                FactRow(L.s("diag.ext.owner", "Installed by"), item.ownerApp ?? L.s("diag.ext.ownerUnknown", "Unknown – the app may have been removed"))
                FactRow(L.s("diag.ext.state", "macOS state"), item.rawState)
                if item.isProblem { Text(advice).font(.callout).fixedSize(horizontal: false, vertical: true) }
                Text(L.s("diag.ext.howRemove", "To remove it, use the vendor's uninstaller or drag the app that installed it to the Trash. macOS does not allow other apps to remove extensions."))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button(L.s("diag.search", "Search online")) { AppRouter.shared.searchOnline("macOS \(item.bundleID) \(item.name)") }
                    Button(L.s("diag.ext.copyID", "Copy ID")) { Pasteboard.copy(item.bundleID) }
                }
                HStack {
                    if let owner = item.ownerApp ?? item.path {
                        Button(L.s("diag.ext.reveal", "Show in Finder")) { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: owner)]) }
                    }
                    Button(L.s("diag.ext.loginItems", "Login Items & Extensions")) { SettingsPane.open(SettingsPane.loginItems) }
                }
            }
            .controlSize(.small)
        }
    }

    private var advice: String {
        switch item.status {
        case .waitingApproval: return L.s("diag.ext.adv.waiting", "Open Login Items & Extensions and allow it, or remove the app if you do not need it.")
        case .notLoaded: return L.s("diag.ext.adv.notLoaded", "Ask the vendor for a version built as a system extension. Loading old kernel extensions needs Reduced Security, which is not recommended.")
        case .intelOnly: return L.s("diag.ext.adv.intel", "Remove it and the app that installed it, or get an Apple silicon version from the vendor.")
        case .unsigned: return L.s("diag.ext.adv.unsigned", "Remove it unless you know exactly where it came from.")
        case .failed, .terminated, .disabled: return L.s("diag.ext.adv.failed", "Update or reinstall the app that installed it; a restart may be needed.")
        case .active: return ""
        }
    }
}

/// Detail card for one device.
struct DeviceCard: View {
    var device: DeviceInfo

    static func problemText(_ d: DeviceInfo) -> String {
        switch d.problem {
        case .overCurrent: return L.s("diag.dev.overCurrent", "Needs more power than the port gives. Use a powered hub or the device's own power supply.")
        case .linkError(let s): return L.s("diag.dev.link", "Connection problem: {0}. Try another cable or port.", s)
        case .noDriver: return L.s("diag.dev.noDriver", "No driver serves this device. It may need the vendor's app.")
        case nil: return L.s("diag.dev.ok", "Working normally.")
        }
    }

    var body: some View {
        SectionCard(device.name) {
            VStack(alignment: .leading, spacing: 8) {
                HStack { StatusDot(device.problem == nil ? .ok : .warning); Text(Self.problemText(device)).font(.callout).fixedSize(horizontal: false, vertical: true) }
                FactRow(L.s("diag.ext.vendor", "Vendor"), device.vendor)
                FactRow(L.s("diag.dev.ids", "Vendor:product ID"), device.vendorID.map { "\($0):\(device.productID ?? "?")" })
                FactRow(L.s("diag.dev.driver", "Driver"), device.driver)
                FactRow(L.s("diag.dev.power", "Power required / available"),
                        device.currentRequiredMA.map { "\($0) mA / \(device.currentAvailableMA.map(String.init) ?? "?") mA" })
                FactRow(L.s("diag.dev.detail", "Details"), device.detail)
                HStack {
                    Button(L.s("diag.search", "Search online")) { AppRouter.shared.searchOnline("macOS \(device.vendorID.map { "USB \($0):\(device.productID ?? "")" } ?? "") \(device.name)") }
                    if let v = device.vendorID { Button(L.s("diag.ext.copyID", "Copy ID")) { Pasteboard.copy("\(v):\(device.productID ?? "")") } }
                }.controlSize(.small)
            }
        }
    }
}
