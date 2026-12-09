//! Farbpalette und Anpassung des GPUI-Component-Themes (Petrol mit Apricot-Akzent).

use gpui_kit::component::{Theme, ThemeMode};
use gpui_kit::*;

pub const BG: u32 = 0x123239;
pub const SIDEBAR: u32 = 0x0e2a30;
pub const CARD: u32 = 0x183d45;
pub const CARD_HOVER: u32 = 0x1d4650;
pub const ELEVATED: u32 = 0x21505a;
pub const BORDER: u32 = 0x2b5f69;
pub const BORDER_SOFT: u32 = 0x224f58;
pub const TEXT: u32 = 0xf1f7f5;
pub const MUTED: u32 = 0xa3c2bf;
pub const SUBTLE: u32 = 0x709a97;
pub const ACCENT: u32 = 0xffb86b;
pub const ACCENT_STRONG: u32 = 0xf89a45;
pub const GREEN: u32 = 0x5ee6a8;
pub const AMBER: u32 = 0xffd166;
pub const RED: u32 = 0xff7a7a;
pub const BLUE: u32 = 0x7cc8ff;
pub const LOG_BG: u32 = 0x0c242a;
/// Text auf Akzentflächen (dunkel, da der Akzent hell ist).
pub const ON_ACCENT: u32 = 0x2a1606;

/// Halbtransparente Variante einer Farbe (für Badges, Hover, Auswahl).
pub fn alpha(color: u32, a: f32) -> Hsla {
    let mut h: Hsla = rgb(color).into();
    h.a = a;
    h
}

pub fn c(color: u32) -> Hsla {
    rgb(color).into()
}

pub fn apply(cx: &mut App) {
    Theme::change(ThemeMode::Dark, None, cx);
    Theme::update(cx, |t| {
    t.background = c(BG);
    t.foreground = c(TEXT);
    t.border = c(BORDER);
    t.input = c(BORDER);
    t.ring = c(ACCENT_STRONG);
    t.muted = c(ELEVATED);
    t.muted_foreground = c(MUTED);
    t.popover = c(ELEVATED);
    t.popover_foreground = c(TEXT);
    t.accent = alpha(ACCENT_STRONG, 0.18);
    t.accent_foreground = c(TEXT);
    t.list_hover = alpha(ACCENT_STRONG, 0.14);
    t.list_active = alpha(ACCENT_STRONG, 0.22);
    t.list_active_border = c(ACCENT_STRONG);
    t.primary = c(ACCENT_STRONG);
    t.primary_hover = c(ACCENT);
    t.primary_active = c(0xe0832f);
    t.primary_foreground = c(ON_ACCENT);
    t.button_primary = c(ACCENT_STRONG);
    t.button_primary_hover = c(ACCENT);
    t.button_primary_active = c(0xe0832f);
    t.button_primary_foreground = c(ON_ACCENT);
    t.button = c(ELEVATED);
    t.button_hover = c(0x275b66);
    t.button_active = c(0x2d6672);
    t.button_foreground = c(TEXT);
    t.danger = c(0xdc2626);
    t.danger_hover = c(0xef4444);
    t.danger_active = c(0xb91c1c);
    t.button_danger = c(0xdc2626);
    t.button_danger_hover = c(0xef4444);
    t.button_danger_active = c(0xb91c1c);
    t.caret = c(ACCENT);
    });
}
