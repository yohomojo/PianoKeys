import AudioToolbox
import AVFoundation
import Darwin

/// AUv3 instrument — plays a piano-like additive-synthesis voice for each incoming MIDI note.
/// Component type: aumu (kAudioUnitType_MusicDevice)
/// Appears in Logic Pro's instrument slot and any host that queries kAudioUnitType_MusicDevice.
public class PianoKeysAudioUnit: AUAudioUnit {

    private static let maxVoices    = 32
    private static let stateVersion = 1

    // MARK: - Buses

    private var _inputBusses:  AUAudioUnitBusArray!
    private var _outputBusses: AUAudioUnitBusArray!

    // MARK: - Per-voice state
    //
    // Four harmonics per voice using inharmonic frequencies that mimic piano strings.
    // All fields are Float to stay on the FPU throughout the render block.

    private struct Voice {
        var isActive:    Bool  = false
        var noteNumber:  UInt8 = 0
        var peakGain:    Float = 0      // 0..1, from velocity

        // Oscillator phases [0, 1)
        var ph0: Float = 0              // fundamental
        var ph1: Float = 0              // harmonic 2
        var ph2: Float = 0              // harmonic 3
        var ph3: Float = 0              // harmonic 4

        // Per-sample phase increments (frequency / sampleRate)
        var inc0: Float = 0
        var inc1: Float = 0
        var inc2: Float = 0
        var inc3: Float = 0

        // Amplitude envelope
        var ampEnv:         Float = 0   // current amplitude (0..1)
        var ampDecayRate:   Float = 0   // per-sample multiplier: decay → sustain
        var ampReleaseRate: Float = 0   // per-sample multiplier: release → silence
        var sustainLevel:   Float = 0
        var ampStage:       UInt8 = 0   // 0=decay, 1=sustain, 2=release

        // Brightness envelope — upper harmonics fade faster than the fundamental
        var brightEnv:      Float = 1.0
        var brightDecayRate:Float = 0

        // Pedal tracking
        var pedalHeld:      Bool  = false

        // Stereo pan (constant-power law)
        var panL: Float = 1.0
        var panR: Float = 1.0
    }

    // MARK: - Shared render resources
    //
    // Captured by the render block via a direct let — no ARC on the audio thread.

    private final class RenderResources {
        var sampleRate:   Float  = 44100
        var sustainPedal: Bool   = false
        var voices: [Voice]      = Array(repeating: Voice(), count: PianoKeysAudioUnit.maxVoices)
    }

    private let res = RenderResources()

    // MARK: - Init

    public override init(
        componentDescription: AudioComponentDescription,
        options: AudioComponentInstantiationOptions = []
    ) throws {
        try super.init(componentDescription: componentDescription, options: options)

        // Instruments have no audio input — only MIDI in + audio out.
        _inputBusses = AUAudioUnitBusArray(audioUnit: self, busType: .input, busses: [])

        let stereo = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2)!
        let outBus = try AUAudioUnitBus(format: stereo)
        outBus.maximumChannelCount = 2
        _outputBusses = AUAudioUnitBusArray(audioUnit: self, busType: .output, busses: [outBus])
    }

    public override var inputBusses:  AUAudioUnitBusArray { _inputBusses  }
    public override var outputBusses: AUAudioUnitBusArray { _outputBusses }

    // MARK: - Resource allocation

    public override func allocateRenderResources() throws {
        try super.allocateRenderResources()
        res.sampleRate   = Float(outputBusses[0].format.sampleRate)
        res.sustainPedal = false
        res.voices       = Array(repeating: Voice(), count: Self.maxVoices)
    }

    public override func deallocateRenderResources() {
        super.deallocateRenderResources()
        res.sustainPedal = false
        res.voices       = Array(repeating: Voice(), count: Self.maxVoices)
    }

    // MARK: - State save / restore

    public override var fullState: [String: Any]? {
        get { ["version": Self.stateVersion] }
        set { guard let _ = newValue else { return } }
    }

    // MARK: - Render block

    public override var internalRenderBlock: AUInternalRenderBlock {

        let res      = self.res         // direct capture — no ARC on audio thread
        let maxVoices = Self.maxVoices
        let twoPi: Float = 2.0 * .pi

        // ── Voice allocator ───────────────────────────────────────────────────
        // Called from noteOn (audio thread only).  No allocations.
        func findVoiceIndex() -> Int {
            // 1. Prefer a completely idle slot.
            for i in 0..<maxVoices { if !res.voices[i].isActive { return i } }
            // 2. Steal the quietest already-releasing voice.
            var bestIdx = -1; var minAmp: Float = .greatestFiniteMagnitude
            for i in 0..<maxVoices {
                if res.voices[i].ampStage == 2 && res.voices[i].ampEnv < minAmp {
                    minAmp = res.voices[i].ampEnv; bestIdx = i
                }
            }
            if bestIdx >= 0 { return bestIdx }
            // 3. Steal the quietest active voice.
            for i in 0..<maxVoices {
                if res.voices[i].ampEnv < minAmp { minAmp = res.voices[i].ampEnv; bestIdx = i }
            }
            return max(0, bestIdx)
        }

        // ── Note on ───────────────────────────────────────────────────────────
        func noteOn(note: UInt8, velocity: UInt8) {
            let sr   = res.sampleRate
            let velF = Float(velocity) / 127.0

            // MIDI pitch → Hz
            let freq: Float = 440.0 * pow(2.0, (Float(note) - 69.0) / 12.0)

            // Piano string inharmonicity: harmonic n is tuned to n·f·√(1 + B·n²).
            // B increases slightly toward the treble register.
            let B: Float = 0.00003 * pow(2.0, Float(note - 21) / 30.0)
            let f1 = freq
            let f2 = freq * 2.0 * sqrt(1.0 + B *  4.0)
            let f3 = freq * 3.0 * sqrt(1.0 + B *  9.0)
            let f4 = freq * 4.0 * sqrt(1.0 + B * 16.0)

            // Decay: bass strings ring longest (≈5 s); treble decays faster (≈0.4 s).
            let noteRange   = min(1.0, max(0.0, Float(note - 21) / Float(108 - 21)))
            let decaySec    = 5.0 - noteRange * 4.6 as Float
            let sustainLvl  = Float(0.15)
            let releaseSec  = Float(0.4)

            // Per-sample exponential rates: target^(1 / durationSamples)
            let ampDecayRate    = pow(sustainLvl,           1.0 / (decaySec   * sr))
            let ampReleaseRate  = pow(Float(0.001),         1.0 / (releaseSec * sr))
            // Brightness fades 4× faster than amplitude — simulates high-partial dampening.
            let brightDecayRate = pow(Float(0.001), 1.0 / ((decaySec / 4.0) * sr))

            // Constant-power pan: A0 (note 21) → left, C8 (note 108) → right.
            let panPos: Float = noteRange
            let panL: Float   = cos(panPos * .pi / 2.0)
            let panR: Float   = sin(panPos * .pi / 2.0)

            let idx = findVoiceIndex()
            var v = Voice()
            v.isActive       = true
            v.noteNumber     = note
            v.peakGain       = velF * 0.45          // headroom for full polyphony
            v.inc0 = f1 / sr; v.inc1 = f2 / sr
            v.inc2 = f3 / sr; v.inc3 = f4 / sr
            v.ampEnv         = 1.0                  // instant attack (piano hammer)
            v.ampDecayRate   = ampDecayRate
            v.ampReleaseRate = ampReleaseRate
            v.sustainLevel   = sustainLvl
            v.ampStage       = 0                    // begin in decay stage
            v.brightEnv      = velF                 // velocity → initial brightness
            v.brightDecayRate = brightDecayRate
            v.panL = panL; v.panR = panR
            res.voices[idx] = v
        }

        // ── Note off ──────────────────────────────────────────────────────────
        func noteOff(note: UInt8) {
            for i in 0..<maxVoices {
                guard res.voices[i].isActive,
                      res.voices[i].noteNumber == note,
                      res.voices[i].ampStage   != 2 else { continue }
                if res.sustainPedal {
                    res.voices[i].pedalHeld = true  // keep ringing while pedal is down
                } else {
                    res.voices[i].ampStage = 2      // trigger release
                }
                break
            }
        }

        // ── Sustain pedal ─────────────────────────────────────────────────────
        func sustainPedalChanged(value: UInt8) {
            res.sustainPedal = value >= 64
            guard !res.sustainPedal else { return }
            // Pedal lifted — release all notes that were held by the pedal.
            for i in 0..<maxVoices {
                if res.voices[i].isActive && res.voices[i].pedalHeld {
                    res.voices[i].pedalHeld = false
                    res.voices[i].ampStage  = 2
                }
            }
        }

        // ── Render block ──────────────────────────────────────────────────────
        return { _, _, frameCount, _, outputData, eventListHead, _ in

            // ── Zero audio output ─────────────────────────────────────────────
            for buf in UnsafeMutableAudioBufferListPointer(outputData) {
                if let p = buf.mData { memset(p, 0, Int(buf.mDataByteSize)) }
            }

            // ── Process MIDI events ───────────────────────────────────────────
            // All events are processed at buffer start (non-sample-accurate, same
            // pragmatic trade-off as TestSeq).
            var evtPtr = eventListHead
            while let evt = evtPtr {
                defer { evtPtr = evt.pointee.head.next.map { UnsafePointer($0) } }

                guard evt.pointee.head.eventType == .MIDI else { continue }
                let midi   = evt.pointee.MIDI
                let status = midi.data.0 & 0xF0
                let data1  = midi.data.1
                let data2  = midi.data.2

                switch status {
                case 0x90 where data2 > 0:
                    noteOn(note: data1, velocity: data2)

                case 0x80, 0x90:           // note off (or note-on with vel 0)
                    noteOff(note: data1)

                case 0xB0:                 // control change
                    switch data1 {
                    case 64:               // sustain pedal
                        sustainPedalChanged(value: data2)
                    case 120:              // all sound off — silence immediately
                        for i in 0..<maxVoices { res.voices[i].isActive = false }
                    case 123:              // all notes off — trigger release
                        for i in 0..<maxVoices {
                            if res.voices[i].isActive && res.voices[i].ampStage != 2 {
                                res.voices[i].ampStage = 2
                            }
                        }
                    default: break
                    }

                default: break
                }
            }

            // ── Mix voices into output buffers ────────────────────────────────
            let bufList = UnsafeMutableAudioBufferListPointer(outputData)
            let nFrames = Int(frameCount)
            let isStereo = bufList.count > 1

            let ptr0: UnsafeMutablePointer<Float>? =
                bufList.count > 0 ? bufList[0].mData?.assumingMemoryBound(to: Float.self) : nil
            let ptr1: UnsafeMutablePointer<Float>? =
                bufList.count > 1 ? bufList[1].mData?.assumingMemoryBound(to: Float.self) : nil

            for i in 0..<maxVoices {
                guard res.voices[i].isActive else { continue }

                var v = res.voices[i]

                // Constant-power mono fold-down: blend L+R at -3 dB per side.
                let monoGain: Float = (v.panL + v.panR) * 0.5 * Float(sqrt(2.0))

                // Harmonic amplitude weights (1 : ½ : ¼ : ⅛)
                render: for frame in 0..<nFrames {

                    // Additive synthesis: fundamental + 3 inharmonic partials.
                    let s0 = sin(v.ph0 * twoPi)
                    let s1 = sin(v.ph1 * twoPi) * 0.50
                    let s2 = sin(v.ph2 * twoPi) * 0.25
                    let s3 = sin(v.ph3 * twoPi) * 0.125
                    let sample = v.ampEnv * v.peakGain
                               * (s0 + v.brightEnv * (s1 + s2 + s3))

                    // Write to output.
                    if isStereo {
                        ptr0?[frame] += sample * v.panL
                        ptr1?[frame] += sample * v.panR
                    } else {
                        ptr0?[frame] += sample * monoGain
                    }

                    // Advance oscillator phases (wrap within [0, 1) each step).
                    v.ph0 += v.inc0; if v.ph0 >= 1.0 { v.ph0 -= 1.0 }
                    v.ph1 += v.inc1; if v.ph1 >= 1.0 { v.ph1 -= 1.0 }
                    v.ph2 += v.inc2; if v.ph2 >= 1.0 { v.ph2 -= 1.0 }
                    v.ph3 += v.inc3; if v.ph3 >= 1.0 { v.ph3 -= 1.0 }

                    // Envelope state machine.
                    switch v.ampStage {
                    case 0:  // decay: ride from peak down to sustain level
                        v.ampEnv    *= v.ampDecayRate
                        v.brightEnv *= v.brightDecayRate
                        if v.ampEnv <= v.sustainLevel {
                            v.ampEnv    = v.sustainLevel
                            v.brightEnv = 0             // partials fully damped at sustain
                            v.ampStage  = 1
                        }
                    case 1:  // sustain: hold until note off
                        break
                    default: // release (ampStage == 2): fade to silence
                        v.ampEnv    *= v.ampReleaseRate
                        v.brightEnv *= v.brightDecayRate
                        if v.ampEnv < 0.0001 {
                            v.isActive = false
                            break render    // labeled break exits the for-frame loop
                        }
                    }
                }

                res.voices[i] = v   // write modified voice back (struct copy, no alloc)
            }

            return noErr
        }
    }
}
