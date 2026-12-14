// Fixes for deep run 5 of the security review (2026-11-14, DEC-038): a link through a file leads
// nowhere, and a character is bounded in code points as well as counted.
import Testing
import Foundation
import ZeugwartSys
@testable import ZeugwartCore

@Suite struct LinkThroughAFileTests {
    /// is.ars.zeugwart.PATH-015: a link inside a forbidden location whose target runs through a regular
    /// file (ENOTDIR) leads nowhere, as one through a missing folder does (ENOENT). A client with write
    /// on `Documents/other` can plant that file; it must not make every root refused at the next reload.
    @Test func aLinkThroughAFileLeavesRootsOpen() throws {
        let home = try Fixture.make("home-links-enotdir", """
            mkdir -p .ssh Documents/other Library && printf x > Documents/other/missing \
            && ln -s ../Documents/other/missing/x .ssh/deep
            """)
        let forbidden = ForbiddenLocations(home: home, stateDirectory: home + "/state-missing")
        #expect(forbidden.unresolved.isEmpty, Comment(rawValue: forbidden.unresolved.joined(separator: ", ")))
        #expect(try LinkInsideForbiddenTests.verdict(forbidden, home + "/Documents/other") == nil)
    }
}

@Suite struct CharacterBoundTests {
    static func params(_ o: [String: JSONValue]) throws -> Params { try Params(.object(o)) }
    static func add(_ o: [String: JSONValue]) throws(BrokerError) -> FakeReminderStore {
        let store = FakeReminderStore()
        _ = try EventsCapability.addReminder(try Params(.object(o)), store: store)
        return store
    }
    static let combining = "\u{301}"

    /// is.ars.zeugwart.EVT-009: one letter with 20 000 combining marks is one character to a count of
    /// grapheme clusters, and 40 001 bytes. Refused; nothing is created.
    @Test func aCharacterOfManyCodePointsIsRefusedInNotes() throws {
        let store = FakeReminderStore()
        let long = "a" + String(repeating: Self.combining, count: 20_000)
        #expect(throws: BrokerError.invalidParams("notes has a character of more than 32 code points")) {
            _ = try EventsCapability.addReminder(try Self.params(["title": .string("t"), "notes": .string(long)]), store: store)
        }
        #expect(store.created.isEmpty)
    }

    /// is.ars.zeugwart.EVT-009 and EVT-011: the same for the title and the location title.
    @Test func aCharacterOfManyCodePointsIsRefusedInTitles() throws {
        let long = "b" + String(repeating: Self.combining, count: 5_000)
        let store = FakeReminderStore()
        #expect(throws: BrokerError.invalidParams("title has a character of more than 32 code points")) {
            _ = try EventsCapability.addReminder(try Self.params(["title": .string(long)]), store: store)
        }
        let loc: JSONValue = .object(["title": .string(long), "latitude": .number(47), "longitude": .number(8), "proximity": .string("enter")])
        #expect(throws: BrokerError.invalidParams("location.title has a character of more than 32 code points")) {
            _ = try EventsCapability.addReminder(try Self.params(["title": .string("t"), "location": loc]), store: store)
        }
        #expect(store.created.isEmpty)
    }

    /// is.ars.zeugwart.EVT-009: the limit is on one character, so a character of exactly 32 code points
    /// passes and one of 33 does not.
    @Test func theLimitIs32CodePointsOnOneCharacter() throws {
        let at = "a" + String(repeating: Self.combining, count: 31)
        let over = "a" + String(repeating: Self.combining, count: 32)
        #expect(try Self.add(["title": .string("t"), "notes": .string(at)]).created.count == 1)
        #expect(throws: BrokerError.self) { _ = try Self.add(["title": .string("t"), "notes": .string(over)]) }
    }

    /// is.ars.zeugwart.EVT-009: what a person writes still fits: 200 flags as a title, decomposed
    /// Hangul and Devanagari in the notes, and family emoji joined by ZWJ in a location title.
    @Test func realTextStillPasses() throws {
        let flags = String(repeating: "\u{1F1E8}\u{1F1ED}", count: 200)
        #expect(flags.count == 200)
        let hangul = String(repeating: "\u{1112}\u{1161}\u{11AB}", count: 300)         // decomposed jamo, 3 per syllable
        let devanagari = String(repeating: "\u{0915}\u{094D}\u{0937}\u{093F}", count: 200)
        let family = String(repeating: "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}\u{200D}\u{1F466}", count: 14)
        let loc: JSONValue = .object(["title": .string(family), "latitude": .number(47), "longitude": .number(8), "proximity": .string("leave")])
        let store = try Self.add(["title": .string(flags), "notes": .string(hangul + devanagari), "location": loc])
        #expect(store.created.count == 1)
    }
}
