import AppKit
import Carbon
import CoreMIDI
import ServiceManagement
import SwiftUI

@MainActor
final class PanelModel: ObservableObject {
    @Published var devices: [MIDIOutputDevice] = []
    @Published var selectedDevice: MIDIEndpointRef = 0 {
        didSet {
            if oldValue != selectedDevice {
                releaseSustain(on: oldValue, channel: channel)
            }
        }
    }
    @Published var channel = 1 {
        didSet {
            if oldValue != channel {
                releaseSustain(on: selectedDevice, channel: oldValue)
            }
        }
    }
    @Published var controllerValues = [UInt8: Double]()
    @Published private(set) var inputMessages: [MIDIMessage] = []
    @Published private(set) var panelFocusResetID = 0
    @Published var pitchBend = 8_192.0
    @Published var programNumber = 1
    @Published private(set) var sustainPedalOn = false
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

    func clearInputMessages() {
        inputMessages.removeAll()
    }

    func prepareForPanelDisplay() {
        panelFocusResetID += 1
    }

    private func appendInputMessage(_ message: MIDIMessage) {
        inputMessages.append(message)
        if inputMessages.count > 100 {
            inputMessages.removeFirst(inputMessages.count - 100)
        }
    }

    private let midi: MIDIController
    private var refreshTimer: Timer?
    private var shortcutRecorder: Any?
    private var refreshInProgress = false
    private var pendingTuningSends: [UInt8: Task<Void, Never>] = [:]

    init(midi: MIDIController) {
        self.midi = midi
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
        devices = midi.devices
        selectedDevice = devices.first?.endpoint ?? 0
        midi.onMessage = { [weak self] message in
            self?.appendInputMessage(message)
        }
        if let saved = UserDefaults.standard.dictionary(forKey: "shortcut"),
           let keyCode = saved["code"] as? Int,
           let modifiers = saved["mods"] as? Int,
           let label = saved["label"] as? String {
            shortcut = Shortcut(keyCode: UInt32(keyCode), modifiers: UInt32(modifiers), label: label)
        } else {
            shortcut = Shortcut(keyCode: 46, modifiers: UInt32(controlKey | optionKey), label: "⌃⌥M")
        }
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refreshDevices() }
        }
    }

    var hasSelectedDevice: Bool { devices.contains { $0.endpoint == selectedDevice } }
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

    func sendPitchBend(_ value: Double) {
        pitchBend = min(max(value.rounded(), 0), 16_383)
        guard hasSelectedDevice else { return }
        midi.sendPitchBend(UInt16(pitchBend), channel: channel, to: selectedDevice)
    }

    func centerPitchBend() {
        sendPitchBend(8_192)
    }

    func sendProgramChange(_ number: Int) {
        programNumber = min(max(number, 1), 128)
        guard hasSelectedDevice else { return }
        midi.sendProgramChange(UInt8(programNumber - 1), channel: channel, to: selectedDevice)
    }

    func setSustainPedal(_ isOn: Bool) {
        guard hasSelectedDevice else { return }
        guard sustainPedalOn != isOn else { return }
        sustainPedalOn = isOn
        midi.sendController(64, value: isOn ? 127 : 0, channel: channel, to: selectedDevice)
    }

    private func releaseSustain(on endpoint: MIDIEndpointRef, channel: Int) {
        guard sustainPedalOn else { return }
        sustainPedalOn = false
        guard endpoint != 0 else { return }
        midi.sendController(64, value: 0, channel: channel, to: endpoint)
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
        sustainPedalOn = false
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

    var body: some View {
        HStack(spacing: 6) {
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: expands ? .infinity : nil, alignment: .leading)
            Image(systemName: "chevron.down")
                .font(.system(size: 8, weight: .semibold))
                .foregroundStyle(.tertiary)
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 10)
        .frame(maxWidth: expands ? .infinity : nil)
        .frame(height: 30)
        .background(Color.primary.opacity(0.045), in: Capsule())
        .overlay(Capsule().stroke(Color.primary.opacity(0.06), lineWidth: 1))
        .contentShape(Capsule())
        .environment(\.layoutDirection, .leftToRight)
    }
}

struct ContentView: View {
    @EnvironmentObject private var model: PanelModel
    @FocusState private var isProgramNumberFocused: Bool
    @State private var programNumberFrame = CGRect.zero
    @State private var hiddenMessageTypes = Set(
        UserDefaults.standard
            .stringArray(forKey: "midiMonitorHiddenMessageTypes")?
            .compactMap { MIDIMessageType(rawValue: $0) } ?? []
    )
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
        model.inputMessages.filter { !hiddenMessageTypes.contains($0.type) }
    }

    var body: some View {
        ZStack {
            mainPanel
                .opacity(model.showingSettings ? 0 : 1)
                .allowsHitTesting(!model.showingSettings)
                .accessibilityHidden(model.showingSettings)
            shortcutSettings
                .opacity(model.showingSettings ? 1 : 0)
                .allowsHitTesting(model.showingSettings)
                .accessibilityHidden(!model.showingSettings)
        }
        .frame(width: 390, height: 700)
        .background(.clear)
        .preferredColorScheme(.dark)
        .onChange(of: hiddenMessageTypes) { hiddenTypes in
            UserDefaults.standard.set(
                hiddenTypes.map(\.rawValue),
                forKey: "midiMonitorHiddenMessageTypes"
            )
        }
    }

    private var mainPanel: some View {
        VStack(spacing: 0) {
            header
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 16) {
                    routing
                    messageMonitorSection
                    panicButton
                    performanceSection
                    controllerSection
                    tuningSection
                }
                .padding(.horizontal, 18)
                .padding(.top, 14)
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
        HStack(spacing: 8) {
            Menu {
                if model.devices.isEmpty {
                    Text("No MIDI devices")
                } else {
                    ForEach(model.devices) { device in
                        Button {
                            model.selectedDevice = device.endpoint
                        } label: {
                            if model.selectedDevice == device.endpoint {
                                Label(device.name, systemImage: "checkmark")
                            } else {
                                Text(device.name)
                            }
                        }
                    }
                }
            } label: {
                DropdownMenuLabel(title: selectedDeviceName, expands: true)
            }
            .environment(\.layoutDirection, .leftToRight)
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .frame(maxWidth: .infinity, minHeight: 38)
            .disabled(model.devices.isEmpty)

            Menu {
                ForEach(1...16, id: \.self) { channel in
                    Button {
                        model.channel = channel
                    } label: {
                        if model.channel == channel {
                            Label("Channel \(channel)", systemImage: "checkmark")
                        } else {
                            Text("Channel \(channel)")
                        }
                    }
                }
            } label: {
                DropdownMenuLabel(title: "Channel \(model.channel)")
            }
            .environment(\.layoutDirection, .leftToRight)
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .frame(height: 38)
            .accessibilityLabel("MIDI channel \(model.channel)")
        }
        .frame(height: 38)
    }

    private var selectedDeviceName: String {
        model.devices.first { $0.endpoint == model.selectedDevice }?.name ?? "No MIDI devices"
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
                                get: { !hiddenMessageTypes.contains(type) },
                                set: { isVisible in
                                    if isVisible {
                                        hiddenMessageTypes.remove(type)
                                    } else {
                                        hiddenMessageTypes.insert(type)
                                    }
                                }
                            )
                        )
                    }
                } label: {
                    DropdownMenuLabel(title: "Filter")
                }
                .environment(\.layoutDirection, .leftToRight)
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .accessibilityLabel("Filter MIDI message types")
                Button("Clear", action: model.clearInputMessages)
                    .buttonStyle(.plain)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Color.accentColor)
                    .disabled(model.inputMessages.isEmpty)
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
                    .font(.system(size: 12))
                Text("Panic").font(.system(size: 13, weight: .semibold))
                Spacer()
                Text("All Notes Off").font(.system(size: 11, weight: .medium)).opacity(0.78)
            }
            .foregroundStyle(Color.red)
            .padding(.horizontal, 14)
            .frame(height: 42)
            .background(Color.red.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.red.opacity(0.2), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .disabled(!model.hasSelectedDevice)
        .opacity(model.hasSelectedDevice ? 1 : 0.5)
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
                VStack(spacing: 7) {
                    HStack(spacing: 8) {
                        Image(systemName: "arrow.up.and.down")
                            .foregroundStyle(Color.accentColor.opacity(0.85))
                        Text("Pitch Bend")
                            .font(.system(size: 11, weight: .medium))
                        Spacer()
                        Text("\(Int(model.pitchBend) - 8_192)")
                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                        Button("Center", action: model.centerPitchBend)
                            .buttonStyle(.plain)
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(Color.accentColor)
                            .disabled(!model.hasSelectedDevice)
                    }
                    Slider(
                        value: Binding(
                            get: { model.pitchBend },
                            set: { model.sendPitchBend($0) }
                        ),
                        in: 0...16_383
                    )
                    .disabled(!model.hasSelectedDevice)
                }
                .padding(12)

                Divider().opacity(0.45).padding(.leading, 12)

                HStack {
                    Label("Sustain Pedal", systemImage: "pedal")
                        .font(.system(size: 11, weight: .medium))
                    Spacer()
                    Button(model.sustainPedalOn ? "On" : "Off") {
                        model.setSustainPedal(!model.sustainPedalOn)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .tint(model.sustainPedalOn ? Color.accentColor : Color.secondary)
                    .disabled(!model.hasSelectedDevice)
                }
                .padding(12)

                Divider().opacity(0.45).padding(.leading, 12)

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
                                set: { model.sendProgramChange($0) }
                            ),
                            format: .number
                        )
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .monospacedDigit()
                        .multilineTextAlignment(.center)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 52)
                        .focused($isProgramNumberFocused)
                        .background {
                            GeometryReader { proxy in
                                Color.clear.preference(
                                    key: ProgramNumberFrameKey.self,
                                    value: proxy.frame(in: .global)
                                )
                            }
                        }
                        .disabled(!model.hasSelectedDevice)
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
                    display: "\(Int(model.fineTuning))",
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
                    display: "\(Int(model.coarseTuning))",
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
            HStack {
                Text("0").foregroundStyle(.tertiary)
                Spacer()
                Text("16383").foregroundStyle(.tertiary)
            }
            .font(.system(size: 9, design: .monospaced))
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
