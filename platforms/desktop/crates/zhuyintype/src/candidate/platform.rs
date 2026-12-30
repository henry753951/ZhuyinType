//! What GPUI does not offer for the floating windows: moving a window that exists, hiding it without closing it,
//! letting clicks through its shadow, and keeping it from ever taking focus.
//!
//! - X11: GPUI's `WindowKind::PopUp` is an override-redirect window (the window manager never focuses, decorates or
//!   places it), typed `_NET_WM_WINDOW_TYPE_NOTIFICATION`.  GPUI only resizes windows, so this module moves, maps and
//!   unmaps it with its own x11rb connection on the window's XID (from `raw-window-handle`); GPUI hears the
//!   ConfigureNotify, MapNotify and UnmapNotify like any other and keeps its bounds and visibility in step.  The input
//!   shape is cut to the surface, so the transparent margin around it (the shadow) never catches a click.
//! - Windows: GPUI gives PopUp `WS_EX_TOOLWINDOW | WS_EX_TOPMOST` but answers `WM_MOUSEACTIVATE` with `MA_ACTIVATE`,
//!   so a click would activate it.  `platform/windows.rs` adds `WS_EX_NOACTIVATE`, answers `MA_NOACTIVATE`, moves
//!   with `SetWindowPos(SWP_NOACTIVATE)`, hides and shows with `SW_HIDE`/`SW_SHOWNOACTIVATE`, and makes the shadow
//!   (or the whole badge) transparent to clicks.
//! - Wayland: a client cannot place its own windows; these return false and the popup reopens its window (the
//!   compositor places it).  Fcitx5 draws its own candidate window there when ours cannot follow the caret.

use gpui_kit::Window;

/// A window rectangle in device pixels.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct DeviceRect {
    pub x: i32,
    pub y: i32,
    pub width: u32,
    pub height: u32,
}

#[cfg(target_os = "linux")]
mod x11 {
    use std::cell::OnceCell;

    use raw_window_handle::{HasWindowHandle, RawWindowHandle};
    use x11rb::connection::Connection as _;
    use x11rb::protocol::randr::ConnectionExt as _;
    use x11rb::protocol::shape::{ConnectionExt as _, SK, SO};
    use x11rb::protocol::xproto::{ClipOrdering, ConfigureWindowAux, ConnectionExt as _, Rectangle, StackMode};
    use x11rb::rust_connection::RustConnection;

    use super::DeviceRect;

    thread_local! {
        static CONNECTION: OnceCell<Option<(RustConnection, usize)>> = const { OnceCell::new() };
    }

    fn with<R>(f: impl FnOnce(&RustConnection, usize) -> Option<R>) -> Option<R> {
        CONNECTION.with(|cell| {
            let connection = cell.get_or_init(|| {
                x11rb::connect(None).map_err(|error| log::debug!("no X11 connection for the popups: {error}")).ok()
            });
            connection.as_ref().and_then(|(connection, screen)| f(connection, *screen))
        })
    }

    /// The window's XID, when GPUI runs on X11.
    pub fn xid(window: &gpui_kit::Window) -> Option<u32> {
        match HasWindowHandle::window_handle(window).ok()?.as_raw() {
            RawWindowHandle::Xcb(handle) => Some(handle.window.get()),
            RawWindowHandle::Xlib(handle) => u32::try_from(handle.window).ok(),
            _ => None,
        }
    }

    pub fn place(xid: u32, rect: DeviceRect) -> bool {
        with(|connection, _| {
            let aux = ConfigureWindowAux::new()
                .x(rect.x)
                .y(rect.y)
                .width(rect.width.max(1))
                .height(rect.height.max(1))
                .stack_mode(StackMode::ABOVE);
            connection.configure_window(xid, &aux).ok()?;
            connection.flush().ok()
        })
        .is_some()
    }

    pub fn set_mapped(xid: u32, mapped: bool) -> bool {
        with(|connection, _| {
            if mapped {
                connection.map_window(xid).ok()?;
                connection.configure_window(xid, &ConfigureWindowAux::new().stack_mode(StackMode::ABOVE)).ok()?;
            } else {
                connection.unmap_window(xid).ok()?;
            }
            connection.flush().ok()
        })
        .is_some()
    }

    pub fn set_input_region(xid: u32, region: Option<DeviceRect>) -> bool {
        with(|connection, _| {
            let rectangles: Vec<Rectangle> = region
                .map(|r| Rectangle {
                    x: r.x as i16,
                    y: r.y as i16,
                    width: r.width.min(u16::MAX as u32) as u16,
                    height: r.height.min(u16::MAX as u32) as u16,
                })
                .into_iter()
                .collect();
            connection.shape_rectangles(SO::SET, SK::INPUT, ClipOrdering::UNSORTED, xid, 0, 0, &rectangles).ok()?;
            connection.flush().ok()
        })
        .is_some()
    }

    /// The monitors, in device pixels.  RandR's list as the server knows it (`GetMonitors`): unlike
    /// `GetScreenResources` it never probes the hardware, which stops the whole desktop for ~50 ms on some drivers.
    pub fn monitors() -> Vec<DeviceRect> {
        with(|connection, screen| {
            let root = connection.setup().roots.get(screen)?.root;
            let monitors = connection.randr_get_monitors(root, true).ok()?.reply().ok()?.monitors;
            Some(
                monitors
                    .iter()
                    .map(|m| DeviceRect {
                        x: m.x.into(),
                        y: m.y.into(),
                        width: m.width.into(),
                        height: m.height.into(),
                    })
                    .collect(),
            )
        })
        .unwrap_or_default()
    }

    /// A compositing manager runs (transparent windows show what is behind them; without one they show black).
    pub fn compositing() -> bool {
        with(|connection, screen| {
            let name = format!("_NET_WM_CM_S{screen}");
            let atom = connection.intern_atom(false, name.as_bytes()).ok()?.reply().ok()?.atom;
            Some(connection.get_selection_owner(atom).ok()?.reply().ok()?.owner != 0)
        })
        .unwrap_or(false)
    }
}

/// The window is an X11 one: carets from Fcitx are then in its device pixels (`popup::in_logical_pixels`).
pub fn x11_pixels(window: &Window) -> bool {
    #[cfg(target_os = "linux")]
    {
        x11::xid(window).is_some()
    }
    #[cfg(not(target_os = "linux"))]
    {
        let _ = window;
        false
    }
}

/// The monitors in device pixels, on X11: GPUI's display there is the whole X screen, every monitor together.  Empty
/// elsewhere (GPUI's displays are the monitors) and where RandR gives none.
pub fn x11_monitors(window: &Window) -> Vec<DeviceRect> {
    #[cfg(target_os = "linux")]
    {
        if x11::xid(window).is_some() { x11::monitors() } else { Vec::new() }
    }
    #[cfg(not(target_os = "linux"))]
    {
        let _ = window;
        Vec::new()
    }
}

/// The one of `monitors` with the point (`x`, `y`) on it, else the nearest (a caret just past an edge, or in the gap
/// beside a smaller monitor).
pub fn monitor_at(monitors: &[DeviceRect], x: f64, y: f64) -> Option<DeviceRect> {
    let outside = |at: f64, start: i32, length: u32| {
        let (start, end) = (f64::from(start), f64::from(start) + f64::from(length));
        (start - at).max(at - end).max(0.)
    };
    let distance = |m: &DeviceRect| outside(x, m.x, m.width).hypot(outside(y, m.y, m.height));
    monitors.iter().copied().min_by(|a, b| distance(a).total_cmp(&distance(b)))
}

/// Moves and sizes `window` (device pixels) without activating it.  False: this platform cannot; reopen it there.
pub fn place(window: &Window, rect: DeviceRect) -> bool {
    #[cfg(target_os = "linux")]
    {
        x11::xid(window).is_some_and(|xid| x11::place(xid, rect))
    }
    #[cfg(windows)]
    {
        crate::platform::windows::place(window, rect)
    }
    #[cfg(not(any(target_os = "linux", windows)))]
    {
        let _ = (window, rect);
        false
    }
}

/// Shows or hides `window` without closing it and without activating it.  False: this platform cannot.
pub fn set_visible(window: &Window, visible: bool) -> bool {
    #[cfg(target_os = "linux")]
    {
        x11::xid(window).is_some_and(|xid| x11::set_mapped(xid, visible))
    }
    #[cfg(windows)]
    {
        crate::platform::windows::set_visible(window, visible)
    }
    #[cfg(not(any(target_os = "linux", windows)))]
    {
        let _ = (window, visible);
        false
    }
}

/// Clicks reach only `region` (window-relative device pixels); None lets every click through (the 中/英 badge).
pub fn set_input_region(window: &Window, region: Option<DeviceRect>) {
    #[cfg(target_os = "linux")]
    {
        if let Some(xid) = x11::xid(window) {
            x11::set_input_region(xid, region);
        }
    }
    #[cfg(windows)]
    {
        crate::platform::windows::set_input_region(window, region);
    }
    #[cfg(not(any(target_os = "linux", windows)))]
    {
        let _ = (window, region);
    }
}

/// Never let the window take focus: called once after it opens.
pub fn make_non_activating(window: &Window) {
    #[cfg(windows)]
    {
        crate::platform::windows::make_non_activating(window);
    }
    // X11: override-redirect windows are never focused by the window manager, and nothing here asks for focus.
    #[cfg(not(windows))]
    {
        let _ = window;
    }
}

/// Whether transparent windows show what is behind them (rounded corners and a shadow need it).
pub fn transparent_windows() -> bool {
    #[cfg(target_os = "linux")]
    {
        if std::env::var_os("WAYLAND_DISPLAY").is_some() {
            return true;
        }
        x11::compositing()
    }
    // Windows: the popup is square and edge to edge; DWM rounds it and draws its shadow like the system's own
    // menus (`platform::windows::make_non_activating`), which needs no transparent window.
    #[cfg(not(target_os = "linux"))]
    {
        false
    }
}

/// The system draws the floating windows' edge: Windows rounds them (DWM, small corners) and draws their border and
/// shadow like the system's own menus, so the surface is square and edge to edge with no border of its own.
pub fn system_frames_popups() -> bool {
    cfg!(windows)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_monitor_is_the_carets_own() {
        // Two monitors side by side, the second lower and smaller.
        let left = DeviceRect { x: 0, y: 0, width: 1920, height: 1080 };
        let right = DeviceRect { x: 1920, y: 200, width: 1280, height: 720 };
        let at = |x, y| monitor_at(&[left, right], x, y);
        assert_eq!(at(1900., 500.), Some(left));
        assert_eq!(at(1930., 500.), Some(right));
        // Beside the smaller monitor, where nothing is shown: the nearest.
        assert_eq!(at(2600., 1000.), Some(right));
        assert_eq!(at(2000., 10.), Some(left));
        assert_eq!(at(-5., -5.), Some(left));
        assert_eq!(monitor_at(&[], 0., 0.), None);
    }
}
