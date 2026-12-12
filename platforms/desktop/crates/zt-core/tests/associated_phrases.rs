//! A legacy setting must not reopen the list after a commit, even when the LM has strong followers.
mod common;

use common::{TempDir, key_for};
use zt_core::controller::{ControllerEvent, InputController};
use zt_core::engine::{EngineData, EngineSession};
use zt_core::keys::{Key, code};
use zt_core::settings::Settings;
use zt_core::shortcuts::Shortcuts;

const LEXICON: &str = "ㄒㄧㄝˋ ㄒㄧㄝˋ\t謝謝\t-3\nㄋㄧˇ\t你\t-2\nㄉㄚˋ ㄐㄧㄚ\t大家\t-3\nㄏㄠˇ\t好\t-2\n";

/// A data directory with the lexicon and a bigram model in which 你 and 大家 follow 謝謝.
fn controller(dir: &TempDir) -> InputController {
    std::fs::write(dir.join("lexicon.tsv"), LEXICON).unwrap();
    let lm = dir.join("lm");
    std::fs::create_dir_all(&lm).unwrap();
    std::fs::write(lm.join("unigram.tsv"), "謝謝\t-3\n你\t-2\n大家\t-3\n好\t-2\n</s>\t-1\n").unwrap();
    std::fs::write(lm.join("bigram.tsv"), "<s>\t謝謝\t-1\n謝謝\t你\t-0.5\n謝謝\t大家\t-1\n大家\t好\t-0.3\n").unwrap();
    std::fs::write(lm.join("backoff.tsv"), "").unwrap();
    let settings = Settings::open(Some(dir.join("settings.json")));

    let shortcuts = Shortcuts::new(settings.clone());
    let mut session = EngineSession::new();
    session.apply(&settings).unwrap();
    session.open(&EngineData::from_lexicon(&dir.join("lexicon.tsv")).unwrap(), Some(&dir.join("personal"))).unwrap();
    InputController::new(session, settings, shortcuts)
}

fn commits(input: &mut InputController) -> Vec<String> {
    input
        .take_events()
        .into_iter()
        .filter_map(|event| match event {
            ControllerEvent::Commit(text) => Some(text),
            _ => None,
        })
        .collect()
}

/// Types 謝謝 and sends it with Enter.
fn thanks(input: &mut InputController) {
    for c in "vu,4vu,4".chars() {
        input.press(&key_for(c));
    }
    assert!(input.press(&Key::new(code::RETURN, 0)));
    assert_eq!(commits(input), ["謝謝"]);
}

#[test]
fn no_post_commit_list_even_for_a_legacy_preference() {
    let dir = TempDir::new();
    std::fs::write(dir.join("settings.json"), r#"{"nextWordSuggestions":true}"#).unwrap();
    assert!(zt_core::settings::descriptor("nextWordSuggestions").is_none());
    let mut input = controller(&dir);
    thanks(&mut input);
    assert!(!input.presentation().has_list());
    assert!(!input.presentation().associated);
}
