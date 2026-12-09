//! Hauptansicht von VMDeploy.

use std::collections::{HashMap, HashSet};
use std::io::{Read, Seek, SeekFrom};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::mpsc::{self, Receiver, RecvTimeoutError, Sender};
use std::sync::Arc;
use std::time::Duration;

use gpui_kit::component::button::{Button, ButtonVariants};
use gpui_kit::component::checkbox::Checkbox;
use gpui_kit::component::input::{Input, InputState, Textarea, TextareaState};
use gpui_kit::component::searchable_list::SearchableVec;
use gpui_kit::component::select::{Select, SelectEvent, SelectState};
use gpui_kit::component::switch::Switch;
use gpui_kit::component::*;
use gpui_kit::*;
use gpui_kit::assets::IconName;
use gpui_kit::prelude::FluentBuilder as _;
use serde_json::{Value, json};

use crate::backend::Backend;
use crate::model::*;
use crate::theme::{self, alpha, c};

type StrSelect = Entity<SelectState<SearchableVec<String>>>;

const NO_SWITCH: &str = "(kein Netzwerk)";
const MAX_LOG: usize = 2500;

#[derive(Clone, Copy, PartialEq, Eq)]
enum Page {
    Vms,
    Templates,
}

enum Msg {
    Log(String),
    Init(Box<InitData>),
    Vms(Vec<Vm>),
    Templates(Vec<Template>),
    Isos(Vec<Iso>, String),
    Editions { iso: String, editions: Vec<Edition> },
    EditionsFailed,
    Done(String),
}

struct InitData {
    config: Config,
    host: HostInfo,
    switches: Vec<String>,
    isos: Vec<Iso>,
    winget: String,
    counts: ScriptCounts,
    next_name: String,
}

pub struct VmDeploy {
    backend: Arc<Backend>,
    tx: Sender<Msg>,
    rx: Receiver<Msg>,
    poke: Sender<()>,
    show_all: Arc<AtomicBool>,
    is_admin: bool,

    page: Page,
    loaded: bool,
    config: Config,
    host: HostInfo,
    vms: Vec<Vm>,
    templates: Vec<Template>,
    isos: Vec<Iso>,
    editions: Vec<Edition>,
    switches: Vec<String>,
    counts: ScriptCounts,
    logs: Vec<(SharedString, Level)>,
    log_open: bool,
    log_scroll: ScrollHandle,
    busy: HashSet<String>,
    confirm: Option<String>,
    deploy_error: Option<SharedString>,
    build_error: Option<SharedString>,

    // Formular "Neue VM"
    sel_template: StrSelect,
    in_name: Entity<InputState>,
    sel_count: StrSelect,
    sel_cpu: StrSelect,
    sel_ram: StrSelect,
    sel_switch: StrSelect,
    in_user: Entity<InputState>,
    in_pass: Entity<InputState>,
    dyn_mem: bool,
    linked: bool,
    autologon: bool,
    start: bool,
    connect: bool,
    checkpoint: bool,

    // Formular "Neues Template"
    sel_iso: StrSelect,
    sel_edition: StrSelect,
    in_tpl_name: Entity<InputState>,
    ta_software: Entity<TextareaState>,
    updates: bool,
    editions_for: Option<String>,

    _subs: Vec<Subscription>,
}

fn strings(items: impl IntoIterator<Item = impl ToString>) -> SearchableVec<String> {
    SearchableVec::new(items.into_iter().map(|s| s.to_string()).collect::<Vec<_>>())
}

fn new_select(items: Vec<String>, window: &mut Window, cx: &mut Context<VmDeploy>) -> StrSelect {
    cx.new(|cx| SelectState::new(SearchableVec::new(items), None, window, cx))
}

impl VmDeploy {
    pub fn new(root: PathBuf, is_admin: bool, window: &mut Window, cx: &mut Context<Self>) -> Self {
        let backend = Arc::new(Backend::new(root));
        let (tx, rx) = mpsc::channel();
        let (poke, poke_rx) = mpsc::channel();
        let show_all = Arc::new(AtomicBool::new(false));

        let sel_template = new_select(vec![], window, cx);
        let in_name = cx.new(|cx| InputState::new(window, cx).placeholder("z.B. Test-01"));
        let sel_count = new_select((1..=10).map(|n| n.to_string()).collect(), window, cx);
        let sel_cpu = new_select(vec![], window, cx);
        let sel_ram = new_select(["2", "4", "6", "8", "12", "16", "24", "32"].map(String::from).to_vec(), window, cx);
        let sel_switch = new_select(vec![], window, cx);
        let in_user = cx.new(|cx| InputState::new(window, cx).placeholder("Benutzername"));
        let in_pass = cx.new(|cx| InputState::new(window, cx).placeholder("Passwort"));
        let sel_iso = new_select(vec![], window, cx);
        let sel_edition = new_select(vec![], window, cx);
        let in_tpl_name = cx.new(|cx| InputState::new(window, cx).placeholder("Template-Name"));
        let ta_software = cx.new(|cx| TextareaState::new(window, cx).rows(8));

        sel_count.update(cx, |s, cx| s.set_selected_index(Some(IndexPath::new(0)), window, cx));

        let mut subs = vec![];
        subs.push(cx.subscribe_in(&sel_iso, window, |this, _, ev: &SelectEvent<SearchableVec<String>>, window, cx| {
            let SelectEvent::Confirm(Some(name)) = ev else { return };
            if let Some(iso) = this.isos.iter().find(|i| &i.name == name).cloned() {
                this.load_editions(iso.full_name, window, cx);
            }
        }));
        subs.push(cx.subscribe_in(&sel_edition, window, |this, _, ev: &SelectEvent<SearchableVec<String>>, window, cx| {
            if let SelectEvent::Confirm(Some(_)) = ev {
                this.suggest_template_name(window, cx);
            }
        }));

        // Nachrichten aus Hintergrund-Threads regelmässig übernehmen.
        cx.spawn_in(window, async move |this, cx| {
            loop {
                cx.background_executor().timer(Duration::from_millis(150)).await;
                if this.update_in(cx, |this, window, cx| this.drain(window, cx)).is_err() {
                    break;
                }
            }
        })
        .detach();

        let mut this = Self {
            backend,
            tx,
            rx,
            poke,
            show_all,
            is_admin,
            page: if std::env::var_os("VMDEPLOY_START_PAGE").is_some_and(|v| v == "templates") { Page::Templates } else { Page::Vms },
            loaded: false,
            config: Config::default(),
            host: HostInfo::default(),
            vms: vec![],
            templates: vec![],
            isos: vec![],
            editions: vec![],
            switches: vec![],
            counts: ScriptCounts::default(),
            logs: vec![],
            log_open: true,
            log_scroll: ScrollHandle::new(),
            busy: HashSet::new(),
            confirm: None,
            deploy_error: None,
            build_error: None,
            sel_template,
            in_name,
            sel_count,
            sel_cpu,
            sel_ram,
            sel_switch,
            in_user,
            in_pass,
            dyn_mem: true,
            linked: true,
            autologon: true,
            start: true,
            connect: true,
            checkpoint: true,
            sel_iso,
            sel_edition,
            in_tpl_name,
            ta_software,
            updates: true,
            editions_for: None,
            _subs: subs,
        };
        this.log_line(format!("VMDeploy gestartet - Backend: {}", this.backend.root().display()));
        if !is_admin {
            this.log_line("[WARN] Keine Administratorrechte - Hyper-V-Funktionen sind nicht verfügbar.".into());
        }
        this.start_background(poke_rx);
        this
    }

    // ------------------------------------------------------------ Hintergrund

    fn start_background(&self, poke_rx: Receiver<()>) {
        // Initiales Laden
        let (b, tx) = (self.backend.clone(), self.tx.clone());
        std::thread::spawn(move || {
            let get = |cmd: &str| b.query(cmd, Value::Null);
            let config = match get("config") {
                Ok(v) => serde_json::from_value(v).unwrap_or_default(),
                Err(e) => {
                    let _ = tx.send(Msg::Log(format!("[ERROR] Konfiguration: {e}")));
                    Config::default()
                }
            };
            let report = |what: &str, r: anyhow::Result<Value>| match r {
                Ok(v) => v,
                Err(e) => {
                    let _ = tx.send(Msg::Log(format!("[ERROR] {what}: {e}")));
                    Value::Null
                }
            };
            let data = InitData {
                host: serde_json::from_value(report("Host", get("host"))).unwrap_or_default(),
                switches: as_vec(report("Switches", get("switches"))),
                isos: as_vec(report("ISOs", get("isos"))),
                winget: report("winget.txt", get("winget")).as_str().unwrap_or_default().to_string(),
                counts: serde_json::from_value(report("Skripte", get("script-counts"))).unwrap_or_default(),
                next_name: report("VM-Name", get("next-vm-name")).as_str().unwrap_or("Test-01").to_string(),
                config,
            };
            let _ = tx.send(Msg::Init(Box::new(data)));
        });

        // Polling von VMs/Templates + Mitlesen der Build-Logs
        let (b, tx, show_all) = (self.backend.clone(), self.tx.clone(), self.show_all.clone());
        std::thread::spawn(move || {
            let mut tails: HashMap<String, u64> = HashMap::new();
            loop {
                if let Ok(v) = b.query("vms", json!({ "all": show_all.load(Ordering::Relaxed) })) {
                    if tx.send(Msg::Vms(as_vec(v))).is_err() {
                        break;
                    }
                }
                if let Ok(v) = b.query("templates", Value::Null) {
                    let templates: Vec<Template> = as_vec(v);
                    tail_build_logs(&templates, &mut tails, &tx);
                    if tx.send(Msg::Templates(templates)).is_err() {
                        break;
                    }
                }
                match poke_rx.recv_timeout(Duration::from_secs(3)) {
                    Ok(()) | Err(RecvTimeoutError::Timeout) => {
                        while poke_rx.try_recv().is_ok() {}
                    }
                    Err(RecvTimeoutError::Disconnected) => break,
                }
            }
        });
    }

    fn refresh_soon(&self) {
        let _ = self.poke.send(());
    }

    /// Langen Vorgang im Hintergrund starten; `key` markiert ihn als "beschäftigt".
    fn run_op(&mut self, key: String, op: &'static str, args: Value, cx: &mut Context<Self>) {
        self.busy.insert(key.clone());
        let (b, tx, poke) = (self.backend.clone(), self.tx.clone(), self.poke.clone());
        std::thread::spawn(move || {
            let log_tx = tx.clone();
            if let Err(e) = b.run_op(op, args, |line| {
                let _ = log_tx.send(Msg::Log(line));
            }) {
                let _ = tx.send(Msg::Log(format!("[ERROR] {e}")));
            }
            let _ = tx.send(Msg::Done(key));
            let _ = poke.send(());
        });
        cx.notify();
    }

    /// Schnelle Backend-Abfrage ohne Ergebnis (z.B. Konsole öffnen).
    fn fire(&self, cmd: &'static str, args: Value) {
        let (b, tx) = (self.backend.clone(), self.tx.clone());
        std::thread::spawn(move || {
            if let Err(e) = b.query(cmd, args) {
                let _ = tx.send(Msg::Log(format!("[ERROR] {e}")));
            }
        });
    }

    fn log_line(&mut self, line: String) {
        let level = Level::from_line(&line);
        self.logs.push((line.into(), level));
        if self.logs.len() > MAX_LOG {
            self.logs.drain(0..self.logs.len() - MAX_LOG);
        }
    }

    fn drain(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        let mut changed = false;
        let mut new_logs = false;
        while let Ok(msg) = self.rx.try_recv() {
            changed = true;
            match msg {
                Msg::Log(l) => {
                    self.log_line(l);
                    new_logs = true;
                }
                Msg::Init(d) => self.apply_init(*d, window, cx),
                Msg::Vms(v) => self.vms = v,
                Msg::Templates(t) => self.apply_templates(t, window, cx),
                Msg::Isos(isos, select) => self.apply_isos(isos, Some(select), window, cx),
                Msg::Editions { iso, editions } => {
                    self.busy.remove("editions");
                    if self.editions_for.as_deref() == Some(iso.as_str()) {
                        self.apply_editions(editions, window, cx);
                    }
                }
                Msg::EditionsFailed => {
                    self.busy.remove("editions");
                }
                Msg::Done(key) => {
                    self.busy.remove(&key);
                }
            }
        }
        if new_logs {
            self.log_scroll.scroll_to_bottom();
        }
        if changed {
            cx.notify();
        }
    }

    fn apply_init(&mut self, d: InitData, window: &mut Window, cx: &mut Context<Self>) {
        let dd = d.config.deploy.clone();
        self.dyn_mem = dd.dynamic_memory;
        self.linked = dd.linked_clone;
        self.autologon = dd.auto_logon;
        self.start = dd.start_after_deploy;
        self.connect = dd.open_console;
        self.checkpoint = dd.checkpoint_when_ready;
        self.in_user.update(cx, |s, cx| s.set_value(dd.user_name.clone(), window, cx));
        self.in_pass.update(cx, |s, cx| s.set_value(dd.password.clone(), window, cx));
        self.in_name.update(cx, |s, cx| s.set_value(d.next_name.clone(), window, cx));
        self.ta_software.update(cx, |s, cx| s.set_value(d.winget.replace("\r\n", "\n"), window, cx));

        let lp = d.host.logical_processors.max(dd.cpu).max(1);
        let cpu = dd.cpu.max(1).to_string();
        self.sel_cpu.update(cx, |s, cx| {
            s.set_items(strings(1..=lp), window, cx);
            s.set_selected_value(&cpu, window, cx);
        });
        let ram = dd.memory_gb.max(2).to_string();
        self.sel_ram.update(cx, |s, cx| s.set_selected_value(&ram, window, cx));

        let mut sw = vec![NO_SWITCH.to_string()];
        sw.extend(d.switches.iter().cloned());
        let pick = if d.switches.iter().any(|s| s == "Default Switch") {
            "Default Switch".to_string()
        } else {
            d.switches.first().cloned().unwrap_or_else(|| NO_SWITCH.to_string())
        };
        self.sel_switch.update(cx, |s, cx| {
            s.set_items(SearchableVec::new(sw), window, cx);
            s.set_selected_value(&pick, window, cx);
        });

        self.switches = d.switches;
        self.counts = d.counts;
        self.host = d.host;
        self.config = d.config;
        self.loaded = true;
        self.apply_isos(d.isos, None, window, cx);
    }

    fn apply_isos(&mut self, isos: Vec<Iso>, select: Option<String>, window: &mut Window, cx: &mut Context<Self>) {
        if isos.is_empty() {
            self.log_line(format!(
                "[WARN] Keine ISOs in {} gefunden. Über 'ISO-Ordner' einen anderen Ordner wählen.",
                self.config.iso_folder
            ));
        }
        let names: Vec<String> = isos.iter().map(|i| i.name.clone()).collect();
        let preferred = select
            .and_then(|s| isos.iter().find(|i| i.full_name == s || i.name == s).cloned())
            .or_else(|| {
                isos.iter()
                    .filter(|i| {
                        let n = i.name.to_lowercase();
                        n.contains("win11") && !n.contains("arm") && !n.contains("tiny")
                    })
                    .last()
                    .cloned()
            })
            .or_else(|| isos.first().cloned());
        self.isos = isos;
        self.sel_iso.update(cx, |s, cx| {
            s.set_items(SearchableVec::new(names), window, cx);
            if let Some(p) = &preferred {
                s.set_selected_value(&p.name, window, cx);
            }
        });
        if let Some(p) = preferred {
            self.load_editions(p.full_name, window, cx);
        }
    }

    fn apply_templates(&mut self, t: Vec<Template>, window: &mut Window, cx: &mut Context<Self>) {
        let ready_old: Vec<&str> = self.templates.iter().filter(|t| t.is_ready()).map(|t| t.name.as_str()).collect();
        let ready_new: Vec<String> = t.iter().filter(|t| t.is_ready()).map(|t| t.name.clone()).collect();
        let changed = ready_old != ready_new.iter().map(String::as_str).collect::<Vec<_>>();
        if changed || !self.loaded {
            let current = self.sel_template.read(cx).selected_value().cloned();
            let pick = current
                .filter(|c| ready_new.contains(c))
                .or_else(|| ready_new.last().cloned());
            self.sel_template.update(cx, |s, cx| {
                s.set_items(SearchableVec::new(ready_new.clone()), window, cx);
                if let Some(p) = &pick {
                    s.set_selected_value(p, window, cx);
                }
            });
        }
        self.templates = t;
    }

    fn apply_editions(&mut self, editions: Vec<Edition>, window: &mut Window, cx: &mut Context<Self>) {
        let items: Vec<String> = editions.iter().map(Edition::display).collect();
        let pick = editions
            .iter()
            .find(|e| e.architecture == "x64" && e.name.ends_with(" Pro"))
            .or_else(|| editions.iter().find(|e| e.architecture == "x64"))
            .map(Edition::display);
        self.editions = editions;
        self.sel_edition.update(cx, |s, cx| {
            s.set_items(SearchableVec::new(items), window, cx);
            if let Some(p) = &pick {
                s.set_selected_value(p, window, cx);
            }
        });
        self.suggest_template_name(window, cx);
    }

    fn load_editions(&mut self, iso_path: String, window: &mut Window, cx: &mut Context<Self>) {
        if self.editions_for.as_deref() == Some(iso_path.as_str()) && !self.editions.is_empty() {
            return;
        }
        self.editions_for = Some(iso_path.clone());
        self.editions.clear();
        self.sel_edition.update(cx, |s, cx| s.set_items(SearchableVec::new(vec![]), window, cx));
        self.busy.insert("editions".into());
        let (b, tx) = (self.backend.clone(), self.tx.clone());
        std::thread::spawn(move || {
            let log_tx = tx.clone();
            match b.run_op("Editions", json!({ "IsoPath": iso_path }), |l| {
                let _ = log_tx.send(Msg::Log(l));
            }) {
                Ok(v) => {
                    let _ = tx.send(Msg::Editions { iso: iso_path, editions: as_vec(v) });
                }
                Err(e) => {
                    let _ = tx.send(Msg::Log(format!("[ERROR] Editionen lesen: {e}")));
                    let _ = tx.send(Msg::EditionsFailed);
                }
            }
        });
        cx.notify();
    }

    fn selected_edition(&self, cx: &App) -> Option<Edition> {
        let v = self.sel_edition.read(cx).selected_value()?.clone();
        self.editions.iter().find(|e| e.display() == v).cloned()
    }

    fn selected_iso(&self, cx: &App) -> Option<Iso> {
        let v = self.sel_iso.read(cx).selected_value()?.clone();
        self.isos.iter().find(|i| i.name == v).cloned()
    }

    fn suggest_template_name(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        let Some(iso) = self.selected_iso(cx) else { return };
        let mut base = iso.name.trim_end_matches(".iso").trim_end_matches(".ISO").to_string();
        for cut in ["_x64", "_German", "_EN", "_Tiny11"] {
            base = base.replace(cut, "");
        }
        if let Some(pos) = base.rfind('_') {
            if base[pos + 1..].chars().all(|c| c.is_ascii_digit()) && base.len() - pos == 5 {
                base.truncate(pos);
            }
        }
        if let Some(ed) = self.selected_edition(cx) {
            let short = ed
                .name
                .replace("Windows Server", "")
                .replace("Windows", "")
                .split_whitespace()
                .filter(|w| !w.chars().all(|c| c.is_ascii_digit()))
                .collect::<String>();
            base = format!("{base}-{short}");
        }
        let clean: String = base
            .chars()
            .map(|c| if c == '_' || c == ' ' { '-' } else { c })
            .filter(|c| c.is_ascii_alphanumeric() || matches!(c, '-' | '.'))
            .collect();
        let date = chrono_like_today();
        let name = format!("{}-{date}", clean.trim_matches('-'));
        self.in_tpl_name.update(cx, |s, cx| s.set_value(name, window, cx));
    }

    // ------------------------------------------------------------ Aktionen

    fn deploy(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        self.deploy_error = None;
        let Some(template) = self.sel_template.read(cx).selected_value().cloned() else {
            self.deploy_error = Some("Noch kein fertiges Template - zuerst unter 'Templates' eines bauen.".into());
            cx.notify();
            return;
        };
        let name = self.in_name.read(cx).value().trim().to_string();
        if name.is_empty() || !name.chars().all(|c| c.is_ascii_alphanumeric() || c == '-') || name.len() > 50 {
            self.deploy_error = Some("VM-Name: nur A-Z, 0-9 und Bindestrich.".into());
            cx.notify();
            return;
        }
        let user = self.in_user.read(cx).value().trim().to_string();
        let pass = self.in_pass.read(cx).value().to_string();
        if user.is_empty() || pass.is_empty() {
            self.deploy_error = Some("Benutzer und Passwort sind erforderlich.".into());
            cx.notify();
            return;
        }
        let count: u32 = self.sel_count.read(cx).selected_value().and_then(|v| v.parse().ok()).unwrap_or(1);
        let cpu: u32 = self.sel_cpu.read(cx).selected_value().and_then(|v| v.parse().ok()).unwrap_or(4);
        let ram: u32 = self.sel_ram.read(cx).selected_value().and_then(|v| v.parse().ok()).unwrap_or(8);
        let switch = self
            .sel_switch
            .read(cx)
            .selected_value()
            .cloned()
            .filter(|s| s != NO_SWITCH);
        let names: Vec<String> = if count <= 1 {
            vec![name.clone()]
        } else {
            (1..=count).map(|i| format!("{name}-{i:02}")).collect()
        };
        let taken: Vec<&String> = names.iter().filter(|n| self.vms.iter().any(|v| &v.name == *n)).collect();
        if !taken.is_empty() {
            self.deploy_error = Some(format!("Existiert bereits: {}", taken.iter().map(|s| s.as_str()).collect::<Vec<_>>().join(", ")).into());
            cx.notify();
            return;
        }
        for n in &names {
            let args = json!({
                "TemplateName": template, "VMName": n, "CPU": cpu, "MemoryGB": ram,
                "DynamicMemory": self.dyn_mem, "SwitchName": switch.clone().unwrap_or_default(),
                "UserName": user, "Password": pass, "AutoLogon": self.autologon,
                "LinkedClone": self.linked, "Start": self.start, "Connect": self.connect,
                "CheckpointWhenReady": self.checkpoint,
            });
            self.log_line(format!("[INFO] Bereitstellung von '{n}' aus '{template}' gestartet."));
            self.run_op(format!("deploy:{n}"), "Deploy", args, cx);
        }
        // nächsten freien Namen vorschlagen
        let mut used: HashSet<String> = self.vms.iter().map(|v| v.name.clone()).collect();
        used.extend(names);
        let next = (1..1000).map(|i| format!("Test-{i:02}")).find(|n| !used.contains(n)).unwrap_or_default();
        self.in_name.update(cx, |s, cx| s.set_value(next, window, cx));
        self.refresh_soon();
        cx.notify();
    }

    fn vm_action(&mut self, name: &str, action: &'static str, cx: &mut Context<Self>) {
        self.confirm = None;
        self.run_op(format!("vm:{name}"), "VmAction", json!({ "Action": action, "Names": [name] }), cx);
    }

    fn build_template(&mut self, cx: &mut Context<Self>) {
        self.build_error = None;
        let (Some(iso), Some(ed)) = (self.selected_iso(cx), self.selected_edition(cx)) else {
            self.build_error = Some("Bitte ISO und Edition wählen.".into());
            cx.notify();
            return;
        };
        if ed.architecture != "x64" {
            self.build_error = Some(format!("Die Edition ist {} - es werden nur x64-VMs unterstützt.", ed.architecture).into());
            cx.notify();
            return;
        }
        let name = self.in_tpl_name.read(cx).value().trim().to_string();
        if name.is_empty() || name.len() > 40 || !name.chars().all(|c| c.is_ascii_alphanumeric() || matches!(c, '.' | '_' | '-')) {
            self.build_error = Some("Template-Name: nur A-Z, 0-9, Punkt, Bindestrich, Unterstrich (max. 40).".into());
            cx.notify();
            return;
        }
        if self.templates.iter().any(|t| t.name == name && (t.is_ready() || t.is_building())) {
            self.build_error = Some(format!("Template '{name}' existiert bereits.").into());
            cx.notify();
            return;
        }
        let software = self.ta_software.read(cx).value().to_string();
        let ids: Vec<String> = software
            .lines()
            .map(|l| l.split('#').next().unwrap_or("").trim().to_string())
            .filter(|l| !l.is_empty())
            .collect();
        let switch = self.sel_switch.read(cx).selected_value().cloned().filter(|s| s != NO_SWITCH);
        let args = json!({
            "Name": name, "IsoPath": iso.full_name, "ImageIndex": ed.index, "EditionName": ed.name,
            "Language": ed.language, "WingetIds": ids, "InstallUpdates": self.updates,
            "SwitchName": switch.clone().unwrap_or_default(),
        });
        self.log_line(format!(
            "[OK] Template-Build '{name}' gestartet ({}, {} Pakete, Updates: {}). Läuft im Hintergrund weiter, auch wenn VMDeploy geschlossen wird.",
            ed.name,
            ids.len(),
            if self.updates { "ja" } else { "nein" }
        ));
        if switch.is_none() {
            self.log_line("[WARN] Ohne Netzwerk-Switch sind keine Updates und kein winget möglich.".into());
        }
        let (b, tx, poke) = (self.backend.clone(), self.tx.clone(), self.poke.clone());
        std::thread::spawn(move || {
            let _ = b.query("save-winget", json!({ "text": software.replace('\n', "\r\n") }));
            if let Err(e) = b.query("start-build", args) {
                let _ = tx.send(Msg::Log(format!("[ERROR] Template-Build: {e}")));
            }
            std::thread::sleep(Duration::from_millis(1200));
            let _ = poke.send(());
        });
        cx.notify();
    }

    fn pick_iso_folder(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        let paths = cx.prompt_for_paths(PathPromptOptions {
            files: false,
            directories: true,
            multiple: false,
            prompt: Some("ISO-Ordner wählen".into()),
        });
        let (b, tx) = (self.backend.clone(), self.tx.clone());
        cx.spawn_in(window, async move |_this, _cx| {
            let Ok(Ok(Some(mut list))) = paths.await else { return };
            let Some(dir) = list.pop() else { return };
            let dir = dir.to_string_lossy().to_string();
            std::thread::spawn(move || {
                match b.query("set-local-config", json!({ "name": "IsoFolder", "value": dir })) {
                    Ok(_) => {
                        let _ = tx.send(Msg::Log(format!("[OK] ISO-Ordner gespeichert: {dir}")));
                        if let Ok(v) = b.query("isos", Value::Null) {
                            let _ = tx.send(Msg::Isos(as_vec(v), String::new()));
                        }
                    }
                    Err(e) => {
                        let _ = tx.send(Msg::Log(format!("[ERROR] {e}")));
                    }
                }
            });
        })
        .detach();
        self.config.iso_folder = "…".into();
    }

    // ------------------------------------------------------------ Rendering

    fn render_sidebar(&self, cx: &mut Context<Self>) -> impl IntoElement {
        let running = self.vms.iter().filter(|v| v.is_running()).count();
        let building = self.templates.iter().filter(|t| t.is_building()).count();
        let nav = |id: &'static str, icon: IconName, label: &'static str, badge: String, page: Page, cx: &mut Context<Self>| {
            let active = self.page == page;
            div()
                .id(id)
                .h_flex()
                .gap_3()
                .px_3()
                .py_2()
                .rounded_lg()
                .cursor_pointer()
                .text_sm()
                .when(active, |d| d.bg(alpha(theme::ACCENT_STRONG, 0.16)).text_color(c(theme::TEXT)))
                .when(!active, |d| d.text_color(c(theme::MUTED)).hover(|d| d.bg(c(theme::CARD_HOVER)).text_color(c(theme::TEXT))))
                .child(Icon::new(icon).size_4().when(active, |i| i.text_color(c(theme::ACCENT))))
                .child(div().flex_1().child(label))
                .when(!badge.is_empty(), |d| {
                    d.child(
                        div()
                            .px_2()
                            .rounded_full()
                            .text_xs()
                            .bg(c(theme::ELEVATED))
                            .text_color(c(theme::MUTED))
                            .child(badge),
                    )
                })
                .on_click(cx.listener(move |this, _, _, cx| {
                    this.page = page;
                    this.confirm = None;
                    cx.notify();
                }))
        };
        let vm_badge = if self.vms.is_empty() { String::new() } else { format!("{running}/{}", self.vms.len()) };
        let tpl_badge = if building > 0 {
            format!("{building} Build")
        } else if self.templates.is_empty() {
            String::new()
        } else {
            self.templates.len().to_string()
        };

        v_flex()
            .w(px(236.))
            .h_full()
            .flex_shrink_0()
            .bg(c(theme::SIDEBAR))
            .border_r_1()
            .border_color(c(theme::BORDER_SOFT))
            .p_3()
            .gap_1()
            .child(
                h_flex()
                    .gap_3()
                    .px_2()
                    .pt_1()
                    .pb_5()
                    .child(
                        div()
                            .size(px(34.))
                            .rounded_lg()
                            .bg(c(theme::ACCENT_STRONG))
                            .flex()
                            .items_center()
                            .justify_center()
                            .child(Icon::new(IconName::LayoutGrid).size_5().text_color(c(theme::ON_ACCENT))),
                    )
                    .child(
                        v_flex()
                            .child(div().text_base().font_weight(FontWeight::SEMIBOLD).text_color(c(theme::TEXT)).child("VMDeploy"))
                            .child(div().text_xs().text_color(c(theme::SUBTLE)).child("Hyper-V Test-VMs")),
                    ),
            )
            .child(div().px_3().pb_1().text_xs().text_color(c(theme::SUBTLE)).child("ÜBERSICHT"))
            .child(nav("nav-vms", IconName::Monitor, "Virtuelle Maschinen", vm_badge, Page::Vms, cx))
            .child(nav("nav-tpl", IconName::Layers, "Templates", tpl_badge, Page::Templates, cx))
            .child(div().flex_1())
            .child(
                v_flex()
                    .gap_2()
                    .p_3()
                    .rounded_lg()
                    .bg(c(theme::CARD))
                    .border_1()
                    .border_color(c(theme::BORDER_SOFT))
                    .child(host_row(IconName::Server, if self.host.computer_name.is_empty() { "Host".into() } else { self.host.computer_name.clone() }))
                    .child(host_row(IconName::Cpu, format!("{} logische Prozessoren", self.host.logical_processors)))
                    .child(host_row(IconName::MemoryStick, format!("{} GB Arbeitsspeicher", self.host.memory_gb)))
                    .child(host_row(IconName::HardDrive, self.config.data_root.clone())),
            )
    }

    fn render_header(&self, title: &str, subtitle: String, right: AnyElement) -> impl IntoElement {
        h_flex()
            .justify_between()
            .items_end()
            .pb_5()
            .child(
                v_flex()
                    .gap_1()
                    .child(div().text_2xl().font_weight(FontWeight::SEMIBOLD).text_color(c(theme::TEXT)).child(title.to_string()))
                    .child(div().text_sm().text_color(c(theme::MUTED)).child(subtitle)),
            )
            .child(right)
    }

    fn render_vms_page(&self, cx: &mut Context<Self>) -> impl IntoElement {
        let running = self.vms.iter().filter(|v| v.is_running()).count();
        let ready = self.templates.iter().filter(|t| t.is_ready()).count();
        let deploying = self.busy.iter().filter(|k| k.starts_with("deploy:")).count();
        let show_all = self.show_all.load(Ordering::Relaxed);

        let header_right = h_flex()
            .gap_3()
            .child(
                Switch::new("show-all")
                    .checked(show_all)
                    .label("Alle Hyper-V-VMs")
                    .on_click(cx.listener(|this, checked: &bool, _, cx| {
                        this.show_all.store(*checked, Ordering::Relaxed);
                        this.refresh_soon();
                        cx.notify();
                    })),
            )
            .child(
                Button::new("refresh")
                    .icon(IconName::RefreshCw)
                    .ghost()
                    .tooltip("Aktualisieren")
                    .on_click(cx.listener(|this, _, _, _| this.refresh_soon())),
            )
            .into_any_element();

        v_flex()
            .size_full()
            .child(self.render_header(
                "Virtuelle Maschinen",
                format!("{running} von {} laufen · {ready} Template(s) bereit", self.vms.len()),
                header_right,
            ))
            .child(
                h_flex()
                    .gap_4()
                    .pb_5()
                    .child(stat_card(IconName::Play, "Laufend", running.to_string(), theme::GREEN))
                    .child(stat_card(IconName::Monitor, "VMs gesamt", self.vms.len().to_string(), theme::BLUE))
                    .child(stat_card(IconName::Layers, "Templates bereit", ready.to_string(), theme::ACCENT))
                    .child(stat_card(IconName::LoaderCircle, "In Bereitstellung", deploying.to_string(), theme::AMBER)),
            )
            .child(
                h_flex()
                    .flex_1()
                    .min_h_0()
                    .gap_4()
                    .items_start()
                    .child(self.render_vm_list(cx))
                    .child(self.render_deploy_form(cx)),
            )
    }

    fn render_vm_list(&self, cx: &mut Context<Self>) -> impl IntoElement {
        let mut list = v_flex().id("vm-list").flex_1().overflow_y_scroll();
        if self.vms.is_empty() {
            list = list.child(empty_state(
                IconName::Monitor,
                "Noch keine VMs",
                if self.templates.iter().any(|t| t.is_ready()) {
                    "Rechts ein Template wählen und 'VM bereitstellen' klicken."
                } else {
                    "Zuerst unter 'Templates' ein Template aus einer ISO bauen."
                },
            ));
        }
        for (ix, vm) in self.vms.iter().enumerate() {
            list = list.child(self.render_vm_row(ix, vm, cx));
        }
        card()
            .flex_1()
            .h_full()
            .min_w_0()
            .child(
                h_flex()
                    .px_4()
                    .py_3()
                    .border_b_1()
                    .border_color(c(theme::BORDER_SOFT))
                    .text_xs()
                    .text_color(c(theme::SUBTLE))
                    .child(div().flex_1().child("NAME"))
                    .child(div().w(px(130.)).child("IP-ADRESSE"))
                    .child(div().w(px(110.)).child("RESSOURCEN"))
                    .child(div().w(px(70.)).child("LAUFZEIT"))
                    .child(div().w(px(228.)).flex().justify_end().child("AKTIONEN")),
            )
            .child(list)
    }

    fn render_vm_row(&self, ix: usize, vm: &Vm, cx: &mut Context<Self>) -> impl IntoElement {
        let busy = self.busy.contains(&format!("vm:{}", vm.name)) || self.busy.contains(&format!("deploy:{}", vm.name));
        let (dot, label_color) = match vm.state.as_str() {
            "Running" => (theme::GREEN, theme::GREEN),
            "Off" => (theme::SUBTLE, theme::MUTED),
            "Saved" | "Paused" => (theme::AMBER, theme::AMBER),
            _ => (theme::BLUE, theme::BLUE),
        };
        let name = vm.name.clone();
        let confirming = self.confirm.as_deref() == Some(&format!("vm:{}", vm.name));
        let sub = [vm.template.as_str(), vm.user.as_str()]
            .iter()
            .filter(|s| !s.is_empty())
            .cloned()
            .collect::<Vec<_>>()
            .join(" · ");
        let id = |what: &str| SharedString::from(format!("{what}-{ix}"));

        let mut actions = h_flex().w(px(228.)).gap_1().justify_end();
        if confirming {
            let n1 = name.clone();
            actions = actions
                .child(div().text_xs().text_color(c(theme::RED)).mr_1().child("Wirklich löschen?"))
                .child(
                    Button::new(id("del-yes"))
                        .danger()
                        .small()
                        .label("Löschen")
                        .on_click(cx.listener(move |this, _, _, cx| this.vm_action(&n1, "delete", cx))),
                )
                .child(
                    Button::new(id("del-no"))
                        .ghost()
                        .small()
                        .icon(IconName::X)
                        .on_click(cx.listener(|this, _, _, cx| {
                            this.confirm = None;
                            cx.notify();
                        })),
                );
        } else if busy {
            actions = actions.child(
                h_flex()
                    .gap_2()
                    .text_xs()
                    .text_color(c(theme::MUTED))
                    .child(Icon::new(IconName::LoaderCircle).size_4().text_color(c(theme::ACCENT)))
                    .child("Arbeitet…"),
            );
        } else {
            let n = name.clone();
            actions = actions.child(
                Button::new(id("connect"))
                    .ghost()
                    .small()
                    .icon(IconName::SquareTerminal)
                    .tooltip("Konsole öffnen")
                    .on_click(cx.listener(move |this, _, _, _| this.fire("connect", json!({ "name": n })))),
            );
            if vm.is_running() {
                let n = name.clone();
                actions = actions.child(
                    Button::new(id("shutdown"))
                        .ghost()
                        .small()
                        .icon(IconName::Power)
                        .tooltip("Herunterfahren")
                        .on_click(cx.listener(move |this, _, _, cx| this.vm_action(&n, "shutdown", cx))),
                );
                let n = name.clone();
                actions = actions.child(
                    Button::new(id("turnoff"))
                        .ghost()
                        .small()
                        .icon(IconName::PowerOff)
                        .tooltip("Ausschalten (hart)")
                        .on_click(cx.listener(move |this, _, _, cx| this.vm_action(&n, "turnoff", cx))),
                );
            } else {
                let n = name.clone();
                actions = actions.child(
                    Button::new(id("start"))
                        .ghost()
                        .small()
                        .icon(IconName::Play)
                        .tooltip("Starten")
                        .on_click(cx.listener(move |this, _, _, cx| this.vm_action(&n, "start", cx))),
                );
            }
            let n = name.clone();
            actions = actions.child(
                Button::new(id("checkpoint"))
                    .ghost()
                    .small()
                    .icon(IconName::Camera)
                    .tooltip("Checkpoint erstellen")
                    .on_click(cx.listener(move |this, _, _, cx| this.vm_action(&n, "checkpoint", cx))),
            );
            let n = name.clone();
            actions = actions.child(
                Button::new(id("revert"))
                    .ghost()
                    .small()
                    .icon(IconName::RotateCcw)
                    .tooltip("Auf letzten Checkpoint zurücksetzen")
                    .disabled(vm.checkpoints == 0)
                    .on_click(cx.listener(move |this, _, _, cx| this.vm_action(&n, "revert", cx))),
            );
            if vm.managed {
                let key = format!("vm:{name}");
                actions = actions.child(
                    Button::new(id("delete"))
                        .ghost()
                        .small()
                        .icon(IconName::Trash)
                        .tooltip("Löschen")
                        .on_click(cx.listener(move |this, _, _, cx| {
                            this.confirm = Some(key.clone());
                            cx.notify();
                        })),
                );
            }
        }

        h_flex()
            .id(id("row"))
            .px_4()
            .py_3()
            .border_b_1()
            .border_color(c(theme::BORDER_SOFT))
            .hover(|d| d.bg(c(theme::CARD_HOVER)))
            .child(
                h_flex()
                    .flex_1()
                    .min_w_0()
                    .gap_3()
                    .child(div().size(px(9.)).rounded_full().bg(c(dot)).flex_shrink_0())
                    .child(
                        v_flex()
                            .min_w_0()
                            .child(
                                h_flex()
                                    .gap_2()
                                    .child(div().text_sm().font_weight(FontWeight::MEDIUM).text_color(c(theme::TEXT)).child(vm.name.clone()))
                                    .child(div().text_xs().text_color(c(label_color)).child(vm.status.clone())),
                            )
                            .child(div().text_xs().text_color(c(theme::SUBTLE)).truncate().child(if sub.is_empty() { "—".to_string() } else { sub })),
                    ),
            )
            .child(
                div()
                    .w(px(130.))
                    .text_sm()
                    .font_family("Cascadia Mono")
                    .text_color(c(if vm.ip.is_empty() { theme::SUBTLE } else { theme::MUTED }))
                    .child(if vm.ip.is_empty() { "—".to_string() } else { vm.ip.clone() }),
            )
            .child(
                div()
                    .w(px(110.))
                    .text_sm()
                    .text_color(c(theme::MUTED))
                    .child(format!("{} vCPU · {}", vm.cpu, vm.ram)),
            )
            .child(
                h_flex()
                    .w(px(70.))
                    .gap_1()
                    .text_sm()
                    .text_color(c(theme::MUTED))
                    .child(if vm.uptime.is_empty() { "—".to_string() } else { vm.uptime.clone() })
                    .when(vm.checkpoints > 0, |d| {
                        d.child(
                            div()
                                .ml_1()
                                .px_1()
                                .rounded_md()
                                .text_xs()
                                .bg(alpha(theme::ACCENT_STRONG, 0.16))
                                .text_color(c(theme::ACCENT))
                                .child(format!("CP {}", vm.checkpoints)),
                        )
                    }),
            )
            .child(actions)
    }

    fn render_deploy_form(&self, cx: &mut Context<Self>) -> impl IntoElement {
        let deploying = self.busy.iter().any(|k| k.starts_with("deploy:"));
        let has_template = self.templates.iter().any(|t| t.is_ready());
        card()
            .w(px(372.))
            .flex_shrink_0()
            .max_h_full()
            .child(card_title(IconName::Plus, "Neue VM", "Fertig eingerichtet in 1–3 Minuten"))
            .child(
                v_flex()
                    .id("deploy-form")
                    .overflow_y_scroll()
                    .px_5()
                    .pb_5()
                    .gap_3()
                    .child(field("Template", Select::new(&self.sel_template).placeholder(if has_template { "Template wählen" } else { "Noch kein Template" })))
                    .child(
                        h_flex()
                            .gap_3()
                            .child(div().flex_1().child(field("VM-Name", Input::new(&self.in_name))))
                            .child(div().w(px(84.)).child(field("Anzahl", Select::new(&self.sel_count).placeholder("–")))),
                    )
                    .child(
                        h_flex()
                            .gap_3()
                            .child(div().flex_1().child(field("vCPUs", Select::new(&self.sel_cpu).placeholder("Auswählen"))))
                            .child(div().flex_1().child(field("RAM (GB)", Select::new(&self.sel_ram).placeholder("Auswählen")))),
                    )
                    .child(field("Netzwerk", Select::new(&self.sel_switch).placeholder("Auswählen")))
                    .child(
                        h_flex()
                            .gap_3()
                            .child(div().flex_1().child(field("Benutzer", Input::new(&self.in_user))))
                            .child(div().flex_1().child(field("Passwort", Input::new(&self.in_pass).mask_toggle()))),
                    )
                    .child(
                        v_flex()
                            .gap_2()
                            .pt_1()
                            .child(check("linked", "Linked Clone (Sekunden, spart Platz)", self.linked, cx, |t, v| t.linked = v))
                            .child(check("dynmem", "Dynamischer Arbeitsspeicher", self.dyn_mem, cx, |t, v| t.dyn_mem = v))
                            .child(check("autologon", "Automatisch anmelden", self.autologon, cx, |t, v| t.autologon = v))
                            .child(check("start", "Nach Erstellung starten", self.start, cx, |t, v| t.start = v))
                            .child(check("connect", "Konsole öffnen", self.connect, cx, |t, v| t.connect = v))
                            .child(check("checkpoint", "Checkpoint 'Frisch eingerichtet' wenn fertig", self.checkpoint, cx, |t, v| t.checkpoint = v)),
                    )
                    .when_some(self.deploy_error.clone(), |d, e| d.child(error_box(e)))
                    .child(
                        Button::new("deploy")
                            .primary()
                            .w_full()
                            .icon(IconName::Rocket)
                            .label(if deploying { "Bereitstellung läuft…" } else { "VM bereitstellen" })
                            .loading(deploying)
                            .disabled(!self.is_admin)
                            .on_click(cx.listener(|this, _, window, cx| this.deploy(window, cx))),
                    ),
            )
    }

    fn render_templates_page(&self, cx: &mut Context<Self>) -> impl IntoElement {
        let ready = self.templates.iter().filter(|t| t.is_ready()).count();
        let building = self.templates.iter().filter(|t| t.is_building()).count();
        let mut list = v_flex().id("tpl-list").flex_1().overflow_y_scroll().gap_3();
        if self.templates.is_empty() {
            list = list.child(card().child(empty_state(
                IconName::Layers,
                "Noch keine Templates",
                "Rechts eine ISO und Edition wählen und 'Template erstellen' klicken. Der Build läuft vollautomatisch (30–90 Minuten).",
            )));
        }
        for (ix, t) in self.templates.iter().enumerate() {
            list = list.child(self.render_template_card(ix, t, cx));
        }
        v_flex()
            .size_full()
            .child(self.render_header(
                "Templates",
                format!("{ready} bereit · {building} im Build · Vorlagen für neue VMs, gebaut aus Windows-ISOs"),
                div().into_any_element(),
            ))
            .child(
                h_flex()
                    .flex_1()
                    .min_h_0()
                    .gap_4()
                    .items_start()
                    .child(div().flex_1().min_w_0().h_full().child(list))
                    .child(self.render_build_form(cx)),
            )
    }

    fn render_template_card(&self, ix: usize, t: &Template, cx: &mut Context<Self>) -> impl IntoElement {
        let (badge_color, badge_text) = match t.status.as_str() {
            "Ready" => (theme::GREEN, "Bereit".to_string()),
            "Building" => (theme::BLUE, "Build läuft".to_string()),
            "Failed" => (theme::RED, "Fehlgeschlagen".to_string()),
            other => (theme::AMBER, other.to_string()),
        };
        let id = |what: &str| SharedString::from(format!("tpl-{what}-{ix}"));
        let key = format!("tpl:{}", t.name);
        let confirming = self.confirm.as_deref() == Some(key.as_str());
        let busy = self.busy.contains(&key);
        let meta = [
            t.edition.clone(),
            t.language.clone(),
            if t.size_gb > 0.0 { format!("{:.1} GB", t.size_gb) } else { String::new() },
            t.created.clone(),
        ]
        .into_iter()
        .filter(|s| !s.is_empty())
        .collect::<Vec<_>>()
        .join("  ·  ");

        let folder = t.folder.clone();
        let mut actions = h_flex().gap_1();
        if confirming {
            let name = t.name.clone();
            actions = actions
                .child(div().text_xs().text_color(c(theme::RED)).mr_1().child("Template löschen?"))
                .child(
                    Button::new(id("del-yes"))
                        .danger()
                        .small()
                        .label("Löschen")
                        .on_click(cx.listener(move |this, _, _, cx| {
                            this.confirm = None;
                            let key = format!("tpl:{name}");
                            this.run_op(key, "RemoveTemplate", json!({ "Name": name }), cx);
                        })),
                )
                .child(Button::new(id("del-no")).ghost().small().icon(IconName::X).on_click(cx.listener(|this, _, _, cx| {
                    this.confirm = None;
                    cx.notify();
                })));
        } else if busy {
            actions = actions.child(div().text_xs().text_color(c(theme::MUTED)).child("Wird gelöscht…"));
        } else {
            let f1 = folder.clone();
            actions = actions.child(
                Button::new(id("log"))
                    .ghost()
                    .small()
                    .icon(IconName::FileText)
                    .label("Log")
                    .on_click(cx.listener(move |this, _, _, _| {
                        for file in ["build.log", "guest-setup.log"] {
                            this.fire("open-file", json!({ "path": Path::new(&f1).join(file) }));
                        }
                    })),
            );
            if !t.is_ready() && !t.build_vm.is_empty() {
                let vm = t.build_vm.clone();
                actions = actions.child(
                    Button::new(id("console"))
                        .ghost()
                        .small()
                        .icon(IconName::SquareTerminal)
                        .label("Build-VM")
                        .on_click(cx.listener(move |this, _, _, _| this.fire("connect", json!({ "name": vm })))),
                );
            }
            let f2 = folder.clone();
            actions = actions.child(
                Button::new(id("folder"))
                    .ghost()
                    .small()
                    .icon(IconName::FolderOpen)
                    .tooltip("Ordner öffnen")
                    .on_click(cx.listener(move |this, _, _, _| this.fire("open-path", json!({ "path": f2 })))),
            );
            actions = actions.child(
                Button::new(id("delete"))
                    .ghost()
                    .small()
                    .icon(IconName::Trash)
                    .tooltip("Löschen")
                    .on_click(cx.listener(move |this, _, _, cx| {
                        this.confirm = Some(key.clone());
                        cx.notify();
                    })),
            );
        }

        card()
            .p_4()
            .gap_3()
            .child(
                h_flex()
                    .gap_3()
                    .child(
                        div()
                            .size(px(38.))
                            .rounded_lg()
                            .flex()
                            .items_center()
                            .justify_center()
                            .bg(alpha(badge_color, 0.14))
                            .child(Icon::new(if t.is_building() { IconName::LoaderCircle } else { IconName::Disc3 }).size_5().text_color(c(badge_color))),
                    )
                    .child(
                        v_flex()
                            .flex_1()
                            .min_w_0()
                            .gap_1()
                            .child(
                                h_flex()
                                    .gap_2()
                                    .child(div().text_base().font_weight(FontWeight::SEMIBOLD).text_color(c(theme::TEXT)).truncate().child(t.name.clone()))
                                    .child(pill(badge_text, badge_color)),
                            )
                            .child(div().text_xs().text_color(c(theme::SUBTLE)).truncate().child(meta)),
                    )
                    .child(actions),
            )
            .when(t.is_building(), |d| {
                d.child(
                    h_flex()
                        .gap_2()
                        .px_3()
                        .py_2()
                        .rounded_md()
                        .bg(alpha(theme::BLUE, 0.08))
                        .text_xs()
                        .text_color(c(theme::BLUE))
                        .child(Icon::new(IconName::Activity).size_3())
                        .child(if t.phase.is_empty() { "Läuft…".to_string() } else { t.phase.clone() }),
                )
            })
            .when(!t.error.is_empty() && !t.is_ready(), |d| d.child(error_box(t.error.clone().into())))
    }

    fn render_build_form(&self, cx: &mut Context<Self>) -> impl IntoElement {
        let loading_editions = self.busy.contains("editions");
        let building = self.templates.iter().any(|t| t.is_building());
        card()
            .w(px(400.))
            .flex_shrink_0()
            .max_h_full()
            .child(card_title(IconName::Disc3, "Neues Template", "Aus einer Windows-ISO, vollautomatisch"))
            .child(
                v_flex()
                    .id("build-form")
                    .overflow_y_scroll()
                    .px_5()
                    .pb_5()
                    .gap_3()
                    .child(
                        v_flex()
                            .gap_1p5()
                            .child(
                                h_flex()
                                    .justify_between()
                                    .child(label("ISO"))
                                    .child(
                                        Button::new("iso-folder")
                                            .text()
                                            .xsmall()
                                            .icon(IconName::FolderOpen)
                                            .label("ISO-Ordner")
                                            .tooltip(SharedString::from(self.config.iso_folder.clone()))
                                            .on_click(cx.listener(|this, _, window, cx| this.pick_iso_folder(window, cx))),
                                    ),
                            )
                            .child(Select::new(&self.sel_iso).placeholder("ISO wählen")),
                    )
                    .child(field(
                        "Edition",
                        Select::new(&self.sel_edition).placeholder(if loading_editions { "Editionen werden gelesen…" } else { "Edition wählen" }),
                    ))
                    .child(field("Template-Name", Input::new(&self.in_tpl_name)))
                    .child(check("updates", "Windows Updates installieren (dauert länger)", self.updates, cx, |t, v| t.updates = v))
                    .child(
                        v_flex()
                            .gap_1p5()
                            .child(label("Software (winget-IDs, eine pro Zeile)"))
                            .child(Textarea::new(&self.ta_software).h(px(170.)).font_family("Cascadia Mono").text_sm()),
                    )
                    .child(
                        div()
                            .text_xs()
                            .text_color(c(theme::SUBTLE))
                            .child(format!(
                                "{} Skript(e) aus Software\\Scripts laufen im Template, {} aus Software\\PostDeploy in jeder neuen VM.",
                                self.counts.template, self.counts.post_deploy
                            )),
                    )
                    .when_some(self.build_error.clone(), |d, e| d.child(error_box(e)))
                    .child(
                        Button::new("build")
                            .primary()
                            .w_full()
                            .icon(IconName::Hammer)
                            .label(if building { "Weiteres Template erstellen" } else { "Template erstellen" })
                            .disabled(!self.is_admin || loading_editions)
                            .on_click(cx.listener(|this, _, _, cx| this.build_template(cx))),
                    ),
            )
    }

    fn render_log(&self, cx: &mut Context<Self>) -> impl IntoElement {
        let errors = self.logs.iter().filter(|(_, l)| *l == Level::Error).count();
        let header = h_flex()
            .id("log-header")
            .h(px(36.))
            .px_4()
            .gap_2()
            .cursor_pointer()
            .border_t_1()
            .border_color(c(theme::BORDER_SOFT))
            .bg(c(theme::SIDEBAR))
            .text_xs()
            .text_color(c(theme::MUTED))
            .child(Icon::new(if self.log_open { IconName::ChevronDown } else { IconName::ChevronUp }).size_3())
            .child(div().font_weight(FontWeight::MEDIUM).child("Aktivität"))
            .when(!self.busy.is_empty(), |d| {
                d.child(pill(format!("{} aktiv", self.busy.len()), theme::BLUE))
            })
            .when(errors > 0, |d| d.child(pill(format!("{errors} Fehler"), theme::RED)))
            .child(div().flex_1())
            .child(div().text_color(c(theme::SUBTLE)).child(self.logs.last().map(|(l, _)| l.clone()).unwrap_or_default()))
            .on_click(cx.listener(|this, _, _, cx| {
                this.log_open = !this.log_open;
                cx.notify();
            }));

        let mut body = v_flex()
            .id("log-body")
            .h(px(150.))
            .px_4()
            .py_2()
            .bg(c(theme::LOG_BG))
            .overflow_y_scroll()
            .track_scroll(&self.log_scroll)
            .font_family("Cascadia Mono")
            .text_xs();
        for (line, level) in self.logs.iter() {
            let color = match level {
                Level::Error => theme::RED,
                Level::Warn => theme::AMBER,
                Level::Ok => theme::GREEN,
                Level::Info => 0xc3dbd8,
            };
            body = body.child(div().text_color(c(color)).child(line.clone()));
        }
        v_flex().flex_shrink_0().child(header).when(self.log_open, |d| d.child(body))
    }
}

impl Render for VmDeploy {
    fn render(&mut self, _window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        let page: AnyElement = match self.page {
            Page::Vms => self.render_vms_page(cx).into_any_element(),
            Page::Templates => self.render_templates_page(cx).into_any_element(),
        };
        v_flex()
            .size_full()
            .bg(c(theme::BG))
            .text_color(c(theme::TEXT))
            .child(
                TitleBar::new().child(
                    h_flex()
                        .gap_2()
                        .text_xs()
                        .text_color(c(theme::MUTED))
                        .child("VMDeploy")
                        .when(!self.is_admin, |d| d.child(pill("Keine Admin-Rechte".into(), theme::AMBER))),
                ),
            )
            .child(
                h_flex()
                    .flex_1()
                    .min_h_0()
                    .child(self.render_sidebar(cx))
                    .child(
                        v_flex()
                            .flex_1()
                            .min_w_0()
                            .h_full()
                            .child(div().flex_1().min_h_0().px_8().pt_7().pb_5().child(page))
                            .child(self.render_log(cx)),
                    ),
            )
    }
}

// ---------------------------------------------------------------- kleine Bausteine

fn card() -> Div {
    v_flex()
        .bg(c(theme::CARD))
        .border_1()
        .border_color(c(theme::BORDER_SOFT))
        .rounded_xl()
        .overflow_hidden()
}

fn card_title(icon: IconName, title: &str, subtitle: &str) -> impl IntoElement {
    h_flex()
        .gap_3()
        .px_5()
        .pt_5()
        .pb_4()
        .child(
            div()
                .size(px(32.))
                .rounded_lg()
                .flex()
                .items_center()
                .justify_center()
                .bg(alpha(theme::ACCENT_STRONG, 0.16))
                .child(Icon::new(icon).size_4().text_color(c(theme::ACCENT))),
        )
        .child(
            v_flex()
                .child(div().text_base().font_weight(FontWeight::SEMIBOLD).child(title.to_string()))
                .child(div().text_xs().text_color(c(theme::SUBTLE)).child(subtitle.to_string())),
        )
}

fn stat_card(icon: IconName, label: &str, value: String, color: u32) -> impl IntoElement {
    h_flex()
        .flex_1()
        .gap_3()
        .p_4()
        .bg(c(theme::CARD))
        .border_1()
        .border_color(c(theme::BORDER_SOFT))
        .rounded_xl()
        .child(
            div()
                .size(px(40.))
                .rounded_lg()
                .flex()
                .items_center()
                .justify_center()
                .bg(alpha(color, 0.13))
                .child(Icon::new(icon).size_5().text_color(c(color))),
        )
        .child(
            v_flex()
                .child(div().text_2xl().font_weight(FontWeight::SEMIBOLD).line_height(px(28.)).child(value))
                .child(div().text_xs().text_color(c(theme::MUTED)).child(label.to_string())),
        )
}

fn host_row(icon: IconName, text: String) -> impl IntoElement {
    h_flex()
        .gap_2()
        .text_xs()
        .text_color(c(theme::MUTED))
        .child(Icon::new(icon).size_3().text_color(c(theme::SUBTLE)))
        .child(div().truncate().child(text))
}

fn label(text: &str) -> impl IntoElement {
    div().text_xs().font_weight(FontWeight::MEDIUM).text_color(c(theme::MUTED)).child(text.to_string())
}

fn field(text: &str, control: impl IntoElement) -> impl IntoElement {
    v_flex().gap_1p5().child(label(text)).child(control)
}

fn pill(text: String, color: u32) -> impl IntoElement {
    div()
        .px_2()
        .py_0p5()
        .rounded_full()
        .text_xs()
        .bg(alpha(color, 0.14))
        .text_color(c(color))
        .child(text)
}

fn error_box(text: SharedString) -> impl IntoElement {
    h_flex()
        .gap_2()
        .items_start()
        .p_3()
        .rounded_lg()
        .bg(alpha(theme::RED, 0.10))
        .border_1()
        .border_color(alpha(theme::RED, 0.3))
        .text_xs()
        .text_color(c(theme::RED))
        .child(Icon::new(IconName::CircleAlert).size_4().flex_shrink_0())
        .child(div().flex_1().child(text))
}

fn empty_state(icon: IconName, title: &str, text: &str) -> impl IntoElement {
    v_flex()
        .items_center()
        .justify_center()
        .gap_2()
        .py_16()
        .px_8()
        .child(
            div()
                .size(px(52.))
                .rounded_full()
                .flex()
                .items_center()
                .justify_center()
                .bg(c(theme::ELEVATED))
                .child(Icon::new(icon).size_6().text_color(c(theme::SUBTLE))),
        )
        .child(div().text_base().font_weight(FontWeight::MEDIUM).child(title.to_string()))
        .child(div().text_sm().text_color(c(theme::MUTED)).text_center().max_w(px(380.)).child(text.to_string()))
}

fn check(
    id: &'static str,
    text: &'static str,
    value: bool,
    cx: &mut Context<VmDeploy>,
    set: fn(&mut VmDeploy, bool),
) -> impl IntoElement {
    Checkbox::new(id)
        .checked(value)
        .label(text)
        .on_click(cx.listener(move |this, checked: &bool, _, cx| {
            set(this, *checked);
            cx.notify();
        }))
}

// ---------------------------------------------------------------- Hilfsfunktionen

/// Liest neue Zeilen aus den build.log-Dateien laufender Template-Builds.
fn tail_build_logs(templates: &[Template], tails: &mut HashMap<String, u64>, tx: &Sender<Msg>) {
    for t in templates {
        let building = t.is_building();
        if !building && !tails.contains_key(&t.name) {
            continue;
        }
        let path = Path::new(&t.folder).join("build.log");
        let Ok(mut f) = std::fs::File::open(&path) else { continue };
        let len = f.metadata().map(|m| m.len()).unwrap_or(0);
        let pos = *tails.entry(t.name.clone()).or_insert_with(|| len.saturating_sub(4000));
        if len > pos && f.seek(SeekFrom::Start(pos)).is_ok() {
            let mut buf = Vec::new();
            if f.read_to_end(&mut buf).is_ok() {
                tails.insert(t.name.clone(), pos + buf.len() as u64);
                let text = String::from_utf8_lossy(&buf);
                for line in text.lines() {
                    let line = line.trim_start_matches('\u{feff}').trim();
                    if !line.is_empty() {
                        let _ = tx.send(Msg::Log(format!("[{}] {line}", t.name)));
                    }
                }
            }
        }
        if !building {
            tails.remove(&t.name);
        }
    }
}

/// Heutiges Datum als JJJJMMTT (ohne zusätzliche Abhängigkeit).
fn chrono_like_today() -> String {
    let secs = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_secs() as i64)
        .unwrap_or(0);
    let days = secs.div_euclid(86_400);
    // Algorithmus nach Howard Hinnant (civil_from_days)
    let z = days + 719_468;
    let era = z.div_euclid(146_097);
    let doe = z - era * 146_097;
    let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365;
    let y = yoe + era * 400;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let d = doy - (153 * mp + 2) / 5 + 1;
    let m = if mp < 10 { mp + 3 } else { mp - 9 };
    let y = if m <= 2 { y + 1 } else { y };
    format!("{y:04}{m:02}{d:02}")
}
