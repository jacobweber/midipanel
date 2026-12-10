# MidiPanel

A macOS menu-bar MIDI control surface with input and output device/channel selection, a pausable, type-filterable incoming MIDI message monitor with readable values and raw bytes, controller sliders, program changes, panic, and fine/coarse RPN tuning.

Controls send MIDI messages to the selected CoreMIDI destination. Fine tuning uses RPN 1; coarse tuning uses RPN 2 in 128-value steps. Use Settings to enable opening MidiPanel at login, add custom controller sliders, or record a global keyboard shortcut (default: `⌃⌥M`).

## MIDI transforms

The **Transform** menu applies a text transformation to incoming MIDI and publishes the transformed stream through the CoreMIDI virtual source **MidiPanel Transform**, which appears as a MIDI input in other apps. The **Send Incoming MIDI to Output** setting in the output device menu controls whether incoming MIDI is also sent to the selected hardware output; messages are transformed first when a transform is selected. Turning **Send Incoming MIDI to Output** off does not affect the virtual source or MIDI messages sent by MidiPanel's controls. Choose **Documentation** in the Transform menu for the in-app guide, or **Open Transform Folder…** to edit scripts. Files in `~/Library/Application Support/MidiPanel/Transforms` with the `.miditransform` extension are loaded automatically.

Each non-empty line is one command. Lines may end with a `#` comment. Commands:

```text
transpose <semitones>           # -127 to 127; shifts every note
transpose-channel <channel> <semitones> # per-input-channel shift, -127 to 127
map <input-note> <output-note>  # MIDI note numbers, 0 to 127
invert <pivot-note>             # mirror notes around MIDI note 0 to 127
scale <root> <name>             # root pitch class 0 to 11; major, minor, major-pentatonic, minor-pentatonic, blues
filter channel <channel>        # pass channel voice messages on channel 1 to 16
filter note <min> <max>         # pass notes in this inclusive range, 0 to 127
filter velocity <min> <max>     # pass note-ons with velocity in this inclusive range, 1 to 127
channel <input> <output>        # remap a MIDI channel, 1 to 16
mapcc <input-cc> <output-cc>    # remap a control number, 0 to 127
mapccvalue <cc> <in-min> <in-max> <out-min> <out-max> # remap a CC value range, values 0 to 127
velocity <percent>              # scale note velocity, 1 to 200 percent
random-velocity <min> <max>     # choose a random nonzero note-on velocity, 1 to 127
velocitycurve <exponent>        # apply a curve, 0.1 to 4.0
duration <milliseconds>        # fixed output note length, 1 to 60000
echo <count> <delay-ms> <decay-percent>
```

Lines beginning with `#` and trailing `#` comments are ignored. `map`, `channel`, `transpose-channel`, `mapcc`, and `mapccvalue` can be repeated; the last mapping for a given input wins. Notes are mapped, inverted around the pivot if configured, transposed by the global and input-channel offsets, clamped to 0–127, then quantized to the selected scale. Scale roots are pitch classes (C=0 through B=11); equidistant notes quantize downward. `filter channel` applies to channel voice messages, `filter note` applies to note-on and note-off messages, and `filter velocity` applies to nonzero note-ons only. `velocity` scales nonzero note velocities and clamps them to 1–127; `random-velocity` first chooses an inclusive random velocity for nonzero note-ons, and `velocitycurve` then applies its exponent. Zero-velocity note-ons stay zero. `mapccvalue` linearly maps the input CC's specified value range to the output range, clamping values outside the input range; it is applied to the incoming CC number, before `mapcc`. If a filter or scalar command is repeated, its last value is used. `duration` replaces incoming note lengths with the given fixed length. `echo` adds 0–16 repeats, each delayed by another `delay-ms`; repeat velocity is multiplied by `decay-percent` for each repeat (1–100). Other MIDI messages pass through unchanged. Invalid files are shown disabled in the menu with an error message; syntax errors include the line number.

Example (`Octave echo.miditransform`):

```text
# Raise the performance by an octave, except map input C3 (note 48) to E4 (64).
map 48 64
transpose 12
echo 2 180 65
duration 450
```

## Build and run

```bash
swift run                  # run from the terminal
swift test                 # run Swift package tests
xcodegen generate          # regenerate MidiPanel.xcodeproj from project.yml
./build-app.sh             # archive and export dist/MidiPanel.app
./build-app.sh --native    # build only for the current architecture
```

The checked-in Xcode project is generated from `project.yml`. Regenerate it after adding, renaming, or removing source, test, or resource files so the project stays in sync. Xcode builds and previews use the app target; SwiftPM is retained for command-line runs and package tests.

## Xcode previews

Open `MidiPanel.xcodeproj` in Xcode, then open `Sources/MidiPanel/ContentView.swift` from the project navigator and resume the canvas. The project is generated from `project.yml` with XcodeGen and enables previews for the macOS app target.

Requires macOS 13 or later.
