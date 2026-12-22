//! RUSTSEC-2024-0429: exercise the actual locked GLib crate with optimizations enabled.
//! Run through apps/linux/scripts/check-glib.py; no display or device is needed.

use glib::variant::ToVariant;

#[test]
fn next_yields_borrowed_utf8_strings_and_stays_exhausted() {
    let value = ["first", "", "Привет", "último"].to_variant();
    let mut strings = value.array_iter_str().unwrap();
    for expected in ["first", "", "Привет", "último"] {
        assert_eq!(strings.next(), Some(expected));
    }
    assert_eq!(strings.next(), None);
    assert_eq!(strings.next(), None);
}

#[test]
fn next_back_yields_strings_in_reverse() {
    let value = ["first", "middle", "last"].to_variant();
    let mut strings = value.array_iter_str().unwrap();
    assert_eq!(strings.next_back(), Some("last"));
    assert_eq!(strings.next_back(), Some("middle"));
    assert_eq!(strings.next_back(), Some("first"));
    assert_eq!(strings.next_back(), None);
}

#[test]
fn nth_reads_the_selected_string_and_handles_out_of_bounds() {
    let value = ["first", "middle", "last"].to_variant();
    let mut strings = value.array_iter_str().unwrap();
    assert_eq!(strings.nth(1), Some("middle"));
    assert_eq!(strings.next(), Some("last"));
    assert_eq!(value.array_iter_str().unwrap().nth(3), None);
    assert_eq!(value.array_iter_str().unwrap().nth(usize::MAX), None);
}

#[test]
fn nth_back_reads_the_selected_string_and_handles_out_of_bounds() {
    let value = ["first", "middle", "last"].to_variant();
    let mut strings = value.array_iter_str().unwrap();
    assert_eq!(strings.nth_back(1), Some("middle"));
    assert_eq!(strings.next_back(), Some("first"));
    assert_eq!(value.array_iter_str().unwrap().nth_back(3), None);
    assert_eq!(value.array_iter_str().unwrap().nth_back(usize::MAX), None);
}

#[test]
fn last_reads_the_remaining_last_string() {
    let value = ["first", "middle", "last"].to_variant();
    assert_eq!(value.array_iter_str().unwrap().last(), Some("last"));
    let mut strings = value.array_iter_str().unwrap();
    assert_eq!(strings.next_back(), Some("last"));
    assert_eq!(strings.last(), Some("middle"));
}

#[test]
fn alternating_ends_and_empty_arrays_never_read_an_invalid_child() {
    let value = ["a", "b", "c"].to_variant();
    let mut strings = value.array_iter_str().unwrap();
    assert_eq!(strings.len(), 3);
    assert_eq!(strings.next(), Some("a"));
    assert_eq!(strings.next_back(), Some("c"));
    assert_eq!(strings.next(), Some("b"));
    assert_eq!(strings.len(), 0);
    assert_eq!(strings.next_back(), None);
    let empty = Vec::<String>::new().to_variant();
    assert_eq!(empty.array_iter_str().unwrap().next(), None);
    assert_eq!(empty.array_iter_str().unwrap().next_back(), None);
    assert_eq!(empty.array_iter_str().unwrap().last(), None);
    assert!(42_i32.to_variant().array_iter_str().is_err());
}
