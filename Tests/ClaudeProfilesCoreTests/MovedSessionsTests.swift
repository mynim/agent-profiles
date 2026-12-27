import Foundation
import Testing
import PlatformSupport
@testable import ClaudeProfilesCore

/// Shared history after Claude Desktop for Windows moved its data to
/// `Claude-Data`: sessions left in the old folders, and accounts known only
/// from Claude's sign-in. Runs on every system, with a fake %LOCALAPPDATA%.
final class MovedSessionsTests {
    let fm = FileManager.default
    let home: URL
    let pm: ProfileManager
    let code = "claude-code-sessions"
    let a1 = "11111111-1111-4111-8111-111111111111", o1 = "22222222-2222-4222-8222-222222222222"
    let a2 = "33333333-3333-4333-8333-333333333333", o2 = "44444444-4444-4444-8444-444444444444"

    init() throws {
        home = fm.temporaryDirectory.appendingPathComponent("moved-sessions-\(UUID().uuidString)")
        try fm.createDirectory(at: home, withIntermediateDirectories: true)
        pm = ProfileManager(home: home, localAppData: home.appendingPathComponent("AppData/Local"))
    }

    deinit { try? fm.removeItem(at: home) }

    var local: URL { home.appendingPathComponent("AppData/Local") }
    var claude: URL { local.appendingPathComponent("Claude-Data/claude_pzs8sxrjxfjjc") }
    var roaming: URL { PlatformPaths.appData(home: home) }

    func write(_ text: String, to url: URL) throws {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }
    func read(_ url: URL) -> String? { try? String(contentsOf: url, encoding: .utf8) }

    /// A sign-in without Cowork's cowork-enabled-cli-ops.json.
    func signIn(_ account: String, org: String?) throws {
        let dxt = org.map { #","dxt:allowlistLastUpdated:\#($0)":"2026-12-20T18:00:00.000Z""# } ?? ""
        try write(#"{"oauth:tokenCacheV2":"sealed","lastKnownAccountUuid":"\#(account)"\#(dxt)}"#,
                  to: claude.appendingPathComponent("config.json"))
    }

    func live(_ account: String, _ org: String) -> URL { claude.appendingPathComponent("\(code)/\(account)/\(org)") }

    func setUpTwoProfiles(orgsInConfig: Bool = true) throws {
        try signIn(a1, org: orgsInConfig ? o1 : nil)
        try write("s1", to: live(a1, o1).appendingPathComponent("local_1.json"))
        try pm.migrate(name: "main")
        try pm.createProfile(name: "work")
        try pm.switchTo(name: "work")
        try signIn(a2, org: orgsInConfig ? o2 : nil)
    }

    func switchAccount(_ name: String) throws {
        try pm.switchTo(name: name)
        try pm.enableSharedHistory(promoteActive: true)
    }

    @Test(arguments: [true, false]) func testAccountsWithoutCoworkFileSeeEverySession(orgsInConfig: Bool) throws {
        try setUpTwoProfiles(orgsInConfig: orgsInConfig)
        try write("s2", to: live(a2, o2).appendingPathComponent("local_2.json"))
        try pm.enableSharedHistory(promoteActive: true)

        for (name, account, org) in [("main", a1, o1), ("work", a2, o2)] {
            try switchAccount(name)
            #expect(!DirectoryLink.isLink(live(account, org))) // Claude won't save into a link
            #expect(read(live(account, org).appendingPathComponent("local_1.json")) == "s1")
            #expect(read(live(account, org).appendingPathComponent("local_2.json")) == "s2")
            #expect(pm.liveOrgState() == .master)
        }
    }

    @Test func testSignedInAccountWinsOverAnOldCoworkOwner() throws {
        try setUpTwoProfiles()
        try write(#"{"ownerAccountId":"\#(a1)"}"#, to: claude.appendingPathComponent("cowork-enabled-cli-ops.json"))
        try pm.enableSharedHistory(promoteActive: true)
        #expect(!DirectoryLink.isLink(live(a2, o2)))
        #expect(read(live(a2, o2).appendingPathComponent("local_1.json")) == "s1")
    }

    @Test func testSessionsLeftInOldFoldersJoinTheSharedList() throws {
        try setUpTwoProfiles()
        let packaged = local.appendingPathComponent("Packages/Claude_pzs8sxrjxfjjc/LocalCache/Roaming")
        let sources = [
            packaged.appendingPathComponent("Claude/\(code)/\(a1)/\(o1)/local_p.json"),
            packaged.appendingPathComponent("Claude-Profiles/x/\(code)/\(a2)/\(o2)/local_v.json"),
            roaming.appendingPathComponent("Claude-Profiles/old/\(code)/\(a1)/\(o1)/local_r.json"),
            roaming.appendingPathComponent("Claude-Profiles/_shared-sessions/\(code)/\(a1)/\(o1)/local_s.json"),
            local.appendingPathComponent("Claude-Data/anthropicpbc.claude_fnn82j28hfe8t/\(code)/\(a1)/\(o1)/local_f.json"),
        ]
        for source in sources { try write("old", to: source) }
        // An older copy of a session the list has.
        try write("stale", to: sources[2].deletingLastPathComponent().appendingPathComponent("local_1.json"))
        for n in 0..<5 { try write("old", to: sources[2].deletingLastPathComponent().appendingPathComponent("local_n\(n).json")) }

        try pm.enableSharedHistory(promoteActive: true)

        let list = live(a2, o2)
        for source in sources {
            #expect(read(list.appendingPathComponent(source.lastPathComponent)) == "old", "\(source.path)")
            #expect(read(source) == "old") // only read
        }
        #expect(read(list.appendingPathComponent("local_1.json")) == "s1")
        #expect(pm.liveOrgState() == .master)

        // A session deleted since does not come back at the next switch.
        try fm.removeItem(at: list.appendingPathComponent("local_p.json"))
        try switchAccount("main")
        #expect(read(live(a1, o1).appendingPathComponent("local_r.json")) == "old")
        #expect(read(live(a1, o1).appendingPathComponent("local_p.json")) == nil)
    }

    @Test func testDeletedSessionsAreNotImported() throws {
        try setUpTwoProfiles()
        try write("1", to: live(a2, o2).appendingPathComponent("deleted_gone"))
        let old = roaming.appendingPathComponent("Claude-Profiles/old/\(code)/\(a1)/\(o1)")
        try write("old", to: old.appendingPathComponent("local_gone.json"))
        try write("old", to: old.appendingPathComponent("local_kept.json"))
        try pm.enableSharedHistory(promoteActive: true)
        #expect(read(live(a2, o2).appendingPathComponent("local_gone.json")) == nil)
        #expect(read(live(a2, o2).appendingPathComponent("local_kept.json")) == "old")
    }

    @Test func testOldSessionsAreTheWholeListWhenThereIsNoOther() throws {
        try signIn(a1, org: o1)
        try pm.migrate(name: "main")
        try write("old", to: roaming.appendingPathComponent("Claude-Profiles/old/\(code)/\(a2)/\(o2)/local_9.json"))
        try pm.enableSharedHistory(promoteActive: true)
        #expect(!DirectoryLink.isLink(live(a1, o1)))
        #expect(read(live(a1, o1).appendingPathComponent("local_9.json")) == "old")
    }

    /// The whole move: three accounts, both session trees, sessions in every
    /// old and new place, and switches back and forth with new sessions made on
    /// the way. Each account must see every session, unchanged, after each switch.
    @Test func testEveryAccountSeesEverySessionThroughSwitches() throws {
        let accounts = [("main", a1, o1), ("work", a2, o2),
                        ("home", "55555555-5555-4555-8555-555555555555", "66666666-6666-4666-8666-666666666666")]
        let agent = "local-agent-mode-sessions"
        let packaged = local.appendingPathComponent("Packages/Claude_pzs8sxrjxfjjc/LocalCache/Roaming")
        let old = [packaged.appendingPathComponent("Claude"), packaged.appendingPathComponent("Claude-Profiles/x"),
                   roaming.appendingPathComponent("Claude"), roaming.appendingPathComponent("Claude-Profiles/old"),
                   roaming.appendingPathComponent("Claude-Profiles/_shared-sessions"),
                   roaming.appendingPathComponent("Claude-Profiles/_third-party/old"),
                   local.appendingPathComponent("Claude-Data/anthropicpbc.claude_fnn82j28hfe8t")]
        var expected: [String: [String: String]] = [code: [:], agent: [:]]
        var n = 0
        func add(_ count: Int, in dir: URL, _ account: String, _ org: String) throws {
            for tree in [code, agent] {
                for _ in 0..<count {
                    n += 1
                    let name = tree == code ? "local_\(n).json" : "local_\(n)/deep/audit.jsonl"
                    try write("session \(n)", to: dir.appendingPathComponent("\(tree)/\(account)/\(org)/\(name)"))
                    expected[tree]![name] = "session \(n)"
                }
            }
        }
        for (i, dir) in old.enumerated() {
            for (_, account, org) in accounts { try add(3 + i, in: dir, account, org) }
        }
        for (i, (name, account, org)) in accounts.enumerated() {
            if i > 0 { try pm.createProfile(name: name); try pm.switchTo(name: name) }
            try signIn(account, org: org)
            try add(5, in: claude, account, org)
            if i == 0 { try pm.migrate(name: name) }
        }
        try pm.enableSharedHistory(promoteActive: true)

        for i in 0..<9 {
            let (name, account, org) = accounts[i % 3]
            try switchAccount(name)
            for tree in [code, agent] {
                let dir = claude.appendingPathComponent("\(tree)/\(account)/\(org)")
                #expect(!DirectoryLink.isLink(dir))
                #expect(try fm.contentsOfDirectory(atPath: dir.path).count == expected[tree]!.count)
                let wrong = expected[tree]!.filter { read(dir.appendingPathComponent($0.key)) != $0.value }
                #expect(wrong.isEmpty, "\(name), \(tree): \(wrong.count) of \(expected[tree]!.count) missing")
            }
            #expect(pm.liveOrgState() == .master)
            try add(2, in: claude, account, org)
        }
        #expect(expected[code]!.count == 7 * 3 * 6 + 15 + 18)
    }

    #if !os(Windows)
    /// One file that can't be read must not keep the others out.
    @Test(.enabled(if: getuid() != 0)) func testUnreadableSessionDoesNotStopTheOthers() throws {
        try setUpTwoProfiles()
        let old = roaming.appendingPathComponent("Claude-Profiles/old/\(code)/\(a1)/\(o1)")
        for i in 0..<20 { try write("old", to: old.appendingPathComponent("local_u\(i).json")) }
        let bad = old.appendingPathComponent("local_u7.json").path
        try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: bad)
        try pm.enableSharedHistory(promoteActive: true)
        func arrived() throws -> [String] {
            try fm.contentsOfDirectory(atPath: live(a2, o2).path).filter { $0.contains("local_u") }
        }
        #expect(try arrived().count == 19)

        // Readable again (the program that held it closed): it joins at the next relink.
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: bad)
        try pm.enableSharedHistory(promoteActive: true)
        #expect(try arrived().count == 20)
    }
    #endif

    @Test func testNothingIsLeftBehindOffWindows() throws {
        #if !os(Windows)
        try write("x", to: roaming.appendingPathComponent("Claude-Profiles/a/\(code)/\(a1)/\(o1)/local_1.json"))
        #expect(ProfileManager(home: home).leftBehindDirs().isEmpty)
        #endif
    }
}
