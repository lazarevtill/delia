// Spec: docs/specs/speech.md
// Ported from Coucou windows/src-tauri/src/speech/mod.rs (77cca6f). MIT License, Copyright (c) 2026 Louis Raillé.
//! A model's tokens as words with their times on the recording's timeline (R5).

use delia_core::text::is_cjk;
use delia_core::transcript::TimedWord;

/// The token the model gives for a sound it has no letters for.
const UNKNOWN: &str = "<unk>";

/// R5: tokens (" Ne", " vous", " dem", "ande", "z") and their times in the chunk as words placed at the chunk's
/// `offset`, in seconds. `length` is the chunk's real length in seconds, before any padding: every token's time is
/// clamped to it, so no word starts or ends after the audio does. A word ends at the next one's start, and at most
/// `tail` seconds after its own last token (`lastWordSeconds` of `shared/config/speech.json`), so a pause after it is
/// none of it. The model's mark for a sound it has no letters for is no text. Each Chinese or Japanese character is a
/// word, and so is what follows one but punctuation, as their writing has no spaces to tell words by.
pub fn words_from_tokens(
    tokens: &[String],
    timestamps: &[f32],
    offset: f64,
    length: f64,
    tail: f64,
) -> Vec<TimedWord> {
    let mut words: Vec<TimedWord> = Vec::new();
    // Each word's last token's time, in step with `words`.
    let mut last: Vec<f64> = Vec::new();
    for (i, token) in tokens.iter().enumerate() {
        // A token the model placed in the padding is clamped to the real audio's end.
        let at = offset
            + f64::from(timestamps.get(i).copied().unwrap_or(0.0))
                .max(0.0)
                .min(length);
        let piece = token.trim_start_matches([' ', '▁']);
        let text = if piece == UNKNOWN { "" } else { piece };
        match (words.last_mut(), last.last_mut()) {
            (Some(word), Some(last)) if piece.len() == token.len() && !parts(&word.text, piece) => {
                word.text.push_str(text);
                if !text.is_empty() {
                    *last = at;
                }
            }
            // A bare space starts a word too: the pieces after it are that word, not the end of the one before.
            _ => {
                words.push(TimedWord {
                    text: text.to_string(),
                    start: at,
                    end: at,
                });
                last.push(at);
            }
        }
    }
    let mut words: Vec<(TimedWord, f64)> = words
        .into_iter()
        .zip(last)
        .filter(|(word, _)| !word.text.is_empty())
        .collect();
    // Each word ends at the next retained word, not at an empty word that was dropped.
    let mut next = offset + length;
    for (word, last) in words.iter_mut().rev() {
        word.end = (*last + tail).min(next).max(word.start);
        next = word.start;
    }
    words.into_iter().map(|(word, _)| word).collect()
}

/// Whether `piece`, with no space before it, starts a word after `word`.
fn parts(word: &str, piece: &str) -> bool {
    piece.starts_with(is_cjk)
        || (word.ends_with(is_cjk) && piece.starts_with(char::is_alphanumeric))
}

#[cfg(test)]
mod tests {
    use super::words_from_tokens;
    use crate::transcript_params;
    use delia_core::transcript::{Turn, build};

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
            close(words[0].end, 3.25) && close(words[1].start, 3.32) && close(words[1].end, 3.56)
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
    fn a_word_lasts_at_most_the_configured_tail_after_its_last_token() {
        // spec: speech R5
        let words = words_from_tokens(&toks(&["▁a"]), &[0.1], 0.0, 2.0, 0.5);
        assert!(close(words[0].end, 0.6), "{words:?}");
        assert_eq!(
            crate::config().last_word_seconds,
            0.25,
            "lastWordSeconds of shared/config/speech.json"
        );
    }

    // spec: speech R5
    #[test]
    fn tokens_become_words_as_the_fixtures_say() {
        #[derive(serde::Deserialize)]
        struct Fixture {
            cases: Vec<Case>,
        }
        #[derive(serde::Deserialize)]
        struct Case {
            name: String,
            tokens: Vec<String>,
            times: Vec<f32>,
            offset: f64,
            length: f64,
            tail: f64,
            words: Vec<(String, f64, f64)>,
        }
        let fixture: Fixture = serde_json::from_str(include_str!(
            "../../../../../shared/fixtures/words/tokens.json"
        ))
        .unwrap();
        for case in fixture.cases {
            let words = words_from_tokens(
                &case.tokens,
                &case.times,
                case.offset,
                case.length,
                case.tail,
            );
            assert!(
                words.len() == case.words.len()
                    && words
                        .iter()
                        .zip(&case.words)
                        .all(|(w, (text, start, end))| {
                            w.text == *text && close(w.start, *start) && close(w.end, *end)
                        }),
                "{}: {words:?}",
                case.name
            );
        }
    }

    // spec: speech R5 recording R18 R19 R20
    #[test]
    fn a_reply_in_the_others_pause_is_neither_an_echo_nor_a_new_person() {
        // One voice says yes, is quiet for ten seconds and goes on; the user says yes in between.
        let tail = crate::config().last_word_seconds;
        let theirs = words_from_tokens(
            &toks(&["▁yes", "▁we", "▁ship"]),
            &[0.2, 10.2, 10.5],
            0.0,
            12.0,
            tail,
        );
        let mine = words_from_tokens(&toks(&["▁yes"]), &[6.0], 0.0, 12.0, tail);
        let turns = [(0.0, 0.7), (10.0, 11.0)].map(|(start, end)| Turn {
            speaker: "S0".into(),
            start,
            end,
            print: None,
        });
        let built = build(&mine, &theirs, &turns, &transcript_params(), "Me", &|n| {
            format!("Person {n}")
        });
        let lines: Vec<(&str, &str)> = built
            .lines
            .iter()
            .map(|line| (line.speaker.as_str(), line.text.as_str()))
            .collect();
        assert_eq!(lines, [("p2", "yes"), ("me", "yes"), ("p2", "we ship")]);
    }

    #[test]
    fn empty_words_do_not_end_the_previous_word() {
        // spec: speech R5
        let words = words_from_tokens(&toks(&["▁a", "▁", "▁b"]), &[0.0, 0.2, 0.4], 0.0, 1.0, 0.25);
        let texts: Vec<&str> = words.iter().map(|w| w.text.as_str()).collect();
        assert_eq!(texts, ["a", "b"]);
        assert!(
            close(words[0].start, 0.0) && close(words[0].end, 0.25),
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
