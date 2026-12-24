//! Automatic English uses a host dictionary. These examples use a fixed, local vocabulary
//! so candidate selection, tone boundaries and editing can be tested without system dictionaries.

use std::sync::Arc;
use zhuyin_core::api::{ComposerOptions, KeyInput};
use zhuyin_core::composer::Composer;
use zhuyin_core::engine::{Engine, EngineConfig};

const LEXICON: &str = "ㄋㄧˇ\t你\t-1
ㄋㄧˇ\t妳\t-2
ㄏㄠˇ\t好\t-1
ㄧˇ\t以\t-1
ㄇㄛˋ\t末\t-1
ㄕㄢˇ\t閃\t-1
ㄋㄧ\t妮\t-1";

fn word(text: &str) -> bool {
    matches!(
        text.to_ascii_lowercase().as_str(),
        "api" | "apis" | "app" | "apps" | "ai" | "git" | "github" | "hello" | "world" | "discord" | "test" | "testing"
    )
}

fn composer() -> Composer {
    let engine = Engine::from_text(LEXICON, None, None, EngineConfig::default());
    let mut composer = Composer::new(Arc::new(engine), ComposerOptions::default());
    composer.set_english_lookup(Some(Box::new(word)));
    composer
}

fn type_keys(c: &mut Composer, keys: &str) {
    for letter in keys.chars() {
        let key = match letter {
            ' ' => KeyInput::Space,
            'A'..='Z' => KeyInput::ShiftedChar(letter.to_ascii_lowercase()),
            _ => KeyInput::Char(letter),
        };
        let result = c.handle(key);
        assert!(result.handled && result.commit.is_none(), "unexpected result at {letter:?}: {result:?}");
    }
}

#[test]
fn case_and_spaces_are_literal_between_readings() {
    let mut c = composer();
    type_keys(&mut c, "su3GitHub hello Worldsu3cl3");
    assert_eq!(c.commit_all(), "你GitHub hello World你好");
}

#[test]
fn a_complete_zhuyin_syllable_beats_an_ambiguous_lowercase_word() {
    let mut c = composer();
    type_keys(&mut c, "ai4AI");
    assert_eq!(c.commit_all(), "末AI");
}

#[test]
fn a_tone_can_return_a_plural_s_to_the_next_reading() {
    for (keys, expected) in [("apisu3", "api你"), ("appsu3", "app你"), ("appssu3", "apps你"), ("appsu ", "app妮")] {
        let mut c = composer();
        type_keys(&mut c, keys);
        assert_eq!(c.commit_all(), expected, "{keys}");
    }
}

#[test]
fn recognized_prefix_can_grow_and_survives_editing_the_last_letter() {
    let mut c = composer();
    type_keys(&mut c, "GitHub");
    c.handle(KeyInput::Backspace);
    assert_eq!(c.presentation().text, "GitHu");
    type_keys(&mut c, "b");
    assert_eq!(c.commit_all(), "GitHub");
}

#[test]
fn correcting_an_unrecognized_suffix_can_still_extend_the_english_prefix() {
    let mut c = composer();
    type_keys(&mut c, "gitx");
    c.handle(KeyInput::Backspace);
    assert_eq!(c.presentation().text, "git");
    type_keys(&mut c, "hub");
    assert_eq!(c.commit_all(), "github");
}

#[test]
fn correcting_a_letter_before_the_first_match_keeps_the_word_recognizable() {
    let mut c = composer();
    type_keys(&mut c, "hex");
    c.handle(KeyInput::Backspace);
    type_keys(&mut c, "llo");
    assert_eq!(c.commit_all(), "hello");
}

#[test]
fn an_english_match_must_not_undo_a_manual_candidate() {
    let mut c = composer();
    type_keys(&mut c, "su3");
    c.handle(KeyInput::Down);
    let list = c.presentation().candidates.as_ref().unwrap();
    let index = list.items().iter().position(|item| item.text == "妳").unwrap();
    c.select_candidate(index);
    type_keys(&mut c, "github");
    assert_eq!(c.commit_all(), "妳github");
}

#[test]
fn cancelling_or_committing_discards_incomplete_spelling() {
    let mut c = composer();
    type_keys(&mut c, "hel");
    c.handle(KeyInput::Escape);
    type_keys(&mut c, "lo");
    assert_ne!(c.commit_all(), "hello");
    type_keys(&mut c, "hel");
    let displayed = c.presentation().text.clone();
    assert_eq!(c.commit_all(), displayed);
    type_keys(&mut c, "lo");
    assert_ne!(c.commit_all(), "hello");
}

#[test]
fn disabling_lookup_does_not_rewind_accepted_letters_or_replay_a_partial_word() {
    let mut c = composer();
    type_keys(&mut c, "git");
    c.set_english_lookup(None);
    assert_eq!(c.presentation().text, "git");
    type_keys(&mut c, "hub");
    assert_ne!(c.commit_all(), "github");
    c.set_english_lookup(Some(Box::new(word)));
    type_keys(&mut c, "hello");
    assert_eq!(c.commit_all(), "hello");
}

#[test]
fn local_dictionary_never_receives_context_or_letters_from_a_previous_composition() {
    let mut c = composer();
    c.set_preceding_text("文件內容");
    c.set_learning_suspended(true);
    c.set_english_lookup(Some(Box::new(|key| {
        assert!("hello".starts_with(key));
        word(key)
    })));
    type_keys(&mut c, "hello");
    assert_eq!(c.commit_all(), "hello");
    assert!(c.learning_suspended());
    c.set_learning_suspended(false);
    type_keys(&mut c, "hello");
    assert_eq!(c.commit_all(), "hello");
}

#[test]
fn a_full_composition_neither_duplicates_the_chinese_head_nor_loses_an_english_letter() {
    let mut c = composer();
    c.set_options(ComposerOptions { max_syllables: 1, ..ComposerOptions::default() });
    let mut text = String::new();
    for key in "su3githubsu3".chars() {
        let result = c.handle(KeyInput::Char(key));
        assert!(result.handled);
        if let Some(head) = result.commit {
            text.push_str(&head);
        }
    }
    text.push_str(&c.commit_all());
    assert_eq!(text, "你github你");
}

#[test]
fn a_second_english_word_does_not_replace_the_previous_word_or_an_explicit_space() {
    let mut c = composer();
    type_keys(&mut c, "test testing");
    assert_eq!(c.commit_all(), "test testing");
}

#[test]
fn an_incomplete_spelling_does_not_replace_or_silently_change_the_displayed_text_on_return() {
    for keys in ["hel", "disco", "testi", "gitx"] {
        let mut c = composer();
        type_keys(&mut c, keys);
        let shown = c.presentation().text.clone();
        assert!(!shown.is_empty());
        assert_eq!(c.handle(KeyInput::Enter).commit.as_deref(), Some(shown.as_str()), "{keys}");
        assert!(c.presentation().text.is_empty());
    }
}

fn mixed_composer() -> Composer {
    let lexicon =
        format!("{LEXICON}\nㄧ\t一\t-3\nㄊㄧ\t踢\t-9\nㄇㄚ˙\t嗎\t-5\nㄏㄠˇ\t好\t-2\nㄕㄟˊ\t誰\t-2\nㄔㄨㄢˊ\t傳\t-3");
    let engine = Engine::from_text(&lexicon, None, None, EngineConfig::default());
    let mut c = Composer::new(Arc::new(engine), ComposerOptions::default());
    c.set_english_lookup(Some(Box::new(|text| {
        word(text)
            || matches!(
                text.to_ascii_lowercase().as_str(),
                "review" | "revie" | "call" | "calls" | "go" | "log" | "disc" | "python" | "email"
            )
    })));
    c
}

#[test]
fn tone_ranks_all_valid_boundaries_without_stealing_the_final_letter() {
    for (keys, expected) in [
        ("reviewu ", "review一"),
        ("callsu3", "call你"),
        ("aicl3", "ai好"),
        ("goa87", "go嗎"),
        ("emaila87", "email嗎"),
        ("Discordtj06", "Discord傳"),
        ("log", "log"),
        ("ai4", "末"),
    ] {
        let mut c = mixed_composer();
        type_keys(&mut c, keys);
        assert_eq!(c.commit_all(), expected, "{keys}");
    }
}

#[test]
fn capitalized_words_keep_the_raw_preview_and_identifiers_keep_their_digits() {
    for name in ["Discord", "Kubernetes", "MyOwnLibrary", "GPT4", "GPT-4", "Python3", "HTTP2"] {
        let mut c = mixed_composer();
        for (i, letter) in name.char_indices() {
            type_keys(&mut c, &letter.to_string());
            assert_eq!(c.presentation().text, name[..=i]);
        }
        assert_eq!(c.commit_all(), name);
    }
}

#[test]
fn personal_spelling_overrides_case_and_can_share_a_boundary_with_chinese() {
    let mut c = mixed_composer();
    c.set_english_names("MyLab\nAI");
    type_keys(&mut c, "mylabsu3aicl3");
    assert_eq!(c.commit_all(), "MyLab你AI好");
    type_keys(&mut c, "ai");
    assert_eq!(c.commit_all(), "AI");
}

#[test]
fn backspace_restores_all_raw_keys_of_a_partially_typed_name() {
    let mut c = mixed_composer();
    type_keys(&mut c, "su3MyNewThing");
    for i in (0.."MyNewThing".len()).rev() {
        c.handle(KeyInput::Backspace);
        assert_eq!(c.presentation().text, format!("你{}", &"MyNewThing"[..i]));
    }
    assert_eq!(c.commit_all(), "你");
}

#[test]
fn long_addresses_survive_typing_and_deleting_across_the_lookup_limit() {
    let mut c = mixed_composer();
    let url = "testing.example.com/path/with/a/long/identifier/and/a/version1234";
    type_keys(&mut c, url);
    assert_eq!(c.presentation().text, url);
    for n in (38..url.len()).rev() {
        c.handle(KeyInput::Backspace);
        assert_eq!(c.presentation().text, &url[..n]);
    }
    type_keys(&mut c, &url[38..]);
    assert_eq!(c.commit_all(), url);
}

#[test]
fn an_ambiguous_lowercase_word_can_precede_a_nonletter_zhuyin_initial() {
    let lexicon = "ㄇㄛˋ\t末\t-1\nㄓㄜˋ\t這\t-1\nㄍㄨㄛˋ\t過\t-1\nㄍㄨ\t姑\t-3\nㄅㄤ\t幫\t-1\nㄊㄧㄢ\t天\t-2";
    let mut c = Composer::new(
        Arc::new(Engine::from_text(lexicon, None, None, EngineConfig::default())),
        ComposerOptions::default(),
    );
    c.set_english_lookup(Some(Box::new(|text| matches!(text, "ai" | "ej" | "wu"))));
    for (keys, expected) in [("ai5k4", "ai這"), ("ai1; ", "ai幫"), ("eji4", "過"), ("wu0 ", "天")] {
        type_keys(&mut c, keys);
        assert_eq!(c.commit_all(), expected, "{keys}");
    }
}

#[test]
fn a_following_word_can_explain_an_unconfirmed_repair_before_space() {
    let lexicon = "ㄙㄨㄣ\t孫\t-2\nㄙㄣ\t森\t-3\nㄋㄧˇ\t你\t-1\nㄊㄧㄢ\t天\t-1\nㄇㄛˋ\t末\t-3";
    let mut c = Composer::new(
        Arc::new(Engine::from_text(lexicon, None, None, EngineConfig::default())),
        ComposerOptions::default(),
    );
    c.set_english_lookup(Some(Box::new(|s| matches!(s, "install" | "testing" | "in" | "ai"))));
    type_keys(&mut c, "npm install");
    assert_eq!(c.commit_all(), "npm install");
    type_keys(&mut c, "wu0 install");
    assert_eq!(c.commit_all(), "天install");
    let mut baseline = Composer::new(
        Arc::new(Engine::from_text(lexicon, None, None, EngineConfig::default())),
        ComposerOptions::default(),
    );
    type_keys(&mut baseline, "npm su3");
    type_keys(&mut c, "npm su3");
    assert_eq!(c.commit_all(), baseline.commit_all());
    type_keys(&mut c, "npm ");
    c.commit_all();
    type_keys(&mut c, "install");
    assert_eq!(c.commit_all(), "install");
}

#[test]
fn an_unlisted_extension_or_variable_can_end_before_a_toned_syllable() {
    for (head, suffix, expected) in [
        ("gitxyz", "cl3", "gitxyz好"),
        ("OrbiTool", "tj06", "OrbiTool傳"),
        ("my", "_valuecl3", "my_value好"),
        ("my", "_value42", "my_value42"),
        ("https", "://site.dev:443", "https://site.dev:443"),
    ] {
        let mut c = mixed_composer();
        type_keys(&mut c, head);
        for ch in suffix.chars() {
            c.handle(match ch {
                '_' => KeyInput::ShiftedChar('-'),
                ':' => KeyInput::ShiftedChar(';'),
                _ => KeyInput::Char(ch),
            });
        }
        assert_eq!(c.commit_all(), expected);
    }
}

fn numeric_composer() -> Composer {
    let lexicon = format!(
        "{LEXICON}\nㄅㄚ\t八\t-2\nㄅㄚˋ\t爸\t-1\nㄅㄨˋ\t不\t-1\nㄉㄢ\t單\t-1\nㄞˋ\t愛\t-1\nㄅㄢ\t班\t-1\nㄉㄡˋ\t豆\t-1\nㄅㄥ\t崩\t-2"
    );
    let mut c = Composer::new(
        Arc::new(Engine::from_text(&lexicon, None, None, EngineConfig::default())),
        ComposerOptions::default(),
    );
    c.set_english_lookup(Some(Box::new(word)));
    c
}

#[test]
fn number_row_can_start_a_number_and_resume_chinese() {
    for keys in
        ["0", "1", "2", "3", "4", "5", "6", "7", "8", "9", "10", "20", "123", "2026", "0941234567", "1234567890"]
    {
        let mut c = numeric_composer();
        type_keys(&mut c, keys);
        assert_eq!(c.handle(KeyInput::Enter).commit.as_deref(), Some(keys), "{keys}");
    }
    for (keys, expected) in [
        ("su3123", "你123"),
        ("su32026su3", "你2026你"),
        ("3su3", "3你"),
        ("2su3", "2你"),
        ("123github", "123github"),
        ("2FA", "2FA"),
        ("5G", "5G"),
        ("3D", "3D"),
        ("5Gsu3", "5G你"),
        ("github123", "github123"),
        ("API2026", "API2026"),
        ("1j4", "不"),
        ("18 ", "八"),
        ("184", "爸"),
        ("94", "愛"),
        ("1841j4", "爸不"),
        ("2.4", "豆"),
        ("1/ ", "崩"),
        ("1.5", "1.5"),
        ("3.14", "3.14"),
        ("2026/12/13", "2026/12/13"),
        ("2026-12-13", "2026-12-13"),
    ] {
        let mut c = numeric_composer();
        type_keys(&mut c, keys);
        assert_eq!(c.commit_all(), expected, "{keys}");
    }
}

#[test]
fn an_ambiguous_number_is_available_beside_the_chinese_candidates() {
    for (keys, expected) in [("10", "10"), ("20", "20"), ("94", "94"), ("184", "184")] {
        let mut c = numeric_composer();
        type_keys(&mut c, "su3");
        type_keys(&mut c, keys);
        c.handle(KeyInput::Down);
        let choices = c.presentation().candidates.as_ref().unwrap().items();
        let index = choices.iter().position(|item| item.text == expected).unwrap();
        c.handle(KeyInput::Char(char::from_digit((index + 1) as u32, 10).unwrap()));
        assert_eq!(c.commit_all(), format!("你{expected}"), "{keys}");
    }
    let mut c = numeric_composer();
    type_keys(&mut c, "su3");
    c.handle(KeyInput::Down);
    type_keys(&mut c, "2");
    assert_eq!(c.commit_all(), "妳");
}

#[test]
fn numeric_edits_do_not_replay_the_previous_composition() {
    let mut c = numeric_composer();
    type_keys(&mut c, "su3123");
    for expected in ["你12", "你1", "你"] {
        c.handle(KeyInput::Backspace);
        assert_eq!(c.presentation().text, expected);
    }
    type_keys(&mut c, "2026");
    c.handle(KeyInput::Backspace);
    type_keys(&mut c, "7");
    assert_eq!(c.commit_all(), "你2027");
    type_keys(&mut c, "20");
    c.handle(KeyInput::Backspace);
    assert_eq!(c.handle(KeyInput::Enter).commit.as_deref(), Some("2"));
    c.set_english_lookup(None);
    type_keys(&mut c, "1");
    assert_eq!(c.handle(KeyInput::Enter).commit.as_deref(), Some("ㄅ"));
}

#[test]
fn digit_keys_inside_a_syllable_stay_a_final_and_a_tone() {
    // ㄢ is the 0 key and ˇ the 3 key.
    for (keys, expected) in
        [("g03", "閃"), ("su3g03", "你閃"), ("g03g03", "閃閃"), ("GitHubg03", "GitHub閃"), ("20g03", "20閃")]
    {
        let mut c = composer();
        type_keys(&mut c, keys);
        assert_eq!(c.commit_all(), expected, "{keys}");
    }
}
