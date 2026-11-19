// Spec: docs/specs/mcp.md
import DeliaCore

/// R10: the words `read_call` gives a call in, the export's as Export as Markdown writes them on the Mac, in the language
/// Delia shows: no highlights, which are the window's own choice.
func readCallLabels() -> ExportLabels {
    ExportLabels(transcript: S.exportTranscript(), minutes: S.exportMinutes(), myNotes: S.exportMyNotes(), summary: S.exportSummaryMac())
}
