// A property test for the request-path rule: is.ars.zeugwart.PATH-001 (the string pre-check), is.ars.zeugwart.PATH-003
// to is.ars.zeugwart.PATH-005 (the walk on descriptors) and is.ars.zeugwart.PATH-008 (no normalisation). For generated
// request paths over one fixture tree, with symlinks inside the root, out of it and in chains, a hardlink, a FIFO, a
// sibling `root-x` (a prefix of the root's name) and names in several Unicode forms, two things hold:
//
//   safety: a path the broker serves leads, with every link followed as the kernel would, to the inode the broker
//           opened, and that inode lies under the root, compared by component;
//   answer: the broker's answer (served, -32003, -32005) equals a reference written from the spec on UTF-8 bytes,
//           and no generated path answers anything else (-32000 among them).
//
// The broker is stricter than "resolve, then under the root": it follows no link at all, so the reference is the
// strict one and the resolving one is the safety net. The generator is seeded; ZEUGWART_PROPERTY_SEED replays one
// seed. A failure names the seed, the index and the shortest failing paths of each kind: that is the shrink.
import Testing
import Foundation
import ZeugwartSys
@testable import ZeugwartCore

/// SplitMix64: small, seeded, the same sequence on every machine.
struct SplitMix64 {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func below(_ n: Int) -> Int { Int(next() % UInt64(n)) }
    mutating func chance(_ percent: Int) -> Bool { below(100) < percent }
    mutating func pick<T>(_ items: [T]) -> T { items[below(items.count)] }
}

/// A path for a failure message: printable ASCII as is, everything else as \u{…}.
func shown(_ s: String) -> String {
    s.unicodeScalars.map { $0.value >= 0x20 && $0.value < 0x7F ? String($0) : "\\u{\(String($0.value, radix: 16))}" }.joined()
}

func sameBytes(_ a: String, _ b: String) -> Bool { a.utf8.elementsEqual(b.utf8) }

/// The fixture as data: the shell builds it, the references walk it. Paths are relative to the fixture's top folder.
struct PathModel {
    enum Kind { case dir, file, hardlink, fifo, link(String) }
    struct Entry {
        let path: [String]
        let kind: Kind
    }

    /// "/ABS/" in a link target stands for the fixture's absolute path.
    static let entries: [Entry] = {
        func d(_ p: String) -> Entry { Entry(path: PathModel.bytesSplit(p), kind: .dir) }
        func f(_ p: String) -> Entry { Entry(path: PathModel.bytesSplit(p), kind: .file) }
        func l(_ p: String, _ t: String) -> Entry { Entry(path: PathModel.bytesSplit(p), kind: .link(t)) }
        return [
            d("root"), d("root/a"), d("root/a/b"), d("root/\u{E9}"), d("root/d\u{600}"), d("root-x"), d("outside"),
            f("root/file.txt"), f("root/a/f.txt"), f("root/a/b/g.txt"), f("root/a/\u{301}x.txt"),
            f("root/\u{E9}/h.txt"), f("root/d\u{600}/k.txt"), f("root-x/secret.txt"),
            Entry(path: ["outside", "secret.txt"], kind: .hardlink),
            Entry(path: ["root", "hard.txt"], kind: .hardlink),            // the same inode as outside/secret.txt
            Entry(path: ["root", "fifo"], kind: .fifo),
            l("root/in-link", "a/f.txt"), l("root/in-dir", "a"), l("root/out-rel", "../outside"),
            l("root/out-abs", "/ABS/outside/secret.txt"), l("root/chain1", "chain2"), l("root/chain2", "a/f.txt"),
            l("root/chain-out1", "chain-out2"), l("root/chain-out2", "../outside/secret.txt"),
            l("root/dangling", "nowhere"), l("root/loop1", "loop2"), l("root/loop2", "loop1"),
            l("root/a/up", "../.."), l("root/a/b/to-root", "../.."), l("root/prefix-link", "../root-x"),
            l("root/etc", "/etc"), l("root/\u{E9}/back", "../a/f.txt"),
        ]
    }()

    static var script: String {
        var lines: [String] = []
        for e in entries {
            let p = "'" + e.path.joined(separator: "/") + "'"
            switch e.kind {
            case .dir: lines.append("mkdir -p \(p)")
            case .file: lines.append("printf %s \(p) > \(p)")
            case .fifo: lines.append("mkfifo \(p)")
            case .link(let t):
                let target = t.hasPrefix("/ABS/") ? "\"$PWD\"/'" + t.dropFirst(5) + "'" : "'" + t + "'"
                lines.append("ln -s \(target) \(p)")
            case .hardlink:
                lines.append(e.path == ["outside", "secret.txt"] ? "printf secret > \(p)" : "ln 'outside/secret.txt' \(p)")
            }
        }
        // What the volume does with spellings, asked of the volume itself rather than assumed (PATH-008): the model
        // looks names up the way the kernel will.
        lines.append("touch probe-a && if [ -e PROBE-A ]; then echo case-insensitive; fi")
        lines.append("touch \"$(printf '\\303\\251')\" && if [ -e \"$(printf 'e\\314\\201')\" ]; then echo normalisation-insensitive; fi")
        lines.append("find . -exec stat -f '%i%t%N' {} +")
        return lines.joined(separator: " && \\\n")
    }

    let top: String
    let inodes: [String: UInt64]
    let caseInsensitive: Bool
    let normalisationInsensitive: Bool

    init(top: String, output: String) {
        self.top = top
        var inodes: [String: UInt64] = [:]
        for line in output.split(separator: "\n") {
            let cols = line.split(separator: "\t", maxSplits: 1).map(String.init)
            guard cols.count == 2, let ino = UInt64(cols[0]), cols[1].hasPrefix("./") else { continue }
            inodes[String(cols[1].dropFirst(2))] = ino
        }
        self.inodes = inodes
        caseInsensitive = output.contains("case-insensitive")
        normalisationInsensitive = output.contains("normalisation-insensitive")
    }

    func inode(_ path: [String]) -> UInt64? { inodes[path.joined(separator: "/")] }

    /// Whether the volume finds the entry `stored` under the spelling `asked`. APFS folds case fully ("\u{FB01}le"
    /// finds "file", "stra\u{DF}e" finds "strasse"), as Foundation's case-insensitive folding does; Swift's
    /// `lowercased()` does not.
    func matches(_ stored: String, _ asked: String) -> Bool {
        if sameBytes(stored, asked) { return true }
        let a = caseInsensitive ? stored.folding(options: [.caseInsensitive], locale: nil) : stored
        let b = caseInsensitive ? asked.folding(options: [.caseInsensitive], locale: nil) : asked
        return normalisationInsensitive ? a == b : sameBytes(a, b)       // Swift's == is canonical equivalence
    }

    func child(of dir: [String], named name: String) -> Entry? {
        PathModel.entries.first { e in
            e.path.count == dir.count + 1 && zip(e.path, dir).allSatisfy { sameBytes($0, $1) } && matches(e.path[dir.count], name)
        }
    }

    func children(of dir: [String]) -> [String] {
        PathModel.entries.filter { e in e.path.count == dir.count + 1 && zip(e.path, dir).allSatisfy { sameBytes($0, $1) } }
            .map { $0.path[dir.count] }
    }

    // MARK: The references

    /// PATH-001 on UTF-8 bytes, written without the code's helpers: nil when the pre-check refuses.
    static func preCheck(_ path: String) -> [String]? {
        let bytes = Array(path.utf8)
        if bytes.isEmpty { return [] }
        if bytes.count > 4096 || bytes[0] == 0x2F || bytes.contains(0) { return nil }
        if path.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) { return nil }
        var parts: [[UInt8]] = [[]]
        for b in bytes {
            if b == 0x2F { parts.append([]) } else { parts[parts.count - 1].append(b) }
        }
        for p in parts where p.isEmpty || p == [0x2E] || p == [0x2E, 0x2E] || p.count > 255 { return nil }
        return parts.map { String(decoding: $0, as: UTF8.self) }
    }

    enum Answer: Equatable, CustomStringConvertible {
        case served(UInt64), refused, notFound, other(String)
        var description: String {
            switch self {
            case .served: "served"
            case .refused: "-32003"
            case .notFound: "-32005"
            case .other(let m): "other(\(m))"
            }
        }
    }

    /// The broker's answer as the spec words it. `wholeWalk`: every component is opened as a folder (fs.list);
    /// otherwise the last may be a file (fs.stat, fs.read).
    func strict(_ path: String, wholeWalk: Bool) -> Answer {
        guard let components = PathModel.preCheck(path) else { return .refused }           // PATH-001
        var at = ["root"]
        for (i, name) in components.enumerated() {
            guard let e = child(of: at, named: name) else { return .notFound }
            let last = i == components.count - 1
            switch e.kind {
            case .link: return .refused                                    // ELOOP from O_NOFOLLOW_ANY (PATH-003)
            case .dir: at = e.path
            case .file, .hardlink, .fifo:
                guard last, !wholeWalk else { return .notFound }           // ENOTDIR: an intermediate must be a folder
                if case .file = e.kind { return inode(e.path).map(Answer.served) ?? .other("no inode in the model") }
                return .refused                                            // PATH-004: a FIFO, a hardlinked file
            }
        }
        return inode(at).map(Answer.served) ?? .other("no inode in the model")
    }

    /// "Resolve, then under the root": the path walked from the root as the kernel would without O_NOFOLLOW_ANY,
    /// every link followed, "." and ".." applied as they come. Nil when it leads nowhere or out of the fixture.
    func resolve(_ path: String) -> [String]? {
        if path.utf8.first == 0x2F { return nil }                         // from "/": not under the fixture's root
        var pending = PathModel.bytesSplit(path).reversed().map { $0 }
        var real = ["root"]
        var hops = 0
        while let c = pending.popLast() {
            if c.isEmpty || sameBytes(c, ".") { continue }
            if sameBytes(c, "..") {
                if real.isEmpty { return nil }
                real.removeLast()
                continue
            }
            guard let e = child(of: real, named: c) else { return nil }
            switch e.kind {
            case .dir:
                real = e.path
            case .file, .hardlink, .fifo:
                guard pending.isEmpty else { return nil }                 // "file/", "file/." and deeper: ENOTDIR
                real = e.path
            case .link(let target):
                hops += 1
                if hops > 32 { return nil }                               // ELOOP
                if target.hasPrefix("/ABS/") {
                    real = []
                    pending += PathModel.bytesSplit(String(target.dropFirst(5))).reversed()
                } else if target.utf8.first == 0x2F {
                    return nil                                             // out of the fixture (/etc)
                } else {
                    pending += PathModel.bytesSplit(target).reversed()
                }
            }
        }
        return real
    }

    static func bytesSplit(_ s: String) -> [String] {
        var parts: [[UInt8]] = [[]]
        for b in s.utf8 {
            if b == 0x2F { parts.append([]) } else { parts[parts.count - 1].append(b) }
        }
        return parts.map { String(decoding: $0, as: UTF8.self) }
    }

    // MARK: The generator

    static let tokens: [String] = [
        ".", "..", "...", "", " ", "missing", "a ", "nowhere", "secret.txt", "root", "root-x", "outside",
        "\u{301}", "\u{301}x", "x\u{301}", "\u{200D}", "\u{200D}x", "\u{903}", "\u{FE0F}", "\u{600}", "\u{600}x",
        "\u{E9}", "e\u{301}", "\u{C9}", "E\u{301}", "\u{FB01}le.txt", "a\u{0}b", "\u{1}", "\u{7F}", "\u{85}",
        String(repeating: "z", count: 256), "\u{1F600}", "\u{1F1E8}\u{1F1ED}",
    ]

    func spelling(_ name: String, _ rng: inout SplitMix64) -> String {
        switch rng.below(10) {
        case 0: name.uppercased()
        case 1: name.decomposedStringWithCanonicalMapping
        case 2: name.precomposedStringWithCanonicalMapping
        default: name
        }
    }

    /// A path of 0 to 5 parts: mostly a walk along the tree (so deep entries are reached), mixed with the tokens,
    /// doubled, leading and trailing slashes.
    func generate(_ rng: inout SplitMix64) -> String {
        var cursor: [String]? = ["root"]
        var path = rng.chance(6) ? "/" : ""
        let count = rng.below(6)
        for i in 0..<count {
            if i > 0 { path += rng.chance(5) ? "//" : "/" }
            var part: String
            let names = cursor.map { children(of: $0) } ?? []
            if let at = cursor, !names.isEmpty, rng.chance(65) {
                part = rng.pick(names)
                if let e = child(of: at, named: part), case .dir = e.kind { cursor = e.path } else { cursor = nil }
                part = spelling(part, &rng)
            } else {
                part = rng.pick(PathModel.tokens)
                cursor = nil
            }
            path += part
        }
        if count > 0, rng.chance(5) { path += "/" }
        return path
    }
}

@Suite struct PathPropertyTests {
    static func buildModel() throws -> (PathModel, Root) {
        let top = try Fixture.make("path-property", "true")
        let p = Process()
        p.launchPath = "/bin/sh"
        p.arguments = ["-c", "cd '\(top)' && \(PathModel.script)"]
        let out = Pipe()
        p.standardOutput = out
        try p.run()
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw Fixture.SetupFailed(status: p.terminationStatus) }
        let model = PathModel(top: top, output: text)
        return (model, try Fixture.root(top + "/root"))
    }

    static func answer(_ body: () throws(BrokerError) -> FsResult) -> PathModel.Answer {
        do {
            let r = try body()
            return r.identity.map { .served($0.ino) } ?? .other("served without an identity")
        } catch {
            switch error {
            case .refused: return .refused
            case .notFound: return .notFound
            default: return .other("\(error.code) \(error.message)")
            }
        }
    }

    struct Failure {
        let seed: UInt64, index: Int, verb: String, path: String, expected: String, actual: String
        var kind: String { "\(verb): expected \(expected), got \(actual)" }
    }

    @Test func requestPathsAnswerAsTheSpecSaysAndNeverLeaveTheRoot() throws {
        let (model, root) = try PathPropertyTests.buildModel()
        #expect(model.inode(["root", "a", "f.txt"]) != nil, "the fixture listing was not read")
        let seeds: [UInt64] = ProcessInfo.processInfo.environment["ZEUGWART_PROPERTY_SEED"].flatMap { UInt64($0) }.map { [$0] }
            ?? [1, 2, 3, 0x5EED]
        let perSeed = 2_500
        var failures: [Failure] = []
        var coverage: [String: Int] = [:]
        for seed in seeds {
            var rng = SplitMix64(state: seed)
            for index in 0..<perSeed {
                let path = model.generate(&rng)
                for (verb, wholeWalk) in [("fs.stat", false), ("fs.list", true)] {
                    let expected = model.strict(path, wholeWalk: wholeWalk)
                    let actual = wholeWalk
                        ? PathPropertyTests.answer { () throws(BrokerError) in try FsCapability.list(root: root, path: path, maxEntries: nil) }
                        : PathPropertyTests.answer { () throws(BrokerError) in try FsCapability.statPath(root: root, path: path) }
                    coverage["\(verb) \(expected)", default: 0] += 1
                    // Safety: served means the inode the links lead to, under the root.
                    if case .served(let ino) = actual {
                        let real = model.resolve(path)
                        let under = real.map { $0.first.map { sameBytes($0, "root") } ?? false } ?? false
                        if !under || real.flatMap(model.inode) != ino {
                            failures.append(Failure(seed: seed, index: index, verb: verb, path: path, expected: "under the root",
                                                    actual: "served \(real.map { $0.joined(separator: "/") } ?? "a path that leads nowhere")"))
                        }
                    }
                    if expected != actual {
                        failures.append(Failure(seed: seed, index: index, verb: verb, path: path,
                                                expected: expected.description, actual: actual.description))
                    }
                }
            }
        }
        // The generator must reach every answer, or the property says little.
        for verb in ["fs.stat", "fs.list"] {
            for kind in ["served", "-32003", "-32005"] {
                #expect(coverage["\(verb) \(kind)", default: 0] >= 200, "\(verb) \(kind) reached \(coverage["\(verb) \(kind)", default: 0]) times")
            }
        }
        let byKind = Dictionary(grouping: failures, by: \.kind)
        let report = byKind.sorted { $0.key < $1.key }.map { kind, list in
            let shortest = list.sorted { ($0.path.utf8.count, $0.index) < ($1.path.utf8.count, $1.index) }.prefix(3)
            return "\(list.count)× \(kind); shortest: " + shortest.map { "\"\(shown($0.path))\" (seed \($0.seed), #\($0.index))" }.joined(separator: ", ")
        }.joined(separator: "\n")
        #expect(failures.isEmpty, Comment(rawValue: "\(failures.count) mismatches over \(seeds.count * perSeed) paths:\n" + report))
    }

    /// The shapes the property shrank to, through every fs verb: a "/" that Swift joins to the scalar next to it in one
    /// Character (a combining mark, a joiner or a spacing mark after it, a prepended mark before it) is still a "/" to
    /// the kernel. PATH-001 refuses the path with -32003 before any call, and nothing in the root or beside it changes.
    @Test(arguments: [
        "/\u{301}etc",              // absolute
        "a/../\u{301}x",            // ".." before a "/" that carries a combining mark
        "../\u{200D}x",             // ".." before a "/" that carries a joiner
        "\u{600}/../x",             // ".." after a "/" that a prepended mark carries
        "a//\u{301}x",              // an empty component
        "a/\u{903}/../x",           // a spacing mark on a "/"; the ".." stands alone and was already refused
    ])
    func aSlashInsideACharacterIsStillASlash(path: String) throws {
        let top = try Fixture.make("path-slash-\(Array(path.utf8).map { String($0, radix: 16) }.joined())", """
            mkdir -p root/a outside && printf keep > root/a/x && printf keep > outside/x && printf keep > root/kept
            """)
        let root = try Fixture.root(top + "/root")
        func listing() throws -> String {
            let p = Process()
            p.launchPath = "/bin/sh"
            p.arguments = ["-c", "cd '\(top)' && find . -exec stat -f '%i %z %N' {} + | sort"]
            let out = Pipe()
            p.standardOutput = out
            try p.run()
            let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            p.waitUntilExit()
            return text
        }
        let before = try listing()
        let calls: [(String, () throws(BrokerError) -> FsResult)] = [
            ("fs.list", { () throws(BrokerError) in try FsCapability.list(root: root, path: path, maxEntries: nil) }),
            ("fs.stat", { () throws(BrokerError) in try FsCapability.statPath(root: root, path: path) }),
            ("fs.read", { () throws(BrokerError) in try FsCapability.read(root: root, path: path, offset: 0, length: 4) }),
            ("fs.write", { () throws(BrokerError) in
                try FsCapability.write(root: root, path: path, data: Array("new".utf8), mtimeNs: nil, ifAbsent: false) }),
            ("fs.mkdir", { () throws(BrokerError) in try FsCapability.makeDirectory(root: root, path: path) }),
            ("fs.remove", { () throws(BrokerError) in try FsCapability.remove(root: root, path: path) }),
            ("fs.rename from", { () throws(BrokerError) in try FsCapability.renamePath(root: root, from: path, to: "moved") }),
            ("fs.rename to", { () throws(BrokerError) in try FsCapability.renamePath(root: root, from: "kept", to: path) }),
        ]
        for (verb, call) in calls {
            let answer = PathPropertyTests.answer(call)
            #expect(answer == .refused, "\(verb) \"\(shown(path))\" answered \(answer)")
        }
        #expect(try listing() == before, "a refused request changed the tree")
    }

    /// A name may start with a combining mark, and a folder's name may end in a prepended mark: both are names the
    /// kernel takes (PATH-008: nothing is normalised), so a client reaches them below the top of its root as it
    /// does at the top.
    @Test func namesThatJoinASlashAreServed() throws {
        let top = try Fixture.make("path-join", "mkdir -p root/a")
        let root = try Fixture.root(top + "/root")
        for path in ["a/\u{301}n.txt", "d\u{600}/k.txt", "a/\u{200D}j.txt", "a/x\u{600}/y"] {
            let parts = PathModel.bytesSplit(path)
            for depth in 1..<parts.count {
                let dir = parts[..<depth].joined(separator: "/")
                if case .notFound = PathPropertyTests.answer({ () throws(BrokerError) in try FsCapability.statPath(root: root, path: dir) }) {
                    _ = try FsCapability.makeDirectory(root: root, path: dir)
                }
            }
            _ = try FsCapability.write(root: root, path: path, data: Array(path.utf8), mtimeNs: nil, ifAbsent: true)
            let read = try FsCapability.read(root: root, path: path, offset: 0, length: 64)
            #expect(read.value["data_b64"]?.stringValue == Data(path.utf8).base64EncodedString(), "\"\(shown(path))\"")
            _ = try FsCapability.remove(root: root, path: path)
        }
    }
}
