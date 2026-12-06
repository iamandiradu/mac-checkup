import XCTest
import CheckupCore
@testable import SoftwareFeature

final class LeftoversTests: XCTestCase {
    override class func setUp() { TestSupport.useTemporaryDataFolder() }

    let home = URL(fileURLWithPath: "/Users/tester")

    func testCandidatesNeverIncludeSharedRoots() {
        let c = Leftovers.candidates(bundleID: "com.foo", name: "Foo", home: home).map(\.path)
        XCTAssertFalse(c.isEmpty)
        let roots = Leftovers.sharedRoots(home: home)
        for p in c { XCTAssertFalse(roots.contains(p), "shared root proposed: \(p)") }
        XCTAssertFalse(c.contains("/Users/tester/Library/Caches"))
        XCTAssertTrue(c.contains("/Users/tester/Library/Caches/com.foo"))
        XCTAssertTrue(c.contains("/Users/tester/Library/Preferences/com.foo.plist"))
        XCTAssertTrue(c.contains("/Users/tester/Library/Application Support/Foo"))
        XCTAssertTrue(c.contains("/Users/tester/Library/Saved Application State/com.foo.savedState"))
        XCTAssertTrue(c.contains("/Users/tester/Library/Containers/com.foo"))
        XCTAssertEqual(Set(c).count, c.count, "no duplicates")
    }

    func testEmptyIdentityGivesNothingUnsafe() {
        let c = Leftovers.candidates(bundleID: "", name: "", home: home)
        XCTAssertTrue(c.isEmpty)
    }

    func testIsSafeRejectsPrefixCollisions() {
        let foobar = home.appendingPathComponent("Library/Caches/com.foobar")
        XCTAssertFalse(Leftovers.isSafe(foobar, bundleID: "com.foo", home: home))
        XCTAssertTrue(Leftovers.isSafe(home.appendingPathComponent("Library/Caches/com.foo"), bundleID: "com.foo", home: home))
        XCTAssertFalse(Leftovers.isSafe(home.appendingPathComponent("Library/Preferences/com.foobar.plist"), bundleID: "com.foo", home: home))
    }

    func testIsSafeRejectsRootsSystemAndApple() {
        XCTAssertFalse(Leftovers.isSafe(home.appendingPathComponent("Library/Caches"), bundleID: "com.foo", home: home))
        XCTAssertFalse(Leftovers.isSafe(home.appendingPathComponent("Library"), bundleID: "com.foo", home: home))
        XCTAssertFalse(Leftovers.isSafe(URL(fileURLWithPath: "/System/Library/com.foo"), bundleID: "com.foo", home: home))
        XCTAssertFalse(Leftovers.isSafe(home.appendingPathComponent("Library/Caches/com.apple.Safari"), bundleID: "com.apple.Safari", home: home))
        XCTAssertFalse(Leftovers.isSafe(URL(fileURLWithPath: "/Library/Application Support"), bundleID: "com.foo", home: home, name: "Application Support"))
    }

    func testNameMatchesOnlyInsideKnownDataFolders() {
        let ok = home.appendingPathComponent("Library/Application Support/Foo")
        XCTAssertTrue(Leftovers.isSafe(ok, bundleID: "com.foo", home: home, name: "Foo"))
        let elsewhere = home.appendingPathComponent("Documents/Foo")
        XCTAssertFalse(Leftovers.isSafe(elsewhere, bundleID: "com.foo", home: home, name: "Foo"))
        // Names shorter than 3 characters are too generic.
        XCTAssertFalse(Leftovers.isSafe(home.appendingPathComponent("Library/Application Support/Go"), bundleID: "", home: home, name: "Go"))
    }

    func testGroupContainersNeedTeamAndLaunchAgentsNeedVerification() {
        let gc = home.appendingPathComponent("Library/Group Containers/ABCDE12345.com.foo.shared")
        XCTAssertFalse(Leftovers.isSafe(gc, bundleID: "com.foo", home: home))
        XCTAssertTrue(Leftovers.isSafe(gc, bundleID: "com.foo", home: home, teamID: "ABCDE12345"))
        XCTAssertFalse(Leftovers.isSafe(home.appendingPathComponent("Library/Group Containers/ABCDE12345"), bundleID: "com.foo", home: home, teamID: "ABCDE12345"))
        let agent = home.appendingPathComponent("Library/LaunchAgents/com.other.helper.plist")
        XCTAssertFalse(Leftovers.isSafe(agent, bundleID: "com.foo", home: home))
        XCTAssertTrue(Leftovers.isSafe(agent, bundleID: "com.foo", home: home, verifiedAgents: [agent.path]))
        XCTAssertTrue(Leftovers.isSafe(home.appendingPathComponent("Library/LaunchAgents/com.foo.plist"), bundleID: "com.foo", home: home))
    }

    func testByHostAndHelperTools() {
        let byHost = home.appendingPathComponent("Library/Preferences/ByHost/com.foo.0123ABCD-1111-2222-3333-444455556666.plist")
        XCTAssertTrue(Leftovers.isSafe(byHost, bundleID: "com.foo", home: home))
        let byHostOther = home.appendingPathComponent("Library/Preferences/ByHost/com.foo.bar.plist")
        XCTAssertFalse(Leftovers.isSafe(byHostOther, bundleID: "com.foo", home: home))
        XCTAssertTrue(Leftovers.isSafe(URL(fileURLWithPath: "/Library/PrivilegedHelperTools/com.foo.helper"), bundleID: "com.foo", home: home))
        XCTAssertFalse(Leftovers.isSafe(URL(fileURLWithPath: "/Library/PrivilegedHelperTools/com.foobar.helper"), bundleID: "com.foo", home: home))
    }

    func testPackageReceipts() {
        let pkgs = "com.foo\ncom.foo.helper\ncom.foobar.pkg\ncom.apple.pkg.Core\n"
        XCTAssertEqual(PackageReceipts.matching(pkgs, bundleID: "com.foo"), ["com.foo", "com.foo.helper"])
        XCTAssertTrue(PackageReceipts.matching(pkgs, bundleID: "com.apple.Safari").isEmpty)
    }
}

final class AppModelTests: XCTestCase {
    override class func setUp() { TestSupport.useTemporaryDataFolder() }

    private func app(_ name: String = "Foo", arch: AppArch = .appleSilicon, source: AppSource = .identified,
                     lastUsed: Date? = nil, size: UInt64? = nil, system: Bool = false) -> InstalledApp {
        InstalledApp(id: "/Applications/\(name).app", name: name, bundleID: "com.example.\(name.lowercased())", version: "1.0",
                     sizeBytes: size, arch: arch, source: source, lastUsed: lastUsed, installed: nil, isSystem: system)
    }

    func testMachOThinArm64() {
        var b = [UInt8](repeating: 0, count: 32)
        b[0] = 0xCF; b[1] = 0xFA; b[2] = 0xED; b[3] = 0xFE      // MH_MAGIC_64 little endian
        b[4] = 0x0C; b[5] = 0x00; b[6] = 0x00; b[7] = 0x01      // CPU_TYPE_ARM64
        let t = MachOArch.cpuTypes(Data(b))
        XCTAssertEqual(t, [MachOArch.cpuARM64])
        XCTAssertEqual(MachOArch.arch(cpuTypes: t), .appleSilicon)
    }

    func testMachOFatUniversal() {
        var b = [UInt8](repeating: 0, count: 64)
        b[0] = 0xCA; b[1] = 0xFE; b[2] = 0xBA; b[3] = 0xBE
        b[7] = 2
        // fat_arch 1 at offset 8: cputype x86_64 (big endian)
        b[8] = 0x01; b[9] = 0x00; b[10] = 0x00; b[11] = 0x07
        // fat_arch 2 at offset 28: cputype arm64
        b[28] = 0x01; b[29] = 0x00; b[30] = 0x00; b[31] = 0x0C
        let t = MachOArch.cpuTypes(Data(b))
        XCTAssertEqual(t, [MachOArch.cpuX86_64, MachOArch.cpuARM64])
        XCTAssertEqual(MachOArch.arch(cpuTypes: t), .universal)
    }

    func testMachOIntelAnd32BitAndGarbage() {
        XCTAssertEqual(MachOArch.arch(cpuTypes: [MachOArch.cpuX86_64]), .intel)
        XCTAssertEqual(MachOArch.arch(cpuTypes: [MachOArch.cpuX86]), .intel32)
        XCTAssertEqual(MachOArch.arch(cpuTypes: [], isIOS: true), .iOS)
        XCTAssertTrue(MachOArch.cpuTypes(Data("#!/bin/sh\necho".utf8)).isEmpty)
        XCTAssertTrue(MachOArch.cpuTypes(Data()).isEmpty)
    }

    func testMachOOfRealBinary() {
        // /bin/ls is a universal or arm64 binary on every Apple silicon Mac.
        let a = MachOArch.arch(executable: URL(fileURLWithPath: "/bin/ls"))
        XCTAssertTrue(a == .universal || a == .appleSilicon, "got \(a)")
    }

    func testInsight() {
        let now = Date()
        XCTAssertTrue(AppInsight.evaluate(app(), now: now).isEmpty)
        XCTAssertTrue(AppInsight.evaluate(app(arch: .intel), now: now).contains { $0.id.hasPrefix("soft.app.intel.") })
        XCTAssertEqual(AppInsight.evaluate(app(arch: .intel32), now: now).first?.severity, .warning)
        XCTAssertTrue(AppInsight.evaluate(app(source: .unsigned), now: now).contains { $0.id.hasPrefix("soft.app.unsigned.") })
        XCTAssertTrue(AppInsight.evaluate(app(lastUsed: now.addingTimeInterval(-200 * 86400)), now: now).contains { $0.id.hasPrefix("soft.app.unused.") })
        XCTAssertFalse(AppInsight.evaluate(app(lastUsed: now.addingTimeInterval(-100 * 86400)), now: now).contains { $0.id.hasPrefix("soft.app.unused.") })
        XCTAssertTrue(AppInsight.evaluate(app(size: 12_000_000_000), now: now).contains { $0.id.hasPrefix("soft.app.large.") })
        // System apps are never flagged as unsigned, unused or large.
        XCTAssertTrue(AppInsight.evaluate(app(source: .unsigned, lastUsed: .distantPast, size: 20_000_000_000, system: true), now: now).isEmpty)
    }

    func testUnusedNeedsAKnownDate() {
        let now = Date()
        XCTAssertFalse(AppInsight.isUnused(app(lastUsed: nil), now: now))
        XCTAssertTrue(AppInsight.isUnused(app(lastUsed: now.addingTimeInterval(-91 * 86400)), now: now))
        XCTAssertFalse(AppInsight.isUnused(app(lastUsed: now.addingTimeInterval(-89 * 86400)), now: now))
    }

    func testUnwantedHintAndSource() {
        XCTAssertTrue(AppInsight.looksUnwanted(app("MacKeeper")))
        XCTAssertFalse(AppInsight.looksUnwanted(app("Safari", system: true)))
        XCTAssertFalse(AppInsight.looksUnwanted(app("Pages")))
        XCTAssertEqual(AppScanner.source(hasReceipt: true, signature: .developerID, system: false), .appStore)
        XCTAssertEqual(AppScanner.source(hasReceipt: false, signature: .adHoc, system: false), .unsigned)
        XCTAssertEqual(AppScanner.source(hasReceipt: false, signature: .developerID, system: false), .identified)
        XCTAssertEqual(AppScanner.source(hasReceipt: false, signature: .unsigned, system: true), .apple)
    }

    func testUninstallerNamesAndCopyright() {
        XCTAssertTrue(AppScanner.isUninstallerName("Uninstall Foo.app"))
        XCTAssertTrue(AppScanner.isUninstallerName("uninstall.sh"))
        XCTAssertFalse(AppScanner.isUninstallerName("Foo.app"))
        XCTAssertEqual(AppScanner.copyrightOwner("Copyright © 2020-2024 Example Ltd. All rights reserved."), "Example Ltd.")
    }

    func testSigningHelpers() {
        XCTAssertEqual(CodeSigning.developerName(leafSubject: "Developer ID Application: Example Ltd (ABCDE12345)"), "Example Ltd")
        XCTAssertEqual(CodeSigning.classify(leafSubject: "Developer ID Application: X (Y)", platform: 0), .developerID)
        XCTAssertEqual(CodeSigning.classify(leafSubject: "Apple Mac OS Application Signing", platform: 0), .appStore)
        XCTAssertEqual(CodeSigning.classify(leafSubject: "Software Signing", platform: 0), .apple)
        XCTAssertEqual(CodeSigning.parseSpctlSource("/A.app: accepted\nsource=Notarized Developer ID\n"), "Notarized Developer ID")
    }

    func testNotesStoreKeysAndDeletion() {
        let url = TestSupport.temporaryFile("notes-\(UUID().uuidString).json")
        let store = AppNotesStore(url: url)
        let a = app()
        store.set("  keep this  ", for: a)
        XCTAssertEqual(store.note(for: a), "keep this")
        XCTAssertEqual(AppNotesStore(url: url).note(for: a), "keep this", "persisted")
        store.set("", for: a)
        XCTAssertFalse(store.hasNote(a))
        XCTAssertEqual(AppNotesStore.key(bundleID: nil, name: "Foo", developer: "Acme"), "foo|acme")
    }
}

final class UpdatesTests: XCTestCase {
    override class func setUp() { TestSupport.useTemporaryDataFolder() }

    let outdatedJSON = """
    {"formulae":[],"casks":[
      {"name":"firefox","installed_versions":["120.0"],"current_version":"121.0"},
      {"name":"visual-studio-code","installed_versions":"1.84.0","current_version":"1.85.1"},
      {"name":"orphan","installed_versions":["1"],"current_version":"2"}
    ]}
    """
    let infoJSON = """
    {"casks":[
      {"token":"firefox","artifacts":[{"app":["Firefox.app"]},{"zap":[{"trash":["~/Library/x"]}]}]},
      {"token":"visual-studio-code","artifacts":[{"app":[{"target":"Visual Studio Code.app"}]}]}
    ]}
    """

    func testBrewParsing() {
        let o = BrewParser.outdated(Data(outdatedJSON.utf8))
        XCTAssertEqual(o.count, 3)
        XCTAssertEqual(o[0], BrewOutdatedCask(token: "firefox", installed: "120.0", current: "121.0"))
        XCTAssertEqual(o[1].installed, "1.84.0")
        let apps = BrewParser.caskApps(Data(infoJSON.utf8))
        XCTAssertEqual(apps["firefox"], ["Firefox.app"])
        XCTAssertEqual(apps["visual-studio-code"], ["Visual Studio Code.app"])
        XCTAssertTrue(BrewParser.outdated(Data("not json".utf8)).isEmpty)
    }

    func testBrewMatching() {
        func a(_ n: String) -> InstalledApp {
            InstalledApp(id: "/Applications/\(n).app", name: n, bundleID: nil, version: "1", sizeBytes: nil, arch: .appleSilicon,
                         source: .identified, lastUsed: nil, installed: nil, isSystem: false)
        }
        let m = BrewParser.match(BrewParser.outdated(Data(outdatedJSON.utf8)), caskApps: BrewParser.caskApps(Data(infoJSON.utf8)),
                                 apps: [a("Firefox"), a("Visual Studio Code")])
        XCTAssertEqual(m.count, 2)
        XCTAssertEqual(Set(m.compactMap(\.token)), ["firefox", "visual-studio-code"])
        XCTAssertEqual(m.first { $0.token == "firefox" }?.available, "121.0")
    }

    func testAppcast() {
        let xml = """
        <?xml version="1.0"?>
        <rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle" version="2.0"><channel>
        <item><title>1.1</title><sparkle:version>110</sparkle:version><sparkle:shortVersionString>1.1</sparkle:shortVersionString>
        <enclosure url="https://example.com/a-1.1.zip" sparkle:version="110"/></item>
        <item><title>1.2</title><enclosure url="https://example.com/a-1.2.zip" sparkle:version="120" sparkle:shortVersionString="1.2"/></item>
        </channel></rss>
        """
        let items = AppcastParser.parse(Data(xml.utf8))
        XCTAssertEqual(items.count, 2)
        let latest = AppcastParser.latest(items)
        XCTAssertEqual(latest?.version, "120")
        var app = InstalledApp(id: "/Applications/A.app", name: "A", bundleID: "x.a", version: "1.1", sizeBytes: nil, arch: .appleSilicon,
                               source: .identified, lastUsed: nil, installed: nil, isSystem: false)
        app.build = "110"
        XCTAssertEqual(UpdateChecker.compare(app: app, latest: latest!)?.available, "1.2")
        app.build = "120"; app.version = "1.2"
        XCTAssertNil(UpdateChecker.compare(app: app, latest: latest!))
        XCTAssertEqual(UpdateChecker.upgradeCommand(token: "firefox"), ["upgrade", "--cask", "firefox"])
    }
}
