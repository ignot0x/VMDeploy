//! Anbindung an das PowerShell-Backend (Backend.ps1 + VMDeploy.psm1).
//!
//! * `Backend::query` spricht mit einem dauerhaft laufenden PowerShell-Prozess
//!   (`Backend.ps1 -Server`) über JSON-Zeilen auf stdin/stdout. Für schnelle Abfragen.
//! * `run_op` startet für lange Vorgänge (Deploy, VM-Aktionen, ...) einen eigenen
//!   Prozess und streamt dessen Log-Zeilen.

use std::io::{BufRead, BufReader, Write};
use std::os::windows::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::{Child, ChildStdin, ChildStdout, Command, Stdio};
use std::sync::Mutex;

use anyhow::{Context as _, Result, anyhow, bail};
use serde_json::{Value, json};

const CREATE_NO_WINDOW: u32 = 0x0800_0000;

fn powershell() -> PathBuf {
    let sys = std::env::var("SystemRoot").unwrap_or_else(|_| r"C:\Windows".into());
    Path::new(&sys).join(r"System32\WindowsPowerShell\v1.0\powershell.exe")
}

struct ServerProc {
    child: Child,
    stdin: ChildStdin,
    stdout: BufReader<ChildStdout>,
    next_id: u64,
}

pub struct Backend {
    root: PathBuf,
    server: Mutex<Option<ServerProc>>,
}

impl Backend {
    pub fn new(root: PathBuf) -> Self {
        Self { root, server: Mutex::new(None) }
    }

    pub fn root(&self) -> &Path {
        &self.root
    }

    fn script(&self) -> PathBuf {
        self.root.join("Backend.ps1")
    }

    fn start_server(&self) -> Result<ServerProc> {
        let mut child = Command::new(powershell())
            .args(["-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File"])
            .arg(self.script())
            .arg("-Server")
            .current_dir(&self.root)
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::null())
            .creation_flags(CREATE_NO_WINDOW)
            .spawn()
            .context("PowerShell-Backend konnte nicht gestartet werden")?;
        let stdin = child.stdin.take().unwrap();
        let stdout = BufReader::new(child.stdout.take().unwrap());
        Ok(ServerProc { child, stdin, stdout, next_id: 1 })
    }

    /// Blockierende Abfrage. Nur aus Hintergrund-Threads aufrufen.
    pub fn query(&self, cmd: &str, args: Value) -> Result<Value> {
        let mut guard = self.server.lock().unwrap();
        for attempt in 0..2 {
            if guard.is_none() {
                *guard = Some(self.start_server()?);
            }
            let srv = guard.as_mut().unwrap();
            let id = srv.next_id;
            srv.next_id += 1;
            let req = json!({ "id": id, "cmd": cmd, "args": args });
            let sent = writeln!(srv.stdin, "{req}").and_then(|_| srv.stdin.flush());
            if sent.is_err() {
                let _ = srv.child.kill();
                *guard = None;
                if attempt == 0 { continue; }
                bail!("Backend nicht erreichbar");
            }
            loop {
                let mut line = String::new();
                let n = srv.stdout.read_line(&mut line).unwrap_or(0);
                if n == 0 {
                    let _ = srv.child.kill();
                    *guard = None;
                    break;
                }
                let line = line.trim_start_matches('\u{feff}').trim();
                let Ok(resp) = serde_json::from_str::<Value>(line) else { continue };
                if resp.get("id").and_then(Value::as_u64) != Some(id) {
                    continue;
                }
                if resp.get("ok").and_then(Value::as_bool) == Some(true) {
                    return Ok(resp.get("data").cloned().unwrap_or(Value::Null));
                }
                let err = resp.get("error").and_then(Value::as_str).unwrap_or("Unbekannter Fehler");
                return Err(anyhow!("{err}"));
            }
            if attempt == 1 {
                bail!("Backend wurde unerwartet beendet");
            }
        }
        bail!("Backend nicht erreichbar")
    }

    /// Startet einen langen Vorgang als eigenen Prozess. `on_line` erhält jede Log-Zeile.
    /// Rückgabe: Ergebnis (JSON) oder Fehlertext.
    pub fn run_op(&self, op: &str, args: Value, mut on_line: impl FnMut(String)) -> Result<Value> {
        use base64_lite::encode;
        let b64 = encode(args.to_string().as_bytes());
        let mut child = Command::new(powershell())
            .args(["-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File"])
            .arg(self.script())
            .args(["-Op", op, "-ArgsBase64", &b64])
            .current_dir(&self.root)
            .stdin(Stdio::null())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .creation_flags(CREATE_NO_WINDOW)
            .spawn()
            .context("PowerShell konnte nicht gestartet werden")?;
        let stdout = BufReader::new(child.stdout.take().unwrap());
        let mut result: Option<Result<Value>> = None;
        for line in stdout.lines() {
            let Ok(line) = line else { break };
            let line = line.trim_start_matches('\u{feff}').trim_end().to_string();
            if let Some(rest) = line.strip_prefix("@@RESULT ") {
                result = Some(serde_json::from_str(rest).map_err(|e| anyhow!("{e}")));
            } else if let Some(rest) = line.strip_prefix("@@ERROR ") {
                result = Some(Err(anyhow!("{rest}")));
            } else if !line.trim().is_empty() {
                on_line(line);
            }
        }
        let mut stderr = String::new();
        if let Some(mut e) = child.stderr.take() {
            use std::io::Read;
            let _ = e.read_to_string(&mut stderr);
        }
        let _ = child.wait();
        match result {
            Some(r) => r,
            None => Err(anyhow!(
                "Vorgang ohne Ergebnis beendet. {}",
                stderr.lines().filter(|l| !l.trim().is_empty()).take(3).collect::<Vec<_>>().join(" ")
            )),
        }
    }
}

impl Drop for Backend {
    fn drop(&mut self) {
        if let Ok(mut g) = self.server.lock() {
            if let Some(mut s) = g.take() {
                let _ = s.child.kill();
            }
        }
    }
}

/// Minimaler Base64-Encoder (Standard-Alphabet), um keine weitere Abhängigkeit zu brauchen.
mod base64_lite {
    const T: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    pub fn encode(input: &[u8]) -> String {
        let mut out = String::with_capacity(input.len().div_ceil(3) * 4);
        for chunk in input.chunks(3) {
            let b = [chunk[0], *chunk.get(1).unwrap_or(&0), *chunk.get(2).unwrap_or(&0)];
            let n = ((b[0] as u32) << 16) | ((b[1] as u32) << 8) | b[2] as u32;
            out.push(T[(n >> 18) as usize & 63] as char);
            out.push(T[(n >> 12) as usize & 63] as char);
            out.push(if chunk.len() > 1 { T[(n >> 6) as usize & 63] as char } else { '=' });
            out.push(if chunk.len() > 2 { T[n as usize & 63] as char } else { '=' });
        }
        out
    }
}
