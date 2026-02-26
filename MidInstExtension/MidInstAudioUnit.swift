import AudioToolbox
import AVFoundation
import os.lock

/// AUv3 instrument backed by Apple's built-in DLS GM synth (dls )
/// with program selection exposed to the plugin UI.
public class MidInstAudioUnit: AUAudioUnit {

    private static let stateVersion = 2

    // MARK: - Buses

    private var _inputBusses: AUAudioUnitBusArray!
    private var _outputBusses: AUAudioUnitBusArray!

    // MARK: - Internal synth

    private var dlsUnit: AudioUnit?

    // Shared between UI thread and render thread.
    private var stateLock = os_unfair_lock_s()
    private var selectedProgram: UInt8 = 0
    private var pendingProgramChange: UInt8? = nil

    public override init(
        componentDescription: AudioComponentDescription,
        options: AudioComponentInstantiationOptions = []
    ) throws {
        try super.init(componentDescription: componentDescription, options: options)

        _inputBusses = AUAudioUnitBusArray(audioUnit: self, busType: .input, busses: [])

        let stereo = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2)!
        let outBus = try AUAudioUnitBus(format: stereo)
        outBus.maximumChannelCount = 2
        _outputBusses = AUAudioUnitBusArray(audioUnit: self, busType: .output, busses: [outBus])

        try createInternalDLSSynth()
    }

    deinit {
        if let dlsUnit {
            AudioUnitUninitialize(dlsUnit)
            AudioComponentInstanceDispose(dlsUnit)
        }
    }

    public override var inputBusses: AUAudioUnitBusArray { _inputBusses }
    public override var outputBusses: AUAudioUnitBusArray { _outputBusses }

    private func createInternalDLSSynth() throws {
        var desc = AudioComponentDescription(
            componentType: kAudioUnitType_MusicDevice,
            componentSubType: kAudioUnitSubType_DLSSynth,
            componentManufacturer: kAudioUnitManufacturer_Apple,
            componentFlags: 0,
            componentFlagsMask: 0
        )

        guard let comp = AudioComponentFindNext(nil, &desc) else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(kAudio_ParamError))
        }

        var unit: AudioUnit?
        let newErr = AudioComponentInstanceNew(comp, &unit)
        guard newErr == noErr, let unit else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(newErr))
        }

        dlsUnit = unit
    }

    // MARK: - Resource allocation

    public override func allocateRenderResources() throws {
        try super.allocateRenderResources()
        guard let dlsUnit else { return }

        var asbd = outputBusses[0].format.streamDescription.pointee
        let formatErr = AudioUnitSetProperty(
            dlsUnit,
            kAudioUnitProperty_StreamFormat,
            kAudioUnitScope_Output,
            0,
            &asbd,
            UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        )
        if formatErr != noErr {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(formatErr))
        }

        let initErr = AudioUnitInitialize(dlsUnit)
        if initErr != noErr {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(initErr))
        }

        // Apply currently selected program whenever resources are reallocated.
        _ = MusicDeviceMIDIEvent(dlsUnit, 0xC0, UInt32(instrumentProgramSnapshot()), 0, 0)
    }

    public override func deallocateRenderResources() {
        if let dlsUnit {
            AudioUnitUninitialize(dlsUnit)
        }
        super.deallocateRenderResources()
    }

    // MARK: - Program state

    public func setInstrumentProgram(_ program: Int) {
        let clamped = UInt8(min(max(program, 0), 127))
        os_unfair_lock_lock(&stateLock)
        selectedProgram = clamped
        pendingProgramChange = clamped
        os_unfair_lock_unlock(&stateLock)
    }

    public func instrumentProgramSnapshot() -> Int {
        os_unfair_lock_lock(&stateLock)
        let value = Int(selectedProgram)
        os_unfair_lock_unlock(&stateLock)
        return value
    }

    public override var fullState: [String: Any]? {
        get {
            [
                "version": Self.stateVersion,
                "program": instrumentProgramSnapshot()
            ]
        }
        set {
            guard let state = newValue else { return }
            if let p = state["program"] as? Int {
                setInstrumentProgram(p)
            }
        }
    }

    private func consumePendingProgram() -> UInt8? {
        os_unfair_lock_lock(&stateLock)
        let value = pendingProgramChange
        pendingProgramChange = nil
        os_unfair_lock_unlock(&stateLock)
        return value
    }

    // MARK: - Render block

    public override var internalRenderBlock: AUInternalRenderBlock {
        return { [unowned self] actionFlags, timestamp, frameCount, _, outputData, eventListHead, _ in
            guard let dlsUnit = self.dlsUnit else { return kAudioUnitErr_Uninitialized }

            if let pendingProgram = self.consumePendingProgram() {
                _ = MusicDeviceMIDIEvent(dlsUnit, 0xC0, UInt32(pendingProgram), 0, 0)
            }

            // Forward incoming host MIDI to the DLS synth.
            var evtPtr = eventListHead
            while let evt = evtPtr {
                defer { evtPtr = evt.pointee.head.next.map { UnsafePointer($0) } }
                guard evt.pointee.head.eventType == .MIDI else { continue }

                let midi = evt.pointee.MIDI
                let status = midi.data.0 & 0xF0
                let channel = midi.data.0 & 0x0F
                let fullStatus = UInt32(status | channel)
                let data1 = UInt32(midi.data.1)
                let data2 = UInt32(midi.data.2)

                switch status {
                case 0x80, 0x90, 0xA0, 0xB0, 0xE0:
                    _ = MusicDeviceMIDIEvent(dlsUnit, fullStatus, data1, data2, 0)
                case 0xC0:
                    // Program change from host also updates UI-visible state.
                    self.setInstrumentProgram(Int(data1))
                    _ = MusicDeviceMIDIEvent(dlsUnit, fullStatus, data1, 0, 0)
                case 0xD0:
                    _ = MusicDeviceMIDIEvent(dlsUnit, fullStatus, data1, 0, 0)
                default:
                    break
                }
            }

            // Render synth audio directly into AU output buffers.
            return AudioUnitRender(dlsUnit, actionFlags, timestamp, 0, frameCount, outputData)
        }
    }
}
