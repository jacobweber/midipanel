import AppKit
import Carbon
import CoreMIDI
import ServiceManagement
import SwiftUI

@MainActor
final class PanelModel: ObservableObject {
    private let maxInputMessages = 100
    private var isMonitoringInput = false
    @Published private(set) var transformFiles: [MIDITransformFile] = []
    @Published private(set) var transformFolderError: String?
    @Published var selectedTransformPath: String? {
        didSet {
            if let selectedTransformPath {
                UserDefaults.standard.set(selectedTransformPath, forKey: "selectedMIDITransform")
            } else {
                UserDefaults.standard.removeObject(forKey: "selectedMIDITransform")
            }
        }
    }
    @Published var devices: [MIDIOutputDevice] = []
    @Published private(set) var inputDevices: [MIDIInputDevice] = []
    @Published var selectedDevice: MIDIEndpointRef = 0
    @Published var selectedInputDevice: MIDIEndpointRef?
    @Published var selectedInputChannel: Int?
    @Published var forwardIncomingMIDI =
        (UserDefaults.standard.object(forKey: "forwardIncomingMIDI") as? Bool)
        ?? (UserDefaults.standard.object(forKey: "alsoSendTransformedToOutput") as? Bool)
        ?? true {
        didSet {
            UserDefaults.standard.set(forwardIncomingMIDI, forKey: "forwardIncomingMIDI")
        }
    }
    @Published var channel = 1
    @Published var controllerValues = [UInt8: Double]()
    @Published private(set) var inputMessages: [MIDIMessage] = []
    @Published private(set) var hiddenMessageTypes = Set<MIDIMessageType>()
    @Published private(set) var isInputMonitorPaused = false
    @Published private(set) var panelFocusResetID = 0
    @Published var programNumber = 1
    @Published var fineTuning = 8_192.0
    @Published var coarseTuning = 8_192.0
    @Published private(set) var launchAtLogin: Bool
    @Published private(set) var launchAtLoginError: String?
    @Published var customControllers: [CustomController] {
        didSet { persistCustomControllers() }
    }
    @Published var showingSettings = false
    @Published var recordingShortcut = false
    @Published var shortcutFailed = false
    @Published var shortcut: Shortcut? {
        didSet {
            if let shortcut {
                UserDefaults.standard.set([
                    "code": Int(shortcut.keyCode),
                    "mods": Int(shortcut.modifiers),
                    "label": shortcut.label,
                ], forKey: "shortcut")
            } else {
                UserDefaults.standard.removeObject(forKey: "shortcut")
            }
            if !recordingShortcut {
                shortcutFailed = !HotKeyManager.shared.register(shortcut)
            }
        }
    }

    private struct NoteKey: Hashable {
        let source: String
        let channel: Int
        let note: Int
    }

    private struct ActiveNote {
        let endpoint: MIDIEndpointRef?
        let pitch: Int
        let channel: Int
        let shouldPublish: Bool
        let isSuppressed: Bool
        let echoCount: Int
        let echoDelayMilliseconds: Int
        let echoDecayPercent: Int
        let durationMilliseconds: Int?
    }

    private var activeNotes: [NoteKey: [ActiveNote]] = [:]

    var selectedTransform: MIDITransform? {
        transformFiles.first { $0.id == selectedTransformPath }?.transform
    }

    var selectedTransformName: String {
        transformFiles.first { $0.id == selectedTransformPath }?.name ?? "None"
    }

    func clearInputMessages() {
        inputMessages.removeAll()
    }

    func toggleInputMonitorPaused() {
        isInputMonitorPaused.toggle()
    }

    func setMessageTypeVisible(_ type: MIDIMessageType, isVisible: Bool) {
        if isVisible {
            hiddenMessageTypes.remove(type)
        } else {
            hiddenMessageTypes.insert(type)
        }
    }

    func prepareForPanelDisplay() {
        isMonitoringInput = true
        panelFocusResetID += 1
    }

    private func appendInputMessage(_ message: MIDIMessage) {
        guard isMonitoringInput, !isInputMonitorPaused, !hiddenMessageTypes.contains(message.type) else { return }
        inputMessages.append(message)
        if inputMessages.count > maxInputMessages {
            inputMessages.removeFirst(inputMessages.count - maxInputMessages)
        }
    }

    func stopMonitoringInput() {
        isMonitoringInput = false
    }

    func refreshTransformFiles() {
        do {
            let folder = transformFolderURL
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let urls = try FileManager.default.contentsOfDirectory(
                at: folder,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles]
            )
            transformFiles = urls
                .filter { $0.pathExtension.lowercased() == "miditransform" }
                .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
                .map { url in
                    do {
                        let source = try String(contentsOf: url, encoding: .utf8)
                        return MIDITransformFile(url: url, transform: try MIDITransform.parse(source), error: nil)
                    } catch {
                        NSLog("MidiPanel: unable to load transform %@: %@", url.lastPathComponent, error.localizedDescription)
                        return MIDITransformFile(url: url, transform: nil, error: error.localizedDescription)
                    }
                }
            transformFolderError = nil
            if let selectedTransformPath,
               !transformFiles.contains(where: { $0.id == selectedTransformPath && $0.transform != nil }) {
                self.selectedTransformPath = nil
            }
        } catch {
            transformFolderError = error.localizedDescription
            NSLog("MidiPanel: unable to read transform folder: %@", error.localizedDescription)
        }
    }

    func openTransformFolder() {
        do {
            try FileManager.default.createDirectory(at: transformFolderURL, withIntermediateDirectories: true)
            guard NSWorkspace.shared.open(transformFolderURL) else {
                transformFolderError = "The transform folder could not be opened."
                NSLog("MidiPanel: unable to open transform folder")
                return
            }
            transformFolderError = nil
        } catch {
            transformFolderError = error.localizedDescription
            NSLog("MidiPanel: unable to open transform folder: %@", error.localizedDescription)
        }
    }

    private var transformFolderURL: URL {
        FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MidiPanel", isDirectory: true)
            .appendingPathComponent("Transforms", isDirectory: true)
    }

    private func forwardIncomingMessage(_ message: MIDIMessage) {
        let inputBytes = message.bytes.split(separator: " ").compactMap { UInt8($0, radix: 16) }
        guard !inputBytes.isEmpty, inputBytes.count == message.bytes.split(separator: " ").count else { return }
        let activeTransform = selectedTransform
        let transform = activeTransform ?? MIDITransform()
        let endpoint = forwardIncomingMIDI && hasSelectedDevice ? selectedDevice : nil
        let inputOperation = inputBytes[0] & 0xF0
        let inputChannel = Int(inputBytes[0] & 0x0F)
        let inputPitch = inputBytes.count >= 2 ? Int(inputBytes[1]) : 0
        let inputKey = NoteKey(source: message.source, channel: inputChannel, note: inputPitch)
        let isInputNoteOn = inputBytes.count >= 3 && inputOperation == 0x90 && inputBytes[2] > 0
        let isInputNoteOff = inputBytes.count >= 3 &&
            (inputOperation == 0x80 || (inputOperation == 0x90 && inputBytes[2] == 0))
        guard endpoint != nil || activeTransform != nil ||
            (isInputNoteOff && activeNotes[inputKey]?.isEmpty == false) else { return }

        let bytes: [UInt8]
        if let activeTransform {
            if let transformedBytes = activeTransform.transformedMessage(inputBytes) {
                bytes = transformedBytes
            } else if isInputNoteOff, activeNotes[inputKey]?.isEmpty == false {
                bytes = inputBytes
            } else if isInputNoteOn, activeTransform.filtersVelocityNoteOn(inputBytes) {
                activeNotes[inputKey, default: []].append(ActiveNote(
                    endpoint: nil,
                    pitch: inputPitch,
                    channel: inputChannel,
                    shouldPublish: false,
                    isSuppressed: true,
                    echoCount: 0,
                    echoDelayMilliseconds: 0,
                    echoDecayPercent: 100,
                    durationMilliseconds: nil
                ))
                return
            } else {
                return
            }
        } else {
            bytes = inputBytes
        }
        let shouldPublish = activeTransform != nil
        guard bytes.count >= 3, bytes[0] < 0xF0 else {
            sendForwarded(bytes, to: endpoint, publish: shouldPublish)
            return
        }

        let operation = bytes[0] & 0xF0
        guard operation == 0x80 || operation == 0x90 else {
            sendForwarded(bytes, to: endpoint, publish: shouldPublish)
            return
        }

        let outputChannel = Int(bytes[0] & 0x0F)
        let isNoteOn = operation == 0x90 && bytes[2] > 0
        let key = inputKey

        if isNoteOn {
            let activeNote = ActiveNote(
                endpoint: endpoint,
                pitch: Int(bytes[1]),
                channel: outputChannel,
                shouldPublish: shouldPublish,
                isSuppressed: false,
                echoCount: transform.echoCount,
                echoDelayMilliseconds: transform.echoDelayMilliseconds,
                echoDecayPercent: transform.echoDecayPercent,
                durationMilliseconds: transform.durationMilliseconds
            )
            activeNotes[key, default: []].append(activeNote)
            let status = 0x90 | UInt8(outputChannel)
            sendForwarded([status, bytes[1], bytes[2]], to: endpoint, publish: shouldPublish)
            if transform.echoCount > 0 {
                for echo in 1...transform.echoCount {
                    let velocity = echoVelocity(bytes[2], decayPercent: transform.echoDecayPercent, echo: echo)
                    scheduleMIDISend(
                        [status, bytes[1], velocity],
                        afterMilliseconds: transform.echoDelayMilliseconds * echo,
                        to: endpoint,
                        publish: shouldPublish
                    )
                }
            }
            if let duration = transform.durationMilliseconds {
                for echo in 0...transform.echoCount {
                    scheduleMIDISend(
                        [0x80 | UInt8(outputChannel), bytes[1], 0],
                        afterMilliseconds: duration + transform.echoDelayMilliseconds * echo,
                        to: endpoint,
                        publish: shouldPublish
                    )
                }
            }
            return
        }

        guard var notes = activeNotes[key], !notes.isEmpty else {
            sendForwarded(bytes, to: endpoint, publish: shouldPublish)
            return
        }
        let note = notes.removeFirst()
        if notes.isEmpty {
            activeNotes.removeValue(forKey: key)
        } else {
            activeNotes[key] = notes
        }
        guard !note.isSuppressed else { return }
        guard note.durationMilliseconds == nil else { return }

        let offStatus = 0x80 | UInt8(note.channel)
        sendForwarded(
            [offStatus, UInt8(note.pitch), bytes[2]],
            to: note.endpoint,
            publish: note.shouldPublish
        )
        if note.echoCount > 0 {
            for echo in 1...note.echoCount {
                scheduleMIDISend(
                    [offStatus, UInt8(note.pitch), bytes[2]],
                    afterMilliseconds: note.echoDelayMilliseconds * echo,
                    to: note.endpoint,
                    publish: note.shouldPublish
                )
            }
        }
    }

    private func sendForwarded(_ bytes: [UInt8], to endpoint: MIDIEndpointRef?, publish: Bool) {
        if let endpoint {
            midi.send(bytes, to: endpoint)
        }
        if publish {
            midi.publish(bytes)
        }
    }

    private func echoVelocity(_ velocity: UInt8, decayPercent: Int, echo: Int) -> UInt8 {
        let scaled = Double(velocity) * pow(Double(decayPercent) / 100, Double(echo))
        return UInt8(min(max(Int(scaled.rounded()), 1), 127))
    }

    private func scheduleMIDISend(
        _ bytes: [UInt8],
        afterMilliseconds delay: Int,
        to endpoint: MIDIEndpointRef?,
        publish: Bool
    ) {
        Task { @MainActor [weak self] in
            do {
                try await Task.sleep(nanoseconds: UInt64(delay) * 1_000_000)
            } catch {
                return
            }
            self?.sendForwarded(bytes, to: endpoint, publish: publish)
        }
    }

    private let midi: MIDIController
    private var refreshTimer: Timer?
    private var shortcutRecorder: Any?
    private var refreshInProgress = false
    private var pendingTuningSends: [UInt8: Task<Void, Never>] = [:]

    init(midi: MIDIController, isPreview: Bool = false) {
        self.midi = midi
        if isPreview {
            launchAtLogin = false
            customControllers = []
            return
        }

        let loginStatus = SMAppService.mainApp.status
        launchAtLogin = loginStatus == .enabled || loginStatus == .requiresApproval
        if let data = UserDefaults.standard.data(forKey: "customControllers") {
            do {
                customControllers = try JSONDecoder().decode([CustomController].self, from: data)
            } catch {
                NSLog("MidiPanel: unable to load custom controllers: %@", error.localizedDescription)
                customControllers = []
            }
        } else {
            customControllers = []
        }
        hiddenMessageTypes = Set(
            UserDefaults.standard
                .stringArray(forKey: "midiMonitorHiddenMessageTypes")?
                .compactMap { MIDIMessageType(rawValue: $0) } ?? []
        )
        devices = midi.devices
        inputDevices = midi.inputDevices
        selectedDevice = devices.first?.endpoint ?? 0
        midi.onMessage = { [weak self] message in
            guard let self, self.acceptsInput(message) else { return }
            self.forwardIncomingMessage(message)
            self.appendInputMessage(message)
        }
        selectedTransformPath = UserDefaults.standard.string(forKey: "selectedMIDITransform")
        refreshTransformFiles()
        if let saved = UserDefaults.standard.dictionary(forKey: "shortcut"),
           let keyCode = saved["code"] as? Int,
           let modifiers = saved["mods"] as? Int,
           let label = saved["label"] as? String {
            shortcut = Shortcut(keyCode: UInt32(keyCode), modifiers: UInt32(modifiers), label: label)
        } else {
            shortcut = Shortcut(keyCode: 46, modifiers: UInt32(controlKey | optionKey), label: "⌃⌥M")
        }
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refreshDevices()
                self?.refreshTransformFiles()
            }
        }
    }

    var hasSelectedDevice: Bool { devices.contains { $0.endpoint == selectedDevice } }
    private func acceptsInput(_ message: MIDIMessage) -> Bool {
        (selectedInputDevice == nil || selectedInputDevice == message.sourceEndpoint)
            && (selectedInputChannel == nil || message.channel == nil || selectedInputChannel == message.channel)
    }

    var canAddCustomController: Bool {
        let usedControllers = Set(customControllers.map(\.controller))
            .union([1, 7, 10, 11, 91, 93])
        return (20...119).contains { !usedControllers.contains(UInt8($0)) }
    }

    func refreshDevices() {
        guard !refreshInProgress else { return }
        refreshInProgress = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let updated = MIDIControllerFactory.readDevices()
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.refreshInProgress = false
                self.midi.refreshInputSources()
                self.inputDevices = self.midi.inputDevices
                if let selectedInputDevice = self.selectedInputDevice,
                   !self.inputDevices.contains(where: { $0.endpoint == selectedInputDevice }) {
                    self.selectedInputDevice = nil
                }
                guard updated != self.devices else { return }
                self.devices = updated
                self.midi.updateDevices(updated)
                if !self.hasSelectedDevice {
                    self.selectedDevice = updated.first?.endpoint ?? 0
                }
            }
        }
    }

    func sendController(_ controller: UInt8, value: Double) {
        let value = UInt8(min(max(Int(value.rounded()), 0), 127))
        controllerValues[controller] = Double(value)
        guard hasSelectedDevice else { return }
        midi.sendController(controller, value: value, channel: channel, to: selectedDevice)
    }

    func sendProgramChange(_ number: Int) {
        setProgramNumber(number)
        guard hasSelectedDevice else { return }
        midi.sendProgramChange(UInt8(programNumber - 1), channel: channel, to: selectedDevice)
    }

    func setProgramNumber(_ number: Int) {
        programNumber = min(max(number, 1), 128)
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        launchAtLoginError = nil
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            let status = SMAppService.mainApp.status
            launchAtLogin = status == .enabled || status == .requiresApproval
            if enabled, status == .requiresApproval {
                launchAtLoginError = "Allow MidiPanel in System Settings > General > Login Items."
            }
        } catch {
            let status = SMAppService.mainApp.status
            launchAtLogin = status == .enabled || status == .requiresApproval
            launchAtLoginError = error.localizedDescription
            NSLog("MidiPanel: unable to update login item: %@", error.localizedDescription)
        }
    }

    func sendFineTuning(_ value: Double) {
        fineTuning = min(max(value.rounded(), 0), 16_383)
        scheduleTuningSend(parameter: 1, value: Int(fineTuning))
    }

    func sendCoarseTuning(_ value: Double) {
        let stepped = (value / 128).rounded() * 128
        coarseTuning = min(max(stepped, 0), 16_383)
        scheduleTuningSend(parameter: 2, value: Int(coarseTuning))
    }

    func resetFineTuning() {
        fineTuning = 8_192
        sendTuningImmediately(parameter: 1, value: 8_192)
    }

    func resetCoarseTuning() {
        coarseTuning = 8_192
        sendTuningImmediately(parameter: 2, value: 8_192)
    }

    func stepCoarseTuning(_ amount: Double) {
        let stepped = ((coarseTuning + amount * 128) / 128).rounded() * 128
        coarseTuning = min(max(stepped, 0), 16_383)
        sendTuningImmediately(parameter: 2, value: Int(coarseTuning))
    }

    func stepFineTuning(_ amount: Double) {
        fineTuning = min(max(fineTuning + amount, 0), 16_383)
        sendTuningImmediately(parameter: 1, value: Int(fineTuning))
    }

    func addCustomController() {
        let usedControllers = Set(customControllers.map(\.controller))
            .union([1, 7, 10, 11, 91, 93])
        guard let controller = (20...119).first(where: { !usedControllers.contains(UInt8($0)) }) else {
            return
        }
        let usedNames = Set(customControllers.map(\.name))
        var index = 1
        while usedNames.contains("Custom \(index)") {
            index += 1
        }
        customControllers.append(
            CustomController(name: "Custom \(index)", controller: UInt8(controller))
        )
    }

    func panic() {
        guard hasSelectedDevice else { return }
        midi.panic(to: selectedDevice)
    }

    func registerShortcut() {
        shortcutFailed = !HotKeyManager.shared.register(shortcut)
    }

    func startShortcutRecording() {
        guard !recordingShortcut else { return }
        recordingShortcut = true
        shortcutFailed = false
        _ = HotKeyManager.shared.register(nil)
        guard let recorder = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
            guard let self, self.recordingShortcut else { return event }
            let noModifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty
            if event.keyCode == 53 {
                self.stopShortcutRecording()
            } else if noModifiers && (event.keyCode == 51 || event.keyCode == 117) {
                self.shortcut = nil
                self.stopShortcutRecording()
            } else if let shortcut = Shortcut.from(event: event) {
                self.shortcut = shortcut
                self.stopShortcutRecording()
            } else {
                NSSound.beep()
            }
            return nil
        }) else {
            recordingShortcut = false
            shortcutFailed = !HotKeyManager.shared.register(shortcut)
            NSLog("MidiPanel: unable to monitor shortcut recording")
            return
        }
        shortcutRecorder = recorder
    }

    func stopShortcutRecording() {
        guard recordingShortcut else { return }
        recordingShortcut = false
        let recorder = shortcutRecorder
        shortcutRecorder = nil
        DispatchQueue.main.async { [weak self] in
            if let recorder { NSEvent.removeMonitor(recorder) }
            guard let self, !self.recordingShortcut else { return }
            self.shortcutFailed = !HotKeyManager.shared.register(self.shortcut)
        }
    }

    private func sendRPN(_ parameter: UInt8, value: Int) {
        guard hasSelectedDevice else { return }
        midi.sendRPN(parameter, value: value, channel: channel, to: selectedDevice)
    }

    private func scheduleTuningSend(parameter: UInt8, value: Int) {
        guard hasSelectedDevice else { return }
        pendingTuningSends[parameter]?.cancel()
        let endpoint = selectedDevice
        let channel = channel
        pendingTuningSends[parameter] = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(nanoseconds: 50_000_000)
            } catch {
                return
            }
            guard let self else { return }
            self.pendingTuningSends[parameter] = nil
            self.midi.sendRPN(parameter, value: value, channel: channel, to: endpoint)
        }
    }

    private func sendTuningImmediately(parameter: UInt8, value: Int) {
        pendingTuningSends[parameter]?.cancel()
        pendingTuningSends[parameter] = nil
        sendRPN(parameter, value: value)
    }

    private func persistCustomControllers() {
        do {
            let data = try JSONEncoder().encode(customControllers)
            UserDefaults.standard.set(data, forKey: "customControllers")
        } catch {
            NSLog("MidiPanel: unable to save custom controllers: %@", error.localizedDescription)
        }
    }
}

struct CustomController: Identifiable, Codable {
    var id = UUID()
    var name: String
    var controller: UInt8
}

