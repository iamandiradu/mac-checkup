import SwiftUI
import CoreServices
import CheckupCore

/// What this session can do, and how to grant what is missing.
enum PermissionsProbe {
    enum Automation: Equatable { case granted, denied, notAsked, unknown }

    /// Maps the AEDeterminePermissionToAutomateTarget result. Pure.
    static func automationState(osStatus: OSStatus) -> Automation {
        switch osStatus {
        case 0: return .granted
        case -1743: return .denied          // errAEEventNotPermitted
        case -1744: return .notAsked        // errAEEventWouldRequireUserConsent
        default: return .unknown            // e.g. -600 procNotFound: target not running
        }
    }

    /// Checks (without prompting) whether Mac Checkup may send Apple events to an app.
    static func automation(bundleID: String) -> Automation {
        var desc = AEAddressDesc()
        let created: OSErr = bundleID.withCString { ptr in
            AECreateDesc(DescType(typeApplicationBundleID), ptr, Int(strlen(ptr)), &desc)
        }
        guard created == noErr else { return .unknown }
        defer { AEDisposeDesc(&desc) }
        let status = AEDeterminePermissionToAutomateTarget(&desc, AEEventClass(typeWildCard), AEEventID(typeWildCard), false)
        return automationState(osStatus: status)
    }
}

struct PermissionsBanner: View {
    @Environment(\.colorScheme) private var scheme
    @State private var finder: PermissionsProbe.Automation = .unknown
    @State private var events: PermissionsProbe.Automation = .unknown
    @State private var fda = false

    var body: some View {
        let palette = Palette.current(scheme)
        SectionCard(L.s("diag.perm.title", "Permissions"), subtitle: L.s("diag.perm.subtitle", "Mac Checkup never runs as root. It asks for your password only at the moment a change needs it, and shows the exact command first.")) {
            VStack(alignment: .leading, spacing: 8) {
                row(ok: CommandRunner.isAdminUser, title: L.s("diag.perm.admin", "Administrator account"),
                    yes: L.s("diag.perm.admin.yes", "Yes: the system log and system-wide crash reports can be read."),
                    no: L.s("diag.perm.admin.no", "No: the system log and system crash reports need an administrator account. Everything else works."),
                    action: nil, palette: palette)
                row(ok: fda, title: L.s("diag.perm.fda", "Full Disk Access (optional)"),
                    yes: L.s("diag.perm.fda.yes", "Granted: Trash size, iOS backups and backup details can be read."),
                    no: L.s("diag.perm.fda.no", "Not granted: a few sizes (Trash, iOS backups) stay unknown. Nothing else depends on it."),
                    action: SettingsPane.fullDiskAccess, palette: palette, optional: true)
                row(ok: finder == .granted, title: L.s("diag.perm.finder", "Automation: Finder"),
                    yes: L.s("diag.perm.granted", "Allowed."),
                    no: finder == .denied ? L.s("diag.perm.finder.denied", "Denied: emptying the Trash from Auto-Clean will not work.")
                                          : L.s("diag.perm.finder.ask", "macOS asks the first time Auto-Clean empties the Trash."),
                    action: finder == .denied ? SettingsPane.automation : nil, palette: palette, optional: finder != .denied)
                row(ok: events == .granted, title: L.s("diag.perm.events", "Automation: System Events"),
                    yes: L.s("diag.perm.granted", "Allowed."),
                    no: events == .denied ? L.s("diag.perm.events.denied", "Denied: the shutdown timer cannot shut down gracefully.")
                                          : L.s("diag.perm.events.ask", "macOS asks the first time the shutdown timer runs."),
                    action: events == .denied ? SettingsPane.automation : nil, palette: palette, optional: events != .denied)
                row(ok: true, title: L.s("diag.perm.appMgmt", "App Management"),
                    yes: L.s("diag.perm.appMgmt.x", "Needed only to uninstall other apps; macOS asks when it is needed."),
                    no: "", action: SettingsPane.appManagement, palette: palette, optional: true)
            }
        }
        .task {
            fda = Permissions.hasFullDiskAccess
            let (f, e) = await Task.detached { (PermissionsProbe.automation(bundleID: "com.apple.finder"), PermissionsProbe.automation(bundleID: "com.apple.systemevents")) }.value
            finder = f; events = e
        }
    }

    @ViewBuilder
    private func row(ok: Bool, title: String, yes: String, no: String, action: String?, palette: Palette, optional: Bool = false) -> some View {
        HStack(alignment: .top, spacing: 10) {
            StatusDot(ok ? .ok : (optional ? .info : .warning)).padding(.top, 5)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body.weight(.medium))
                Text(ok ? yes : no).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if let action, !ok {
                Button(L.s("core.openSettings", "Open System Settings")) { SettingsPane.open(action) }.controlSize(.small)
            }
        }
    }
}
