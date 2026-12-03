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

    func testInvertsTransposesAndQuantizesNotes() throws {
        let transform = try MIDITransform.parse("""
        invert 60
        transpose 1
        transpose-channel 2 12
        scale 0 major
        """)

        XCTAssertEqual(transform.transformedNote(60), 60)
        XCTAssertEqual(transform.transformedNote(60, channel: 2), 72)
        XCTAssertEqual(transform.transformedNote(61), 60)
    }

    func testFiltersVelocityWithoutFilteringNoteOffs() throws {
        let transform = try MIDITransform.parse("filter velocity 40 100")

        XCTAssertNil(transform.transformedMessage([0x90, 60, 101]))
        XCTAssertEqual(transform.transformedMessage([0x90, 60, 80]), [0x90, 60, 80])
        XCTAssertEqual(transform.transformedMessage([0x90, 60, 0]), [0x90, 60, 0])
        XCTAssertEqual(transform.transformedMessage([0x80, 60, 127]), [0x80, 60, 127])
    }

    func testAppliesVelocityCurveAndControllerValueMapping() throws {
        let transform = try MIDITransform.parse("""
        velocitycurve 2
        mapcc 1 74
        mapccvalue 1 0 127 127 0
        """)

        XCTAssertEqual(transform.transformedMessage([0x90, 60, 64]), [0x90, 60, 32])
        XCTAssertEqual(transform.transformedMessage([0xB0, 1, 0]), [0xB0, 74, 127])
        XCTAssertEqual(transform.transformedMessage([0xB0, 1, 127]), [0xB0, 74, 0])
    }

    func testRandomizesNonzeroNoteOnVelocityWithinConfiguredRange() throws {
        let transform = try MIDITransform.parse("random-velocity 40 80")

        for _ in 0..<100 {
            let message = try XCTUnwrap(transform.transformedMessage([0x90, 60, 100]))
            XCTAssertEqual(message[0...1], [0x90, 60])
            XCTAssertTrue((40...80).contains(Int(message[2])))
        }

        XCTAssertEqual(transform.transformedMessage([0x90, 60, 0]), [0x90, 60, 0])
        XCTAssertEqual(transform.transformedMessage([0x80, 60, 100]), [0x80, 60, 100])
    }

    func testRejectsInvalidScaleAndControllerValueRanges() {
        XCTAssertThrowsError(try MIDITransform.parse("scale 0 dorian"))
        XCTAssertThrowsError(try MIDITransform.parse("mapccvalue 1 64 64 0 127"))
        XCTAssertThrowsError(try MIDITransform.parse("mapccvalue 1 127 127 0 127"))
        XCTAssertThrowsError(try MIDITransform.parse("random-velocity 0 80"))
        XCTAssertThrowsError(try MIDITransform.parse("random-velocity 80 40"))
    }

    func testRejectsUnknownCommandsWithLineNumber() {
        XCTAssertThrowsError(try MIDITransform.parse("transpose 2\nrepeat 3")) { error in
            XCTAssertEqual(error.localizedDescription, "Line 2: unknown command 'repeat'")
        }
    }
}
