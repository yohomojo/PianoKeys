import SwiftUI

struct ContentView: View {
    var body: some View {
        VStack(spacing: 20) {
            Image(systemName: "pianokeys")
                .font(.system(size: 48))
                .foregroundStyle(.secondary)

            Text("PianoKeys")
                .font(.title.bold())

            Text("Load this plugin in any AUv3 host\nunder the Instrument category.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
        }
        .padding(40)
        .frame(minWidth: 360, minHeight: 240)
    }
}
