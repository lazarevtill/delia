#!/usr/bin/env python3
"""Run the app controller against its real packages with injected devices, without launching AppKit. With
DELIA_HW_TESTS=1 and --filter stopWhileLiveLoadsKeepsCutoff it runs the opt-in real-device Stop measurement instead."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

repo = Path(__file__).resolve().parents[3]
with tempfile.TemporaryDirectory(prefix='delia-controller-') as temporary:
    package = Path(temporary)
    tests = package / 'Tests'; tests.mkdir()
    for relative in ['apps/mac/App/RecordingController.swift', 'apps/mac/App/PermissionController.swift',
                     'apps/mac/App/SetupController.swift', 'apps/mac/App/CaptureRunCheck.swift', 'apps/mac/App/SetupModelBridge.swift',
                     'apps/mac/App/Mascot/MascotArt.swift', 'apps/mac/App/Mascot/MascotMotion.swift', 'apps/mac/App/Presence.swift',
                     'apps/mac/App/StartupChecks.swift', 'apps/mac/App/AppSettings.swift', 'apps/mac/App/HotKey.swift',
                     'apps/mac/App/LaunchAtLogin.swift', 'apps/mac/App/AudioRetention.swift', 'apps/mac/App/AudioCopy.swift', 'apps/mac/App/Webhook.swift', 'apps/mac/AppTests/TranscriptionIntegrationTests.swift',
                     'apps/mac/App/SummaryKeys.swift', 'apps/mac/AppTests/SummaryKeysTests.swift',
                     'apps/mac/AppTests/IntegrationTests.swift',
                     'apps/mac/App/Generated/Strings.swift', 'apps/mac/AppTests/RecordingControllerTests.swift',
                     'apps/mac/AppTests/CaptureRunCheckTests.swift', 'apps/mac/AppTests/MascotArtTests.swift',
                     'apps/mac/AppTests/MascotResourcesTests.swift', 'apps/mac/AppTests/MascotMotionTests.swift',
                     'apps/mac/AppTests/AppSettingsTests.swift', 'apps/mac/AppTests/AudioRetentionTests.swift', 'apps/mac/AppTests/AudioCopyTests.swift', 'apps/mac/AppTests/WebhookSendTests.swift', 'apps/mac/AppTests/LaunchAtLoginTests.swift',
                     # The notes list, the feed and the views, so they compile where the controllers do, with the
                     # transcription they read and a test-only AppRuntime.
                     'apps/mac/App/Selection.swift', 'apps/mac/App/AppLog.swift', 'apps/mac/App/NotesLibrary.swift', 'apps/mac/App/NoteSearch.swift',
                     'apps/mac/App/RecordingFeed.swift', 'apps/mac/App/Elapsed.swift', 'apps/mac/App/UIState.swift',
                     'apps/mac/App/Observe.swift', 'apps/mac/App/TranscriptionApp.swift', 'apps/mac/App/MainWindow.swift',
                     'apps/mac/App/CaptureControls.swift', 'apps/mac/App/Pages/Sidebar.swift', 'apps/mac/App/Pages/HomePage.swift',
                     'apps/mac/App/Pages/NotePage.swift', 'apps/mac/App/Pages/SettingsPage.swift', 'apps/mac/App/Pages/NotesPage.swift',
                     'apps/mac/App/Pages/WelcomePage.swift', 'apps/mac/App/HomeRules.swift',
                     'apps/mac/App/Pages/StepList.swift', 'apps/mac/AppTests/HostRuntime.swift', 'apps/mac/AppTests/HomeTests.swift', 'apps/mac/AppTests/ScreenRenders.swift',
                     'apps/mac/App/MicrophoneChoice.swift', 'apps/mac/App/MicrophonePicker.swift',
                     'apps/mac/AppTests/NotesLibraryTests.swift', 'apps/mac/AppTests/NoteSearchTests.swift', 'apps/mac/AppTests/ObservedTests.swift',
                     # The note page: My notes, the transcript, export and the app commands.
                     'apps/mac/App/NoteSaver.swift', 'apps/mac/App/LiveVisibility.swift', 'apps/mac/App/Export.swift',
                     'apps/mac/App/TranscriptViewport.swift', 'apps/mac/App/QuitFlow.swift', 'apps/mac/App/AppCommands.swift',
                     'apps/mac/App/TranscriptFind.swift', 'apps/mac/AppTests/TranscriptFindTests.swift',
                     'apps/mac/App/Pages/TranscriptView.swift', 'apps/mac/App/Pages/SpeakerInsightsView.swift', 'apps/mac/AppTests/NotePageTests.swift',
                     # The words the helper for AI apps reads a call in, the export's own.
                     'apps/mac/McpHelper/Labels.swift',
                     'apps/mac/App/Pages/FoldStyle.swift', 'apps/mac/App/NoteMarks.swift', 'apps/mac/App/Pages/HighlightsView.swift', 'apps/mac/AppTests/MarksTests.swift',
                     'apps/mac/App/NotePeople.swift', 'apps/mac/App/Pages/PeopleView.swift', 'apps/mac/AppTests/NotePeopleTests.swift',
                     'apps/mac/App/NoteCollections.swift', 'apps/mac/App/Pages/CollectionsSettings.swift', 'apps/mac/AppTests/CollectionsTests.swift',
                     'apps/mac/App/NotePlayer.swift', 'apps/mac/App/Pages/PlayerBar.swift', 'apps/mac/AppTests/PlaybackTests.swift',
                     'apps/mac/App/Vocabulary.swift', 'apps/mac/AppTests/VocabularySettingsTests.swift',
                     'apps/mac/App/Import.swift', 'apps/mac/AppTests/ImportTests.swift',
                     'apps/mac/AppTests/TranscriptViewRenderTests.swift',
                     # The notch island, with the mascot's view it shows.
                     'apps/mac/App/Mascot/MascotView.swift', 'apps/mac/App/Island/IslandPanel.swift',
                     'apps/mac/App/Island/IslandController.swift', 'apps/mac/App/Island/IslandView.swift',
                     'apps/mac/AppTests/IslandTests.swift',
                     # Meeting detection, its runner and its tests.
                     'apps/mac/App/MeetingDetection.swift', 'apps/mac/AppTests/MeetingDetectionTests.swift',
                     # The UI check's own assertions and the accessibility reader it uses.
                     'apps/mac/App/UIRunCheckRules.swift', 'apps/mac/App/WindowSnapshot.swift', 'apps/mac/AppTests/UIRunCheckTests.swift',
                     # Apple's on-device model behind the protocol a summary run reads.
                     'apps/mac/App/TextModel.swift', 'apps/mac/App/AppleTextModel.swift', 'apps/mac/AppTests/TextModelTests.swift',
                     'apps/mac/App/LlamaTextModel.swift', 'apps/mac/App/OnThisMac.swift', 'apps/mac/AppTests/OnThisMacTests.swift',
                     'apps/mac/App/ChineseModel.swift', 'apps/mac/AppTests/ChineseModelTests.swift',
                     'apps/mac/App/FastSpeakers.swift', 'apps/mac/AppTests/FastSpeakerTests.swift',
                     # Delia's own updates over stand-ins, and their install over a disk image the test makes.
                     'apps/mac/App/Updates.swift', 'apps/mac/App/UpdateFolder.swift', 'apps/mac/AppTests/UpdatesTests.swift',
                     # The summary runs, who writes them, the user's templates and their Settings.
                     'apps/mac/App/SummaryEngines.swift', 'apps/mac/App/SummaryProblem.swift', 'apps/mac/App/SummaryRunner.swift',
                     'apps/mac/App/SummaryAuto.swift', 'apps/mac/AppTests/SummaryAutoTests.swift',
                     'apps/mac/App/NoteTemplates.swift', 'apps/mac/App/Pages/SummarySettings.swift', 'apps/mac/App/Pages/TemplateSettings.swift',
                     'apps/mac/AppTests/SummaryRunnerTests.swift', 'apps/mac/AppTests/SummaryEnginesTests.swift', 'apps/mac/AppTests/TemplatesTests.swift',
                     'apps/mac/AppTests/AppleModelLongCallTests.swift', 'apps/mac/AppTests/SummarySettingsTests.swift',
                     # The summary on the note page.
                     'apps/mac/App/NoteSummary.swift', 'apps/mac/App/Pages/SummaryView.swift', 'apps/mac/App/Pages/SummaryText.swift',
                     'apps/mac/AppTests/SummaryViewTests.swift',
                     # Ask about the calls and about one call.
                     'apps/mac/App/Ask.swift', 'apps/mac/App/Pages/AskView.swift', 'apps/mac/AppTests/AskTests.swift',
                     # Settings › AI apps: the setup texts, the connect flows and their section.
                     'apps/mac/App/AiApps.swift', 'apps/mac/App/Pages/AiAppsSettings.swift', 'apps/mac/AppTests/AiAppsTests.swift',
                     # The calendar over the stand-in source; never EventKitSource.swift, so the host cannot reach EventKit.
                     'apps/mac/App/CalendarWatch.swift', 'apps/mac/App/CalendarSourceChoice.swift', 'apps/mac/AppTests/CalendarWatchTests.swift',
                     'apps/mac/App/Pages/MeetingsView.swift', 'apps/mac/App/Pages/MeetingsMonth.swift', 'apps/mac/App/Pages/CalendarSettings.swift', 'apps/mac/AppTests/CalendarSettingsTests.swift',
                     # The ready notification over its stand-in notifier; never SystemNotifier.swift, so the host cannot reach macOS's.
                     'apps/mac/App/ReadyNotification.swift', 'apps/mac/AppTests/ReadyNotificationTests.swift',
                     'apps/mac/AppTests/ControllerHardwareTests.swift']:
        shutil.copyfile(repo / relative, tests / Path(relative).name)
    # The tests read these from the package root, as they read them from the checkout.
    for relative in ['shared/config/recording.json', 'shared/config/presence.json', 'shared/brand/tokens/delia-colours.json',
                     'shared/config/setup.json', 'shared/config/model-steps-mac.json', 'shared/config/transcription-mac.json',
                     'shared/config/speech.json', 'shared/config/models-mac.json', 'shared/config/net.json', 'shared/config/storage.json',
                     'shared/config/mac-capture-checks.json', 'shared/config/shortcuts.json', 'shared/config/retention.json', 'shared/config/notes.json', 'shared/config/webhook.json', 'shared/config/plain-language.json',
                     'shared/config/fillers.json', 'shared/config/insights.json', 'shared/config/playback.json', 'shared/config/vocabulary.json',
                     'shared/config/import.json', 'shared/config/marks.json', 'shared/config/collections.json', 'shared/config/summary-mac.json', 'shared/config/summary.json',
                     'shared/config/llama-server.json', 'shared/config/llama-server-mac.json', 'shared/config/models.json',
                     'shared/config/mcp-mac.json', 'shared/config/people.json', 'shared/config/ask.json', 'shared/config/calendar.json',
                     'shared/config/calendar-mac.json', 'shared/config/detection.json', 'shared/config/detection-mac.json', 'shared/config/window-mac.json',
                     'shared/config/updates.json', 'shared/config/updates-mac.json',
                     'shared/strings/catalog.json',
                     'shared/brand/mascot/delia-base.svg', 'shared/brand/mascot/delia-recording.svg', 'shared/brand/mascot/delia-ready.svg',
                     'shared/fixtures/mascot/art.json']:
        (package / relative).parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(repo / relative, package / relative)
    core = json.dumps(str(repo / 'apps/mac/Packages/DeliaCore'))
    kit = json.dumps(str(repo / 'apps/mac/Packages/DeliaKit'))
    (package / 'Package.swift').write_text('''// swift-tools-version: 6.4
import PackageDescription
let package = Package(name: "CaptureControllerChecks", platforms: [.macOS(.v26)],
    dependencies: [.package(path: CORE), .package(path: KIT)],
    targets: [.testTarget(name: "CaptureControllerTests", dependencies: [
        .product(name: "DeliaCore", package: "DeliaCore"),
        .product(name: "DeliaAudio", package: "DeliaKit"),
        .product(name: "DeliaStore", package: "DeliaKit"),
        .product(name: "DeliaNet", package: "DeliaKit"),
        .product(name: "DeliaNotes", package: "DeliaKit"),
        .product(name: "DeliaSpeech", package: "DeliaKit")], path: "Tests")])
'''.replace('CORE', core).replace('KIT', kit))
    # Arguments go to swift test (a --filter); each `--then` starts another run of the same package, which reuses its build.
    # The opt-in hardware test reads the measured checkout's config.
    passes = [[]]
    for argument in sys.argv[1:]:
        if argument == '--then': passes.append([])
        else: passes[-1].append(argument)
    for arguments in passes:
        subprocess.run(['swift', 'test', '--package-path', str(package)] + arguments, check=True,
                       env=dict(os.environ, DELIA_CHECKOUT=str(repo)))
