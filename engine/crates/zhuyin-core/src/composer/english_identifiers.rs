//! Preserve an ASCII span once its structure rules out a single phonetic syllable.
//! A dot and a slash are also Zhuyin finals, so they cannot establish this on their own.
use super::{KeyInput, keyboard};

pub(super) fn is_identifier(word: &str) -> bool {
    word.contains(['@', '_', ':', '\\'])
        || word.split_once(['.', '/']).is_some_and(|(left, right)| {
            left.len() >= 3 && right.as_bytes().first().is_some_and(u8::is_ascii_alphanumeric)
        })
}

pub(super) fn identifier_key(word: &str, key: KeyInput) -> Option<char> {
    let c = match key {
        KeyInput::Char(c) => c,
        KeyInput::ShiftedChar(c) => keyboard::shifted_symbol(c)?,
        _ => return None,
    };
    if is_identifier(word) {
        // Keep delimiters of an address, query, path or code identifier in the original script.
        return (c.is_ascii_digit() || "@_%+-.:/\\?&=#~".contains(c)).then_some(c);
    }
    let separator = match c {
        '@' | '_' => !word.is_empty(),
        ':' | '\\' | '.' | '/' | '+' => word.len() >= 3,
        _ => false,
    };
    separator.then_some(c)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn structural_separators_do_not_capture_short_zhuyin_finals() {
        for (head, key) in [("su", '.'), ("m", '/'), ("ji", '3')] {
            assert_eq!(identifier_key(head, KeyInput::Char(key)), None);
        }
        assert_eq!(identifier_key("user", KeyInput::ShiftedChar('2')), Some('@'));
        for text in ["user@host", "config.toml", "test_id", "localhost:", "https://", "src/lib"] {
            assert!(is_identifier(text));
            assert_eq!(identifier_key(text, KeyInput::Char('4')), Some('4'));
        }
        for text in ["su.", "m/", "api", "phonea8", "foo-bar"] {
            assert!(!is_identifier(text));
        }
    }
}
