import XCTest
@testable import MidiPanel

final class MIDITransformTests: XCTestCase {
    func testParsesCommandsAndAppliesMappingBeforeTransposition() throws {
        let transform = try MIDITransform.parse("""
        map 48 64
        map 60 62
        transpose 12
        duration 450
        echo 2 180 65
        """)

        XCTAssertEqual(transform.transformedNote(48), 76)
        XCTAssertEqual(transform.transformedNote(60), 74)
        XCTAssertEqual(transform.transformedNote(61), 73)
        XCTAssertEqual(transform.durationMilliseconds, 450)
        XCTAssertEqual(transform.echoCount, 2)
        XCTAssertEqual(transform.echoDelayMilliseconds, 180)
        XCTAssertEqual(transform.echoDecayPercent, 65)
    }

    func testClampsTransposedNotesToMIDIByteRange() throws {
        let transform = try MIDITransform.parse("transpose 12")

        XCTAssertEqual(transform.transformedNote(120), 127)
    }

    func testIgnoresFullLineAndInlineHashComments() throws {
        let transform = try MIDITransform.parse("""
        # A comment-only line
        transpose 2 # An inline comment
        """)

        XCTAssertEqual(transform.transformedNote(60), 62)
    }

    func testFiltersAndTransformsChannelMessages() throws {
        let transform = try MIDITransform.parse("""
        filter channel 2
        filter note 60 72
        channel 2 5
        mapcc 1 74
        velocity 150
        """)

        XCTAssertEqual(transform.transformedMessage([0x91, 60, 100]), [0x94, 60, 127])
        XCTAssertEqual(transform.transformedMessage([0x91, 59, 100]), nil)
        XCTAssertEqual(transform.transformedMessage([0x90, 60, 100]), nil)
        XCTAssertEqual(transform.transformedMessage([0xB1, 1, 80]), [0xB4, 74, 80])
    }

    func testRejectsUnknownCommandsWithLineNumber() {
        XCTAssertThrowsError(try MIDITransform.parse("transpose 2\nrepeat 3")) { error in
            XCTAssertEqual(error.localizedDescription, "Line 2: unknown command 'repeat'")
        }
    }
}
