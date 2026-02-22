import CoreAudioKit
import SwiftUI

/// View controller that acts as the AUv3 factory and hosts the plugin UI.
public class AudioUnitViewController: AUViewController, AUAudioUnitFactory {

    public weak var audioUnit: PianoKeysAudioUnit? {
        didSet {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.isViewLoaded else { return }
                self.embedUI()
            }
        }
    }

    public override func viewDidLoad() {
        super.viewDidLoad()
        preferredContentSize = CGSize(width: 440, height: 210)
        if audioUnit != nil { embedUI() }
    }

    private func embedUI() {
        // Remove any previously embedded child.
        children.forEach { $0.view.removeFromSuperview(); $0.removeFromParent() }

        let hc = NSHostingController(rootView: PianoKeysView())
        addChild(hc)
        hc.view.frame = view.bounds
        hc.view.autoresizingMask = [.width, .height]
        view.addSubview(hc.view)
    }

    // MARK: - AUAudioUnitFactory

    public func createAudioUnit(with componentDescription: AudioComponentDescription) throws -> AUAudioUnit {
        let au = try PianoKeysAudioUnit(componentDescription: componentDescription)
        audioUnit = au
        return au
    }
}

// MARK: - Plugin UI

private struct PianoKeysView: View {
    var body: some View {
        ZStack {
            Color(nsColor: .windowBackgroundColor)

            VStack(spacing: 14) {
                Text("PianoKeys")
                    .font(.system(size: 16, weight: .semibold, design: .rounded))

                MiniKeyboard()
                    .padding(.horizontal, 24)

                Text("32 voices  ·  stereo  ·  sustain pedal  ·  MIDI ch 1–16")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 20)
        }
    }
}

// MARK: - Mini keyboard canvas (two octaves, decorative)

private struct MiniKeyboard: View {

    private let octaves   = 2
    // Black key offsets within an octave, measured in white-key widths
    private let blackPos: [Double] = [0.6, 1.6, 3.6, 4.6, 5.6]

    var body: some View {
        Canvas { ctx, size in
            let whites  = Double(octaves * 7)
            let wW      = size.width / whites       // white key width
            let wH      = size.height               // white key height
            let bW      = wW * 0.58                 // black key width
            let bH      = wH * 0.62                 // black key height
            let gap     = 1.0

            // ── White keys ─────────────────────────────────────────────────────
            for i in 0..<Int(whites) {
                let r = CGRect(x: Double(i) * wW + gap / 2,
                               y: 0,
                               width: wW - gap,
                               height: wH - 1)
                ctx.fill(Path(roundedRect: r, cornerRadius: 3), with: .color(.white))
                ctx.stroke(Path(roundedRect: r, cornerRadius: 3),
                           with: .color(.gray.opacity(0.35)), lineWidth: 0.5)
            }

            // ── Black keys ─────────────────────────────────────────────────────
            for oct in 0..<octaves {
                for pos in blackPos {
                    let x = (Double(oct * 7) + pos) * wW - bW / 2
                    let r = CGRect(x: x, y: 0, width: bW, height: bH)
                    ctx.fill(Path(roundedRect: r, cornerRadius: 2), with: .color(.black))
                }
            }
        }
        .frame(height: 72)
    }
}
