//! Hardware detection for a phone running a Linux rootfs.
//!
//! Everything here is read from `/proc`, `/sys` and the environment: no root,
//! no vendor libraries, no assumptions about which phone it is. The output is
//! used by `start-desktop.sh` to pick an affinity mask, a DPI and a rendering
//! path before the desktop starts.

use std::collections::BTreeMap;
use std::fmt::Write as _;
use std::path::{Path, PathBuf};

pub const SYSFS_CPU: &str = "/sys/devices/system/cpu";
pub const PROC_CPUINFO: &str = "/proc/cpuinfo";
pub const PROC_MEMINFO: &str = "/proc/meminfo";

#[derive(Debug, Clone)]
pub struct Cpu {
    pub id: usize,
    pub max_khz: Option<u64>,
    pub capacity: Option<u32>,
    pub part_name: Option<String>,
}

#[derive(Debug, Clone)]
pub struct Cluster {
    pub start: usize,
    pub end: usize,
    pub max_khz: Option<u64>,
    pub part_name: Option<String>,
}

impl Cluster {
    pub fn mask(&self) -> u64 {
        let mut m = 0u64;
        for id in self.start..=self.end {
            if id < 64 {
                m |= 1u64 << id;
            }
        }
        m
    }

    pub fn label(&self) -> String {
        if self.start == self.end {
            format!("cpu{}", self.start)
        } else {
            format!("cpu{}-{}", self.start, self.end)
        }
    }
}

#[derive(Debug, Clone)]
pub struct Memory {
    pub total_mb: u64,
    pub available_mb: u64,
    pub swap_total_mb: u64,
}

#[derive(Debug, Clone)]
pub struct Display {
    pub width: u32,
    pub height: u32,
    pub dpi: u32,
    pub source: String,
}

#[derive(Debug, Clone)]
pub struct Gpu {
    pub device: String,
    pub driver: String,
    pub renderer: String,
    pub vulkan: bool,
    pub gles: bool,
}

#[derive(Debug, Clone)]
pub struct Report {
    pub cpus: Vec<Cpu>,
    pub clusters: Vec<Cluster>,
    pub mask: u64,
    pub mask_label: String,
    pub memory: Memory,
    pub display: Display,
    pub gpu: Gpu,
    pub audio: String,
    pub storage_free_mb: u64,
    pub battery_percent: Option<u32>,
    pub network: Vec<String>,
    pub notes: Vec<String>,
}

impl Report {
    pub fn mask_hex(&self) -> String {
        format!("0x{:02x}", self.mask)
    }
}

fn read_trim(path: &Path) -> Option<String> {
    std::fs::read_to_string(path)
        .ok()
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty())
}

fn read_u64(path: &Path) -> Option<u64> {
    read_trim(path).and_then(|s| s.parse().ok())
}

fn part_name(part: u32) -> Option<&'static str> {
    Some(match part {
        0xd03 => "Cortex-A53",
        0xd04 => "Cortex-A35",
        0xd05 => "Cortex-A55",
        0xd07 => "Cortex-A57",
        0xd08 => "Cortex-A72",
        0xd0a => "Cortex-A75",
        0xd0b => "Cortex-A76",
        0xd0d => "Cortex-A77",
        0xd41 => "Cortex-A78",
        0xd42 => "Cortex-A78AE",
        0xd44 => "Cortex-X1",
        0xd46 => "Cortex-A510",
        0xd47 => "Cortex-A710",
        0xd48 => "Cortex-X2",
        0xd4d => "Cortex-A715",
        0xd4e => "Cortex-X3",
        0xd81 => "Cortex-A720",
        0xd85 => "Cortex-X4",
        _ => return None,
    })
}

fn cpuinfo_parts(path: &Path) -> BTreeMap<usize, u32> {
    let mut map = BTreeMap::new();
    let Ok(text) = std::fs::read_to_string(path) else {
        return map;
    };
    let mut current = None;
    for line in text.lines() {
        let line = line.trim();
        if let Some(rest) = line.strip_prefix("processor") {
            current = rest.split(':').nth(1).and_then(|v| v.trim().parse().ok());
        } else if let Some(rest) = line.strip_prefix("CPU part") {
            if let (Some(id), Some(v)) = (current, rest.split(':').nth(1)) {
                if let Ok(part) = u32::from_str_radix(v.trim().trim_start_matches("0x"), 16) {
                    map.insert(id, part);
                }
            }
        }
    }
    map
}

pub fn cpus() -> Vec<Cpu> {
    let parts = cpuinfo_parts(Path::new(PROC_CPUINFO));
    let mut out = Vec::new();
    for id in 0..64usize {
        let dir = PathBuf::from(SYSFS_CPU).join(format!("cpu{id}"));
        if !dir.exists() {
            continue;
        }
        let max_khz = read_u64(&dir.join("cpufreq/cpuinfo_max_freq"))
            .or_else(|| read_u64(&dir.join("cpufreq/scaling_max_freq")));
        let capacity = read_u64(&dir.join("cpu_capacity")).map(|v| v as u32);
        let part = parts.get(&id).copied();
        out.push(Cpu {
            id,
            max_khz,
            capacity,
            part_name: part.and_then(part_name).map(|s| s.to_string()),
        });
    }
    out
}

pub fn clusters(cpus: &[Cpu]) -> Vec<Cluster> {
    let mut out: Vec<Cluster> = Vec::new();
    for cpu in cpus {
        match out.last_mut() {
            Some(last)
                if last.max_khz == cpu.max_khz && last.part_name == cpu.part_name =>
            {
                last.end = cpu.id;
            }
            _ => out.push(Cluster {
                start: cpu.id,
                end: cpu.id,
                max_khz: cpu.max_khz,
                part_name: cpu.part_name.clone(),
            }),
        }
    }
    out
}

/// The mask the desktop, Wine and compilers should run on: the fastest cluster.
pub fn performance_mask(_cpus: &[Cpu], clusters: &[Cluster]) -> (u64, String) {
    if clusters.is_empty() {
        return (0xff, "cpu0-7".to_string());
    }
    if clusters.len() == 1 {
        let c = &clusters[0];
        return (c.mask(), c.label());
    }
    let best = clusters
        .iter()
        .max_by_key(|c| (c.max_khz.unwrap_or(0), c.max_khz.is_some() as u8))
        .unwrap();
    let label = match &best.part_name {
        Some(name) => format!("{} ({name})", best.label()),
        None => best.label(),
    };
    (best.mask(), label)
}

pub fn memory() -> Memory {
    let mut total = 0;
    let mut available = 0;
    let mut swap_total = 0;
    if let Ok(text) = std::fs::read_to_string(PROC_MEMINFO) {
        for line in text.lines() {
            let mut it = line.split_whitespace();
            let Some(key) = it.next() else { continue };
            let Some(value) = it.next().and_then(|v| v.parse::<u64>().ok()) else {
                continue;
            };
            match key {
                "MemTotal:" => total = value / 1024,
                "MemAvailable:" => available = value / 1024,
                "SwapTotal:" => swap_total = value / 1024,
                _ => {}
            }
        }
    }
    Memory {
        total_mb: total,
        available_mb: available,
        swap_total_mb: swap_total,
    }
}

/// Screen geometry and a DPI that suits it.
///
/// The phone's panel is described by the framebuffer node when the container can
/// see it, and by the X server when one is running. When neither says anything,
/// a sane phone default is used rather than a wrong number.
pub fn display() -> Display {
    if let Ok(out) = std::process::Command::new("xdpyinfo").output() {
        if out.status.success() {
            let text = String::from_utf8_lossy(&out.stdout);
            let mut width = 0u32;
            let mut height = 0u32;
            let mut mm_w = 0u32;
            let mut mm_h = 0u32;
            for line in text.lines() {
                let line = line.trim();
                if let Some(rest) = line.strip_prefix("dimensions:") {
                    // "dimensions:    1080x2400 pixels (71x158 millimeters)"
                    let parts: Vec<&str> = rest.split_whitespace().collect();
                    if let Some(px) = parts.first() {
                        let mut it = px.split('x');
                        width = it.next().and_then(|v| v.parse().ok()).unwrap_or(0);
                        height = it.next().and_then(|v| v.parse().ok()).unwrap_or(0);
                    }
                    for p in parts.iter() {
                        if let Some(inner) = p.trim_start_matches('(').strip_suffix(')') {
                            let mut it = inner.split('x');
                            mm_w = it.next().and_then(|v| v.parse().ok()).unwrap_or(0);
                            mm_h = it.next().and_then(|v| v.parse().ok()).unwrap_or(0);
                        }
                    }
                }
            }
            if width > 0 && height > 0 {
                let dpi = if mm_w > 0 {
                    ((width as f64 / (mm_w as f64 / 25.4)).round() as u32).clamp(96, 320)
                } else if mm_h > 0 {
                    ((height as f64 / (mm_h as f64 / 25.4)).round() as u32).clamp(96, 320)
                } else {
                    scale_dpi(width, height)
                };
                return Display {
                    width,
                    height,
                    dpi,
                    source: "xdpyinfo".to_string(),
                };
            }
        }
    }

    if let Some(size) = read_trim(&PathBuf::from("/sys/class/graphics/fb0/virtual_size")) {
        let mut it = size.split(',');
        let width: u32 = it.next().and_then(|v| v.trim().parse().ok()).unwrap_or(0);
        let height: u32 = it.next().and_then(|v| v.trim().parse().ok()).unwrap_or(0);
        if width > 0 && height > 0 {
            return Display {
                width,
                height,
                dpi: scale_dpi(width, height),
                source: "framebuffer".to_string(),
            };
        }
    }

    Display {
        width: 1080,
        height: 2400,
        dpi: 240,
        source: "default".to_string(),
    }
}

/// A phone panel at this resolution wants roughly this many dots per inch for
/// the desktop to be readable and not cramped.
fn scale_dpi(width: u32, height: u32) -> u32 {
    let long = width.max(height);
    match long {
        0..=800 => 160,
        801..=1280 => 200,
        1281..=1920 => 240,
        1921..=2560 => 280,
        _ => 320,
    }
}

pub fn gpu() -> Gpu {
    let mut device = "unknown".to_string();
    let mut driver = "unknown".to_string();
    let mut vulkan = false;
    let mut gles = false;

    for (path, name, drv) in [
        ("/dev/mali0", "Mali", "mali"),
        ("/dev/kgsl-3d0", "Adreno", "kgsl"),
        ("/dev/dri/renderD128", "DRM render node", "mesa"),
    ] {
        if Path::new(path).exists() {
            device = name.to_string();
            driver = drv.to_string();
            break;
        }
    }

    if Path::new("/usr/share/vulkan/icd.d").is_dir() {
        if let Ok(rd) = std::fs::read_dir("/usr/share/vulkan/icd.d") {
            let icds: Vec<String> = rd
                .filter_map(|e| e.ok())
                .map(|e| e.file_name().to_string_lossy().to_string())
                .collect();
            vulkan = !icds.is_empty();
            if let Some(name) = icds.iter().find(|n| n.contains("lvp") || n.contains("llvmpipe")) {
                if icds.len() == 1 {
                    driver = format!("software ({name})");
                }
            }
        }
    }

    gles = Path::new("/usr/lib/aarch64-linux-gnu/libGLESv2.so.2").exists()
        || Path::new("/usr/lib/aarch64-linux-gnu/libEGL.so.1").exists();

    let renderer = if vulkan {
        "vulkan".to_string()
    } else if gles {
        "opengl-es".to_string()
    } else {
        "software".to_string()
    };

    Gpu {
        device,
        driver,
        renderer,
        vulkan,
        gles,
    }
}

pub fn audio() -> String {
    let has_snd = Path::new("/dev/snd").is_dir();
    let has_pulse = Path::new("/run/user/0/pulse/native").exists()
        || std::env::var("PULSE_SERVER").is_ok();
    match (has_snd, has_pulse) {
        (true, true) => "pulseaudio (alsa backend present)".to_string(),
        (true, false) => "alsa only".to_string(),
        (false, true) => "pulseaudio (network socket)".to_string(),
        (false, false) => "none detected".to_string(),
    }
}

pub fn storage_free_mb() -> u64 {
    // statvfs on / without pulling in a crate: read /proc/mounts is not enough,
    // so use the block counts the kernel exposes for the root mount.
    unsafe {
        let mut buf: libc::statvfs = std::mem::zeroed();
        let path = std::ffi::CString::new("/").unwrap();
        if libc::statvfs(path.as_ptr(), &mut buf) == 0 {
            let frsize = buf.f_frsize as u64;
            let avail = buf.f_bavail as u64;
            return (frsize * avail) / (1024 * 1024);
        }
    }
    0
}

pub fn battery_percent() -> Option<u32> {
    for supply in ["/sys/class/power_supply/battery", "/sys/class/power_supply/bms"] {
        if let Some(v) = read_u64(&PathBuf::from(supply).join("capacity")) {
            return Some(v as u32);
        }
    }
    None
}

pub fn network() -> Vec<String> {
    let mut out = Vec::new();
    if let Ok(rd) = std::fs::read_dir("/sys/class/net") {
        for entry in rd.filter_map(|e| e.ok()) {
            let name = entry.file_name().to_string_lossy().to_string();
            if name == "lo" {
                continue;
            }
            let state = read_trim(&entry.path().join("operstate")).unwrap_or_default();
            if state == "up" {
                out.push(name);
            }
        }
    }
    out
}

pub fn probe() -> Report {
    let cpus = cpus();
    let clusters = clusters(&cpus);
    let (mask, mask_label) = performance_mask(&cpus, &clusters);
    let mut notes = Vec::new();

    if clusters.len() > 1 {
        notes.push(format!(
            "{} clock domains: {}",
            clusters.len(),
            clusters
                .iter()
                .map(|c| format!(
                    "{}={}",
                    c.label(),
                    c.max_khz
                        .map(|k| format!("{:.2}GHz", k as f64 / 1_000_000.0))
                        .unwrap_or_else(|| "?".into())
                ))
                .collect::<Vec<_>>()
                .join(", ")
        ));
    } else if clusters.len() == 1 {
        notes.push("one clock domain: every core is equal, so all are used".to_string());
    }

    let memory = memory();
    if memory.total_mb > 0 && memory.swap_total_mb == 0 {
        notes.push("no swap: heavy compiles will be memory bound".to_string());
    }

    Report {
        cpus,
        clusters,
        mask,
        mask_label,
        memory,
        display: display(),
        gpu: gpu(),
        audio: audio(),
        storage_free_mb: storage_free_mb(),
        battery_percent: battery_percent(),
        network: network(),
        notes,
    }
}

impl Report {
    /// Shell assignments, so `eval "$(hw-detect --export)"` works.
    pub fn to_export(&self) -> String {
        let mut s = String::new();
        let _ = writeln!(s, "export HW_CPU_MASK=0x{:02x}", self.mask);
        let _ = writeln!(s, "export HW_CPU_MASK_LABEL='{}'", self.mask_label);
        let _ = writeln!(s, "export HW_CORES={}", self.mask.count_ones());
        let _ = writeln!(s, "export HW_MEM_TOTAL_MB={}", self.memory.total_mb);
        let _ = writeln!(s, "export HW_MEM_AVAILABLE_MB={}", self.memory.available_mb);
        let _ = writeln!(s, "export HW_SCREEN={}x{}", self.display.width, self.display.height);
        let _ = writeln!(s, "export HW_DPI={}", self.display.dpi);
        let _ = writeln!(s, "export HW_GPU_DEVICE='{}'", self.gpu.device);
        let _ = writeln!(s, "export HW_GPU_RENDERER='{}'", self.gpu.renderer);
        let _ = writeln!(s, "export HW_AUDIO='{}'", self.audio);
        let _ = writeln!(s, "export HW_STORAGE_FREE_MB={}", self.storage_free_mb);
        if let Some(b) = self.battery_percent {
            let _ = writeln!(s, "export HW_BATTERY_PERCENT={b}");
        }
        if self.gpu.vulkan {
            let _ = writeln!(s, "export MESA_LOADER_DRIVER_OVERRIDE=zink");
        }
        s
    }

    pub fn to_json(&self) -> String {
        let clusters: Vec<String> = self
            .clusters
            .iter()
            .map(|c| {
                format!(
                    "{{\"cpus\":\"{}\",\"mask\":\"0x{:02x}\",\"max_khz\":{},\"part\":\"{}\"}}",
                    c.label(),
                    c.mask(),
                    c.max_khz.unwrap_or(0),
                    c.part_name.clone().unwrap_or_default()
                )
            })
            .collect();
        let net: Vec<String> = self.network.iter().map(|n| format!("\"{n}\"")).collect();
        format!(
            concat!(
                "{{\"cpu\":{{\"mask\":\"{}\",\"label\":\"{}\",\"cores\":{},",
                "\"clusters\":[{}]}},",
                "\"memory\":{{\"total_mb\":{},\"available_mb\":{},\"swap_mb\":{}}},",
                "\"display\":{{\"width\":{},\"height\":{},\"dpi\":{},\"source\":\"{}\"}},",
                "\"gpu\":{{\"device\":\"{}\",\"driver\":\"{}\",\"renderer\":\"{}\",\"vulkan\":{},\"gles\":{}}},",
                "\"audio\":\"{}\",\"storage_free_mb\":{},\"battery_percent\":{},",
                "\"network\":[{}]}}"
            ),
            self.mask_hex(),
            self.mask_label,
            self.mask.count_ones(),
            clusters.join(","),
            self.memory.total_mb,
            self.memory.available_mb,
            self.memory.swap_total_mb,
            self.display.width,
            self.display.height,
            self.display.dpi,
            self.display.source,
            self.gpu.device,
            self.gpu.driver,
            self.gpu.renderer,
            self.gpu.vulkan,
            self.gpu.gles,
            self.audio,
            self.storage_free_mb,
            self.battery_percent.map(|b| b.to_string()).unwrap_or_else(|| "null".into()),
            net.join(",")
        )
    }
}

/// Pin the calling process (and its children) to a mask.
pub fn apply_affinity(mask: u64) -> Result<(), String> {
    if mask == 0 {
        return Err("refusing an empty affinity mask".to_string());
    }
    unsafe {
        let mut set: libc::cpu_set_t = std::mem::zeroed();
        libc::CPU_ZERO(&mut set);
        for id in 0..64 {
            if mask & (1u64 << id) != 0 {
                libc::CPU_SET(id, &mut set);
            }
        }
        if libc::sched_setaffinity(0, std::mem::size_of::<libc::cpu_set_t>(), &set) != 0 {
            return Err(format!(
                "sched_setaffinity failed: {}",
                std::io::Error::last_os_error()
            ));
        }
    }
    Ok(())
}
