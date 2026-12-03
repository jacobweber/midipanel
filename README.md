# MidiPanel

A macOS menu-bar MIDI control surface with device and channel selection, a type-filterable incoming MIDI message monitor with readable values and raw bytes, controller sliders, program changes, panic, and fine/coarse RPN tuning.

Controls send MIDI messages to the selected CoreMIDI destination. Fine tuning uses RPN 1; coarse tuning uses RPN 2 in 128-value steps. Use Settings to enable opening MidiPanel at login, add custom controller sliders, or record a global keyboard shortcut (default: `⌃⌥M`).

## MIDI transforms

The **Transform** menu applies a text transformation to incoming MIDI and publishes the transformed stream through the CoreMIDI virtual source **MidiPanel Transform**, which appears as a MIDI input in other apps. Enable **Also send to selected output** in the Transform menu to send transformed messages to the selected hardware output as well. When **None** is selected, incoming events go to the selected hardware output as usual. Choose **Documentation** in the Transform menu for the in-app guide, or **Open Transform Folder…** to edit scripts. Files in `~/Library/Application Support/MidiPanel/Transforms` with the `.miditransform` extension are loaded automatically.

Each non-empty line is one command. Lines may end with a `#` comment. Commands:

```text
transpose <semitones>           # -127 to 127; shifts every note
map <input-note> <output-note>  # MIDI note numbers, 0 to 127
filter channel <channel>        # pass channel voice messages on channel 1 to 16
filter note <min> <max>         # pass notes in this inclusive range, 0 to 127
channel <input> <output>        # remap a MIDI channel, 1 to 16
mapcc <input-cc> <output-cc>    # remap a control number, 0 to 127
velocity <percent>              # scale note velocity, 1 to 200 percent
duration <milliseconds>        # fixed output note length, 1 to 60000
echo <count> <delay-ms> <decay-percent>
```

Lines beginning with `#` and trailing `#` comments are ignored. `map`, `channel`, and `mapcc` can be repeated; the last mapping for a given input wins. Note mapping happens before transposition and the result is clamped to MIDI's 0–127 note range. `filter channel` applies to channel voice messages, while `filter note` applies to note-on and note-off messages; both filters can be used together. `velocity` scales nonzero note velocities and clamps them to 1–127; zero-velocity note-ons stay zero. If a filter or scalar command is repeated, its last value is used. `duration` replaces incoming note lengths with the given fixed length. `echo` adds 0–16 repeats, each delayed by another `delay-ms`; repeat velocity is multiplied by `decay-percent` for each repeat (1–100). Other MIDI messages pass through unchanged. Invalid files are shown disabled in the menu with an error message; syntax errors include the line number.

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
./build-app.sh             # universal dist/MidiPanel.app
./build-app.sh --native    # build for the current architecture
```

Requires macOS 13 or later.
