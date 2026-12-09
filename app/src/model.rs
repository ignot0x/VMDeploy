//! Datenmodell, wie es das PowerShell-Backend liefert.

use serde::Deserialize;
use serde::de::DeserializeOwned;
use serde_json::Value;

/// PowerShell rollt Arrays mit einem Element aus und liefert für leere Arrays `null`.
/// Diese Funktion akzeptiert daher `null`, ein Objekt oder ein Array.
pub fn as_vec<T: DeserializeOwned>(v: Value) -> Vec<T> {
    match v {
        Value::Null => vec![],
        Value::Array(items) => items.into_iter().filter_map(|i| serde_json::from_value(i).ok()).collect(),
        other => serde_json::from_value(other).map(|x| vec![x]).unwrap_or_default(),
    }
}

#[derive(Debug, Clone, Default, Deserialize)]
#[serde(rename_all = "PascalCase", default)]
pub struct DeployDefaults {
    #[serde(rename = "CPU")]
    pub cpu: u32,
    #[serde(rename = "MemoryGB")]
    pub memory_gb: u32,
    pub dynamic_memory: bool,
    pub user_name: String,
    pub password: String,
    pub auto_logon: bool,
    pub linked_clone: bool,
    pub start_after_deploy: bool,
    pub open_console: bool,
    pub checkpoint_when_ready: bool,
}

#[derive(Debug, Clone, Default, Deserialize)]
#[serde(rename_all = "PascalCase", default)]
pub struct Config {
    pub iso_folder: String,
    pub data_root: String,
    pub deploy: DeployDefaults,
}

#[derive(Debug, Clone, Default, Deserialize)]
#[serde(rename_all = "PascalCase", default)]
pub struct HostInfo {
    pub logical_processors: u32,
    #[serde(rename = "MemoryGB")]
    pub memory_gb: u32,
    pub computer_name: String,
}

#[derive(Debug, Clone, Default, Deserialize, PartialEq)]
#[serde(rename_all = "PascalCase", default)]
pub struct Vm {
    pub name: String,
    pub status: String,
    pub state: String,
    #[serde(rename = "CPU")]
    pub cpu: u32,
    #[serde(rename = "RAM")]
    pub ram: String,
    #[serde(rename = "IP")]
    pub ip: String,
    pub uptime: String,
    pub template: String,
    pub user: String,
    pub checkpoints: u32,
    pub created: String,
    pub managed: bool,
}

impl Vm {
    pub fn is_running(&self) -> bool {
        self.state == "Running"
    }
}

#[derive(Debug, Clone, Default, Deserialize, PartialEq)]
#[serde(rename_all = "PascalCase", default)]
pub struct Template {
    pub name: String,
    pub status: String,
    pub phase: String,
    pub edition: String,
    pub language: String,
    #[serde(rename = "SizeGB")]
    pub size_gb: f64,
    pub created: String,
    pub folder: String,
    #[serde(rename = "BuildVM")]
    pub build_vm: String,
    pub error: String,
}

impl Template {
    pub fn is_ready(&self) -> bool {
        self.status == "Ready"
    }
    pub fn is_building(&self) -> bool {
        self.status == "Building"
    }
}

#[derive(Debug, Clone, Default, Deserialize, PartialEq)]
#[serde(rename_all = "PascalCase", default)]
pub struct Iso {
    pub name: String,
    pub full_name: String,
    #[serde(rename = "SizeGB")]
    pub size_gb: f64,
}

#[derive(Debug, Clone, Default, Deserialize, PartialEq)]
#[serde(rename_all = "PascalCase", default)]
pub struct Edition {
    pub index: u32,
    pub name: String,
    pub architecture: String,
    pub language: String,
}

impl Edition {
    pub fn display(&self) -> String {
        format!("{}  ·  {} · {}", self.name, self.architecture, self.language)
    }
}

#[derive(Debug, Clone, Default, Deserialize)]
#[serde(rename_all = "PascalCase", default)]
pub struct ScriptCounts {
    pub template: u32,
    pub post_deploy: u32,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Level {
    Info,
    Ok,
    Warn,
    Error,
}

impl Level {
    pub fn from_line(line: &str) -> Level {
        if line.contains("[ERROR]") {
            Level::Error
        } else if line.contains("[WARN]") {
            Level::Warn
        } else if line.contains("[OK]") {
            Level::Ok
        } else {
            Level::Info
        }
    }
}
