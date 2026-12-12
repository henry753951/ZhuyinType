//! In-process lookups against the shared, redistributable vocabulary. No OS dictionary is required.
use std::collections::HashSet;
use std::sync::LazyLock;

static WORDS: LazyLock<HashSet<&'static str>> =
    LazyLock::new(|| include_str!("../../../../../resources/english-common.txt").split_ascii_whitespace().collect());

pub(crate) fn contains(text: &str) -> bool {
    let word = text.to_ascii_lowercase();
    WORDS.contains(word.as_str())
        || (word.len() >= 6
            && word
                .strip_suffix("ing")
                .is_some_and(|stem| WORDS.contains(stem) || WORDS.contains(format!("{stem}e").as_str())))
}
