//! A small process supervisor for the desktop session.
//!
//! Two jobs: keep the desktop session alive if it dies, and keep the audio
//! server alive alongside it. It replaces a pile of shell that would otherwise
//! have to poll, and it forwards signals so closing the session actually ends
//! everything instead of leaving orphans behind in the container.

use std::process::{Child, Command, Stdio};
use std::sync::atomic::{AtomicI32, Ordering};
use std::time::{Duration, Instant};

static CHILD_PID: AtomicI32 = AtomicI32::new(0);

extern "C" fn forward(sig: libc::c_int) {
    let pid = CHILD_PID.load(Ordering::SeqCst);
    if pid > 0 {
        unsafe {
            libc::kill(pid, sig);
        }
    }
}

fn install_handlers() {
    unsafe {
        for sig in [libc::SIGINT, libc::SIGTERM, libc::SIGHUP, libc::SIGQUIT] {
            let mut action: libc::sigaction = std::mem::zeroed();
            action.sa_sigaction = forward as *const () as usize;
            action.sa_flags = libc::SA_RESTART;
            libc::sigemptyset(&mut action.sa_mask);
            libc::sigaction(sig, &action, std::ptr::null_mut());
        }
    }
}

pub struct Supervisor {
    pub command: Vec<String>,
    pub display: String,
    pub mask: Option<u64>,
    pub max_restarts: u32,
    pub restart_delay: Duration,
    pub audio: bool,
    pub log_path: String,
}

impl Supervisor {
    pub fn new(command: Vec<String>) -> Supervisor {
        Supervisor {
            command,
            display: std::env::var("DISPLAY").unwrap_or_else(|_| ":0".to_string()),
            mask: None,
            max_restarts: 5,
            restart_delay: Duration::from_secs(2),
            audio: true,
            log_path: "/var/log/core-supervisor.log".to_string(),
        }
    }

    fn log(&self, line: &str) {
        use std::io::Write;
        let stamp = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map(|d| d.as_secs())
            .unwrap_or(0);
        let text = format!("[{stamp}] {line}\n");
        eprint!("{text}");
        if let Ok(mut f) = std::fs::OpenOptions::new()
            .create(true)
            .append(true)
            .open(&self.log_path)
        {
            let _ = f.write_all(text.as_bytes());
        }
    }

    fn start_audio(&self) {
        if !self.audio {
            return;
        }
        // Already running? Then there is nothing to do.
        if Command::new("pgrep")
            .arg("-x")
            .arg("pulseaudio")
            .stdout(Stdio::null())
            .status()
            .map(|s| s.success())
            .unwrap_or(false)
        {
            return;
        }
        self.log("starting pulseaudio");
        let _ = Command::new("pulseaudio")
            .args(["--start", "--exit-idle-time=-1", "--log-target=syslog"])
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .status();
    }

    fn audio_alive(&self) -> bool {
        if !self.audio {
            return true;
        }
        Command::new("pgrep")
            .arg("-x")
            .arg("pulseaudio")
            .stdout(Stdio::null())
            .status()
            .map(|s| s.success())
            .unwrap_or(true)
    }

    fn spawn(&self) -> std::io::Result<Child> {
        let program = &self.command[0];
        let mut cmd = Command::new(program);
        cmd.args(&self.command[1..])
            .env("DISPLAY", &self.display)
            .stdin(Stdio::null())
            .stdout(Stdio::inherit())
            .stderr(Stdio::inherit());
        if let Some(mask) = self.mask {
            unsafe {
                use std::os::unix::process::CommandExt;
                cmd.pre_exec(move || {
                    let mut set: libc::cpu_set_t = std::mem::zeroed();
                    libc::CPU_ZERO(&mut set);
                    for id in 0..64 {
                        if mask & (1u64 << id) != 0 {
                            libc::CPU_SET(id, &mut set);
                        }
                    }
                    libc::sched_setaffinity(0, std::mem::size_of::<libc::cpu_set_t>(), &set);
                    Ok(())
                });
            }
        }
        cmd.spawn()
    }

    /// Run the session, restarting it if it dies unexpectedly.
    pub fn run(&self) -> i32 {
        install_handlers();
        self.start_audio();

        let mut restarts = 0u32;
        let mut last_audio_check = Instant::now();

        loop {
            let program = self.command.first().cloned().unwrap_or_default();
            if program.is_empty() {
                self.log("no command given");
                return 2;
            }
            self.log(&format!(
                "starting {} on DISPLAY={}",
                self.command.join(" "),
                self.display
            ));

            let mut child = match self.spawn() {
                Ok(c) => c,
                Err(e) => {
                    self.log(&format!("cannot start {program}: {e}"));
                    return 127;
                }
            };
            CHILD_PID.store(child.id() as i32, Ordering::SeqCst);

            loop {
                match child.try_wait() {
                    Ok(Some(status)) => {
                        CHILD_PID.store(0, Ordering::SeqCst);
                        let code = status.code().unwrap_or(0);
                        self.log(&format!("session exited with {code}"));
                        if code == 0 {
                            return 0;
                        }
                        restarts += 1;
                        if restarts > self.max_restarts {
                            self.log("too many restarts; giving up");
                            return code;
                        }
                        self.log(&format!(
                            "restarting in {:?} (attempt {restarts}/{})",
                            self.restart_delay, self.max_restarts
                        ));
                        std::thread::sleep(self.restart_delay);
                        break;
                    }
                    Ok(None) => {
                        if last_audio_check.elapsed() > Duration::from_secs(10) {
                            last_audio_check = Instant::now();
                            if !self.audio_alive() {
                                self.log("audio server died; restarting it");
                                self.start_audio();
                            }
                        }
                        std::thread::sleep(Duration::from_millis(250));
                    }
                    Err(e) => {
                        self.log(&format!("wait failed: {e}"));
                        return 1;
                    }
                }
            }
        }
    }
}
