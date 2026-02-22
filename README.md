# PianoKeys

An AUv3 instrument plugin for macOS that receives a MIDI stream and plays notes with a piano sound using additive synthesis.

Part of the **MidiSuite** collection.

## Features

- **32-voice polyphony** with intelligent voice stealing
- **Additive piano synthesis** — 4 inharmonic sine partials per voice, modelled on real piano string physics
- **Velocity-sensitive brightness** — soft notes are warm, hard hits are bright
- **Pitch-dependent decay** — bass strings ring for ~5 s, treble for ~0.4 s
- **Constant-power stereo panning** — low notes left, high notes right
- **Sustain pedal** (CC 64)
- **All Notes Off** (CC 123) and **All Sound Off** (CC 120)
- Sandbox-safe, allocation-free render block

## Requirements

- macOS 14.0 or later
- Xcode 16.0 or later
- [xcodegen](https://github.com/yonaskolb/XcodeGen)

## Building

```bash
brew install xcodegen   # if not already installed
xcodegen generate
open PianoKeys.xcodeproj
```

Build and run the **PianoKeys** scheme. macOS registers the extension automatically; it then appears in any AUv3 host (Logic Pro, GarageBand, AUM, etc.) under the **Instrument** category as **MidiSuite: PianoKeys**.

## Project Structure

```
PianoKeys/                        Host app wrapper (required by macOS)
PianoKeysExtension/
  PianoKeysAudioUnit.swift        Synthesis engine + MIDI handling
  AudioUnitViewController.swift   AUv3 factory + SwiftUI UI
project.yml                       xcodegen spec
```

## Audio Unit Identity

| Field        | Value   |
|--------------|---------|
| Type         | `aumu`  |
| Subtype      | `Pnky`  |
| Manufacturer | `Mdst`  |
