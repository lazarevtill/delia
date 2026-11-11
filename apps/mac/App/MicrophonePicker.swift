// The microphone choice's views (recording R41): the picker the note's popover, the menu's submenu and Settings share,
// the button next to Record, its line on the island's resting card, and the quiet lines under the controls.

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
            runtime.settingsWork.run { await runtime.choose { $0.microphone = option.map { ChosenMicrophone(uid: $0.uid, name: $0.name) } } }
        })) {
            Label(list.automatic.map { S.microphoneAutomaticNow($0.name) } ?? S.microphoneAutomatic(), systemImage: "wand.and.stars")
                .tag(String?.none)
            ForEach(list.options) { Label($0.name, systemImage: $0.symbol).tag(Optional($0.uid)) }
            // A chosen microphone the list leaves out: connected but beyond its limit, or not connected at all.
            if let chosen, !list.options.contains(where: { $0.uid == chosen.uid }) {
                if let connected = list.option(chosen.uid) { Label(connected.name, systemImage: connected.symbol).tag(Optional(chosen.uid)) }
                else { Label(S.microphoneNotConnected(chosen.name), systemImage: "mic.slash").tag(Optional(chosen.uid)) }
            }
        }
        .task { await list.refresh() }
    }
}

/// "Microphone: MacBook microphone" and its symbol: the choice, connected or not, or what Automatic uses now.
@MainActor func microphoneLine(_ list: MicrophoneList, chosen: ChosenMicrophone?) -> (label: String, symbol: String) {
    let current = chosen.map { c in list.option(c.uid) ?? MicrophoneOption(uid: c.uid, name: c.name, symbol: "mic.slash") } ?? list.automatic
    return (S.captureSourceState(S.recordSourceMicrophone(), current?.name ?? S.microphoneAutomatic()), current?.symbol ?? "mic")
}

/// The quiet "Microphone: …" line under Record; its popover holds the picker.
struct MicrophoneButton: View {
    let runtime: AppRuntime
    @State private var open = false
    var body: some View {
        let list = runtime.microphones, (label, symbol) = microphoneLine(list, chosen: runtime.appSettings.value.microphone)
        Button { open = true } label: {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                Text(label).lineLimit(1)
                Image(systemName: "chevron.down").font(.caption2.weight(.semibold))
            }
            .foregroundStyle(.secondary).contentShape(Rectangle())
        }
            .buttonStyle(.plain)
            .accessibilityLabel(label)
            .help(label)
            .popover(isPresented: $open) { MicrophonePicker(runtime: runtime).pickerStyle(.inline).labelsHidden().padding() }
            .task { await list.refresh() }
    }
}

/// The same line without its picker, on the island's resting card (recording R42); the list is read when it shows.
struct MicrophoneLine: View {
    let list: MicrophoneList
    let settings: AppSettings
    var body: some View {
        let (label, symbol) = microphoneLine(list, chosen: settings.value.microphone)
        Label(label, systemImage: symbol).lineLimit(1).task { await list.refresh() }
    }
}

/// While the chosen microphone is missing, the one actually recording instead; and the headphones tip, once per note,
/// until it is closed for good.
struct MicrophoneLines: View {
    let runtime: AppRuntime
    /// The note whose controls these are; nil in the menu, which shows no tip.
    let tipNote: String?
    var body: some View {
        let settings = runtime.appSettings.value, list = runtime.microphones, ui = runtime.ui
        let standIn = runtime.recording.state == .recording
            ? runtime.recording.snapshots.first { $0.info.kind == .microphone && $0.connected && $0.fallback } : nil
        if let chosen = settings.microphone, let standIn {
            Group {
                let name = list.standIn(standIn.deviceUID)
                // While the lookup hangs, Delia does not know whether the chosen microphone is connected.
                if runtime.recording.notice == .lookupStalled { if let name { Text(S.microphoneUsing(name)) } }
                else if let name { Text(S.microphoneFallback(chosen.name, name)) }
                else { Text(S.microphoneFallbackOther(chosen.name)) }
            }
            .font(.caption).foregroundStyle(.secondary)
            .task(id: standIn.deviceUID) { await list.refresh() } // the plain name of the device recording now
        }
        let tipDue = !settings.tipHeadphonesDismissed && list.headphonesTip(chosen: settings.microphone?.uid)
        if let tipNote, ui.tipNote == tipNote, tipDue {
            HStack {
                Text(S.tipHeadphones()).font(.caption).foregroundStyle(.secondary)
                Button { runtime.settingsWork.run { await runtime.choose { $0.tipHeadphonesDismissed = true } } } label: { Image(systemName: "xmark") }
                    .buttonStyle(.plain).accessibilityLabel(S.tipClose()).help(S.tipClose())
            }
        }
        Color.clear.frame(width: 0, height: 0)
            // A note counts as having seen the tip only once it was shown there.
            .onAppear { if let tipNote, tipDue { runtime.tipAppeared(tipNote) } }
            .onChange(of: tipNote) { old, new in
                if let old { runtime.tipDisappeared(old) }
                if let new, tipDue { runtime.tipAppeared(new) }
            }
            .onChange(of: tipDue) { _, due in if due, let tipNote { runtime.tipAppeared(tipNote) } }
            .onDisappear { if let tipNote { runtime.tipDisappeared(tipNote) } }
    }
}

/// What the controls say about recording, with one Retry for a chosen microphone whose return cannot be watched for.
struct RecordingNotice: View {
    let recording: RecordingController
    var body: some View {
        if let notice = recording.notice {
            Text(notice.text)
            if notice == .microphoneWatchFailed || notice == .lookupStalled {
                Button(S.setupActionRetry()) { recording.retryMicrophoneWatch() }.accessibilityHint(notice.text)
            }
        }
    }
}
