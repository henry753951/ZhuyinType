//! The candidate list is the escape hatch for an ambiguous spelling. Reuse the from-keys decoder
//! without replaying events (which could commit text or learn from an intermediate choice).
use super::{CandidateAnchor, Composer, CompositionToken, FixedWord, Key, KeyInput, Snapshot, keyboard, keys_used};
use std::ops::Range;

fn literal(mut before: Snapshot, spelling: &str) -> Snapshot {
    before.run.clear();
    before.run_tokens = 0;
    before.tokens.extend(spelling.chars().map(|c| CompositionToken::Literal(c.to_string().into())));
    before.cursor = before.tokens.len();
    before
}

// A valid unfinished syllable stays editable, so a tone can still be supplied after a pick.
// For non-syllabic sequences preserve every symbol instead of dropping conflicting keys.
fn zhuyin(mut before: Snapshot, symbols: &str, keys: &str) -> Snapshot {
    let mut slots = [None; 3];
    for symbol in symbols.chars() {
        let Some(slot) = keyboard::slot(symbol) else { return literal(before, symbols) };
        slots[slot] = Some(symbol);
    }
    if !slots.iter().flatten().copied().eq(symbols.chars()) {
        return literal(before, symbols);
    }
    before.run.clear();
    before.run_tokens = 0;
    before.buffer = slots;
    before.buffer_keys = keys.to_ascii_lowercase();
    before
}

fn item(range: Range<usize>, text: &str) -> FixedWord {
    FixedWord {
        range,
        text: text.into(),
        reading: "".into(),
        word_id: None,
        annotation: None,
        components: vec![],
        frozen: false,
    }
}

impl Composer {
    pub(super) fn close_mixed_candidates(&mut self) {
        if self.candidate_window.has_spellings() {
            self.close_candidates();
            self.refresh();
        }
    }

    pub(super) fn pick_mixed_candidate(&mut self, index: usize) -> bool {
        let Some(state) = self.candidate_window.take_spelling(index) else { return false };
        self.close_candidates();
        self.restore(state);
        self.literal_undo = None;
        self.notice = None;
        self.refresh();
        true
    }

    pub(super) fn open_english_candidates(&mut self) -> bool {
        let (before, span, text) = if let Some(letters) = self.letters.take() {
            if letters.is_number() {
                return self.offer_spelling(letters.before, None, &letters.text);
            }
            let text = letters.text;
            if text.len() < 2 || !text.bytes().all(|b| b.is_ascii_alphabetic()) {
                return false;
            }
            let span = letters.before.cursor..self.tokens.len();
            if letters.accepted != text.len() {
                return self.offer_spelling(letters.before, None, &text);
            }
            (letters.before, span, text)
        } else {
            if self.has_buffer() || self.tokens.is_empty() {
                return false;
            }
            let forward = self.cursor == 0
                || (self.options.candidate_anchor == CandidateAnchor::AfterCursor && self.cursor < self.tokens.len());
            let target = if forward { self.cursor } else { self.cursor - 1 };
            if let CompositionToken::Syllable { keys, .. } = &self.tokens[target] {
                // First tone may have been implicit. An explicit tone digit, on the other hand,
                // isn't part of an all-letter English spelling.
                let Some(raw) = keys.strip_suffix(' ') else { return false };
                if raw.len() < 2 || !raw.bytes().all(|c| c.is_ascii_alphabetic()) {
                    return false;
                }
                let spelling = raw.to_owned();
                return self.offer_spelling(self.before_span(target), Some(target + 1), &spelling);
            }
            let Some(span) = self.english_span(target) else { return false };
            (self.before_span(span.start), span.clone(), self.shown(&span))
        };
        if span.is_empty() {
            return false;
        }
        self.settle_run();
        self.notice = None;
        let symbols: String = text.chars().filter_map(|c| keyboard::symbol(c.to_ascii_lowercase())).collect();
        let decoded = self.phonetic_spelling(before.clone(), &text);
        let shown = self.shown(&span);
        self.candidate_window.open_spelling(item(span.clone(), &shown), self.snapshot());
        // A personal spelling may have changed the case. Keep both the display and the original keys.
        if shown != text {
            self.candidate_window.insert_spelling(1, item(span.clone(), &text), literal(before.clone(), &text));
        }
        let next = self.candidate_window.choices().len();
        self.candidate_window.insert_spelling(
            next,
            item(span.clone(), &symbols),
            self.with_suffix(zhuyin(before, &symbols, &text), span.end),
        );
        if let Some((word, state)) = decoded
            && word != symbols
        {
            let replacement = self.with_suffix(state, span.end);
            self.candidate_window.insert_spelling(next + 1, item(span, &word), replacement);
        }
        self.refresh();
        true
    }

    fn before_span(&self, start: usize) -> Snapshot {
        let mut before = self.snapshot();
        before.tokens.truncate(start);
        before.cursor = start;
        before.fixed.retain(|w| w.range.end <= start);
        before
    }

    fn offer_spelling(&mut self, before: Snapshot, end: Option<usize>, text: &str) -> bool {
        // Keep the usual first choice and all of its normal selection and learning behavior.
        // Don't displace regular Chinese choices for an unambiguous syllable.
        if !text.as_bytes().first().is_some_and(u8::is_ascii_digit)
            && !self.english_lookup.as_ref().is_some_and(|lookup| lookup(text))
        {
            return false;
        }
        self.process(KeyInput::Down);
        let end = end.unwrap_or(self.tokens.len());
        if self.candidate_window.is_open() && before.cursor < end {
            let choice = item(before.cursor..end, text);
            let replacement = self.with_suffix(literal(before, text), end);
            self.candidate_window.insert_spelling(1, choice, replacement);
            self.refresh();
        }
        true
    }

    // On revisiting a word, use the letters still visible in the composition. A cursor move
    // deliberately discards the original keyboard history; never reach into the host document.
    fn english_span(&self, target: usize) -> Option<Range<usize>> {
        let letter = |i: usize| {
            matches!(self.tokens.get(i), Some(CompositionToken::Literal(s))
            if s.len() == 1 && s.as_bytes()[0].is_ascii_alphabetic())
        };
        if !letter(target) {
            return None;
        }
        let mut span = target..target + 1;
        while span.len() <= 40 && span.start > 0 && letter(span.start - 1) {
            span.start -= 1;
        }
        while span.len() <= 40 && letter(span.end) {
            span.end += 1;
        }
        (2..=40).contains(&span.len()).then_some(span)
    }

    fn with_suffix(&self, mut state: Snapshot, end: usize) -> Snapshot {
        if end < self.tokens.len() {
            let offset = state.tokens.len();
            state.tokens.extend_from_slice(&self.tokens[end..]);
            for word in self.fixed.iter().filter(|w| w.range.start >= end) {
                let mut word = word.clone();
                word.range = word.range.start - end + offset..word.range.end - end + offset;
                state.fixed.push(word);
            }
        }
        state
    }

    fn phonetic_spelling(&self, mut state: Snapshot, spelling: &str) -> Option<(String, Snapshot)> {
        let keys: Vec<_> =
            spelling.chars().map(|c| Key::new(c.to_ascii_lowercase(), None)).chain([Key::new(' ', None)]).collect();
        let split = self.split(&keys, &state.tokens, false)?;
        if !split.buffer_keys.is_empty() || keys_used(&split) != keys.len() {
            return None;
        }
        let start = state.cursor;
        state.run.clear();
        state.run_tokens = 0;
        state
            .tokens
            .extend(split.syllables.iter().map(|s| CompositionToken::syllable(&s.reading, &s.keys, s.implicit)));
        state.cursor = state.tokens.len();
        let mut request = self.request(&state.tokens);
        request.fixed = &state.fixed;
        let words = self.engine.convert(&request, &mut None);
        let mut text = String::new();
        for word in words.into_iter().filter(|w| w.range.end > start) {
            if word.range.start < start || word.reading.is_empty() || word.corrected {
                return None;
            }
            text.push_str(&word.text);
            state.fixed.push(FixedWord {
                range: word.range,
                text: word.text,
                reading: word.reading,
                word_id: word.word_id,
                annotation: None,
                components: vec![],
                frozen: true,
            });
        }
        (!text.is_empty()).then_some((text, state))
    }
}
