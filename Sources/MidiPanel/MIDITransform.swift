import Foundation

struct MIDITransform: Sendable {
    var transpose = 0
    var noteMap: [Int: Int] = [:]
    var channelMap: [Int: Int] = [:]
    var controllerMap: [Int: Int] = [:]
    var filteredChannel: Int?
    var filteredNoteRange: ClosedRange<Int>?
    var velocityPercent = 100
    var durationMilliseconds: Int?
    var echoCount = 0
    var echoDelayMilliseconds = 0
    var echoDecayPercent = 100

    func transformedNote(_ note: Int) -> Int {
        min(max((noteMap[note] ?? note) + transpose, 0), 127)
    }

    func transformedMessage(_ bytes: [UInt8]) -> [UInt8]? {
        guard let status = bytes.first, status < 0xF0 else { return bytes }

        let channel = Int(status & 0x0F) + 1
        let operation = status & 0xF0
        if let filteredChannel, channel != filteredChannel { return nil }

        var transformed = bytes
        if let outputChannel = channelMap[channel] {
            transformed[0] = operation | UInt8(outputChannel - 1)
        }

        if (operation == 0x80 || operation == 0x90), bytes.count >= 3 {
            let note = Int(bytes[1])
            if let filteredNoteRange, !filteredNoteRange.contains(note) { return nil }
            transformed[1] = UInt8(transformedNote(note))
            if bytes[2] > 0 {
                let velocity = (Int(bytes[2]) * velocityPercent + 50) / 100
                transformed[2] = UInt8(min(max(velocity, 1), 127))
            }
        } else if operation == 0xB0, bytes.count >= 3, let mappedController = controllerMap[Int(bytes[1])] {
            transformed[1] = UInt8(mappedController)
        }

        return transformed
    }

    static func parse(_ source: String) throws -> MIDITransform {
        var transform = MIDITransform()

        for (index, rawLine) in source.components(separatedBy: .newlines).enumerated() {
            let line = rawLine.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !line.isEmpty else { continue }

            let parts = line.split(whereSeparator: \.isWhitespace).map(String.init)
            let lineNumber = index + 1

            func integer(_ position: Int, range: ClosedRange<Int>) throws -> Int {
                guard parts.indices.contains(position),
                      let value = Int(parts[position]),
                      range.contains(value) else {
                    throw MIDITransformError.invalidArgument(line: lineNumber, command: parts[0])
                }
                return value
            }

            switch parts[0].lowercased() {
            case "transpose":
                guard parts.count == 2 else {
                    throw MIDITransformError.invalidArgument(line: lineNumber, command: parts[0])
                }
                transform.transpose = try integer(1, range: -127...127)
            case "map":
                guard parts.count == 3 else {
                    throw MIDITransformError.invalidArgument(line: lineNumber, command: parts[0])
                }
                let sourceNote = try integer(1, range: 0...127)
                let targetNote = try integer(2, range: 0...127)
                transform.noteMap[sourceNote] = targetNote
            case "channel":
                guard parts.count == 3 else {
                    throw MIDITransformError.invalidArgument(line: lineNumber, command: parts[0])
                }
                let sourceChannel = try integer(1, range: 1...16)
                let targetChannel = try integer(2, range: 1...16)
                transform.channelMap[sourceChannel] = targetChannel
            case "mapcc":
                guard parts.count == 3 else {
                    throw MIDITransformError.invalidArgument(line: lineNumber, command: parts[0])
                }
                let sourceController = try integer(1, range: 0...127)
                let targetController = try integer(2, range: 0...127)
                transform.controllerMap[sourceController] = targetController
            case "filter":
                guard parts.count >= 2 else {
                    throw MIDITransformError.invalidArgument(line: lineNumber, command: parts[0])
                }
                switch parts[1].lowercased() {
                case "channel":
                    guard parts.count == 3 else {
                        throw MIDITransformError.invalidArgument(line: lineNumber, command: parts[0])
                    }
                    transform.filteredChannel = try integer(2, range: 1...16)
                case "note":
                    guard parts.count == 4 else {
                        throw MIDITransformError.invalidArgument(line: lineNumber, command: parts[0])
                    }
                    let lowerBound = try integer(2, range: 0...127)
                    let upperBound = try integer(3, range: lowerBound...127)
                    transform.filteredNoteRange = lowerBound...upperBound
                default:
                    throw MIDITransformError.invalidArgument(line: lineNumber, command: parts[0])
                }
            case "velocity":
                guard parts.count == 2 else {
                    throw MIDITransformError.invalidArgument(line: lineNumber, command: parts[0])
                }
                transform.velocityPercent = try integer(1, range: 1...200)
            case "duration":
                guard parts.count == 2 else {
                    throw MIDITransformError.invalidArgument(line: lineNumber, command: parts[0])
                }
                transform.durationMilliseconds = try integer(1, range: 1...60_000)
            case "echo":
                guard parts.count == 4 else {
                    throw MIDITransformError.invalidArgument(line: lineNumber, command: parts[0])
                }
                transform.echoCount = try integer(1, range: 0...16)
                transform.echoDelayMilliseconds = try integer(2, range: 1...60_000)
                transform.echoDecayPercent = try integer(3, range: 1...100)
            default:
                throw MIDITransformError.unknownCommand(line: lineNumber, command: parts[0])
            }
        }

        return transform
    }
}

enum MIDITransformError: LocalizedError {
    case unknownCommand(line: Int, command: String)
    case invalidArgument(line: Int, command: String)

    var errorDescription: String? {
        switch self {
        case let .unknownCommand(line, command):
            "Line \(line): unknown command '\(command)'"
        case let .invalidArgument(line, command):
            "Line \(line): invalid arguments for '\(command)'"
        }
    }
}

struct MIDITransformFile: Identifiable {
    let url: URL
    let transform: MIDITransform?
    let error: String?

    var id: String { url.path }
    var name: String { url.deletingPathExtension().lastPathComponent }
}
