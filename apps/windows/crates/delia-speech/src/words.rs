// Spec: docs/specs/speech.md
// Ported from Coucou windows/src-tauri/src/speech/mod.rs (77cca6f). MIT License, Copyright (c) 2026 Louis Raillé.
//! A model's tokens as words with their times on the recording's timeline (R5).

use delia_core::transcript::TimedWord;

/// R5: tokens (" Ne", " vous", " dem", "ande", "z") and their times in the chunk as words placed at the chunk's
/// `offset`, in seconds. `length` is the chunk's real length in seconds, before any padding: every token's time is
/// clamped to it, so no word starts or ends after the audio does. The last word ends at most `last_word` seconds
/// after its last token (`lastWordSeconds` of `shared/config/speech.json`).
pub fn words_from_tokens(
    tokens: &[String],
    timestamps: &[f32],
    offset: f64,
    length: f64,
    last_word: f64,
) -> Vec<TimedWord> {
    let mut words: Vec<TimedWord> = Vec::new();
    let mut last_piece = offset;
    for (i, token) in tokens.iter().enumerate() {
        // A token the model placed in the padding is clamped to the real audio's end.
        let at = offset
            + f64::from(timestamps.get(i).copied().unwrap_or(0.0))
                .max(0.0)
                .min(length);
        let piece = token.trim_start_matches([' ', '▁']);
        match words.last_mut() {
            Some(word) if piece.len() == token.len() => word.text.push_str(piece),
            // A bare space starts a word too: the pieces after it are that word, not the end of the one before.
            _ => words.push(TimedWord {
                text: piece.to_string(),
                start: at,
                end: at,
            }),
        }
        if !piece.is_empty() {
            last_piece = at;
        }
    }
    words.retain(|w| !w.text.is_empty());
    // Each word ends at the next retained word, not at an empty word that was dropped.
    for i in 1..words.len() {
        words[i - 1].end = words[i].start.max(words[i - 1].start);
    }
    if let Some(word) = words.last_mut() {
        word.end = (last_piece + last_word)
            .min(offset + length)
            .max(word.start);
    }
    words
}

#[cfg(test)]
mod tests {
    use super::words_from_tokens;

    fn toks(list: &[&str]) -> Vec<String> {
        list.iter().map(|s| s.to_string()).collect()
    }

    fn close(a: f64, b: f64) -> bool {
        (a - b).abs() < 1e-6
    }

    #[test]
    fn tokens_make_words_with_their_times() {
        // spec: speech R5
        let words = words_from_tokens(
            &toks(&[" Ne", " vous", " dem", "ande", "z", " pas", "."]),
            &[0.0, 0.16, 0.32, 0.4, 0.56, 0.72, 0.8],
            10.0,
            2.0,
            0.25,
        );
        let texts: Vec<&str> = words.iter().map(|w| w.text.as_str()).collect();
        assert_eq!(texts, ["Ne", "vous", "demandez", "pas."]);
        let starts = [10.0, 10.16, 10.32, 10.72];
        let ends = [10.16, 10.32, 10.72, 11.05]; // each word ends where the next starts; the last 0.25 s after its token
        for (w, (start, end)) in words.iter().zip(starts.into_iter().zip(ends)) {
            assert!(close(w.start, start) && close(w.end, end), "{w:?}");
        }

        // The last word ends within the chunk; `▁` starts a word like a space, also when it stands alone.
        let words = words_from_tokens(
            &toks(&["▁It", "▁", "5", "▁wor", "ld"]),
            &[0.0, 0.32, 0.4, 0.56, 0.8],
            3.0,
            0.9,
            0.25,
        );
        let texts: Vec<&str> = words.iter().map(|w| w.text.as_str()).collect();
        assert_eq!(texts, ["It", "5", "world"]);
        assert!(
            close(words[0].end, 3.32) && close(words[1].start, 3.32) && close(words[1].end, 3.56)
        );
        assert!(
            close(words[2].start, 3.56) && close(words[2].end, 3.9),
            "{:?}",
            words[2]
        );

        // A bare space at the end starts no word: the word before it is the last word.
        let words = words_from_tokens(&toks(&[" a", " "]), &[0.0, 0.5], 0.0, 2.0, 0.25);
        assert_eq!(words.len(), 1);
        assert!(close(words[0].end, 0.25), "{words:?}");

        assert!(words_from_tokens(&[], &[], 0.0, 1.0, 0.25).is_empty());
    }

    #[test]
    fn the_last_word_lasts_the_configured_tail() {
        // spec: speech R5
        let words = words_from_tokens(&toks(&["▁a"]), &[0.1], 0.0, 2.0, 0.5);
        assert!(close(words[0].end, 0.6), "{words:?}");
        assert_eq!(
            crate::config().last_word_seconds,
            0.25,
            "lastWordSeconds of shared/config/speech.json"
        );
    }

    #[test]
    fn empty_words_do_not_end_the_previous_word() {
        // spec: speech R5
        let words = words_from_tokens(&toks(&["▁a", "▁", "▁b"]), &[0.0, 0.2, 0.4], 0.0, 1.0, 0.25);
        let texts: Vec<&str> = words.iter().map(|w| w.text.as_str()).collect();
        assert_eq!(texts, ["a", "b"]);
        assert!(
            close(words[0].start, 0.0) && close(words[0].end, 0.4),
            "{words:?}"
        );
        assert!(
            close(words[1].start, 0.4) && close(words[1].end, 0.65),
            "{words:?}"
        );
    }

    #[test]
    fn a_token_in_the_padding_is_clamped_to_the_real_audio() {
        // spec: speech R5
        // A 0.1 s tail chunk at 14.96 s, padded for the model, whose one token the model places at 0.24 s: the word
        // lies inside the real audio, which ends at 15.06 s.
        let words = words_from_tokens(&toks(&["▁yes"]), &[0.24], 14.96, 0.1, 0.25);
        assert_eq!(words.len(), 1);
        assert!(
            close(words[0].start, 15.06) && close(words[0].end, 15.06),
            "{words:?}"
        );
        // A token before the chunk, a negative time, is clamped to its start.
        let early = words_from_tokens(&toks(&["▁a", "▁b"]), &[-0.5, 0.05], 10.0, 0.1, 0.25);
        assert!(
            close(early[0].start, 10.0) && close(early[0].end, 10.05) && close(early[1].end, 10.1),
            "{early:?}"
        );
    }
}
