//! The design system's components.  Pages are composed only from these and the tokens in `theme`; a page that needs
//! something new adds a component here rather than styling raw elements.

pub mod actions;
pub mod alert;
pub mod content;
pub mod controls;
pub mod keycap;
pub mod list;
pub mod row;
pub mod search;
pub mod section;
pub mod slider;
pub mod stepper;
pub mod title_bar;

pub use controls::*;
pub use keycap::{key_combo, keycap};
pub use row::{Row, row, setting_row};
pub use section::section;

use gpui_kit::{Div, Styled, div};

/// A horizontal flex row, items centred.
pub fn h() -> Div {
    div().flex().flex_row().items_center()
}

/// The root of a settings or wizard window: rounded with the window on Linux, where the component library's root
/// already draws the frame, its shadow and the resize edges (`gpui_kit::open_window`).  Another `window_border` in it
/// is a second window inside the first.
pub fn window_surface<E: Styled>(surface: E, window: &gpui_kit::Window, cx: &gpui_kit::App) -> E {
    let radii = gpui_kit::component::window_corner_radii(window, cx);
    surface
        .rounded_tl(radii.top_left)
        .rounded_tr(radii.top_right)
        .rounded_bl(radii.bottom_left)
        .rounded_br(radii.bottom_right)
}

/// Whether the window is narrow: the page's column has no room for decorations beside a row's text (the minimum
/// window width and a little more).
pub fn narrow(window: &gpui_kit::Window) -> bool {
    window.viewport_size().width < crate::theme::size::NARROW_W
}

/// A vertical flex column.
pub fn v() -> Div {
    div().flex().flex_col()
}
pub mod charts;
pub mod current_keys;
pub mod demo;
pub mod feature;
pub mod feature_card;
pub mod shortcuts;
