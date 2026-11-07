// The microphone choice's views (recording R41): the picker the note's popover, the menu's submenu and Settings share,
// the button next to Record, and the quiet lines under the controls.

import SwiftUI

/// Automatic, with what it uses now, then the microphones connected now, and a chosen one that is not connected.
/// The list is read when the picker shows; nothing watches it meanwhile.
struct MicrophonePicker: View {
    let runtime: AppRuntime
    var body: some View {
        let list = runtime.microphones, chosen = runtime.appSettings.value.microphone
        Picker(S.recordSourceMicrophone(), selection: Binding(get: { chosen?.uid }, set: { uid in
            guard uid != chosen?.uid else { return }
            let option = list.options.first { $0.uid == uid }
            runtime.choose { $0.microphone = option.map { ChosenMicrophone(uid: $0.uid, name: $0.name) } }
        })) {
            Label(list.automatic.map { S.microphoneAutomaticNow($0.name) } ?? S.microphoneAutomatic(), systemImage: "wand.and.stars")
                .tag(String?.none)
            ForEach(list.options) { Label($0.name, systemImage: $0.symbol).tag(Optional($0.uid)) }
            if let chosen, !list.options.contains(where: { $0.uid == chosen.uid }) {
                Label(S.microphoneNotConnected(chosen.name), systemImage: "mic.slash").tag(Optional(chosen.uid))
            }
        }
        .task { await list.refresh() }
    }
}

/// The small microphone button next to Record; its popover holds the picker.
struct MicrophoneButton: View {
    let runtime: AppRuntime
    @State private var open = false
    var body: some View {
        let list = runtime.microphones, chosen = runtime.appSettings.value.microphone
        let current = chosen.map { c in list.options.first { $0.uid == c.uid } ?? MicrophoneOption(uid: c.uid, name: c.name, symbol: "mic.slash") }
            ?? list.automatic
        let label = S.captureSourceState(S.recordSourceMicrophone(), current?.name ?? S.microphoneAutomatic())
        Button { open = true } label: { Image(systemName: current?.symbol ?? "mic") }
            .accessibilityLabel(label)
            .help(label)
            .popover(isPresented: $open) { MicrophonePicker(runtime: runtime).pickerStyle(.inline).labelsHidden().padding() }
            .task { await list.refresh() }
    }
}

/// While the chosen microphone is missing, which one stands in; and the headphones tip until it is closed.
struct MicrophoneLines: View {
    let runtime: AppRuntime
    /// The menu shows the stand-in line only.
    let tip: Bool
    var body: some View {
        let settings = runtime.appSettings.value, list = runtime.microphones
        if let chosen = settings.microphone, runtime.recording.state == .recording,
           runtime.recording.snapshots.contains(where: { $0.info.kind == .microphone && $0.connected && $0.fallback }) {
            Text(S.microphoneFallback(chosen.name, list.automatic?.name ?? S.microphoneAutomatic()))
                .font(.caption).foregroundStyle(.secondary)
        }
        if tip, !settings.tipHeadphonesDismissed, list.headphonesTip(chosen: settings.microphone?.uid) {
            HStack {
                Text(S.tipHeadphones()).font(.caption).foregroundStyle(.secondary)
                Button { runtime.choose { $0.tipHeadphonesDismissed = true } } label: { Image(systemName: "xmark") }
                    .buttonStyle(.plain).accessibilityLabel(S.tipClose()).help(S.tipClose())
            }
        }
    }
}
