import CoreAudioKit
import SwiftUI

/// View controller that acts as the AUv3 factory and hosts the plugin UI.
public class AudioUnitViewController: AUViewController, AUAudioUnitFactory {

    public weak var audioUnit: MidInstAudioUnit? {
        didSet {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.isViewLoaded else { return }
                self.embedUI()
            }
        }
    }

    public override func viewDidLoad() {
        super.viewDidLoad()
        preferredContentSize = CGSize(width: 560, height: 300)
        if audioUnit != nil { embedUI() }
    }

    private func embedUI() {
        children.forEach { $0.view.removeFromSuperview(); $0.removeFromParent() }

        let hc = NSHostingController(rootView: MidInstView(audioUnit: audioUnit))
        addChild(hc)
        hc.view.frame = view.bounds
        hc.view.autoresizingMask = [.width, .height]
        view.addSubview(hc.view)
    }

    // MARK: - AUAudioUnitFactory

    public func createAudioUnit(with componentDescription: AudioComponentDescription) throws -> AUAudioUnit {
        let au = try MidInstAudioUnit(componentDescription: componentDescription)
        audioUnit = au
        return au
    }
}

@MainActor
private final class MidInstViewModel: ObservableObject {
    @Published var selectedProgram: Int

    private weak var audioUnit: MidInstAudioUnit?

    init(audioUnit: MidInstAudioUnit?) {
        self.audioUnit = audioUnit
        self.selectedProgram = audioUnit?.instrumentProgramSnapshot() ?? 0
    }

    func setProgram(_ program: Int) {
        let clamped = min(max(program, 0), 127)
        selectedProgram = clamped
        audioUnit?.setInstrumentProgram(clamped)
    }
}

private struct GSMidiInstrument: Identifiable {
    let program: Int
    let name: String
    var id: Int { program }

    static let all: [GSMidiInstrument] = [
        "Acoustic Grand Piano", "Bright Acoustic Piano", "Electric Grand Piano", "Honky-tonk Piano", "Electric Piano 1", "Electric Piano 2", "Harpsichord", "Clavi",
        "Celesta", "Glockenspiel", "Music Box", "Vibraphone", "Marimba", "Xylophone", "Tubular Bells", "Dulcimer",
        "Drawbar Organ", "Percussive Organ", "Rock Organ", "Church Organ", "Reed Organ", "Accordion", "Harmonica", "Tango Accordion",
        "Acoustic Guitar (nylon)", "Acoustic Guitar (steel)", "Electric Guitar (jazz)", "Electric Guitar (clean)", "Electric Guitar (muted)", "Overdriven Guitar", "Distortion Guitar", "Guitar Harmonics",
        "Acoustic Bass", "Electric Bass (finger)", "Electric Bass (pick)", "Fretless Bass", "Slap Bass 1", "Slap Bass 2", "Synth Bass 1", "Synth Bass 2",
        "Violin", "Viola", "Cello", "Contrabass", "Tremolo Strings", "Pizzicato Strings", "Orchestral Harp", "Timpani",
        "String Ensemble 1", "String Ensemble 2", "SynthStrings 1", "SynthStrings 2", "Choir Aahs", "Voice Oohs", "Synth Voice", "Orchestra Hit",
        "Trumpet", "Trombone", "Tuba", "Muted Trumpet", "French Horn", "Brass Section", "SynthBrass 1", "SynthBrass 2",
        "Soprano Sax", "Alto Sax", "Tenor Sax", "Baritone Sax", "Oboe", "English Horn", "Bassoon", "Clarinet",
        "Piccolo", "Flute", "Recorder", "Pan Flute", "Blown Bottle", "Shakuhachi", "Whistle", "Ocarina",
        "Lead 1 (square)", "Lead 2 (sawtooth)", "Lead 3 (calliope)", "Lead 4 (chiff)", "Lead 5 (charang)", "Lead 6 (voice)", "Lead 7 (fifths)", "Lead 8 (bass + lead)",
        "Pad 1 (new age)", "Pad 2 (warm)", "Pad 3 (polysynth)", "Pad 4 (choir)", "Pad 5 (bowed)", "Pad 6 (metallic)", "Pad 7 (halo)", "Pad 8 (sweep)",
        "FX 1 (rain)", "FX 2 (soundtrack)", "FX 3 (crystal)", "FX 4 (atmosphere)", "FX 5 (brightness)", "FX 6 (goblins)", "FX 7 (echoes)", "FX 8 (sci-fi)",
        "Sitar", "Banjo", "Shamisen", "Koto", "Kalimba", "Bagpipe", "Fiddle", "Shanai",
        "Tinkle Bell", "Agogo", "Steel Drums", "Woodblock", "Taiko Drum", "Melodic Tom", "Synth Drum", "Reverse Cymbal",
        "Guitar Fret Noise", "Breath Noise", "Seashore", "Bird Tweet", "Telephone Ring", "Helicopter", "Applause", "Gunshot"
    ].enumerated().map { GSMidiInstrument(program: $0.offset, name: $0.element) }
}

// MARK: - Plugin UI

private struct MidInstView: View {
    @StateObject private var model: MidInstViewModel

    init(audioUnit: MidInstAudioUnit?) {
        _model = StateObject(wrappedValue: MidInstViewModel(audioUnit: audioUnit))
    }

    private var selectedName: String {
        GSMidiInstrument.all[model.selectedProgram].name
    }

    var body: some View {
        ZStack {
            Color(nsColor: .windowBackgroundColor)

            VStack(alignment: .leading, spacing: 14) {
                Text("MidInst")
                    .font(.system(size: 17, weight: .semibold, design: .rounded))

                HStack(spacing: 10) {
                    Text("Instrument")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 70, alignment: .leading)

                    Picker("Instrument", selection: Binding(
                        get: { model.selectedProgram },
                        set: { model.setProgram($0) }
                    )) {
                        ForEach(GSMidiInstrument.all) { item in
                            Text("\(item.program + 1). \(item.name)").tag(item.program)
                        }
                    }
                    .pickerStyle(.menu)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                Text("Selected: \(selectedName)")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)

                MiniKeyboard()
                    .padding(.horizontal, 10)

                Text("GM/GS program list  ·  32 voices  ·  sustain pedal  ·  MIDI ch 1-16")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            .padding(16)
        }
    }
}

// MARK: - Mini keyboard canvas (two octaves, decorative)

private struct MiniKeyboard: View {

    private let octaves = 2
    private let blackPos: [Double] = [0.6, 1.6, 3.6, 4.6, 5.6]

    var body: some View {
        Canvas { ctx, size in
            let whites = Double(octaves * 7)
            let wW = size.width / whites
            let wH = size.height
            let bW = wW * 0.58
            let bH = wH * 0.62
            let gap = 1.0

            for i in 0..<Int(whites) {
                let r = CGRect(x: Double(i) * wW + gap / 2, y: 0, width: wW - gap, height: wH - 1)
                ctx.fill(Path(roundedRect: r, cornerRadius: 3), with: .color(.white))
                ctx.stroke(Path(roundedRect: r, cornerRadius: 3), with: .color(.gray.opacity(0.35)), lineWidth: 0.5)
            }

            for oct in 0..<octaves {
                for pos in blackPos {
                    let x = (Double(oct * 7) + pos) * wW - bW / 2
                    let r = CGRect(x: x, y: 0, width: bW, height: bH)
                    ctx.fill(Path(roundedRect: r, cornerRadius: 2), with: .color(.black))
                }
            }
        }
        .frame(height: 88)
    }
}
