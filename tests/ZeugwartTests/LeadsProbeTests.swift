// Deep run 6 of the security review (2026-12-04), lead "fs.list reads every name before it checks max_entries":
// a measurement, not a requirement. It runs only with ZEUGWART_PROBES=1 and prints what the broker holds while it
// refuses a directory of many entries; nothing here asserts a limit that the spec does not state (DEC-040 records
// the result).
import Testing
import Foundation
import ZeugwartSys
@testable import ZeugwartCore

@Suite struct LeadsProbeTests {
    private static func residentKiB() -> Int {
        let p = Process()
        let out = Pipe()
        p.launchPath = "/bin/ps"
        p.arguments = ["-o", "rss=", "-p", String(getpid())]
        p.standardOutput = out
        do { try p.run() } catch { return -1 }
        p.waitUntilExit()
        let text = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        return Int(text.trimmingCharacters(in: .whitespacesAndNewlines)) ?? -1
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["ZEUGWART_PROBES"] == "1"))
    func fsListWithAHugeDirectoryAndASmallLimit() throws {
        let entries = 200_000
        let dir = try Fixture.make("probe-list", """
            mkdir big && cd big && i=0 && while [ $i -lt \(entries) ]; do : > "entry-name-padded-to-some-length-$i"; i=$((i+1)); done
            """)
        let root = try Fixture.root(dir)
        let before = Self.residentKiB()
        var refused = false
        do { _ = try FsCapability.list(root: root, path: "big", maxEntries: 10) } catch { refused = true }
        let after = Self.residentKiB()
        print("PROBE fs.list: entries=\(entries) limit=10 refused=\(refused) rss_before_KiB=\(before) rss_after_KiB=\(after)")
        #expect(refused)
    }
}
