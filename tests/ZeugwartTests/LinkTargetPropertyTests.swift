// A property test for the root rule of is.ars.zeugwart.PATH-015 and is.ars.zeugwart.PATH-016: for a generated symlink
// inside a secret location (~/.ssh in a fake home), directly or in a subfolder, relative or absolute, to a file or a
// folder, straight or through a second link in another folder, and for generated names on every step of the way:
//
//   the folder that holds what the link leads to refuses a root at it and above it (and, for a linked folder, under
//   it); the folder that holds the second link refuses a root at it; a root beside them is served; and the link is
//   neither skipped as dangling nor a problem that refuses every root.
//
// The reference is the construction itself: the tree has no other links, so the real folders are the spelled ones.
// Seeded like PathPropertyTests; ZEUGWART_PROPERTY_SEED replays one seed.
import Testing
import Foundation
import ZeugwartSys
@testable import ZeugwartCore

@Suite struct LinkTargetPropertyTests {
    /// Plain names, and names that put a "/" beside them into one Character: a combining mark, a joiner or a
    /// spacing mark at the start, a prepended mark at the end.
    static let plain = ["k", "notes", "\u{E9}", "e\u{301}"]
    static let joining = ["\u{301}k", "\u{200D}k", "\u{903}k", "k\u{600}", "\u{600}k", "k\u{301}"]

    struct Case: CustomStringConvertible {
        let sub: String?          // a subfolder of ~/.ssh that holds the link
        let link: String
        let dir: String           // ~/Dev/<dir> holds the target (or is it)
        let file: String?         // nil: the link leads to the folder
        let hop: String?          // ~/Hop/<hop>/<hopLink> is a second link on the way
        let hopLink: String
        let absolute: Bool

        var description: String {
            let at = ".ssh/" + (sub.map { $0 + "/" } ?? "") + link
            let end = "Dev/" + dir + (file.map { "/" + $0 } ?? "")
            let via = hop.map { " via Hop/\($0)/\(hopLink)" } ?? ""
            return shown("\(at) -> \(absolute ? "/…/" : "")\(end)\(via)")
        }
        var weight: Int { description.utf8.count }

        var script: String {
            let up = sub == nil ? "../" : "../../"
            let end = "Dev/'\(dir)'" + (file.map { "/'\($0)'" } ?? "")
            let linkPath = ".ssh/" + (sub.map { "'\($0)'/" } ?? "") + "'\(link)'"
            var lines = ["mkdir -p .ssh Library Documents/other Dev/'\(dir)'"]
            if let sub { lines.append("mkdir -p .ssh/'\(sub)'") }
            lines.append(file == nil ? "mkdir -p \(end)/inner" : "printf s > \(end)")
            if let hop {
                lines.append("mkdir -p Hop/'\(hop)'")
                lines.append("ln -s \(absolute ? "\"$PWD\"/" : "../../")\(end) Hop/'\(hop)'/'\(hopLink)'")
                lines.append("ln -s \(absolute ? "\"$PWD\"/" : up)Hop/'\(hop)'/'\(hopLink)' \(linkPath)")
            } else {
                lines.append("ln -s \(absolute ? "\"$PWD\"/" : up)\(end) \(linkPath)")
            }
            return lines.joined(separator: " && ")
        }
    }

    static func name(_ rng: inout SplitMix64) -> String {
        rng.chance(50) ? rng.pick(plain) : rng.pick(joining)
    }

    static func generate(_ rng: inout SplitMix64) -> Case {
        Case(sub: rng.chance(40) ? name(&rng) : nil, link: name(&rng), dir: name(&rng),
             file: rng.chance(60) ? name(&rng) : nil, hop: rng.chance(40) ? name(&rng) : nil, hopLink: name(&rng),
             absolute: rng.chance(30))
    }

    /// What the rule says about one case, as a list of broken expectations (empty: it holds).
    static func broken(_ c: Case, home: String) -> [String] {
        let forbidden = ForbiddenLocations(home: home, stateDirectory: home + "/state-missing")
        func verdict(_ path: String) -> String? {
            do {
                let fd = try Paths.openDirectory(absolutePath: path)
                return forbidden.check(root: fd, identity: try Paths.stat(fd).identity)
            } catch {
                return "cannot open: \(error)"
            }
        }
        var out: [String] = []
        if !forbidden.danglingLinks.isEmpty { out.append("link skipped as dangling") }
        if !forbidden.unresolved.isEmpty { out.append("every root refused (\(forbidden.unresolved.map(shown)))") }
        let target = home + "/Dev/" + c.dir
        if verdict(target) == nil { out.append("root at the target's folder served") }
        if verdict(home + "/Dev") == nil { out.append("root above the target served") }
        if c.file == nil, verdict(target + "/inner") == nil { out.append("root under the linked folder served") }
        if let hop = c.hop, verdict(home + "/Hop/" + hop) == nil { out.append("root at the second link's folder served") }
        if let why = verdict(home + "/Documents/other") { out.append("root beside them refused: \(why)") }
        return out
    }

    @Test func whatALinkInASecretLocationLeadsToIsClosedToRoots() throws {
        let seeds: [UInt64] = ProcessInfo.processInfo.environment["ZEUGWART_PROPERTY_SEED"].flatMap { UInt64($0) }.map { [$0] }
            ?? [1, 2]
        let perSeed = 60
        var failures: [(seed: UInt64, index: Int, c: Case, broken: [String])] = []
        var joiningCases = 0
        for seed in seeds {
            var rng = SplitMix64(state: seed)
            for index in 0..<perSeed {
                let c = LinkTargetPropertyTests.generate(&rng)
                let names = [c.sub, c.link, c.dir, c.file, c.hop].compactMap { $0 } + (c.hop == nil ? [] : [c.hopLink])
                if names.contains(where: { LinkTargetPropertyTests.joining.contains($0) }) { joiningCases += 1 }
                let home = try Fixture.make("link-target-\(seed)-\(index)", c.script)
                let broken = LinkTargetPropertyTests.broken(c, home: home)
                if !broken.isEmpty { failures.append((seed, index, c, broken)) }
            }
        }
        #expect(joiningCases >= seeds.count * perSeed / 2, "only \(joiningCases) cases had a joining name")
        let byKind = Dictionary(grouping: failures, by: { $0.broken.joined(separator: "; ") })
        let report = byKind.sorted { $0.key < $1.key }.map { kind, list in
            let shortest = list.sorted { ($0.c.weight, $0.index) < ($1.c.weight, $1.index) }.prefix(2)
            return "\(list.count)× \(kind); shortest: " + shortest.map { "\($0.c) (seed \($0.seed), #\($0.index))" }.joined(separator: ", ")
        }.joined(separator: "\n")
        #expect(failures.isEmpty, Comment(rawValue: "\(failures.count) of \(seeds.count * perSeed) cases broke the rule:\n" + report))
    }
}
