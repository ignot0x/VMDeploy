#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]
//! VMDeploy - Windows-Test-VMs auf Hyper-V in Minuten bereitstellen.
//! Oberfläche in Rust/GPUI, Hyper-V-Logik im PowerShell-Modul VMDeploy.psm1.

mod app;
mod backend;
mod model;
mod theme;

use std::ffi::c_void;
use std::path::PathBuf;

use gpui_kit::*;

// Zusätzliche Lucide-Icons, die nicht im Standard-Bundle von gpui-kit enthalten sind.
gpui_kit::assets::icon_assets!(ExtraIcons, [
    Activity, Camera, ChevronDown, ChevronUp, CircleAlert, Cpu, Disc3, FileText, FolderOpen, Hammer,
    HardDrive, Layers, LayoutGrid, LoaderCircle, MemoryStick, Monitor, Play, Plus, Power, PowerOff,
    RefreshCw, Rocket, RotateCcw, Server, SquareTerminal, Trash, X,
]);

/// Standard-Assets von gpui-kit plus die zusätzlichen Icons.
struct AppAssets;

impl AssetSource for AppAssets {
    fn load(&self, path: &str) -> anyhow::Result<Option<std::borrow::Cow<'static, [u8]>>> {
        if let Some(data) = ExtraIcons.load(path)? {
            return Ok(Some(data));
        }
        gpui_kit::assets::Assets.load(path)
    }

    fn list(&self, path: &str) -> anyhow::Result<Vec<SharedString>> {
        let mut all = gpui_kit::assets::Assets.list(path)?;
        all.extend(ExtraIcons.list(path)?);
        Ok(all)
    }
}

#[link(name = "shell32")]
unsafe extern "system" {
    fn IsUserAnAdmin() -> i32;
    fn ShellExecuteW(
        hwnd: *mut c_void,
        operation: *const u16,
        file: *const u16,
        parameters: *const u16,
        directory: *const u16,
        show_cmd: i32,
    ) -> isize;
}

#[link(name = "user32")]
unsafe extern "system" {
    fn MessageBoxW(hwnd: *mut c_void, text: *const u16, caption: *const u16, utype: u32) -> i32;
}

fn wide(s: &str) -> Vec<u16> {
    s.encode_utf16().chain(std::iter::once(0)).collect()
}

fn message_box(text: &str) {
    unsafe { MessageBoxW(std::ptr::null_mut(), wide(text).as_ptr(), wide("VMDeploy").as_ptr(), 0x10) };
}

fn is_admin() -> bool {
    unsafe { IsUserAnAdmin() != 0 }
}

/// Startet sich selbst mit Administratorrechten neu (UAC). true = Neustart ausgelöst.
fn relaunch_elevated() -> bool {
    let Ok(exe) = std::env::current_exe() else { return false };
    let args: Vec<String> = std::env::args().skip(1).map(|a| format!("\"{a}\"")).collect();
    let r = unsafe {
        ShellExecuteW(
            std::ptr::null_mut(),
            wide("runas").as_ptr(),
            wide(&exe.to_string_lossy()).as_ptr(),
            wide(&args.join(" ")).as_ptr(),
            std::ptr::null(),
            1,
        )
    };
    r > 32
}

/// Sucht den Ordner mit VMDeploy.psm1 + Backend.ps1: neben der EXE oder (bei Entwicklung) darüber.
fn find_root() -> Option<PathBuf> {
    if let Ok(p) = std::env::var("VMDEPLOY_ROOT") {
        return Some(PathBuf::from(p));
    }
    let exe = std::env::current_exe().ok()?;
    let mut dir = exe.parent()?.to_path_buf();
    for _ in 0..6 {
        if dir.join("VMDeploy.psm1").exists() && dir.join("Backend.ps1").exists() {
            return Some(dir);
        }
        dir = dir.parent()?.to_path_buf();
    }
    None
}

fn main() {
    let skip_elevation = std::env::var("VMDEPLOY_NO_ELEVATE").is_ok();
    let admin = is_admin();
    if !admin && !skip_elevation {
        if relaunch_elevated() {
            return;
        }
        message_box("VMDeploy benötigt Administratorrechte (Hyper-V).\nDie Rechteanfrage wurde abgelehnt.");
        return;
    }
    let Some(root) = find_root() else {
        message_box("VMDeploy.psm1 / Backend.ps1 wurden nicht gefunden.\nVMDeploy.exe muss im selben Ordner wie die Skripte liegen.");
        return;
    };

    gpui_kit::application()
        .with_assets(AppAssets)
        .run(move |cx| {
            gpui_kit::init(cx);
            theme::apply(cx);
            // So gross, dass das Bereitstellungs-Formular ohne Scrollen Platz hat, aber nie grösser als der Bildschirm.
            let (max_w, max_h) = cx
                .primary_display()
                .map(|d| {
                    let s = d.bounds().size;
                    (f32::from(s.width) - 40., f32::from(s.height) - 60.)
                })
                .unwrap_or((1440., 1000.));
            let bounds = Bounds::centered(None, size(px(1440f32.min(max_w)), px(1140f32.min(max_h))), cx);
            let mut options = gpui_kit::component::TitleBar::window_options();
            options.window_bounds = Some(WindowBounds::Windowed(bounds));
            options.window_min_size = Some(size(px(1040.), px(680.)));
            gpui_kit::open_window(options, cx, move |window, cx| {
                cx.new(|cx| app::VmDeploy::new(root.clone(), admin, window, cx))
            })
            .detach_and_log_err(cx);
        });
}
