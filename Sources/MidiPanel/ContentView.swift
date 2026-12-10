import SwiftUI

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
