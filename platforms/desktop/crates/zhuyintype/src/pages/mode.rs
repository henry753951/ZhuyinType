//! 「中英輸入」 page (SETTINGS_IA.md §2; macOS `ModePane`): mixed input, Shift and Caps Lock,
//! how typing starts and the 中／英 badge, and the 快速設定 key with links to the other switches it flips.

use std::cell::Cell;
use std::rc::Rc;

use gpui_kit::component::input::InputState;
use gpui_kit::prelude::FluentBuilder as _;
use gpui_kit::{
    App, AppContext as _, Context, Focusable as _, IntoElement, ParentElement, Render, SharedString, Styled, Window,
};
use serde_json::Value;

use super::{Page, links};
use crate::app;
use crate::theme::{size, space};
use crate::ui::actions::{ButtonKind, push_button};
use crate::ui::alert::{AlertButton, alert};
use crate::ui::content::text_input;
use crate::ui::current_keys::{Command, CurrentKeys};
use crate::ui::feature::{command_row, feature_row, keys_overview_link, place_link};
use crate::ui::{h, row, section, setting_row, v};

pub struct ModePage;

impl ModePage {
    pub fn new(_window: &mut Window, _cx: &mut Context<Self>) -> Self {
        Self
    }
}

impl Render for ModePage {
    fn render(&mut self, _window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        let settings = app::settings(cx);
        let shift_switch = settings.bool("shiftSwitch");
        let toast = match CurrentKeys::new(cx).mode_key() {
            Some(key) => format!("按 {key} 切換時，在游標旁顯示「中」或「英」"),
            None => "切換時在游標旁顯示「中」或「英」".to_owned(),
        };
        v().gap(size::SECTION_GAP)
            .child(
                section("中英混打").row(setting_row("automaticEnglish", cx)).row(
                    row("row-englishNames", "英文專名")
                        .anchor("englishNames")
                        .subtitle(if settings.bool("automaticEnglish") {
                            "指定大小寫，例如把 pytorch 顯示為 PyTorch"
                        } else {
                            "開啟「自動辨識英數」後套用"
                        })
                        .value(format!("{} 個詞", settings.string("englishNames").split_whitespace().count()))
                        .marked(settings.is_customised("englishNames"))
                        .trailing(push_button(
                            "edit-english-names",
                            "編輯…",
                            ButtonKind::Normal,
                            true,
                            |_, window, cx| edit_english_names(None, window, cx),
                            cx,
                        )),
                ),
            )
            .child(
                section("切換鍵")
                    .row(setting_row("shiftSwitch", cx))
                    .when(shift_switch, |this| this.row(setting_row("shiftToggle", cx).indent(true)))
                    .rows(feature_row("feature.capsLockEnglish").rows(cx)),
            )
            .child(
                section("預設與提示")
                    .row(setting_row("startInEnglish", cx))
                    .row(setting_row("showModeToast", cx).subtitle(toast)),
            )
            .child(
                section("快速設定")
                    .row(command_row(
                        Command::QuickSettings,
                        "開啟快速設定",
                        "在游標旁切換英文、半形標點、簡體與暫停學習；預設沒有按鍵",
                        cx,
                    ))
                    .footer(
                        v().gap(space::S8)
                            .child(h().flex_wrap().gap(space::S12).child("也可以在這裡設定：").children(
                                links::quick_settings_links().into_iter().map(|(title, place)| {
                                    place_link(SharedString::from(format!("quick-link-{title}")), title, place, cx)
                                }),
                            ))
                            .child(keys_overview_link(Page::Mode, cx)),
                    ),
            )
    }
}

fn edit_english_names(retry: Option<String>, window: &mut Window, cx: &mut App) {
    let problem = retry.is_some();
    let current = retry.unwrap_or_else(|| app::settings(cx).string("englishNames"));
    let input = cx.new(|cx| InputState::new(window, cx).placeholder("例如 GitHub MyLab").default_value(current));
    let focus = Rc::new(Cell::new(true));
    let field = input.clone();
    alert("英文專名")
        .message(if problem {
            "每個專名限 2 到 40 個英文字母，請勿重複。每個詞只能保留一種大小寫。"
        } else {
            "每個專名可用 2 到 40 個英文字母，以空白或逗號分隔。刪除全部文字即可清空。"
        })
        .width(440.)
        .content(move |window, cx| {
            if focus.replace(false) {
                field.focus_handle(cx).focus(window, cx);
            }
            text_input(&field).into_any_element()
        })
        .buttons([
            AlertButton::cancel(),
            AlertButton::new("儲存", move |window, cx| {
                let text = input.read(cx).value().to_string();
                let words: Vec<_> = text
                    .split(|c: char| c.is_whitespace() || matches!(c, ',' | '，'))
                    .filter(|s| !s.is_empty())
                    .collect();
                let mut seen = std::collections::HashSet::new();
                if words.iter().any(|s| {
                    !(2..=40).contains(&s.len())
                        || !s.bytes().all(|b| b.is_ascii_alphabetic())
                        || !seen.insert(s.to_ascii_lowercase())
                }) {
                    window.defer(cx, move |window, cx| edit_english_names(Some(text), window, cx));
                    return;
                }
                app::set_setting("englishNames", Value::from(words.join(" ")), cx);
            })
            .default(),
        ])
        .show(window, cx);
}
