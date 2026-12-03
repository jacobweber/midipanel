# MidiPanel

A macOS menu-bar MIDI control surface with device and channel selection, a type-filterable incoming MIDI message monitor with readable values and raw bytes, controller sliders, pitch bend, sustain pedal, program changes, panic, and fine/coarse RPN tuning.

Controls send MIDI messages to the selected CoreMIDI destination. Fine tuning uses RPN 1; coarse tuning uses RPN 2 in 128-value steps. Use Settings to enable opening MidiPanel at login, add custom controller sliders, or record a global keyboard shortcut (default: `⌃⌥M`).

## Build and run

```bash
swift run                  # run from the terminal
./build-app.sh             # universal dist/MidiPanel.app
./build-app.sh --native    # build for the current architecture
```

Requires macOS 13 or later.
