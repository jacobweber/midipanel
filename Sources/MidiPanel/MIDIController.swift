import CoreMIDI
import Foundation

struct MIDIOutputDevice: Identifiable, Hashable, Sendable {
    let endpoint: MIDIEndpointRef
    let name: String

    var id: MIDIEndpointRef { endpoint }
}

struct MIDIInputDevice: Identifiable, Hashable, Sendable {
    let endpoint: MIDIEndpointRef
    let name: String

    var id: MIDIEndpointRef { endpoint }
}

struct MIDIControllerSetup: Sendable {
    let client: MIDIClientRef
    let outputPort: MIDIPortRef
    let virtualSource: MIDIEndpointRef
    let devices: [MIDIOutputDevice]
}

enum MIDIMessageType: String, CaseIterable, Identifiable {
    case noteOn
    case noteOff
    case controlChange
    case programChange
    case pitchBend
    case polyPressure
    case channelPressure
    case systemExclusive
    case systemCommon
    case systemRealtime
    case other

    var id: String { rawValue }

    var title: String {
        switch self {
        case .noteOn: "Note On"
        case .noteOff: "Note Off"
        case .controlChange: "Control Change"
        case .programChange: "Program Change"
        case .pitchBend: "Pitch Bend"
        case .polyPressure: "Polyphonic Pressure"
        case .channelPressure: "Channel Pressure"
        case .systemExclusive: "System Exclusive (SysEx)"
        case .systemCommon: "System Common"
        case .systemRealtime: "System Real-time"
        case .other: "Other"
        }
    }
}

struct MIDIMessage: Identifiable {
    let id = UUID()
    let receivedAt: Date
    let sourceEndpoint: MIDIEndpointRef
    let source: String
    let channel: Int?
    let type: MIDIMessageType
    let summary: String
    let bytes: String
}

enum MIDIControllerFactory {
    static func prepare() -> MIDIControllerSetup {
        var client = MIDIClientRef()
        let clientStatus = MIDIClientCreate("MidiPanel" as CFString, nil, nil, &client)
        guard clientStatus == noErr else {
            NSLog("MidiPanel: unable to create CoreMIDI client (%d)", clientStatus)
            return MIDIControllerSetup(client: 0, outputPort: 0, virtualSource: 0, devices: readDevices())
        }

        var outputPort = MIDIPortRef()
        let portStatus = MIDIOutputPortCreate(client, "MidiPanel Output" as CFString, &outputPort)
        guard portStatus == noErr else {
            NSLog("MidiPanel: unable to create CoreMIDI output port (%d)", portStatus)
            MIDIClientDispose(client)
            return MIDIControllerSetup(client: 0, outputPort: 0, virtualSource: 0, devices: readDevices())
        }

        var virtualSource = MIDIEndpointRef()
        let sourceStatus = MIDISourceCreate(client, "MidiPanel Transform" as CFString, &virtualSource)
        if sourceStatus != noErr {
            NSLog("MidiPanel: unable to create virtual MIDI source (%d)", sourceStatus)
            virtualSource = 0
        }

        return MIDIControllerSetup(
            client: client,
            outputPort: outputPort,
            virtualSource: virtualSource,
            devices: readDevices()
        )
    }

    static func readDevices() -> [MIDIOutputDevice] {
        let count = MIDIGetNumberOfDestinations()
        var found: [MIDIOutputDevice] = []
        for index in 0..<count {
            let endpoint = MIDIGetDestination(index)
            guard endpoint != 0 else { continue }
            var name: Unmanaged<CFString>?
            let status = MIDIObjectGetStringProperty(endpoint, kMIDIPropertyDisplayName, &name)
            if status == noErr, let name {
                found.append(MIDIOutputDevice(endpoint: endpoint, name: name.takeRetainedValue() as String))
            } else {
                found.append(MIDIOutputDevice(endpoint: endpoint, name: "MIDI Output \(index + 1)"))
            }
        }
        return found
    }
}

@MainActor
final class MIDIController: ObservableObject {
    @Published private(set) var devices: [MIDIOutputDevice]
    @Published private(set) var inputDevices: [MIDIInputDevice] = []

    private var client: MIDIClientRef
    private var outputPort: MIDIPortRef
    private let virtualSource: MIDIEndpointRef
    private var inputPort: MIDIPortRef = 0
    private var connectedSources = Set<MIDIEndpointRef>()
    private var sourceNames: [MIDIEndpointRef: String] = [:]
    private var runningStatuses: [MIDIEndpointRef: UInt8] = [:]
    private var sysexSources = Set<MIDIEndpointRef>()
    var onMessage: ((MIDIMessage) -> Void)?

    init() {
        client = 0
        outputPort = 0
        virtualSource = 0
        devices = []
    }

    init(setup: MIDIControllerSetup) {
        client = setup.client
        outputPort = setup.outputPort
        virtualSource = setup.virtualSource
        devices = setup.devices
        let status = MIDIInputPortCreate(
            client,
            "MidiPanel Monitor" as CFString,
            midiReadProc,
            UnsafeMutableRawPointer(Unmanaged.passUnretained(self).toOpaque()),
            &inputPort
        )
        if status != noErr {
            NSLog("MidiPanel: unable to create MIDI input port (%d)", status)
        } else {
            refreshInputSources()
        }
    }

    deinit {
        if inputPort != 0 { MIDIPortDispose(inputPort) }
        if outputPort != 0 { MIDIPortDispose(outputPort) }
        if virtualSource != 0 { MIDIEndpointDispose(virtualSource) }
        if client != 0 { MIDIClientDispose(client) }
    }

    func updateDevices(_ devices: [MIDIOutputDevice]) { self.devices = devices }

    func refreshInputSources() {
        guard inputPort != 0 else { return }
        let count = MIDIGetNumberOfSources()
        var currentSources = Set<MIDIEndpointRef>()
        var foundInputDevices: [MIDIInputDevice] = []

        for index in 0..<count {
            let source = MIDIGetSource(index)
            guard source != 0 else { continue }
            currentSources.insert(source)
            guard source != virtualSource else { continue }

            var name: Unmanaged<CFString>?
            let nameStatus = MIDIObjectGetStringProperty(source, kMIDIPropertyDisplayName, &name)
            let sourceName: String
            if nameStatus == noErr, let name {
                sourceName = name.takeRetainedValue() as String
            } else {
                sourceName = "MIDI Input \(index + 1)"
            }
            foundInputDevices.append(MIDIInputDevice(endpoint: source, name: sourceName))
            guard !connectedSources.contains(source) else { continue }

            let sourceReference = UnsafeMutableRawPointer(bitPattern: UInt(source))
            let status = MIDIPortConnectSource(inputPort, source, sourceReference)
            if status == noErr {
                connectedSources.insert(source)
                sourceNames[source] = sourceName
            } else {
                NSLog("MidiPanel: unable to connect MIDI source %@ (%d)", sourceName, status)
            }
        }
        inputDevices = foundInputDevices

        for source in connectedSources.subtracting(currentSources) {
            let status = MIDIPortDisconnectSource(inputPort, source)
            if status != noErr {
                NSLog("MidiPanel: unable to disconnect MIDI source (%d)", status)
            }
            connectedSources.remove(source)
            sourceNames.removeValue(forKey: source)
        }
    }

    nonisolated func enqueueInput(_ bytes: [UInt8], source: MIDIEndpointRef, receivedAt: Date) {
        DispatchQueue.main.async { [weak self] in
            self?.processInput(bytes, source: source, receivedAt: receivedAt)
        }
    }

    private func processInput(_ bytes: [UInt8], source: MIDIEndpointRef, receivedAt: Date) {
        let sourceName = sourceNames[source] ?? "MIDI Input"
        var cursor = 0
        var runningStatus = runningStatuses[source]

        func record(_ type: MIDIMessageType, _ summary: String, _ rawBytes: [UInt8]) {
            onMessage?(MIDIMessage(
                receivedAt: receivedAt,
                sourceEndpoint: source,
                source: sourceName,
                channel: rawBytes.first.flatMap { status in
                    status < 0xF0 ? Int(status & 0x0F) + 1 : nil
                },
                type: type,
                summary: summary,
                bytes: rawBytes.map { String(format: "%02X", $0) }.joined(separator: " ")
            ))
        }

        while cursor < bytes.count {
            if sysexSources.contains(source) {
                let start = cursor
                while cursor < bytes.count, bytes[cursor] != 0xF7 {
                    cursor += 1
                }
                if cursor < bytes.count {
                    cursor += 1
                    sysexSources.remove(source)
                }
                let fragment = Array(bytes[start..<cursor])
                record(.systemExclusive, "System Exclusive · \(fragment.count) bytes", fragment)
                continue
            }

            let byte = bytes[cursor]
            if byte >= 0xF8 {
                cursor += 1
                record(.systemRealtime, "\(realtimeName(byte))", [byte])
                continue
            }

            let status: UInt8
            if byte & 0x80 != 0 {
                status = byte
                cursor += 1
                if status < 0xF0 {
                    runningStatus = status
                } else {
                    runningStatus = nil
                }
            } else if let runningStatus {
                status = runningStatus
            } else {
                cursor += 1
                continue
            }

            if status == 0xF0 {
                sysexSources.insert(source)
                let start = cursor - 1
                while cursor < bytes.count, bytes[cursor] != 0xF7 {
                    cursor += 1
                }
                if cursor < bytes.count {
                    cursor += 1
                    sysexSources.remove(source)
                }
                let messageBytes = Array(bytes[start..<cursor])
                record(.systemExclusive, "System Exclusive · \(messageBytes.count) bytes", messageBytes)
                continue
            }

            if status == 0xF7 {
                cursor += 1
                record(.systemExclusive, "System Exclusive End", [status])
                continue
            }

            let dataLength = midiDataLength(for: status)
            var data: [UInt8] = []
            while cursor < bytes.count, data.count < dataLength {
                let nextByte = bytes[cursor]
                if nextByte >= 0xF8 {
                    cursor += 1
                    record(.systemRealtime, realtimeName(nextByte), [nextByte])
                } else if nextByte & 0x80 == 0 {
                    data.append(nextByte)
                    cursor += 1
                } else {
                    break
                }
            }
            guard data.count == dataLength else { break }

            let rawBytes = [status] + data
            if status < 0xF0 {
                let channel = Int(status & 0x0F) + 1
                let operation = status & 0xF0
                switch operation {
                case 0x80:
                    record(.noteOff, "\(noteName(data[0])) · Velocity \(data[1]) · Ch \(channel)", rawBytes)
                case 0x90:
                    let isNoteOff = data[1] == 0
                    record(
                        isNoteOff ? .noteOff : .noteOn,
                        "\(noteName(data[0])) · Velocity \(data[1]) · Ch \(channel)",
                        rawBytes
                    )
                case 0xA0:
                    record(.polyPressure, "\(noteName(data[0])) · Pressure \(data[1]) · Ch \(channel)", rawBytes)
                case 0xB0:
                    record(
                        .controlChange,
                        "\(controllerName(data[0])) (CC \(data[0])) · Value \(data[1]) · Ch \(channel)",
                        rawBytes
                    )
                case 0xC0:
                    record(
                        .programChange,
                        "Program \(Int(data[0]) + 1) (MIDI \(data[0])) · Ch \(channel)",
                        rawBytes
                    )
                case 0xD0:
                    record(.channelPressure, "Pressure \(data[0]) · Ch \(channel)", rawBytes)
                case 0xE0:
                    let value = Int(data[0]) | (Int(data[1]) << 7)
                    let bend = value - 8_192
                    let signedBend = bend >= 0 ? "+\(bend)" : "\(bend)"
                    record(.pitchBend, "\(signedBend) (\(value)) · Ch \(channel)", rawBytes)
                default:
                    record(.other, "MIDI message · Ch \(channel)", rawBytes)
                }
            } else {
                let dataSummary = data.isEmpty ? "" : " · \(data.map(String.init).joined(separator: " "))"
                record(.systemCommon, "\(systemCommonName(status))\(dataSummary)", rawBytes)
            }
        }

        if let runningStatus {
            runningStatuses[source] = runningStatus
        } else {
            runningStatuses.removeValue(forKey: source)
        }
    }

    private func midiDataLength(for status: UInt8) -> Int {
        if status >= 0xF0 {
            switch status {
            case 0xF1, 0xF3: 1
            case 0xF2: 2
            default: 0
            }
        } else {
            switch status & 0xF0 {
            case 0xC0, 0xD0: 1
            default: 2
            }
        }
    }

    private func noteName(_ note: UInt8) -> String {
        let names = ["C", "C♯", "D", "D♯", "E", "F", "F♯", "G", "G♯", "A", "A♯", "B"]
        return "\(names[Int(note) % names.count])\(Int(note) / 12 - 1) (Note \(note))"
    }

    private func controllerName(_ controller: UInt8) -> String {
        switch controller {
        case 0: "Bank Select MSB"
        case 1: "Modulation"
        case 5: "Portamento Time"
        case 6: "Data Entry MSB"
        case 7: "Volume"
        case 10: "Pan"
        case 11: "Expression"
        case 32: "Bank Select LSB"
        case 38: "Data Entry LSB"
        case 64: "Sustain Pedal"
        case 65: "Portamento"
        case 66: "Sostenuto"
        case 67: "Soft Pedal"
        case 71: "Resonance"
        case 72: "Release"
        case 73: "Attack"
        case 74: "Cutoff"
        case 91: "Reverb Send"
        case 93: "Chorus Send"
        case 120: "All Sound Off"
        case 121: "Reset All Controllers"
        case 123: "All Notes Off"
        default: "Control Change"
        }
    }

    private func realtimeName(_ status: UInt8) -> String {
        switch status {
        case 0xF8: "Timing Clock"
        case 0xFA: "Start"
        case 0xFB: "Continue"
        case 0xFC: "Stop"
        case 0xFE: "Active Sensing"
        case 0xFF: "System Reset"
        default: "System Real-time"
        }
    }

    private func systemCommonName(_ status: UInt8) -> String {
        switch status {
        case 0xF1: "MIDI Time Code"
        case 0xF2: "Song Position"
        case 0xF3: "Song Select"
        case 0xF6: "Tune Request"
        default: "System Common"
        }
    }

    func send(_ bytes: [UInt8], to endpoint: MIDIEndpointRef) {
        guard outputPort != 0, !bytes.isEmpty, bytes.count <= 256 else { return }
        var packetList = MIDIPacketList(numPackets: 0, packet: MIDIPacket())
        bytes.withUnsafeBufferPointer { buffer in
            guard let baseAddress = buffer.baseAddress else { return }
            let packet = MIDIPacketListInit(&packetList)
            MIDIPacketListAdd(
                &packetList,
                MemoryLayout<MIDIPacketList>.size,
                packet,
                0,
                bytes.count,
                baseAddress
            )
            let status = MIDISend(outputPort, endpoint, &packetList)
            if status != noErr {
                NSLog("MidiPanel: MIDI send failed (%d)", status)
            }
        }
    }

    func publish(_ bytes: [UInt8]) {
        guard virtualSource != 0, !bytes.isEmpty, bytes.count <= 256 else { return }
        var packetList = MIDIPacketList(numPackets: 0, packet: MIDIPacket())
        bytes.withUnsafeBufferPointer { buffer in
            guard let baseAddress = buffer.baseAddress else { return }
            let packet = MIDIPacketListInit(&packetList)
            MIDIPacketListAdd(
                &packetList,
                MemoryLayout<MIDIPacketList>.size,
                packet,
                0,
                bytes.count,
                baseAddress
            )
            MIDIReceived(virtualSource, &packetList)
        }
    }

    func sendController(_ controller: UInt8, value: UInt8, channel: Int, to endpoint: MIDIEndpointRef) {
        send([0xB0 | UInt8(channel - 1), controller, value], to: endpoint)
    }

    func sendProgramChange(_ program: UInt8, channel: Int, to endpoint: MIDIEndpointRef) {
        send([0xC0 | UInt8(channel - 1), min(program, 127)], to: endpoint)
    }

    func sendRPN(_ parameter: UInt8, value: Int, channel: Int, to endpoint: MIDIEndpointRef) {
        let value = min(max(value, 0), 16_383)
        let status = 0xB0 | UInt8(channel - 1)
        send([
            status, 101, 0,
            status, 100, parameter,
            status, 6, UInt8(value >> 7),
            status, 38, UInt8(value & 0x7F),
            status, 101, 127,
            status, 100, 127,
        ], to: endpoint)
    }

    func panic(to endpoint: MIDIEndpointRef) {
        var messages: [UInt8] = []
        for channel in 0..<16 {
            let status = 0xB0 | UInt8(channel)
            messages += [status, 64, 0, status, 120, 0, status, 123, 0]
        }
        send(messages, to: endpoint)
    }
}

private let midiReadProc: MIDIReadProc = { packetList, readProcRefCon, sourceRefCon in
    guard let readProcRefCon else { return }
    let controller = Unmanaged<MIDIController>.fromOpaque(readProcRefCon).takeUnretainedValue()
    let source = sourceRefCon.map { MIDIEndpointRef(UInt32(UInt(bitPattern: $0))) } ?? 0

    let mutablePacketList = UnsafeMutablePointer(mutating: packetList)
    withUnsafePointer(to: &mutablePacketList.pointee.packet) { firstPacketPointer in
        var packetPointer = UnsafeMutablePointer(mutating: firstPacketPointer)
        for _ in 0..<packetList.pointee.numPackets {
            let packet = packetPointer.pointee
            let bytes = withUnsafeBytes(of: packet.data) { Array($0.prefix(Int(packet.length))) }
            controller.enqueueInput(bytes, source: source, receivedAt: Date())
            packetPointer = MIDIPacketNext(packetPointer)
        }
    }
}
