import AppKit
import CoreMIDI
import SwiftUI

@main
enum MidiPanelMain {
    @MainActor static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
        withExtendedLifetime(delegate) {}
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var model: PanelModel?
    private let panel = MidiPanelWindow()
    private var statusItem: NSStatusItem!
    private var lastResignHide = Date.distantPast

    func applicationDidFinishLaunching(_ notification: Notification) {
        if !NSApp.setActivationPolicy(.accessory) {
            NSLog("MidiPanel: unable to set accessory activation policy")
        }
        installMainMenu()
        panel.install(rootView: MIDIInitializingView())
        panel.onResignKey = { [weak self] in self?.lastResignHide = Date() }
        panel.onOrderOut = { [weak self] in self?.model?.stopMonitoringInput() }
        prepareStatusItem()

        HotKeyManager.shared.onPress = { [weak self] in
            guard let self, self.model?.recordingShortcut != true else { return }
            self.togglePanel()
        }
        NSLog("MidiPanel: beginning MIDI setup")
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let setup = MIDIControllerFactory.prepare()
            DispatchQueue.main.async { [weak self] in
                guard let self else {
                    if setup.outputPort != 0 { MIDIPortDispose(setup.outputPort) }
                    if setup.virtualSource != 0 { MIDIEndpointDispose(setup.virtualSource) }
                    if setup.client != 0 { MIDIClientDispose(setup.client) }
                    return
                }
                let model = PanelModel(midi: MIDIController(setup: setup))
                self.model = model
                self.panel.install(rootView: ContentView().environmentObject(model))
                model.registerShortcut()
                self.statusItem.button?.toolTip = "MidiPanel"
                NSLog("MidiPanel: MIDI setup complete")
            }
        }
    }

    func prepareStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "pianokeys", accessibilityDescription: "MidiPanel")
            button.target = self
            button.action = #selector(statusItemClicked)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.toolTip = "Initializing MIDI…"
            NSLog("MidiPanel: status item created")
        } else {
            NSLog("MidiPanel: status item was created without a button")
        }
    }

    private func installMainMenu() {
        let mainMenu = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Quit MidiPanel", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        mainMenu.addItem(appItem)

        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu
        mainMenu.addItem(editItem)

        NSApp.mainMenu = mainMenu
    }

    @objc private func statusItemClicked() {
        if NSApp.currentEvent?.type == .rightMouseUp {
            let menu = NSMenu()
            let quit = menu.addItem(withTitle: "Quit MidiPanel", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
            quit.target = NSApp
            statusItem.menu = menu
            statusItem.button?.performClick(nil)
            statusItem.menu = nil
        } else {
            togglePanel()
        }
    }

    private func togglePanel() {
        guard model != nil, statusItem.button?.isEnabled == true else { return }
        if panel.isVisible {
            panel.orderOut(nil)
            return
        } else if Date().timeIntervalSince(lastResignHide) < 0.25 {
            return
        }

        NSApp.unhideWithoutActivation()
        var anchor = NSRect.zero
        var screen = NSScreen.main ?? NSScreen.screens[0]
        if let window = statusItem.button?.window, window.occlusionState.contains(.visible), let buttonScreen = window.screen {
            screen = buttonScreen
            anchor = window.frame
            anchor.origin.y = min(anchor.origin.y, screen.frame.maxY)
        } else {
            screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? screen
            anchor = NSRect(x: screen.frame.maxX - 16, y: screen.visibleFrame.maxY, width: 0, height: 0)
        }
        panel.position(below: anchor, in: screen)
        model?.prepareForPanelDisplay()
        panel.makeKeyAndOrderFront(nil)
    }
}

private struct MIDIInitializingView: View {
    var body: some View {
        ProgressView("Initializing MIDI…")
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

@MainActor
final class MidiPanelWindow: NSPanel {
    private static let panelSize = NSSize(width: 390, height: 700)
    fileprivate static let arrowHeight: CGFloat = 8
    private let frameView = PanelFrameView()
    private var hostingView: NSView?
    var onResignKey: (() -> Void)?
    var onOrderOut: (() -> Void)?

    init() {
        super.init(contentRect: .zero, styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        level = .mainMenu
        collectionBehavior = [.moveToActiveSpace]
        animationBehavior = .utilityWindow
        contentView = frameView
        setContentSize(NSSize(width: Self.panelSize.width, height: Self.panelSize.height + Self.arrowHeight))
    }

    func install<V: View>(rootView: V) {
        hostingView?.removeFromSuperview()
        let host = NSHostingView(rootView: rootView)
        host.translatesAutoresizingMaskIntoConstraints = false
        frameView.addSubview(host)
        NSLayoutConstraint.activate([
            host.leadingAnchor.constraint(equalTo: frameView.leadingAnchor),
            host.trailingAnchor.constraint(equalTo: frameView.trailingAnchor),
            host.bottomAnchor.constraint(equalTo: frameView.bottomAnchor),
            host.topAnchor.constraint(equalTo: frameView.topAnchor, constant: Self.arrowHeight),
        ])
        hostingView = host
    }

    func position(below anchor: NSRect, in screen: NSScreen) {
        let margin: CGFloat = 8
        var x = anchor.midX - frame.width / 2
        x = max(screen.frame.minX + margin, min(x, screen.frame.maxX - frame.width - margin))
        setFrameOrigin(NSPoint(x: x, y: anchor.minY - frame.height))
        frameView.arrowMidX = anchor.midX - x
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) { orderOut(nil) }
    override func orderOut(_ sender: Any?) {
        super.orderOut(sender)
        onOrderOut?()
    }
    override func resignKey() {
        super.resignKey()
        onResignKey?()
        orderOut(nil)
    }
}

final class PanelFrameView: NSVisualEffectView {
    var arrowMidX: CGFloat = 195 { didSet { needsLayout = true } }
    private let maskLayer = CAShapeLayer()

    init() {
        super.init(frame: .zero)
        material = .popover
        state = .active
        blendingMode = .behindWindow
        wantsLayer = true
        maskLayer.fillColor = NSColor.black.cgColor
        layer?.mask = maskLayer
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let arrowHeight = MidiPanelWindow.arrowHeight
        let body = NSRect(x: 0, y: 0, width: bounds.width, height: bounds.height - arrowHeight)
        let path = CGMutablePath()
        path.addRoundedRect(in: body, cornerWidth: 12, cornerHeight: 12)
        let mid = max(20, min(arrowMidX, bounds.width - 20))
        path.move(to: CGPoint(x: mid - arrowHeight, y: body.maxY))
        path.addLine(to: CGPoint(x: mid, y: bounds.height))
        path.addLine(to: CGPoint(x: mid + arrowHeight, y: body.maxY))
        path.closeSubpath()
        maskLayer.frame = bounds
        maskLayer.path = path
    }
}
