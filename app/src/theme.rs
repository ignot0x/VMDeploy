//! Farbpalette und Anpassung des GPUI-Component-Themes (dunkel, Indigo-Akzent).

use gpui_kit::component::{Theme, ThemeMode};
use gpui_kit::*;

pub const BG: u32 = 0x0b0d12;
pub const SIDEBAR: u32 = 0x0e1117;
pub const CARD: u32 = 0x12161f;
pub const CARD_HOVER: u32 = 0x171c27;
pub const ELEVATED: u32 = 0x1a1f2b;
pub const BORDER: u32 = 0x232937;
pub const BORDER_SOFT: u32 = 0x1b2030;
pub const TEXT: u32 = 0xe7eaf1;
pub const MUTED: u32 = 0x8d96a8;
pub const SUBTLE: u32 = 0x5d6679;
pub const ACCENT: u32 = 0x7c7ff5;
pub const ACCENT_STRONG: u32 = 0x6366f1;
pub const GREEN: u32 = 0x34d399;
pub const AMBER: u32 = 0xfbbf24;
pub const RED: u32 = 0xf87171;
pub const BLUE: u32 = 0x60a5fa;
pub const LOG_BG: u32 = 0x090b0f;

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
    let t = Theme::global_mut(cx);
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
    t.primary_active = c(0x4f46e5);
    t.primary_foreground = c(0xffffff);
    t.button_primary = c(ACCENT_STRONG);
    t.button_primary_hover = c(ACCENT);
    t.button_primary_active = c(0x4f46e5);
    t.button_primary_foreground = c(0xffffff);
    t.button = c(ELEVATED);
    t.button_hover = c(0x222837);
    t.button_active = c(0x283042);
    t.button_foreground = c(TEXT);
    t.danger = c(0xdc2626);
    t.danger_hover = c(0xef4444);
    t.danger_active = c(0xb91c1c);
    t.button_danger = c(0xdc2626);
    t.button_danger_hover = c(0xef4444);
    t.button_danger_active = c(0xb91c1c);
    t.caret = c(ACCENT);
}
