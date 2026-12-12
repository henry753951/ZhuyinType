use super::Composer;

impl Composer {
    /// Replace this composer's user spellings. Each entry is one ASCII word, so every
    /// replacement preserves the one-key-per-byte offsets used by mixed composition.
    pub fn set_english_names(&mut self, lines: &str) {
        self.english_names = lines
            .lines()
            .map(str::trim)
            .filter(|s| (2..=40).contains(&s.len()) && s.bytes().all(|c| c.is_ascii_alphabetic()))
            .map(|s| (s.to_ascii_lowercase(), s.to_owned()))
            .collect();
    }

    pub(super) fn english_name(&self, spelling: &str) -> Option<&str> {
        if self.english_names.is_empty() || self.english_lookup.is_none() {
            return None;
        }
        self.english_names.get(&spelling.to_ascii_lowercase()).map(String::as_str)
    }
}
