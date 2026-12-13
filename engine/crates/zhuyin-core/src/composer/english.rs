//! A word may be recognized only after the phonetic decoder has consumed or dropped some of its
//! letters. Keep checkpoints at the current boundary and at most one unresolved space. Never replay commits or picks.
use super::english_identifiers::{identifier_key, is_identifier};
use super::{Composer, CompositionToken, KeyInput, KeyResult, Snapshot, keyboard};

/// A local, synchronous dictionary supplied by the host. No document context leaves the composer.
pub type EnglishLookup = Box<dyn Fn(&str) -> bool + Send>;

pub(super) struct Letters {
    pub(super) before: Snapshot,
    pub(super) text: String,
    pub(super) accepted: usize,
    // One hypothesis per byte boundary. Raw spelling survives preview, deletion and later resegmentation.
    ends: Vec<Evidence>,
    // A space after disordered keys might separate two words, or mark a repaired first tone.
    previous: Option<Box<(Snapshot, String)>>,
}

#[derive(Clone, Copy, Eq, Ord, PartialEq, PartialOrd)]
enum Evidence {
    Unknown,
    Capitalized,
    Identifier,
    Dictionary,
    Personal,
}

// These separators double as Zhuyin finals. Accept them only after a digit.
fn is_separator(c: char) -> bool {
    matches!(c, '.' | '/' | '-')
}

fn continues_number(tokens: &[CompositionToken], key: char) -> bool {
    let mut last = tokens.iter().rev().map(|token| match token {
        CompositionToken::Literal(s) if s.len() == 1 => s.chars().next(),
        _ => None,
    });
    let previous = last.next().flatten();
    previous.is_some_and(|c| c.is_ascii_digit())
        || (key.is_ascii_digit()
            && previous.is_some_and(is_separator)
            && last.next().flatten().is_some_and(|c| c.is_ascii_digit()))
}

impl Composer {
    /// Enable automatic English words in Chinese mode. Without a dictionary input is purely phonetic.
    pub fn set_english_lookup(&mut self, lookup: Option<EnglishLookup>) {
        self.letters = None;
        self.close_mixed_candidates();
        self.english_lookup = lookup;
    }

    fn english_key(&mut self, key: KeyInput) -> Option<KeyResult> {
        let mut pending = self.letters.take();
        self.english_lookup.as_ref()?;
        if self.cursor != self.tokens.len() || self.selection_anchor.is_some() || self.candidate_window.is_open() {
            return None;
        }
        if let Some(mut digits) = pending.take_if(|span| span.is_number()) {
            match key {
                KeyInput::Char(c) if c.is_ascii_digit() || (self.has_buffer() && is_separator(c)) => {
                    return self.extend_number(digits, c);
                }
                KeyInput::Backspace if self.has_buffer() => {
                    digits.text.pop();
                    self.letters = (!digits.text.is_empty()).then_some(digits);
                    return None;
                }
                // A digit can still be a phonetic initial. Only switch to a literal if the
                // next symbol cannot extend it, or Enter or an explicit full stop confirms the number.
                _ if self.has_buffer()
                    && (matches!(key, KeyInput::Enter | KeyInput::ShiftEnter | KeyInput::ControlChar('.'))
                        || matches!(key, KeyInput::ShiftedChar(c) if c.is_ascii_alphabetic())
                        || matches!(key, KeyInput::Char(c) if keyboard::symbol(c).is_some() && !self.extends_reading(c))) =>
                {
                    self.show_english(digits.before, &digits.text);
                    self.refresh();
                }
                _ => {}
            }
        }
        if let KeyInput::Char(c) = key
            && (c.is_ascii_digit() || is_separator(c))
            && !self.has_buffer()
            && pending.as_ref().is_none_or(|span| span.text.is_empty())
        {
            if continues_number(&self.tokens, c) {
                return Some(self.process(KeyInput::Printed(c)));
            }
            if c.is_ascii_digit() {
                return self.extend_number(Letters::new(self.snapshot()), c);
            }
        }
        let preview = pending.as_ref().is_some_and(Letters::complete);
        let ambiguous = pending.as_ref().is_some_and(|l| l.ends.last() == Some(&Evidence::Dictionary));
        let letter = match key {
            KeyInput::Char(c) if c.is_ascii_alphabetic() => c,
            KeyInput::ShiftedChar(c) if c.is_ascii_alphabetic() => c.to_ascii_uppercase(),
            KeyInput::Backspace => return self.erase_letter(pending?),
            KeyInput::Space if preview => return self.end_spelling(pending?, ' '),
            KeyInput::Space => return self.ambiguous_space(pending?),
            KeyInput::Char(c) if preview && keyboard::tone(c).is_some() => return self.end_spelling(pending?, c),
            // A non-letter can be part of either path (version number or phonetic final).
            _ => pending.as_ref().and_then(|l| identifier_key(&l.text, key)).or_else(|| match key {
                KeyInput::Char(c) if (preview || ambiguous) && keyboard::symbol(c).is_some() => Some(c),
                _ => None,
            })?,
        };
        if pending.is_none() && self.has_buffer() {
            return None;
        }
        let letters = pending.unwrap_or_else(|| Letters::new(self.snapshot()));
        self.extend_spelling(letters, letter)
    }

    fn extends_reading(&self, key: char) -> bool {
        if let Some(tone) = keyboard::tone(key) {
            return self.has_buffer() && self.engine.is_valid_syllable(&(self.buffer_text() + tone));
        }
        keyboard::symbol(key)
            .and_then(keyboard::slot)
            .is_some_and(|slot| self.buffer[slot..].iter().all(Option::is_none))
    }

    // Keep only the still-ambiguous prefix. Once a digit contradicts the slot order or
    // supplies a tone without a reading, the entire run is literal and grows one key at a time.
    fn extend_number(&mut self, mut digits: Letters, c: char) -> Option<KeyResult> {
        digits.text.push(c);
        if self.extends_reading(c) {
            if digits.text.len() < 40 {
                self.letters = Some(digits);
            }
            return None;
        }
        self.show_english(digits.before, &digits.text);
        self.refresh();
        Some(KeyResult::CONSUMED)
    }

    fn ambiguous_space(&mut self, letters: Letters) -> Option<KeyResult> {
        // Keep ordinary syllables and exact multi-syllable runs (omitted first tones) on
        // the original decoder path. Only reconsider a lossy repair of an unconfirmed span.
        if !letters.text.bytes().all(|c| c.is_ascii_lowercase())
            || letters.text.chars().filter_map(keyboard::symbol).filter_map(keyboard::slot).is_sorted_by(|a, b| a < b)
        {
            return None;
        }
        let result = self.process(KeyInput::Space);
        let start = letters.before.cursor;
        if result.handled
            && result.commit.is_none()
            && self.sent.is_empty()
            && !self.has_buffer()
            && self.candidate_window.is_closed()
            && self.cursor == self.tokens.len()
            && self.cursor > start
            && self.fixed.iter().all(|choice| choice.range.end <= start)
            && self.tokens[start..].iter().all(|token| token.reading().is_some())
        {
            let canonical = self.tokens[start..]
                .iter()
                .filter_map(CompositionToken::reading)
                .flat_map(str::chars)
                .filter_map(keyboard::key_for_symbol);
            if !canonical.eq(letters.text.chars()) {
                let mut next = Letters::new(self.snapshot());
                next.previous = Some(Box::new((letters.before, letters.text)));
                self.letters = Some(next);
            }
        }
        Some(result)
    }

    fn extend_spelling(&mut self, mut letters: Letters, letter: char) -> Option<KeyResult> {
        // After the word limit a structured address is unambiguous. Append it once instead
        // of copying its entire token history or looking up unbounded dictionary prefixes.
        if letters.text.len() >= 40 {
            if !is_identifier(&letters.text) {
                return None;
            }
            self.insert(CompositionToken::Literal(letter.to_string().into()));
            letters.text.push(letter);
            letters.accepted += 1;
            self.letters = Some(letters);
            self.refresh();
            return Some(KeyResult::CONSUMED);
        }
        letters.text.push(letter);
        let word = &letters.text;
        let evidence = self.english_evidence(word);
        letters.ends.push(evidence);
        // The phonetic decoder owns ordinary short syllables, including ambiguous spellings.
        // A longer key sequence can expose a previously hidden English boundary.
        let preview = letters.accepted > 0
            || evidence == Evidence::Personal
            || (letters.ends.iter().any(|end| *end != Evidence::Unknown) && !self.is_plain_syllable(word));
        if preview {
            // A longer dictionary match cannot be a single Zhuyin syllable. Only this
            // stronger evidence can turn the preceding unconfirmed repair back into text.
            if evidence >= Evidence::Dictionary
                && word.len() > 3
                && let Some(previous) = letters.previous.take()
            {
                let (before, raw) = *previous;
                self.show_english(before, &(raw + " "));
                letters.before = self.snapshot();
            }
            letters.accepted = word.len();
            self.preview_spelling(&letters);
        }
        self.letters = Some(letters);
        preview.then_some(KeyResult::CONSUMED)
    }

    fn english_evidence(&self, word: &str) -> Evidence {
        if self.english_name(word).is_some() {
            Evidence::Personal
        } else if word.len() >= 2
            && word.bytes().all(|c| c.is_ascii_alphabetic())
            && self.english_lookup.as_ref().is_some_and(|lookup| lookup(word))
        {
            Evidence::Dictionary
        } else if is_identifier(word) || word.ends_with(|c: char| c.is_ascii_digit()) {
            Evidence::Identifier
        } else if word.bytes().any(|c| c.is_ascii_uppercase()) {
            Evidence::Capitalized
        } else {
            Evidence::Unknown
        }
    }

    fn erase_letter(&mut self, mut letters: Letters) -> Option<KeyResult> {
        letters.text.pop()?;
        letters.previous = None;
        if letters.text.len() >= 40 {
            letters.accepted -= 1;
            self.letters = Some(letters);
            return None;
        }
        letters.ends.pop();
        if letters.accepted == 0 && !letters.text.is_empty() {
            self.letters = Some(letters);
            return None;
        }
        letters.accepted = letters.text.len();
        self.preview_spelling(&letters);
        self.letters = (!letters.text.is_empty()).then_some(letters);
        Some(KeyResult::CONSUMED)
    }

    fn preview_spelling(&mut self, letters: &Letters) {
        let word = &letters.text;
        let spelling = self.english_name(word).unwrap_or(word).to_owned();
        self.show_english(letters.before.clone(), &spelling);
        self.refresh();
    }

    pub(super) fn show_english(&mut self, before: Snapshot, word: &str) {
        self.restore(before);
        self.settle_run();
        self.literal_undo = None;
        self.notice = None;
        for c in word.chars() {
            self.insert(CompositionToken::Literal(c.to_string().into()));
        }
    }

    // Only the last three keys can form one standard-layout syllable. Rank these competing
    // boundaries by evidence for the English span, then by the Chinese lexicon's reading prior.
    // This lets a common final beat a longer rare syllable, and vice versa, without a suffix list.
    fn end_spelling(&mut self, letters: Letters, key: char) -> Option<KeyResult> {
        let word = &letters.text;
        let whole = *letters.ends.last()?;
        // Keep the interior of paths, URLs and mail addresses literal. A variable name
        // can still precede Zhuyin. Long spans no longer retain evidence for each key.
        if word.len() > letters.ends.len() || (is_identifier(word) && word.contains(['@', '.', '/', ':', '\\'])) {
            return if key == ' ' {
                Some(self.process(KeyInput::Printed(' ')))
            } else {
                self.extend_spelling(letters, key)
            };
        }
        // A legal three-key syllable can have a two-key prefix that the Chinese lexicon
        // does not list on its own. Its final plus tone disambiguate an English preview.
        if whole != Evidence::Personal
            && word.len() <= 3
            && let Some(mut reading) = word.chars().map(keyboard::symbol).collect::<Option<String>>()
        {
            reading.push_str(keyboard::tone(key).unwrap_or(""));
            if self.engine.is_valid_syllable(&reading) {
                self.show_english(letters.before, "");
                self.insert(CompositionToken::syllable(&reading, &format!("{word}{key}"), false));
                self.refresh();
                return Some(KeyResult::CONSUMED);
            }
        }
        let split = (word.len().saturating_sub(3).max(1)..word.len())
            .filter_map(|i| {
                let evidence = letters.ends[i - 1];
                let suffix = &word[i..];
                // A known prefix can grow into an unlisted name. Give it a boundary only
                // if an explicit tone completes a multi-key reading with an initial.
                let weak = evidence < Evidence::Dictionary;
                // A single shifted letter after digits already has both case and
                // numeric evidence (e.g. the G in 5G). Do not absorb the next syllable.
                let numbered_initial = i == 1
                    && evidence == Evidence::Capitalized
                    && matches!(letters.before.tokens.last(), Some(CompositionToken::Literal(s))
                        if s.len() == 1 && s.as_bytes()[0].is_ascii_digit());
                if weak
                    && ((i < 2 && !numbered_initial)
                        || key == ' '
                        || suffix.len() < 2
                        || !suffix.as_bytes()[0].is_ascii_lowercase()
                        || suffix.chars().next().and_then(keyboard::symbol).and_then(keyboard::slot) != Some(0))
                {
                    return None;
                }
                let mut reading: String = suffix.chars().map(keyboard::symbol).collect::<Option<_>>()?;
                reading.push_str(keyboard::tone(key).unwrap_or(""));
                if !self.engine.is_valid_syllable(&reading) {
                    return None;
                }
                let score = self
                    .engine
                    .entries(&reading)
                    .iter()
                    .map(|entry| entry.logp + entry.reading_prior - entry.penalty)
                    .max_by(f64::total_cmp)
                    .unwrap_or(f64::NEG_INFINITY);
                Some((i, evidence, score, reading))
            })
            .max_by(|a, b| {
                // For unlisted words the longer complete syllable carries more evidence
                // than the frequency of its final alone.
                if a.1 < Evidence::Dictionary && b.1 < Evidence::Dictionary {
                    b.0.cmp(&a.0)
                } else {
                    a.1.cmp(&b.1).then_with(|| a.2.total_cmp(&b.2)).then_with(|| b.0.cmp(&a.0))
                }
            });
        // A complete known word owns its following space or version number. Stronger evidence
        // for the shorter prefix means the rest of the keys belong to the next syllable.
        if let Some((i, evidence, _, reading)) = split
            && (evidence > whole
                || (key != ' '
                    && whole <= Evidence::Identifier
                    && word[i..].starts_with(|c: char| c.is_ascii_lowercase())))
            && !word[i..].starts_with('-')
        {
            let spelling = self.english_name(&word[..i]).unwrap_or(&word[..i]).to_owned();
            self.show_english(letters.before, &spelling);
            self.insert(CompositionToken::syllable(&reading, &format!("{}{key}", &word[i..]), false));
            self.refresh();
            return Some(KeyResult::CONSUMED);
        }
        if key == ' ' {
            return Some(self.process(KeyInput::Printed(' ')));
        }
        self.extend_spelling(letters, key)
    }

    fn is_plain_syllable(&self, word: &str) -> bool {
        if word.len() > 3 || word.bytes().any(|b| b.is_ascii_uppercase()) {
            return false;
        }
        let Some(reading) = word.chars().map(keyboard::symbol).collect::<Option<String>>() else { return false };
        ["", "ˊ", "ˇ", "ˋ", "˙"].iter().any(|tone| self.engine.is_valid_syllable(&format!("{reading}{tone}")))
    }

    pub(super) fn process_mixed(&mut self, key: KeyInput) -> KeyResult {
        if key == KeyInput::Down
            && self.english_lookup.is_some()
            && self.candidate_window.is_closed()
            && self.selection_anchor.is_none()
            && self.open_english_candidates()
        {
            return KeyResult::CONSUMED;
        }
        let result = self.english_key(key).unwrap_or_else(|| self.process(key));
        if !result.handled || result.commit.is_some() {
            self.letters = None;
        }
        result
    }
}

impl Letters {
    fn new(before: Snapshot) -> Self {
        Self { before, text: String::new(), accepted: 0, ends: Vec::new(), previous: None }
    }

    /// Remove already delivered text from the checkpoint. If the cut consumed any of this
    /// spelling itself, it can no longer be replaced.
    pub(super) fn trim_head(&mut self, cut: usize) -> bool {
        if cut > self.before.cursor {
            return false;
        }
        self.previous = None;
        self.before.tokens.drain(..cut);
        self.before.cursor -= cut;
        self.before.fixed.retain_mut(|word| {
            if word.range.start < cut {
                return false;
            }
            word.range = word.range.start - cut..word.range.end - cut;
            true
        });
        self.before.run.clear();
        self.before.run_tokens = 0;
        true
    }

    pub(super) fn is_number(&self) -> bool {
        self.text.as_bytes().first().is_some_and(u8::is_ascii_digit)
    }

    fn complete(&self) -> bool {
        self.accepted != 0 && self.accepted == self.text.len()
    }
}
