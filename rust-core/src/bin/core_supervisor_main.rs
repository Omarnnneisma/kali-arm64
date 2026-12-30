//! core-supervisor — run the desktop session and keep it alive.
//!
//!   core-supervisor --display :0 -- xfce4-session
//!   core-supervisor --mask 0xf0 -- xfce4-session
//!   core-supervisor --no-audio -- xfce4-session

use std::time::Duration;

use kali_core::hw_detect;
use kali_core::supervisor::Supervisor;

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let mut display: Option<String> = None;
    let mut mask: Option<u64> = None;
    let mut audio = true;
    let mut restarts = 5u32;
    let mut command: Vec<String> = Vec::new();

    let mut i = 0;
    while i < args.len() {
        match args[i].as_str() {
            "--display" => {
                display = args.get(i + 1).cloned();
                i += 2;
            }
            "--mask" => {
                if let Some(v) = args.get(i + 1) {
                    let v = v.trim_start_matches("0x");
                    mask = u64::from_str_radix(v, 16).ok();
                }
                i += 2;
            }
            "--restarts" => {
                restarts = args
                    .get(i + 1)
                    .and_then(|v| v.parse().ok())
                    .unwrap_or(restarts);
                i += 2;
            }
            "--no-audio" => {
                audio = false;
                i += 1;
            }
            "--" => {
                command = args[i + 1..].to_vec();
                break;
            }
            "-h" | "--help" => {
                println!("usage: core-supervisor [--display :0] [--mask 0xf0] [--no-audio] [--restarts N] -- <command>");
                return;
            }
            other => {
                // Anything that is not one of our flags starts the command.
                command = args[i..].to_vec();
                let _ = other;
                break;
            }
        }
    }

    if command.is_empty() {
        command = vec!["xfce4-session".to_string()];
    }

    let mut sup = Supervisor::new(command);
    sup.display = display
        .or_else(|| std::env::var("DISPLAY").ok())
        .unwrap_or_else(|| ":0".to_string());
    sup.mask = mask.or_else(|| Some(hw_detect::probe().mask));
    sup.audio = audio;
    sup.max_restarts = restarts;
    sup.restart_delay = Duration::from_secs(2);

    std::process::exit(sup.run());
}
