//! Linux: whether typing reaches ZhuyinType at all.  It needs a running input method framework, Fcitx 5 or IBus
//! (GNOME's, so Ubuntu's and Fedora's default); nothing else tells the user.  The settings window asks the package's
//! helpers (`packaging/linux/fcitx5-setup` and `ibus-setup status`) once and, when neither carries the typing, says
//! so above the page with a button: add ZhuyinType to IBus, or make Fcitx 5 this user's framework (effective at the
//! next sign-in).  [`register`] adds ZhuyinType to the running framework's list once, by itself.

use std::path::PathBuf;
use std::process::Command;
use std::time::{Duration, Instant};

use gpui_kit::prelude::FluentBuilder as _;
use gpui_kit::{AnyElement, App, Global, IntoElement, ParentElement, SharedString, Styled, div};
use zt_core::health::linux::{FcitxStatus, IbusStatus, uses_ibus};

use crate::theme::{self, size as sz, space, text};
use crate::ui::actions::{ButtonKind, push_button};
use crate::ui::h;

/// The helper the package installs: beside a development build's `bin/`, else the package's place.
pub fn fcitx_helper() -> Option<PathBuf> {
    let exe = std::env::current_exe().ok();
    [
        exe.as_ref().and_then(|exe| exe.parent()).map(|bin| bin.join("../lib/zhuyintype/fcitx5-setup")),
        Some(PathBuf::from("/usr/lib/zhuyintype/fcitx5-setup")),
    ]
    .into_iter()
    .flatten()
    .find(|path| path.is_file())
}

/// `ibus-setup`, installed beside `fcitx5-setup`.
fn ibus_helper() -> Option<PathBuf> {
    fcitx_helper().map(|helper| helper.with_file_name("ibus-setup")).filter(|path| path.is_file())
}

fn status_of(helper: Option<PathBuf>) -> Option<String> {
    let output = Command::new(helper?).arg("status").output().ok()?;
    Some(String::from_utf8_lossy(&output.stdout).into_owned())
}

/// What both helpers say.
fn frameworks() -> (Option<FcitxStatus>, Option<IbusStatus>) {
    (
        status_of(fcitx_helper()).map(|status| FcitxStatus::parse(&status)),
        status_of(ibus_helper()).map(|status| IbusStatus::parse(&status)),
    )
}

/// Adds ZhuyinType to the input methods of the framework this session runs, once each, with the package's helpers.
/// Runs as the signed-in user, off the UI thread; keeps every existing entry.  A marker in the personal data folder
/// then says so: someone who later removes ZhuyinType from the list keeps it removed.  At sign-in the framework may
/// still be starting: it is waited for, at most `limit`.
pub fn register(limit: Duration) {
    let start = Instant::now();
    let (mut fcitx, mut ibus) = frameworks();
    while !fcitx.as_ref().is_some_and(|fcitx| fcitx.running)
        && !ibus.as_ref().is_some_and(|ibus| ibus.running)
        && start.elapsed() < limit
    {
        std::thread::sleep(Duration::from_millis(500));
        (fcitx, ibus) = frameworks();
    }
    if uses_ibus(fcitx.as_ref(), ibus.as_ref()) {
        let there = ibus.is_some_and(|ibus| ibus.in_sources && ibus.engine_loaded == Some(true));
        add_once("ibus-added", there, ibus_helper());
    } else if let Some(fcitx) = fcitx.filter(|fcitx| fcitx.installed) {
        add_once("fcitx5-added", fcitx.in_profile, fcitx_helper());
    }
}

fn add_once(marker: &str, there: bool, helper: Option<PathBuf>) {
    let marker = zt_core::paths::data_dir().map(|dir| dir.join(marker));
    if marker.as_ref().is_some_and(|marker| marker.exists()) {
        return;
    }
    let Some(helper) = helper else { return };
    let added = there
        || match Command::new(&helper).arg("enable").status() {
            Ok(code) if code.success() => {
                log::info!("added ZhuyinType with {}", helper.display());
                true
            }
            Ok(code) => {
                log::warn!("{} enable: {code}", helper.display());
                false
            }
            Err(error) => {
                log::warn!("{}: {error}", helper.display());
                false
            }
        };
    if let (true, Some(marker)) = (added, marker) {
        if let Some(dir) = marker.parent() {
            let _ = std::fs::create_dir_all(dir);
        }
        if let Err(error) = std::fs::write(&marker, b"") {
            log::warn!("{}: {error}", marker.display());
        }
    }
}

/// The active X11 window is full screen.  In a Wayland session no client may know; the desktop itself holds
/// notifications back there (GNOME and KDE do over a full-screen window).
pub fn full_screen() -> bool {
    use x11rb::connection::Connection as _;
    use x11rb::protocol::xproto::{AtomEnum, ConnectionExt as _};

    fn active_window_is_full_screen() -> Option<bool> {
        let (connection, screen) = x11rb::connect(None).ok()?;
        let root = connection.setup().roots.get(screen)?.root;
        let atom = |name: &[u8]| Some(connection.intern_atom(false, name).ok()?.reply().ok()?.atom);
        let (active, state, full) =
            (atom(b"_NET_ACTIVE_WINDOW")?, atom(b"_NET_WM_STATE")?, atom(b"_NET_WM_STATE_FULLSCREEN")?);
        let window = connection.get_property(false, root, active, AtomEnum::WINDOW, 0, 1).ok()?.reply().ok()?;
        let window = window.value32()?.next()?;
        let states = connection.get_property(false, window, state, AtomEnum::ATOM, 0, 32).ok()?.reply().ok()?;
        Some(states.value32()?.any(|state| state == full))
    }
    active_window_is_full_screen().unwrap_or(false)
}

/// What the notice says.
#[derive(Clone, Debug, PartialEq, Eq)]
enum Framework {
    /// Not known yet, or a framework carries the typing: no notice.
    Fine,
    /// IBus runs, without ZhuyinType.
    NotInIbus,
    /// Neither Fcitx 5 nor IBus runs in this session.
    NotRunning,
    /// Fcitx 5 becomes the framework at the next sign-in.
    NextLogin,
    /// `fcitx5-setup framework` could not do it; its reason.
    Failed(String),
}

struct FrameworkNotice {
    state: Framework,
    switching: bool,
}

impl Global for FrameworkNotice {}

/// The notice for what the helpers said.
fn judge(fcitx: Option<&FcitxStatus>, ibus: Option<&IbusStatus>) -> Framework {
    if let Some(ibus) = ibus.filter(|ibus| uses_ibus(fcitx, Some(ibus))) {
        let works = ibus.in_sources && ibus.engine_loaded != Some(false);
        return if works { Framework::Fine } else { Framework::NotInIbus };
    }
    match fcitx {
        Some(fcitx) if fcitx.installed && !fcitx.running => {
            if fcitx.framework == "fcitx5-next-login" {
                Framework::NextLogin
            } else {
                Framework::NotRunning
            }
        }
        _ => Framework::Fine,
    }
}

/// Asks the helpers once, off the UI thread (the settings window, when it opens).
pub fn check(cx: &mut App) {
    if cx.has_global::<FrameworkNotice>() {
        return;
    }
    cx.set_global(FrameworkNotice { state: Framework::Fine, switching: false });
    let task = cx.background_executor().spawn(async move { frameworks() });
    cx.spawn(async move |cx| {
        let (fcitx, ibus) = task.await;
        cx.update(|cx| {
            cx.global_mut::<FrameworkNotice>().state = judge(fcitx.as_ref(), ibus.as_ref());
            cx.refresh_windows();
        });
    })
    .detach();
}

/// 加入 IBus: `ibus-setup enable`, at once.  改用 Fcitx 5: `fcitx5-setup framework` (im-config or imsettings),
/// effective at the next sign-in.
fn switch(cx: &mut App) {
    let ibus = cx.global::<FrameworkNotice>().state == Framework::NotInIbus;
    let Some(helper) = (if ibus { ibus_helper() } else { fcitx_helper() }) else { return };
    let command = if ibus { "enable" } else { "framework" };
    cx.global_mut::<FrameworkNotice>().switching = true;
    cx.refresh_windows();
    let task = cx.background_executor().spawn(async move { Command::new(helper).arg(command).output() });
    cx.spawn(async move |cx| {
        let result = task.await;
        cx.update(|cx| {
            let notice = cx.global_mut::<FrameworkNotice>();
            notice.switching = false;
            notice.state = match result {
                Ok(output) if output.status.success() && ibus => Framework::Fine,
                Ok(output) if output.status.success() => Framework::NextLogin,
                Ok(output) => {
                    let reason = String::from_utf8_lossy(&output.stderr);
                    let reason = reason
                        .trim()
                        .trim_start_matches("fcitx5-setup：")
                        .trim_start_matches("ibus-setup：")
                        .to_owned();
                    Framework::Failed(if reason.is_empty() { output.status.to_string() } else { reason })
                }
                Err(error) => Framework::Failed(error.to_string()),
            };
            cx.refresh_windows();
        });
    })
    .detach();
}

/// The notice above the settings page, when typing does not reach ZhuyinType.
pub fn notice(cx: &App) -> Option<AnyElement> {
    let notice = cx.try_global::<FrameworkNotice>()?;
    let (message, button) = match &notice.state {
        Framework::Fine => return None,
        Framework::NotInIbus => ("輸入法清單中還沒有 ZhuyinType。加入後，原有的輸入法都保留。".to_owned(), true),
        Framework::NotRunning => {
            ("輸入法框架沒有在執行，打字時不會用到 ZhuyinType。改用 Fcitx 5 後，登出再登入一次即可。".to_owned(), true)
        }
        Framework::NextLogin => {
            ("輸入法框架已設為 Fcitx 5，登出再登入一次後就能用 ZhuyinType 打字。".to_owned(), false)
        }
        Framework::Failed(reason) => {
            (format!("無法自動設定輸入法：{reason}。也可以在系統的輸入法清單中自行加入 ZhuyinType。"), false)
        }
    };
    let p = theme::palette(cx);
    let switching = notice.switching;
    let ibus = notice.state == Framework::NotInIbus;
    Some(
        h().mb(space::S20)
            .px(sz::ROW_PADDING_X)
            .py(space::S8)
            .gap(space::S12)
            .items_center()
            .rounded(sz::R_SM)
            .border_1()
            .border_color(p.accent)
            .child(
                div()
                    .flex_1()
                    .min_w_0()
                    .text_size(text::SUBTITLE)
                    .text_color(p.text)
                    .child(SharedString::from(message)),
            )
            .when(button, |this| {
                this.child(push_button(
                    "fcitx-framework",
                    match (switching, ibus) {
                        (true, _) => "設定中…",
                        (false, true) => "加入 IBus",
                        (false, false) => "改用 Fcitx 5",
                    },
                    ButtonKind::Default,
                    !switching,
                    |_, _, cx| switch(cx),
                    cx,
                ))
            })
            .into_any_element(),
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_notice_follows_the_helpers_status() {
        let fcitx = |running: &str, framework: &str| {
            FcitxStatus::parse(&format!(
                "fcitx5=installed\nrunning={running}\naddon=unknown\nprofile=absent\nframework={framework}\n"
            ))
        };
        let status = |running: &str, framework: &str| judge(Some(&fcitx(running, framework)), None);
        assert_eq!(status("yes", "unknown"), Framework::Fine, "Fcitx runs (KDE sets no variables)");
        assert_eq!(status("no", "other"), Framework::NotRunning);
        let ibus = |engine: &str, sources: &str| {
            IbusStatus::parse(&format!("ibus=installed\nrunning=yes\nengine={engine}\nsources={sources}\n"))
        };
        for stopped in [Some(fcitx("no", "other")), Some(FcitxStatus::parse("fcitx5=missing\n")), None] {
            assert_eq!(judge(stopped.as_ref(), Some(&ibus("loaded", "added"))), Framework::Fine);
            assert_eq!(judge(stopped.as_ref(), Some(&ibus("loaded", "absent"))), Framework::NotInIbus);
            assert_eq!(judge(stopped.as_ref(), Some(&ibus("not-loaded", "added"))), Framework::NotInIbus);
        }
        assert_eq!(judge(Some(&fcitx("yes", "fcitx5")), Some(&ibus("loaded", "absent"))), Framework::Fine);
        assert_eq!(status("no", "unknown"), Framework::NotRunning);
        assert_eq!(status("no", "fcitx5-next-login"), Framework::NextLogin);
        assert_eq!(judge(Some(&FcitxStatus::parse("fcitx5=missing\nrunning=no\n")), None), Framework::Fine);
        assert_eq!(judge(None, None), Framework::Fine);
    }
}
