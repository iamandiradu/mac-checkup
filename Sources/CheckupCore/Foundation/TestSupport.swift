import Foundation

/// The core target's own resource bundle (language packs).
public enum CoreResources {
    public static let bundle: Bundle = .module
}

/// Helpers for unit tests of core and feature modules.
public enum TestSupport {
    /// Points the data folder at a fresh temporary directory so tests never touch the user's real data.
    /// Call from `override class func setUp()` of EVERY XCTestCase (it must run before the first AppPaths access).
    public static func useTemporaryDataFolder() {
        guard ProcessInfo.processInfo.environment["MACCHECKUP_DATA_DIR"] == nil else { return }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("maccheckup-tests-\(ProcessInfo.processInfo.processIdentifier)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        setenv("MACCHECKUP_DATA_DIR", dir.path, 1)
    }

    /// A unique temporary file URL inside the test data folder.
    public static func temporaryFile(_ name: String) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("maccheckup-\(UUID().uuidString)-\(name)")
    }
}
