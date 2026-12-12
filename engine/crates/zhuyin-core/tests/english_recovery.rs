//! Recover the other interpretation of a spelling in the ordinary candidate window.
use std::sync::Arc;
use zhuyin_core::api::{ComposerOptions, KeyInput};
use zhuyin_core::composer::Composer;
use zhuyin_core::engine::{Engine, EngineConfig};

fn composer() -> Composer {
    let lexicon = "ㄋㄧˇ\t你\t-1\nㄋㄧˇ\t妳\t-2\nㄇㄛ\t摸\t-1\nㄇㄛˋ\t末\t-1";
    let engine = Engine::from_text(lexicon, None, None, EngineConfig::default());
    let mut composer = Composer::new(Arc::new(engine), ComposerOptions::default());
    composer.set_english_lookup(Some(Box::new(|s| matches!(s.to_ascii_lowercase().as_str(), "ai" | "api"))));
    composer
}

fn type_keys(c: &mut Composer, keys: &str) {
    for letter in keys.chars() {
        let key = match letter {
            'A'..='Z' => KeyInput::ShiftedChar(letter.to_ascii_lowercase()),
            _ => KeyInput::Char(letter),
        };
        let result = c.handle(key);
        assert!(result.handled && result.commit.is_none());
    }
}

fn pick(c: &mut Composer, word: &str) {
    c.handle(KeyInput::Down);
    let list = c.presentation().candidates.as_ref().unwrap();
    let index =
        list.items().iter().position(|item| item.text == word).unwrap_or_else(|| panic!("{word} missing: {list:?}"));
    assert!(c.select_candidate(index).commit.is_none());
}

#[test]
fn keep_the_normal_first_choice_and_offer_the_entire_spelling() {
    let mut c = composer();
    type_keys(&mut c, "ai");
    c.handle(KeyInput::Down);
    let list = c.presentation().candidates.as_ref().unwrap();
    assert_eq!(list.items()[0].text, "摸");
    assert_eq!(list.items()[1].text, "ai");
    c.handle(KeyInput::Char('2'));
    type_keys(&mut c, "su3");
    assert_eq!(c.commit_all(), "ai你");
}

#[test]
fn a_pick_changes_only_the_uncertain_span_and_can_still_receive_a_tone() {
    let mut c = composer();
    type_keys(&mut c, "su3");
    pick(&mut c, "妳");
    type_keys(&mut c, "AI");
    pick(&mut c, "ㄇㄛ");
    type_keys(&mut c, "4");
    assert_eq!(c.commit_all(), "妳末");
}

#[test]
fn the_phonetic_choice_keeps_all_keys_or_falls_back_to_symbols() {
    let mut c = composer();
    type_keys(&mut c, "AI");
    pick(&mut c, "摸");
    assert_eq!(c.commit_all(), "摸");
    type_keys(&mut c, "api");
    pick(&mut c, "ㄇㄣㄛ");
    assert_eq!(c.commit_all(), "ㄇㄣㄛ");
}

#[test]
fn the_spelling_remains_editable_after_accepting_the_first_choice() {
    let mut c = composer();
    type_keys(&mut c, "api");
    c.handle(KeyInput::Down);
    c.handle(KeyInput::Enter);
    c.handle(KeyInput::Backspace);
    assert_eq!(c.commit_all(), "ap");
}

#[test]
fn custom_capitalization_can_be_rejected_without_changing_the_dictionary() {
    let mut c = composer();
    c.set_english_names("Api");
    type_keys(&mut c, "api");
    assert_eq!(c.presentation().text, "Api");
    pick(&mut c, "api");
    assert_eq!(c.commit_all(), "api");
    type_keys(&mut c, "api");
    assert_eq!(c.commit_all(), "Api");
}

#[test]
fn changing_the_lookup_or_closing_the_list_discards_the_replacement() {
    let mut c = composer();
    type_keys(&mut c, "api");
    c.handle(KeyInput::Down);
    c.set_english_lookup(None);
    assert!(c.presentation().candidates.is_none());
    assert_eq!(c.commit_all(), "api");
    type_keys(&mut c, "ai");
    c.handle(KeyInput::Down);
    assert!(c.presentation().candidates.as_ref().unwrap().items().iter().all(|item| item.text != "ai"));
    c.handle(KeyInput::Escape);
    type_keys(&mut c, "su3");
    pick(&mut c, "妳");
    assert_eq!(c.commit_all(), "摸妳");
}

#[test]
fn revisiting_a_word_inside_the_composition_preserves_picks_on_both_sides() {
    for (replacement, expected) in [("摸", "妳摸妳"), ("ㄇㄛ", "妳末妳")] {
        let mut c = composer();
        type_keys(&mut c, "su3");
        pick(&mut c, "妳");
        type_keys(&mut c, "AIsu3");
        pick(&mut c, "妳");
        c.handle(KeyInput::Left);
        c.handle(KeyInput::Left);
        pick(&mut c, replacement);
        if replacement == "ㄇㄛ" {
            type_keys(&mut c, "4");
        }
        assert_eq!(c.commit_all(), expected);
    }
}

#[test]
fn revisiting_a_chinese_first_tone_can_recover_its_english_spelling() {
    let mut c = composer();
    type_keys(&mut c, "ai");
    c.handle(KeyInput::Space);
    type_keys(&mut c, "su3");
    pick(&mut c, "妳");
    c.handle(KeyInput::Home);
    pick(&mut c, "ai");
    assert_eq!(c.commit_all(), "ai妳");
}
