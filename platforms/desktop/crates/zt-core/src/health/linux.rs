//! Linux: typing reaches ZhuyinType through the session's input method framework, Fcitx 5 or IBus (GNOME's): it must
//! run, have ZhuyinType in its list and have loaded its addon or engine.  The facts come from the package's helpers
//! (`fcitx5-setup status` and `ibus-setup status`, packaging/linux) and the session's environment (`probe_linux`).

use super::{Check, Fix, Status};

/// The GNOME Shell extension that shows Fcitx's candidate list at the caret on Wayland.
pub const KIMPANEL_EXTENSION: &str = "kimpanel@kde.org";
const KIMPANEL_PAGE: &str = "https://extensions.gnome.org/extension/261/kimpanel/";

/// What `fcitx5-setup status` printed.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct FcitxStatus {
    pub installed: bool,
    pub running: bool,
    /// The addon is loaded (None: not known, Fcitx 5 is not running).
    pub addon_loaded: Option<bool>,
    /// ZhuyinType is in the user's Fcitx 5 profile.
    pub in_profile: bool,
    /// `fcitx5`, `fcitx5-next-login`, `other` or `unknown`.
    pub framework: String,
}

impl FcitxStatus {
    /// Reads the helper's `key=value` lines.
    #[must_use]
    pub fn parse(status: &str) -> Self {
        let value = |key: &str| {
            status.lines().find_map(|line| line.strip_prefix(key)?.strip_prefix('=')).unwrap_or_default().trim()
        };
        Self {
            installed: value("fcitx5") == "installed",
            running: value("running") == "yes",
            addon_loaded: match value("addon") {
                "loaded" => Some(true),
                "not-loaded" => Some(false),
                _ => None,
            },
            in_profile: value("profile") == "added",
            framework: value("framework").to_owned(),
        }
    }
}

/// What `ibus-setup status` printed.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct IbusStatus {
    pub installed: bool,
    pub running: bool,
    /// The running IBus knows the engine (None: not known, IBus is not running).
    pub engine_loaded: Option<bool>,
    /// ZhuyinType is in the user's input sources.
    pub in_sources: bool,
}

impl IbusStatus {
    /// Reads the helper's `key=value` lines.
    #[must_use]
    pub fn parse(status: &str) -> Self {
        let is = |line: &str| status.lines().any(|found| found.trim() == line);
        Self {
            installed: is("ibus=installed"),
            running: is("running=yes"),
            engine_loaded: match (is("engine=loaded"), is("engine=not-loaded")) {
                (true, _) => Some(true),
                (_, true) => Some(false),
                _ => None,
            },
            in_sources: is("sources=added"),
        }
    }
}

/// Which framework carries this session's typing: Fcitx 5 when it runs, else a running IBus.
#[must_use]
pub fn uses_ibus(fcitx: Option<&FcitxStatus>, ibus: Option<&IbusStatus>) -> bool {
    ibus.is_some_and(|ibus| ibus.running)
        && !fcitx.is_some_and(|fcitx| fcitx.running || fcitx.framework.starts_with("fcitx5"))
}

/// What `probe_linux` read.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct LinuxFacts {
    /// The helper's answer (None: the helper is not installed, as in a development build).
    pub fcitx: Option<FcitxStatus>,
    /// `ibus-setup`'s answer (None: the helper is not installed).
    pub ibus: Option<IbusStatus>,
    /// `GTK_IM_MODULE`, `QT_IM_MODULE` and `XMODIFIERS` that name another framework (`GTK_IM_MODULE=ibus`).
    pub other_modules: Vec<String>,
    /// `XDG_SESSION_TYPE` is `wayland`.
    pub wayland: bool,
    /// `XDG_CURRENT_DESKTOP` contains GNOME.
    pub gnome: bool,
    /// The Kimpanel extension is enabled (GNOME on Wayland only; None: not asked).
    pub kimpanel: Option<bool>,
    /// `fcitx5 --version` (「fcitx5 5.1.7」).
    pub fcitx_version: Option<String>,
    /// This user's Fcitx 5 profile (`~/.config/fcitx5/profile`), when it could be read.
    pub profile: Option<FcitxProfile>,
    /// Every input method variable of the session, set or not (`GTK_IM_MODULE`, `QT_IM_MODULE`, …).
    pub im_variables: Vec<(String, Option<String>)>,
    /// `XDG_SESSION_TYPE` (`wayland`, `x11`).
    pub session_type: String,
    /// `WAYLAND_DISPLAY` and `DISPLAY` are set.
    pub wayland_display: bool,
    pub x_display: bool,
}

/// The variables that pick an input method framework.
pub const IM_VARIABLES: [&str; 6] =
    ["GTK_IM_MODULE", "QT_IM_MODULE", "XMODIFIERS", "SDL_IM_MODULE", "GLFW_IM_MODULE", "INPUT_METHOD"];

/// The input methods of the user's Fcitx 5 profile, in order, every group's (the groups' own names are left out:
/// the user names them).
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct FcitxProfile {
    /// `keyboard-us`, `zhuyintype`, …
    pub methods: Vec<String>,
    /// Each group's `DefaultIM` and `Default Layout`.
    pub default_methods: Vec<String>,
    pub layouts: Vec<String>,
}

impl FcitxProfile {
    /// Reads the profile's INI text.
    #[must_use]
    pub fn parse(text: &str) -> Self {
        let mut profile = Self::default();
        let mut section = "";
        for line in text.lines().map(str::trim) {
            if let Some(name) = line.strip_prefix('[').and_then(|line| line.strip_suffix(']')) {
                section = name;
                continue;
            }
            let Some((key, value)) = line.split_once('=') else { continue };
            let (key, value) = (key.trim(), value.trim().to_owned());
            if value.is_empty() {
                continue;
            }
            let item = section.starts_with("Groups/") && section.contains("/Items/");
            let group = section.starts_with("Groups/") && !item;
            match key {
                "Name" if item => profile.methods.push(value),
                "DefaultIM" if group => profile.default_methods.push(value),
                "Default Layout" if group => profile.layouts.push(value),
                _ => {}
            }
        }
        profile
    }
}

/// The report's 輸入法 lines.
#[must_use]
pub fn input_lines(facts: &LinuxFacts) -> Vec<(String, String)> {
    let mut lines = Vec::new();
    let flag = |value: bool| super::yes_no(value).to_owned();
    match &facts.fcitx {
        None => lines.push(("Fcitx 5".to_owned(), "無法檢查（找不到 fcitx5-setup）".to_owned())),
        Some(fcitx) => {
            lines.push(("Fcitx 5 已安裝".to_owned(), flag(fcitx.installed)));
            lines.push(("Fcitx 5 執行中".to_owned(), flag(fcitx.running)));
            lines.push((
                "輸入法框架".to_owned(),
                if fcitx.framework.is_empty() { "不明".to_owned() } else { fcitx.framework.clone() },
            ));
            lines.push(("Fcitx 5 已載入 ZhuyinType".to_owned(), super::details::flag(fcitx.addon_loaded)));
        }
    }
    if let Some(ibus) = &facts.ibus {
        lines.push(("IBus 已安裝".to_owned(), flag(ibus.installed)));
        lines.push(("IBus 執行中".to_owned(), flag(ibus.running)));
        lines.push(("IBus 已載入 ZhuyinType".to_owned(), super::details::flag(ibus.engine_loaded)));
        lines.push(("在 IBus 的輸入法清單中".to_owned(), flag(ibus.in_sources)));
    }
    lines.push(("Fcitx 5 版本".to_owned(), facts.fcitx_version.clone().unwrap_or_else(|| "不明".to_owned())));
    if let Some(profile) = &facts.profile {
        let list = |items: &[String]| if items.is_empty() { "沒有".to_owned() } else { items.join("、") };
        lines.push(("Fcitx 5 的輸入法".to_owned(), list(&profile.methods)));
        lines.push(("預設的輸入法".to_owned(), list(&profile.default_methods)));
        lines.push(("鍵盤配置".to_owned(), list(&profile.layouts)));
    } else {
        lines.push(("Fcitx 5 的輸入法".to_owned(), "無法讀取設定檔".to_owned()));
    }
    for (name, value) in &facts.im_variables {
        lines.push((name.clone(), value.clone().unwrap_or_else(|| "未設定".to_owned())));
    }
    lines.push((
        "工作階段".to_owned(),
        if facts.session_type.is_empty() { "不明".to_owned() } else { facts.session_type.clone() },
    ));
    lines.push(("WAYLAND_DISPLAY".to_owned(), if facts.wayland_display { "已設定" } else { "未設定" }.to_owned()));
    lines.push(("DISPLAY".to_owned(), if facts.x_display { "已設定" } else { "未設定" }.to_owned()));
    if let Some(kimpanel) = facts.kimpanel {
        lines.push(("Kimpanel 擴充功能".to_owned(), super::on_off(kimpanel).to_owned()));
    }
    lines
}

/// The checks, in the order the page lists them.
#[must_use]
pub fn checks(facts: &LinuxFacts) -> Vec<Check> {
    if let Some(ibus) = facts.ibus.as_ref().filter(|ibus| uses_ibus(facts.fcitx.as_ref(), Some(ibus))) {
        let mut checks = ibus_checks(ibus);
        checks.extend(wayland(&LinuxFacts { kimpanel: None, ..facts.clone() }));
        return checks;
    }
    let Some(fcitx) = &facts.fcitx else {
        return vec![Check::new(
            "fcitx",
            Status::Info,
            "無法檢查 Fcitx 5",
            "找不到套件附的 fcitx5-setup；這份 ZhuyinType 可能不是由套件安裝的。",
        )];
    };
    if !fcitx.installed {
        return vec![Check::new(
            "fcitx",
            Status::Error,
            "沒有執行中的輸入法框架",
            "ZhuyinType 透過 Fcitx 5 或 IBus 接收按鍵，兩個都沒有在執行。請以套件管理員安裝 fcitx5，再登出、登入一次。",
        )];
    }
    let version = facts.fcitx_version.clone().unwrap_or_else(|| "不明".to_owned());
    let framework = framework(fcitx)
        .with_detail("執行中", super::yes_no(fcitx.running))
        .with_detail("輸入法框架", if fcitx.framework.is_empty() { "不明" } else { fcitx.framework.as_str() })
        .with_detail("版本", version);
    let methods = facts.profile.as_ref().map_or_else(
        || "無法讀取設定檔".to_owned(),
        |profile| if profile.methods.is_empty() { "沒有".to_owned() } else { profile.methods.join("、") },
    );
    let profile = profile(fcitx)
        .with_detail("在清單中", super::yes_no(fcitx.in_profile))
        .with_detail("Fcitx 5 的輸入法", methods);
    let mut checks = vec![framework];
    checks.extend(modules(facts, fcitx));
    checks.push(profile);
    checks.extend(addon(fcitx).map(|check| check.with_detail("已載入", super::details::flag(fcitx.addon_loaded))));
    checks.extend(wayland(facts));
    checks
}

/// IBus carries the typing (GNOME).
fn ibus_checks(ibus: &IbusStatus) -> Vec<Check> {
    let sources = if ibus.in_sources {
        Check::ok("ibus-list", "已加入 IBus 的輸入法", "用系統的切換鍵（GNOME 是 Super＋空白鍵）切換到 ZhuyinType。")
    } else {
        Check::new(
            "ibus-list",
            Status::Error,
            "沒有加入 IBus 的輸入法",
            "輸入法清單中沒有 ZhuyinType。加入後就能切換到它，原有的輸入法都保留。",
        )
        .with_fix(Fix::AddToIbus)
    };
    let mut checks = vec![
        Check::ok("ibus", "IBus 正在執行", "這個工作階段的輸入法框架是 IBus。")
            .with_detail("執行中", super::yes_no(ibus.running)),
        sources.with_detail("在清單中", super::yes_no(ibus.in_sources)),
    ];
    if let Some(loaded) = ibus.engine_loaded {
        let check = if loaded {
            Check::ok("ibus-engine", "IBus 已載入 ZhuyinType", "按鍵會送到 ZhuyinType 的輸入法服務。")
        } else {
            Check::new(
                "ibus-engine",
                Status::Error,
                "IBus 沒有載入 ZhuyinType",
                "IBus 可能在安裝 ZhuyinType 之前就已啟動。重新載入後即可使用；仍然不行時請登出再登入一次。",
            )
            .with_fix(Fix::AddToIbus)
        };
        checks.push(check.with_detail("已載入", super::yes_no(loaded)));
    }
    checks
}

fn framework(fcitx: &FcitxStatus) -> Check {
    if fcitx.running {
        return Check::ok("fcitx", "Fcitx 5 正在執行", "這個工作階段的輸入法框架是 Fcitx 5。");
    }
    if fcitx.framework == "fcitx5-next-login" {
        return Check::new(
            "fcitx",
            Status::Warning,
            "Fcitx 5 下次登入後啟用",
            "輸入法框架已設為 Fcitx 5，登出再登入一次後就能用 ZhuyinType 打字。",
        );
    }
    Check::new(
        "fcitx",
        Status::Error,
        "Fcitx 5 沒有在執行",
        "打字時不會用到 ZhuyinType。把輸入法框架設為 Fcitx 5 後，登出再登入一次即可。",
    )
    .with_fix(Fix::UseFcitx)
}

/// Programs told to use another framework do not reach Fcitx 5.
fn modules(facts: &LinuxFacts, fcitx: &FcitxStatus) -> Option<Check> {
    if facts.other_modules.is_empty() || !fcitx.running {
        return None;
    }
    Some(
        Check::new(
            "modules",
            Status::Warning,
            "有些程式會用其他輸入法框架",
            format!(
                "環境變數 {} 指向其他輸入法框架，這些程式中無法使用 ZhuyinType。改用 Fcitx 5 後，登出再登入一次即可。",
                facts.other_modules.join("、")
            ),
        )
        .with_fix(Fix::UseFcitx)
        .with_detail("環境變數", facts.other_modules.join("、")),
    )
}

fn profile(fcitx: &FcitxStatus) -> Check {
    if fcitx.in_profile {
        Check::ok(
            "fcitx-list",
            "已加入 Fcitx 5 的輸入法",
            "按 Ctrl＋空白鍵（或 Fcitx 5 設定的切換鍵）切換到 ZhuyinType。",
        )
    } else {
        Check::new(
            "fcitx-list",
            Status::Error,
            "沒有加入 Fcitx 5 的輸入法",
            "Fcitx 5 的輸入法清單中沒有 ZhuyinType。加入後就能切換到它，原有的輸入法都保留。",
        )
        .with_fix(Fix::AddToFcitx)
    }
}

fn addon(fcitx: &FcitxStatus) -> Option<Check> {
    match fcitx.addon_loaded? {
        true => Some(Check::ok("addon", "Fcitx 5 已載入 ZhuyinType", "按鍵會送到 ZhuyinType 的輸入法服務。")),
        false => Some(
            Check::new(
                "addon",
                Status::Error,
                "Fcitx 5 沒有載入 ZhuyinType",
                "Fcitx 5 可能在安裝 ZhuyinType 之前就已啟動。重新載入後即可使用；仍然不行時請重新安裝套件。",
            )
            .with_fix(Fix::AddToFcitx),
        ),
    }
}

/// Wayland notes: where the candidate list appears, and the programs that need a flag.
fn wayland(facts: &LinuxFacts) -> Vec<Check> {
    if !facts.wayland {
        return Vec::new();
    }
    let mut checks = Vec::new();
    if facts.gnome && facts.kimpanel == Some(false) {
        checks.push(
            Check::new(
                "kimpanel",
                Status::Info,
                "候選字清單可能不在游標旁",
                "GNOME 的 Wayland 工作階段需要「Input Method Panel」（Kimpanel）擴充功能，才會把候選字清單畫在游標旁。",
            )
            .with_fix(Fix::Open { label: "開啟擴充功能頁面", url: KIMPANEL_PAGE.to_owned() }),
        );
    }
    checks.push(Check::new(
        "wayland-apps",
        Status::Info,
        "Wayland 上的 Chrome 與 Electron App",
        "以 Wayland 執行時，這些程式要加上 --enable-wayland-ime 參數才會使用輸入法。",
    ));
    checks
}

#[cfg(test)]
mod tests {
    use super::*;

    fn status(running: &str, addon: &str, profile: &str, framework: &str) -> FcitxStatus {
        FcitxStatus::parse(&format!(
            "fcitx5=installed\nrunning={running}\naddon={addon}\nprofile={profile}\nframework={framework}\n"
        ))
    }

    fn fine() -> LinuxFacts {
        LinuxFacts {
            fcitx: Some(status("yes", "loaded", "added", "fcitx5")),
            other_modules: Vec::new(),
            wayland: false,
            gnome: false,
            kimpanel: None,
            ..LinuxFacts::default()
        }
    }

    #[test]
    fn ibus_carries_the_typing_unless_fcitx_does() {
        let ibus = |engine: &str, sources: &str| {
            IbusStatus::parse(&format!("ibus=installed\nrunning=yes\nengine={engine}\nsources={sources}\n"))
        };
        let facts =
            |fcitx: FcitxStatus, ibus: IbusStatus| LinuxFacts { fcitx: Some(fcitx), ibus: Some(ibus), ..fine() };
        let stopped = || status("no", "unknown", "absent", "other");
        let working = checks(&facts(stopped(), ibus("loaded", "added")));
        assert_eq!(super::super::problems(&working), 0, "{working:#?}");
        assert_eq!(working.iter().map(|check| check.id).collect::<Vec<_>>(), ["ibus", "ibus-list", "ibus-engine"]);
        let absent = checks(&facts(FcitxStatus::parse("fcitx5=missing\n"), ibus("not-loaded", "absent")));
        assert_eq!(find(&absent, "ibus-list").unwrap().fix, Some(Fix::AddToIbus));
        assert_eq!(find(&absent, "ibus-engine").unwrap().status, Status::Error);
        // Both run, or Fcitx 5 is chosen for the next sign-in: Fcitx 5 it is.
        for fcitx in [status("yes", "loaded", "added", "fcitx5"), status("no", "unknown", "added", "fcitx5-next-login")]
        {
            assert!(find(&checks(&facts(fcitx, ibus("loaded", "added"))), "fcitx").is_some());
        }
        assert!(find(&checks(&facts(stopped(), IbusStatus::default())), "fcitx").is_some());
    }

    fn find<'a>(checks: &'a [Check], id: &str) -> Option<&'a Check> {
        checks.iter().find(|check| check.id == id)
    }

    #[test]
    fn the_helpers_status_is_read() {
        let parsed = status("yes", "not-loaded", "absent", "other");
        assert!(parsed.installed && parsed.running && !parsed.in_profile);
        assert_eq!((parsed.addon_loaded, parsed.framework.as_str()), (Some(false), "other"));
        assert_eq!(FcitxStatus::parse(""), FcitxStatus::default());
        assert!(!FcitxStatus::parse("fcitx5=missing\n").installed);
    }

    #[test]
    fn a_working_setup_has_no_problems() {
        let checks = checks(&fine());
        assert_eq!(super::super::problems(&checks), 0, "{checks:#?}");
        let ids: Vec<_> = checks.iter().map(|check| check.id).collect();
        assert_eq!(ids, ["fcitx", "fcitx-list", "addon"]);
    }

    #[test]
    fn ibus_offers_to_switch_to_fcitx() {
        let facts = LinuxFacts {
            fcitx: Some(status("no", "unknown", "added", "other")),
            other_modules: vec!["GTK_IM_MODULE=ibus".into()],
            ..fine()
        };
        let checks = checks(&facts);
        let check = find(&checks, "fcitx").unwrap();
        assert_eq!((check.status, check.fix.clone()), (Status::Error, Some(Fix::UseFcitx)));
        assert!(find(&checks, "modules").is_none(), "one fix for one cause");
        assert!(find(&checks, "addon").is_none(), "not known while Fcitx is not running");
        let next =
            super::checks(&LinuxFacts { fcitx: Some(status("no", "unknown", "added", "fcitx5-next-login")), ..fine() });
        assert_eq!(find(&next, "fcitx").unwrap().status, Status::Warning);
    }

    #[test]
    fn other_modules_while_fcitx_runs() {
        let checks = checks(&LinuxFacts { other_modules: vec!["QT_IM_MODULE=ibus".into()], ..fine() });
        let check = find(&checks, "modules").unwrap();
        assert!(check.detail.contains("QT_IM_MODULE=ibus"));
        assert_eq!(check.fix, Some(Fix::UseFcitx));
    }

    #[test]
    fn missing_from_the_list_or_not_loaded_offers_to_add_it() {
        let absent = checks(&LinuxFacts { fcitx: Some(status("yes", "loaded", "absent", "fcitx5")), ..fine() });
        assert_eq!(find(&absent, "fcitx-list").unwrap().fix, Some(Fix::AddToFcitx));
        let unloaded = checks(&LinuxFacts { fcitx: Some(status("yes", "not-loaded", "added", "fcitx5")), ..fine() });
        assert_eq!(find(&unloaded, "addon").unwrap().status, Status::Error);
    }

    #[test]
    fn no_fcitx_or_no_helper() {
        let missing = checks(&LinuxFacts { fcitx: Some(FcitxStatus::parse("fcitx5=missing\n")), ..fine() });
        assert_eq!((missing.len(), missing[0].status), (1, Status::Error));
        let unknown = checks(&LinuxFacts { fcitx: None, ..fine() });
        assert_eq!((unknown.len(), unknown[0].status), (1, Status::Info));
    }

    #[test]
    fn the_profile_lists_methods_without_group_names() {
        let profile = FcitxProfile::parse(
            "[Groups/0]\nName=我的群組\nDefault Layout=us\nDefaultIM=zhuyintype\n\n[Groups/0/Items/0]\nName=keyboard-us\nLayout=\n\n\
             [Groups/0/Items/1]\nName=zhuyintype\nLayout=\n\n[GroupOrder]\n0=我的群組\n",
        );
        assert_eq!(profile.methods, ["keyboard-us", "zhuyintype"]);
        assert_eq!(
            (profile.default_methods.as_slice(), profile.layouts.as_slice()),
            (&["zhuyintype".to_owned()][..], &["us".to_owned()][..])
        );
        let facts = LinuxFacts {
            profile: Some(profile),
            fcitx_version: Some("fcitx5 5.1.7".into()),
            im_variables: vec![("GTK_IM_MODULE".into(), Some("fcitx".into())), ("SDL_IM_MODULE".into(), None)],
            session_type: "wayland".into(),
            wayland_display: true,
            ..fine()
        };
        let lines = input_lines(&facts);
        let text = format!("{lines:?}");
        assert!(!text.contains("我的群組"), "{text}");
        assert!(lines.contains(&("Fcitx 5 的輸入法".to_owned(), "keyboard-us、zhuyintype".to_owned())));
        assert!(lines.contains(&("SDL_IM_MODULE".to_owned(), "未設定".to_owned())));
        let checks = checks(&facts);
        assert!(find(&checks, "fcitx").unwrap().details.contains(&("版本".to_owned(), "fcitx5 5.1.7".to_owned())));
    }

    #[test]
    fn wayland_notes() {
        let gnome = checks(&LinuxFacts { wayland: true, gnome: true, kimpanel: Some(false), ..fine() });
        assert_eq!(find(&gnome, "kimpanel").unwrap().status, Status::Info);
        assert!(find(&gnome, "wayland-apps").is_some());
        assert_eq!(super::super::problems(&gnome), 0, "notes, not problems");
        let with_extension = checks(&LinuxFacts { wayland: true, gnome: true, kimpanel: Some(true), ..fine() });
        assert!(find(&with_extension, "kimpanel").is_none());
    }
}
