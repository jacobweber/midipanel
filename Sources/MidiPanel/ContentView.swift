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

private struct ControllerDefinition: Identifiable {
    let name: String
    let controller: UInt8
    let symbol: String
    let initialValue: Double
    let id: String

    init(name: String, controller: UInt8, symbol: String, initialValue: Double, id: String? = nil) {
        self.name = name
        self.controller = controller
        self.symbol = symbol
        self.initialValue = initialValue
        self.id = id ?? "\(controller)"
    }
}

private struct ProgramNumberFrameKey: PreferenceKey {
    static var defaultValue = CGRect.zero

    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        value = nextValue()
    }
}

private struct DropdownMenuLabel: View {
    let title: String
    var expands = false
    var width: CGFloat = 100.0

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "chevron.down")
                .font(.system(size: 8, weight: .semibold))
                .foregroundStyle(.tertiary)
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: expands ? .infinity : .infinity, alignment: .leading)
        }
        .foregroundStyle(.secondary)
        .frame(maxWidth: expands ? .infinity : width)
        .contentShape(Rectangle())
        .environment(\.layoutDirection, .leftToRight)
    }
}

struct ContentView: View {
    @EnvironmentObject private var model: PanelModel
    @FocusState private var isProgramNumberFocused: Bool
    @State private var programNumberFrame = CGRect.zero
    @State private var programNumberWhenEditingBegan: Int?
    @State private var showingTransformDocumentation = false
    private let controllers: [ControllerDefinition] = [
        .init(name: "Modulation", controller: 1, symbol: "waveform.path", initialValue: 0),
        .init(name: "Volume", controller: 7, symbol: "speaker.wave.2", initialValue: 100),
        .init(name: "Expression", controller: 11, symbol: "waveform", initialValue: 127),
        .init(name: "Pan", controller: 10, symbol: "arrow.left.and.right", initialValue: 64),
        .init(name: "Reverb", controller: 91, symbol: "water.waves", initialValue: 0),
        .init(name: "Chorus", controller: 93, symbol: "sparkles", initialValue: 0),
    ]

    private var controllerDefinitions: [ControllerDefinition] {
        controllers + model.customControllers.map {
            ControllerDefinition(
                name: $0.name,
                controller: $0.controller,
                symbol: "slider.horizontal.3",
                initialValue: 0,
                id: $0.id.uuidString
            )
        }
    }

    private var visibleInputMessages: [MIDIMessage] {
        model.inputMessages.filter { !model.hiddenMessageTypes.contains($0.type) }
    }

    private func sendProgramNumberIfChanged() {
        guard let previousProgramNumber = programNumberWhenEditingBegan else { return }
        programNumberWhenEditingBegan = model.programNumber
        guard model.programNumber != previousProgramNumber else { return }
        model.sendProgramChange(model.programNumber)
    }

    var body: some View {
        ZStack {
            mainPanel
                .opacity(model.showingSettings || showingTransformDocumentation ? 0 : 1)
                .allowsHitTesting(!model.showingSettings && !showingTransformDocumentation)
                .accessibilityHidden(model.showingSettings || showingTransformDocumentation)
            shortcutSettings
                .opacity(model.showingSettings && !showingTransformDocumentation ? 1 : 0)
                .allowsHitTesting(model.showingSettings && !showingTransformDocumentation)
                .accessibilityHidden(!model.showingSettings || showingTransformDocumentation)
            if showingTransformDocumentation {
                TransformDocumentationView {
                    showingTransformDocumentation = false
                }
                .zIndex(1)
            }
        }
        .frame(width: 390, height: 700)
        .background(.clear)
        .preferredColorScheme(.dark)
        .onChange(of: model.hiddenMessageTypes) { hiddenTypes in
            UserDefaults.standard.set(
                hiddenTypes.map(\.rawValue),
                forKey: "midiMonitorHiddenMessageTypes"
            )
        }
    }

    private var mainPanel: some View {
        VStack(spacing: 0) {
            header
            routing
            .padding(.horizontal, 18)
            .padding(.top, 14)
            .padding(.bottom, 16)
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 16) {
                    messageMonitorSection
                    performanceSection
                    controllerSection
                    tuningSection
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 18)
            }
        }
        .simultaneousGesture(
            SpatialTapGesture(coordinateSpace: .global).onEnded { value in
                if isProgramNumberFocused && !programNumberFrame.contains(value.location) {
                    isProgramNumberFocused = false
                }
            }
        )
        .onPreferenceChange(ProgramNumberFrameKey.self) { programNumberFrame = $0 }
        .onAppear {
            DispatchQueue.main.async { isProgramNumberFocused = false }
        }
        .onChange(of: model.panelFocusResetID) { _ in
            isProgramNumberFocused = false
            DispatchQueue.main.async { isProgramNumberFocused = false }
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "pianokeys")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Color.accentColor)
                .frame(width: 34, height: 34)
                .background(Color.accentColor.opacity(0.13), in: RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 2) {
                Text("MIDI Panel").font(.system(size: 15, weight: .semibold))
                Text("CONTROL SURFACE").font(.system(size: 9, weight: .medium, design: .rounded)).tracking(1.1).foregroundStyle(.secondary)
            }
            Spacer()
            Circle()
                .fill(model.hasSelectedDevice ? Color.green : Color.secondary.opacity(0.55))
                .frame(width: 7, height: 7)
            Text(model.hasSelectedDevice ? "Ready" : "No device")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
            panicButton
            Button {
                isProgramNumberFocused = false
                model.showingSettings = true
                model.stopShortcutRecording()
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Settings")
        }
        .padding(.horizontal, 20)
        .padding(.top, 20)
        .padding(.bottom, 12)
    }

    private var routing: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 8) {
                Text("INPUT").sectionCaption.frame(width: 80, alignment: .leading)
                Spacer()
                Menu {
                    Toggle("All Inputs", isOn: Binding(
                        get: { model.selectedInputDevice == nil },
                        set: { isSelected in
                            if isSelected {
                                model.selectedInputDevice = nil
                            }
                        }
                    ))
                    if !model.inputDevices.isEmpty {
                        Divider()
                        ForEach(model.inputDevices) { device in
                            Toggle(device.name, isOn: Binding(
                                get: { model.selectedInputDevice == device.endpoint },
                                set: { isSelected in
                                    if isSelected {
                                        model.selectedInputDevice = device.endpoint
                                    }
                                }
                            ))
                        }
                    }
                } label: {
                    DropdownMenuLabel(title: selectedInputDeviceName, width: 120)
                }
                .environment(\.layoutDirection, .leftToRight)
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .accessibilityLabel("MIDI input device, \(selectedInputDeviceName)")

                Menu {
                    Toggle("All Channels", isOn: Binding(
                        get: { model.selectedInputChannel == nil },
                        set: { isSelected in
                            if isSelected {
                                model.selectedInputChannel = nil
                            }
                        }
                    ))
                    Divider()
                    ForEach(1...16, id: \.self) { channel in
                        Toggle("Channel \(channel)", isOn: Binding(
                            get: { model.selectedInputChannel == channel },
                            set: { isSelected in
                                if isSelected {
                                    model.selectedInputChannel = channel
                                }
                            }
                        ))
                    }
                } label: {
                    DropdownMenuLabel(title: selectedInputChannelName, width: 120)
                }
                .environment(\.layoutDirection, .leftToRight)
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .accessibilityLabel("MIDI input channel, \(selectedInputChannelName)")
            }
            HStack(spacing: 8) {
                Text("OUTPUT").sectionCaption.frame(width: 80, alignment: .leading)
                Spacer()
                Menu {
                    if model.devices.isEmpty {
                        Text("No MIDI devices")
                    } else {
                        ForEach(model.devices) { device in
                            Toggle(device.name, isOn: Binding(
                                get: { model.selectedDevice == device.endpoint },
                                set: { isSelected in
                                    if isSelected {
                                        model.selectedDevice = device.endpoint
                                    }
                                }
                            ))
                        }
                    }
                    Divider()
                    Toggle("Send Incoming MIDI to Output", isOn: $model.forwardIncomingMIDI)
                        .help("Send incoming MIDI to the selected output. Transforms are applied first when enabled.")
                } label: {
                    DropdownMenuLabel(title: selectedDeviceName, width: 120)
                }
                .environment(\.layoutDirection, .leftToRight)
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .accessibilityLabel("MIDI output device, \(selectedDeviceName)")

                Menu {
                    ForEach(1...16, id: \.self) { channel in
                        Toggle("Channel \(channel)", isOn: Binding(
                            get: { model.channel == channel },
                            set: { isSelected in
                                if isSelected {
                                    model.channel = channel
                                }
                            }
                        ))
                    }
                } label: {
                    DropdownMenuLabel(title: "Channel \(model.channel)", width: 120)
                }
                .environment(\.layoutDirection, .leftToRight)
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .accessibilityLabel("MIDI output channel \(model.channel)")
            }
            HStack {
                Text("TRANSFORM").sectionCaption.frame(width: 80, alignment: .leading)
                Spacer()
                transformMenu
            }
        }
    }

    private var transformMenu: some View {
        Menu {
            Toggle("None", isOn: Binding(
                get: { model.selectedTransformPath == nil },
                set: { isSelected in
                    if isSelected {
                        model.selectedTransformPath = nil
                    }
                }
            ))
            if !model.transformFiles.isEmpty {
                ForEach(model.transformFiles) { file in
                    if let error = file.error {
                        Button("\(file.name) — \(error)") {}
                            .disabled(true)
                    } else {
                        Toggle(file.name, isOn: Binding(
                            get: { model.selectedTransformPath == file.id },
                            set: { isSelected in
                                if isSelected {
                                    model.selectedTransformPath = file.id
                                }
                            }
                        ))
                    }
                }
            } else if let error = model.transformFolderError {
                Text(error)
            } else {
                Text("No transform files")
            }
            Divider()
            Button("Open Transform Folder", systemImage: "folder") {
                model.openTransformFolder()
            }
            Button("Documentation", systemImage: "book") {
                showingTransformDocumentation = true
            }
        } label: {
            DropdownMenuLabel(title: model.selectedTransformName, width: 248)
        }
        .environment(\.layoutDirection, .leftToRight)
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .accessibilityLabel("Transform, \(model.selectedTransformName)")
        .help(model.transformFolderError ?? "Choose an incoming MIDI transform")
    }

    private var selectedDeviceName: String {
        model.devices.first { $0.endpoint == model.selectedDevice }?.name ?? "No MIDI devices"
    }

    private var selectedInputDeviceName: String {
        guard let endpoint = model.selectedInputDevice else { return "All Inputs" }
        return model.inputDevices.first { $0.endpoint == endpoint }?.name ?? "All Inputs"
    }

    private var selectedInputChannelName: String {
        model.selectedInputChannel.map { "Channel \($0)" } ?? "All Channels"
    }

    private var messageMonitorSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("MESSAGE MONITOR").sectionCaption
                Spacer()
                Menu {
                    ForEach(MIDIMessageType.allCases) { type in
                        Toggle(
                            type.title,
                            isOn: Binding(
                                get: { !model.hiddenMessageTypes.contains(type) },
                                set: { model.setMessageTypeVisible(type, isVisible: $0) }
                            )
                        )
                    }
                } label: {
                    DropdownMenuLabel(title: "Filter", width: 60)
                }
                .environment(\.layoutDirection, .leftToRight)
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .accessibilityLabel("Filter MIDI message types")
                Button("Clear", action: model.clearInputMessages)
                    .buttonStyle(.plain)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Color.accentColor)
                    .disabled(model.inputMessages.isEmpty)
                Button(model.isInputMonitorPaused ? "Resume" : "Pause", action: model.toggleInputMonitorPaused)
                    .buttonStyle(.plain)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Color.accentColor)
                    .accessibilityLabel(model.isInputMonitorPaused ? "Resume MIDI monitor" : "Pause MIDI monitor")
                    .frame(width: 50)
            }
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: true) {
                    if model.inputMessages.isEmpty {
                        Text("Waiting for MIDI input…")
                            .font(.system(size: 10))
                            .foregroundStyle(.tertiary)
                            .frame(maxWidth: .infinity, minHeight: 52, alignment: .center)
                    } else if visibleInputMessages.isEmpty {
                        Text("No messages match the filter")
                            .font(.system(size: 10))
                            .foregroundStyle(.tertiary)
                            .frame(maxWidth: .infinity, minHeight: 52, alignment: .center)
                    } else {
                        LazyVStack(alignment: .leading, spacing: 7) {
                            ForEach(visibleInputMessages) { message in
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 8) {
                                        Text(message.source)
                                            .lineLimit(1)
                                            .truncationMode(.tail)
                                        Spacer(minLength: 4)
                                        Text(message.receivedAt, style: .time)
                                            .monospacedDigit()
                                    }
                                    .font(.system(size: 9))
                                    .foregroundStyle(.secondary)
                                    Text(message.summary)
                                        .font(.system(size: 10, weight: .medium))
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    Text(message.bytes)
                                        .font(.system(size: 9, weight: .medium, design: .monospaced))
                                        .monospacedDigit()
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                        .textSelection(.enabled)
                                }
                                .id(message.id)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
                .frame(height: 112)
                .onChange(of: visibleInputMessages.last?.id) { _ in
                    if let latest = visibleInputMessages.last {
                        proxy.scrollTo(latest.id, anchor: .bottom)
                    }
                }
            }
            .padding(.horizontal, 10)
            .panelCard()
        }
    }

    private var panicButton: some View {
        Button(action: model.panic) {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 10))
                Text("Panic").font(.system(size: 11, weight: .semibold))
            }
            .foregroundStyle(Color.red)
            .padding(.horizontal, 9)
            .frame(height: 28)
            .background(Color.red.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.red.opacity(0.2), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .disabled(!model.hasSelectedDevice)
        .opacity(model.hasSelectedDevice ? 1 : 0.5)
        .accessibilityLabel("Panic")
        .help("Send All Sound Off and All Notes Off on every channel")
    }

    private var controllerSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionHeader("CONTROLLERS", detail: "CC")
            VStack(spacing: 0) {
                ForEach(controllerDefinitions) { definition in
                    ControllerSlider(
                        definition: definition,
                        value: Binding(
                            get: { model.controllerValues[definition.controller] ?? definition.initialValue },
                            set: { model.sendController(definition.controller, value: $0) }
                        ),
                        isEnabled: model.hasSelectedDevice,
                        reset: { model.sendController(definition.controller, value: definition.initialValue) }
                    )
                    if definition.id != controllerDefinitions.last?.id {
                        Divider().opacity(0.45).padding(.leading, 32)
                    }
                }
            }
            .padding(.horizontal, 12)
            .panelCard()
        }
    }

    private var performanceSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionHeader("PERFORMANCE", detail: "MIDI")
            VStack(spacing: 0) {
                HStack {
                    Label("Program Change", systemImage: "music.note.list")
                        .font(.system(size: 11, weight: .medium))
                    Spacer()
                    HStack(spacing: 5) {
                        Button {
                            model.sendProgramChange(model.programNumber - 1)
                        } label: {
                            Image(systemName: "minus")
                                .frame(width: 22, height: 22)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(!model.hasSelectedDevice || model.programNumber <= 1)
                        .accessibilityLabel("Previous program")

                        TextField(
                            "1",
                            value: Binding(
                                get: { model.programNumber },
                                set: { model.setProgramNumber($0) }
                            ),
                            format: .number
                        )
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .monospacedDigit()
                        .multilineTextAlignment(.center)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 52)
                        .focused($isProgramNumberFocused)
                        .onChange(of: isProgramNumberFocused) { isFocused in
                            if isFocused {
                                programNumberWhenEditingBegan = model.programNumber
                            } else {
                                sendProgramNumberIfChanged()
                            }
                        }
                        .background {
                            GeometryReader { proxy in
                                Color.clear.preference(
                                    key: ProgramNumberFrameKey.self,
                                    value: proxy.frame(in: .global)
                                )
                            }
                        }
                        .disabled(!model.hasSelectedDevice)
                        .onSubmit {
                            sendProgramNumberIfChanged()
                        }
                        .help("Press Return or click away to send this program change")
                        .accessibilityLabel("Program number, 1 to 128")

                        Button {
                            model.sendProgramChange(model.programNumber + 1)
                        } label: {
                            Image(systemName: "plus")
                                .frame(width: 22, height: 22)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(!model.hasSelectedDevice || model.programNumber >= 128)
                        .accessibilityLabel("Next program")
                    }
                }
                .padding(12)
            }
            .panelCard()
        }
    }

    private var tuningSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionHeader("TUNING", detail: "RPN")
            VStack(spacing: 0) {
                TuningSlider(
                    title: "Fine",
                    subtitle: "Fine pitch adjustment",
                    value: $model.fineTuning,
                    range: 0...16_383,
                    enabled: model.hasSelectedDevice,
                    display: "\(Int(model.fineTuning) - 8_192)",
                    reset: model.resetFineTuning,
                    changed: model.sendFineTuning,
                    stepDown: { model.stepFineTuning(-1) },
                    stepUp: { model.stepFineTuning(1) }
                )
                Divider().opacity(0.45).padding(.leading, 12)
                TuningSlider(
                    title: "Coarse",
                    subtitle: "Semitone steps",
                    value: $model.coarseTuning,
                    range: 0...16_383,
                    enabled: model.hasSelectedDevice,
                    display: "\(Int(model.coarseTuning / 128) - 64)",
                    reset: model.resetCoarseTuning,
                    changed: model.sendCoarseTuning,
                    stepDown: { model.stepCoarseTuning(-1) },
                    stepUp: { model.stepCoarseTuning(1) }
                )
            }
            .panelCard()
        }
    }

    private var shortcutSettings: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Button {
                    model.showingSettings = false
                    model.stopShortcutRecording()
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 12, weight: .semibold))
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Text("Settings").font(.system(size: 15, weight: .semibold))
                Spacer()
            }
            .padding(.horizontal, 20)
            .padding(.top, 20)
            .padding(.bottom, 14)

            Divider().opacity(0.45)

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("STARTUP").sectionCaption
                        Toggle(
                            "Open MidiPanel at login",
                            isOn: Binding(
                                get: { model.launchAtLogin },
                                set: { model.setLaunchAtLogin($0) }
                            )
                        )
                        .toggleStyle(.switch)
                        .font(.system(size: 12))
                        Text("Start MidiPanel automatically when you sign in.")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                        if let error = model.launchAtLoginError {
                            Label(error, systemImage: "exclamationmark.triangle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(.orange)
                        }
                    }

                    Divider().opacity(0.45)

                    VStack(alignment: .leading, spacing: 10) {
                        Text("CUSTOM CONTROLS").sectionCaption
                        Text("Add MIDI controller sliders to the main panel. Choose a name and CC number for each.")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                        ForEach($model.customControllers) { $custom in
                            HStack(spacing: 8) {
                                TextField("Name", text: $custom.name)
                                    .textFieldStyle(.roundedBorder)
                                    .frame(maxWidth: .infinity)
                                Text("CC")
                                    .font(.system(size: 10))
                                    .foregroundStyle(.secondary)
                                TextField(
                                    "CC",
                                    value: Binding(
                                        get: { Int(custom.controller) },
                                        set: { custom.controller = UInt8(min(max($0, 0), 127)) }
                                    ),
                                    format: .number
                                )
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 42)
                                Button {
                                    model.customControllers.removeAll { $0.id == custom.id }
                                } label: {
                                    Image(systemName: "minus.circle")
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                                .help("Remove custom control")
                            }
                        }
                        Button {
                            model.addCustomController()
                        } label: {
                            Label("Add Custom Control", systemImage: "plus")
                        }
                        .buttonStyle(.bordered)
                        .disabled(!model.canAddCustomController)
                    }

                    Divider().opacity(0.45)

                    VStack(alignment: .leading, spacing: 12) {
                        Text("KEYBOARD SHORTCUT").sectionCaption
                        Text("Use this shortcut from any app to show or hide MidiPanel.")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)

                        HStack(spacing: 10) {
                            Button {
                                model.recordingShortcut ? model.stopShortcutRecording() : model.startShortcutRecording()
                            } label: {
                                Text(model.recordingShortcut ? "Press shortcut…" : (model.shortcut?.label ?? "Click to record"))
                                    .font(.system(size: 14, weight: .medium, design: .rounded))
                                    .foregroundStyle(model.recordingShortcut ? Color.accentColor : (model.shortcut == nil ? .secondary : .primary))
                                    .frame(minWidth: 150)
                                    .padding(.vertical, 8)
                                    .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor)))
                                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(model.recordingShortcut ? Color.accentColor : Color.primary.opacity(0.15), lineWidth: model.recordingShortcut ? 2 : 1))
                            }
                            .buttonStyle(.plain)

                            if model.shortcut != nil {
                                Button("Clear") {
                                    model.stopShortcutRecording()
                                    model.shortcut = nil
                                }
                                .controlSize(.small)
                            }
                        }

                        if model.shortcutFailed {
                            Label("That shortcut is in use. Try another one.", systemImage: "exclamationmark.triangle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(.orange)
                        }

                        Text("Include at least one of ⌃ ⌥ ⌘. Press Esc to cancel recording; Delete to clear.")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.tertiary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(18)
            }
        }
    }

    private func sectionHeader(_ title: String, detail: String) -> some View {
        HStack {
            Text(title).sectionCaption
            Spacer()
            Text(detail)
                .font(.system(size: 9, weight: .semibold, design: .monospaced))
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 2)
    }
}

private struct ControllerSlider: View {
    let definition: ControllerDefinition
    @Binding var value: Double
    let isEnabled: Bool
    let reset: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: definition.symbol)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Color.accentColor.opacity(0.85))
                .frame(width: 18)
            Text(definition.name)
                .font(.system(size: 11, weight: .medium))
                .frame(width: 62, alignment: .leading)
                .lineLimit(1)
            Slider(value: $value, in: 0...127)
                .disabled(!isEnabled)
            Text("\(Int(value))")
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 25, alignment: .trailing)
            Button("Reset", action: reset)
                .buttonStyle(.plain)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(Color.accentColor)
                .frame(width: 38, alignment: .trailing)
                .disabled(!isEnabled)
        }
        .frame(height: 36)
    }
}

private struct TuningSlider: View {
    let title: String
    let subtitle: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let enabled: Bool
    let display: String
    let reset: () -> Void
    let changed: (Double) -> Void
    let stepDown: () -> Void
    let stepUp: () -> Void

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 12, weight: .medium))
                    Text(subtitle).font(.system(size: 10)).foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                Button(action: stepDown) {
                    Image(systemName: "minus")
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(!enabled)
                .accessibilityLabel("Decrease \(title.lowercased()) tuning")
                Text(display)
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .monospacedDigit()
                    .frame(width: 52, alignment: .center)
                Button(action: stepUp) {
                    Image(systemName: "plus")
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(!enabled)
                .accessibilityLabel("Increase \(title.lowercased()) tuning")
                Button("Reset", action: reset)
                    .buttonStyle(.plain)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Color.accentColor)
                    .disabled(!enabled)
            }
            Slider(
                value: Binding(
                    get: { value },
                    set: {
                        value = $0
                        changed($0)
                    }
                ),
                in: range
            )
            .disabled(!enabled)
        }
        .padding(12)
    }
}

private extension View {
    var sectionCaption: some View {
        self.font(.system(size: 9, weight: .semibold, design: .rounded))
            .tracking(0.9)
            .foregroundStyle(.secondary)
    }

    func panelCard() -> some View {
        background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 11))
            .overlay(RoundedRectangle(cornerRadius: 11).stroke(Color.primary.opacity(0.06), lineWidth: 1))
    }
}

#Preview {
    ContentView()
        .environmentObject(PanelModel(midi: MIDIController(), isPreview: true))
        .allowsHitTesting(false)
}
