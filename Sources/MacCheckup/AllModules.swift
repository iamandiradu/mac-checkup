import CheckupCore
import DashboardFeature
import SystemInfoFeature
import ThermalFeature
import BenchmarkMemoryFeature
import StorageFeature
import PowerFeature
import NetworkFeature
import SoftwareFeature
import DiagnosticsFeature
import ShellFeature

/// The only place where the app references feature modules. Frozen after the scaffold.
enum AllModules {
    static let descriptors: [ModuleDescriptor] = [
        DashboardModule.descriptor,
        SystemInfoModule.descriptor,
        ThermalModule.descriptor,
        BenchmarkMemoryModule.descriptor,
        StorageModule.descriptor,
        PowerModule.descriptor,
        NetworkModule.descriptor,
        SoftwareModule.descriptor,
        DiagnosticsModule.descriptor,
        ShellModule.descriptor,
    ]
}
