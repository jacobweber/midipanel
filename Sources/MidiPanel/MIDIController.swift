import CoreMIDI
import Foundation

struct MIDIOutputDevice: Identifiable, Hashable, Sendable {
    let endpoint: MIDIEndpointRef
    let name: String

    var id: MIDIEndpointRef { endpoint }
}

struct MIDIControllerSetup: Sendable {
    let client: MIDIClientRef
    let outputPort: MIDIPortRef
    let devices: [MIDIOutputDevice]
}

enum MIDIControllerFactory {
    static func prepare() -> MIDIControllerSetup {
        var client = MIDIClientRef()
        let clientStatus = MIDIClientCreate("MidiPanel" as CFString, nil, nil, &client)
        guard clientStatus == noErr else {
            NSLog("MidiPanel: unable to create CoreMIDI client (%d)", clientStatus)
            return MIDIControllerSetup(client: 0, outputPort: 0, devices: readDevices())
        }

        var outputPort = MIDIPortRef()
        let portStatus = MIDIOutputPortCreate(client, "MidiPanel Output" as CFString, &outputPort)
        guard portStatus == noErr else {
            NSLog("MidiPanel: unable to create CoreMIDI output port (%d)", portStatus)
            MIDIClientDispose(client)
            return MIDIControllerSetup(client: 0, outputPort: 0, devices: readDevices())
        }

        return MIDIControllerSetup(client: client, outputPort: outputPort, devices: readDevices())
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

    private var client: MIDIClientRef
    private var outputPort: MIDIPortRef

    init(setup: MIDIControllerSetup) {
        client = setup.client
        outputPort = setup.outputPort
        devices = setup.devices
    }

    deinit {
        if outputPort != 0 { MIDIPortDispose(outputPort) }
        if client != 0 { MIDIClientDispose(client) }
    }

    func updateDevices(_ devices: [MIDIOutputDevice]) { self.devices = devices }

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

    func sendController(_ controller: UInt8, value: UInt8, channel: Int, to endpoint: MIDIEndpointRef) {
        send([0xB0 | UInt8(channel - 1), controller, value], to: endpoint)
    }

    func sendPitchBend(_ value: UInt16, channel: Int, to endpoint: MIDIEndpointRef) {
        let value = min(value, 16_383)
        send([
            0xE0 | UInt8(channel - 1),
            UInt8(value & 0x7F),
            UInt8((value >> 7) & 0x7F),
        ], to: endpoint)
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
