//! hw-detect — probe the phone's hardware and say what the session should use.
//!
//!   hw-detect                 human readable report
//!   hw-detect --export        shell assignments for eval
//!   hw-detect --json          machine readable
//!   hw-detect --dpi           just the DPI, for the desktop scaler
//!   hw-detect --mask          just the CPU mask, in hex
//!   hw-detect --apply         pin this process (and everything it starts)

use kali_core::hw_detect;

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let has = |flag: &str| args.iter().any(|a| a == flag);

    if has("--help") || has("-h") {
        println!("usage: hw-detect [--export|--json|--dpi|--mask|--apply]");
        return;
    }

    let report = hw_detect::probe();

    if has("--export") {
        print!("{}", report.to_export());
        return;
    }
    if has("--json") {
        println!("{}", report.to_json());
        return;
    }
    if has("--dpi") {
        println!("{}", report.display.dpi);
        return;
    }
    if has("--mask") {
        println!("{}", report.mask_hex());
        return;
    }
    if has("--apply") {
        match hw_detect::apply_affinity(report.mask) {
            Ok(()) => println!(
                "hw-detect: pinned to {} ({})",
                report.mask_hex(),
                report.mask_label
            ),
            Err(e) => eprintln!("hw-detect: {e}"),
        }
        return;
    }

    println!("cpu");
    for cluster in &report.clusters {
        println!(
            "  {:<10} {:<8} {}",
            cluster.label(),
            format!("0x{:02x}", cluster.mask()),
            cluster
                .max_khz
                .map(|k| format!("{:.2} GHz", k as f64 / 1_000_000.0))
                .unwrap_or_else(|| "clock unknown".to_string())
        );
    }
    println!(
        "  chosen     {} ({}) = {} cores",
        report.mask_hex(),
        report.mask_label,
        report.mask.count_ones()
    );
    println!("memory");
    println!(
        "  {} MB total, {} MB available, {} MB swap",
        report.memory.total_mb, report.memory.available_mb, report.memory.swap_total_mb
    );
    println!("display");
    println!(
        "  {}x{} at {} dpi ({})",
        report.display.width, report.display.height, report.display.dpi, report.display.source
    );
    println!("graphics");
    println!(
        "  {} / {} / {} (vulkan: {}, gles: {})",
        report.gpu.device, report.gpu.driver, report.gpu.renderer, report.gpu.vulkan, report.gpu.gles
    );
    println!("audio");
    println!("  {}", report.audio);
    println!("storage");
    println!("  {} MB free on /", report.storage_free_mb);
    if let Some(b) = report.battery_percent {
        println!("battery");
        println!("  {b}%");
    }
    if !report.network.is_empty() {
        println!("network");
        println!("  {}", report.network.join(", "));
    }
    if !report.notes.is_empty() {
        println!("notes");
        for note in &report.notes {
            println!("  {note}");
        }
    }
}
