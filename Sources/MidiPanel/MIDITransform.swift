import Foundation

struct MIDITransform: Sendable {
    var transpose = 0
    var channelTranspose: [Int: Int] = [:]
    var noteMap: [Int: Int] = [:]
    var channelMap: [Int: Int] = [:]
    var controllerMap: [Int: Int] = [:]
    var controllerValueMaps: [Int: MIDIControllerValueMap] = [:]
    var inversionPivot: Int?
    var scale: MIDINoteScale?
    var filteredChannel: Int?
    var filteredNoteRange: ClosedRange<Int>?
    var filteredVelocityRange: ClosedRange<Int>?
    var randomVelocityRange: ClosedRange<Int>?
    var velocityPercent = 100
    var velocityCurve: Double?
    var durationMilliseconds: Int?
    var echoCount = 0
    var echoDelayMilliseconds = 0
    var echoDecayPercent = 100

    func transformedNote(_ note: Int, channel: Int? = nil) -> Int {
        var transformed = noteMap[note] ?? note
        if let inversionPivot {
            transformed = 2 * inversionPivot - transformed
        }
        transformed += transpose
        if let channel, let channelOffset = channelTranspose[channel] {
            transformed += channelOffset
        }
        transformed = min(max(transformed, 0), 127)
        if let scale {
            transformed = scale.nearestNote(to: transformed)
        }
        return transformed
    }

    func transformedMessage(_ bytes: [UInt8]) -> [UInt8]? {
        guard let status = bytes.first, status < 0xF0 else { return bytes }

        let channel = Int(status & 0x0F) + 1
        let operation = status & 0xF0
        if let filteredChannel, channel != filteredChannel { return nil }
        if filtersVelocityNoteOn(bytes) {
            return nil
        }

        var transformed = bytes
        if let outputChannel = channelMap[channel] {
            transformed[0] = operation | UInt8(outputChannel - 1)
        }

        if (operation == 0x80 || operation == 0x90), bytes.count >= 3 {
            let note = Int(bytes[1])
            if let filteredNoteRange, !filteredNoteRange.contains(note) { return nil }
            transformed[1] = UInt8(transformedNote(note, channel: channel))
            if bytes[2] > 0 {
                let inputVelocity = operation == 0x90
                    ? randomVelocityRange.map { Int.random(in: $0) } ?? Int(bytes[2])
                    : Int(bytes[2])
                var velocity = min(max((inputVelocity * velocityPercent + 50) / 100, 1), 127)
                if let velocityCurve {
                    velocity = Int((pow(Double(velocity) / 127, velocityCurve) * 127).rounded())
                }
                transformed[2] = UInt8(min(max(velocity, 1), 127))
            }
        } else if operation == 0xB0, bytes.count >= 3 {
            let inputController = Int(bytes[1])
            if let mappedController = controllerMap[inputController] {
                transformed[1] = UInt8(mappedController)
            }
            if let valueMap = controllerValueMaps[inputController] {
                transformed[2] = UInt8(valueMap.transformedValue(Int(bytes[2])))
            }
        }

        return transformed
    }

    func filtersVelocityNoteOn(_ bytes: [UInt8]) -> Bool {
        guard bytes.count >= 3, bytes[0] & 0xF0 == 0x90, bytes[2] > 0,
              let filteredVelocityRange else {
            return false
        }
        return !filteredVelocityRange.contains(Int(bytes[2]))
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
            case "transpose-channel":
                guard parts.count == 3 else {
                    throw MIDITransformError.invalidArgument(line: lineNumber, command: parts[0])
                }
                let channel = try integer(1, range: 1...16)
                transform.channelTranspose[channel] = try integer(2, range: -127...127)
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
            case "mapccvalue":
                guard parts.count == 6 else {
                    throw MIDITransformError.invalidArgument(line: lineNumber, command: parts[0])
                }
                let controller = try integer(1, range: 0...127)
                let inputMinimum = try integer(2, range: 0...127)
                let inputMaximum = try integer(3, range: 0...127)
                guard inputMaximum > inputMinimum else {
                    throw MIDITransformError.invalidArgument(line: lineNumber, command: parts[0])
                }
                let outputMinimum = try integer(4, range: 0...127)
                let outputMaximum = try integer(5, range: 0...127)
                transform.controllerValueMaps[controller] = MIDIControllerValueMap(
                    inputMinimum: inputMinimum,
                    inputMaximum: inputMaximum,
                    outputMinimum: outputMinimum,
                    outputMaximum: outputMaximum
                )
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
                case "velocity":
                    guard parts.count == 4 else {
                        throw MIDITransformError.invalidArgument(line: lineNumber, command: parts[0])
                    }
                    let lowerBound = try integer(2, range: 1...127)
                    let upperBound = try integer(3, range: lowerBound...127)
                    transform.filteredVelocityRange = lowerBound...upperBound
                default:
                    throw MIDITransformError.invalidArgument(line: lineNumber, command: parts[0])
                }
            case "invert":
                guard parts.count == 2 else {
                    throw MIDITransformError.invalidArgument(line: lineNumber, command: parts[0])
                }
                transform.inversionPivot = try integer(1, range: 0...127)
            case "scale":
                guard parts.count == 3 else {
                    throw MIDITransformError.invalidArgument(line: lineNumber, command: parts[0])
                }
                let root = try integer(1, range: 0...11)
                guard let scale = MIDINoteScale(name: parts[2].lowercased(), root: root) else {
                    throw MIDITransformError.invalidArgument(line: lineNumber, command: parts[0])
                }
                transform.scale = scale
            case "velocity":
                guard parts.count == 2 else {
                    throw MIDITransformError.invalidArgument(line: lineNumber, command: parts[0])
                }
                transform.velocityPercent = try integer(1, range: 1...200)
            case "random-velocity":
                guard parts.count == 3 else {
                    throw MIDITransformError.invalidArgument(line: lineNumber, command: parts[0])
                }
                let lowerBound = try integer(1, range: 1...127)
                let upperBound = try integer(2, range: lowerBound...127)
                transform.randomVelocityRange = lowerBound...upperBound
            case "velocitycurve":
                guard parts.count == 2, let exponent = Double(parts[1]), (0.1...4).contains(exponent) else {
                    throw MIDITransformError.invalidArgument(line: lineNumber, command: parts[0])
                }
                transform.velocityCurve = exponent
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

struct MIDIControllerValueMap: Sendable {
    let inputMinimum: Int
    let inputMaximum: Int
    let outputMinimum: Int
    let outputMaximum: Int

    func transformedValue(_ value: Int) -> Int {
        let clampedInput = min(max(value, inputMinimum), inputMaximum)
        let inputRange = Double(inputMaximum - inputMinimum)
        let outputRange = Double(outputMaximum - outputMinimum)
        return Int((Double(outputMinimum) + Double(clampedInput - inputMinimum) / inputRange * outputRange).rounded())
    }
}

struct MIDINoteScale: Sendable {
    private let root: Int
    private let intervals: [Int]

    init?(name: String, root: Int) {
        self.root = root
        switch name {
        case "major":
            intervals = [0, 2, 4, 5, 7, 9, 11]
        case "minor":
            intervals = [0, 2, 3, 5, 7, 8, 10]
        case "major-pentatonic":
            intervals = [0, 2, 4, 7, 9]
        case "minor-pentatonic":
            intervals = [0, 3, 5, 7, 10]
        case "blues":
            intervals = [0, 3, 5, 6, 7, 10]
        default:
            return nil
        }
    }

    func nearestNote(to note: Int) -> Int {
        (0...127)
            .filter { intervals.contains(($0 - root + 12) % 12) }
            .min {
                let leftDistance = abs($0 - note)
                let rightDistance = abs($1 - note)
                return leftDistance == rightDistance ? $0 < $1 : leftDistance < rightDistance
            } ?? note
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
