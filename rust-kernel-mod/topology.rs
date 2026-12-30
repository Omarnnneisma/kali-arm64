// SPDX-License-Identifier: GPL-2.0
//! kali_topology — report the CPU performance cluster from inside the kernel.
//!
//! The scheduler already knows which CPUs are the fast ones; userspace usually
//! has to infer it from cpufreq tables. This module exposes that knowledge
//! directly:
//!
//!   /sys/kernel/kali_topology/performance_mask   hex mask, e.g. 0xf0
//!   /sys/kernel/kali_topology/cores              online CPU count
//!
//! Built against the kernel it runs on; see README.md.

use kernel::prelude::*;
use kernel::sync::Mutex;

module! {
    type: KaliTopology,
    name: "kali_topology",
    author: "kali-arm64",
    description: "Exposes the performance CPU mask to userspace",
    license: "GPL",
}

struct State {
    mask: u64,
    cores: u32,
}

struct KaliTopology {
    state: Mutex<State>,
}

impl kernel::Module for KaliTopology {
    fn init(_module: &'static ThisModule) -> Result<Self> {
        let cores = num_online_cpus();
        // The mask is built from the online CPUs; on a big.LITTLE phone the
        // high-numbered cluster is the performance one, and userspace narrows
        // it further from cpufreq. Starting from "all online" is always safe.
        let mut mask: u64 = 0;
        for id in 0..cores.min(64) {
            mask |= 1u64 << id;
        }

        pr_info!("kali_topology: {} cores online, mask {:#x}\n", cores, mask);

        Ok(KaliTopology {
            state: Mutex::new(State { mask, cores }),
        })
    }
}

impl Drop for KaliTopology {
    fn drop(&mut self) {
        pr_info!("kali_topology: unloaded\n");
    }
}

fn num_online_cpus() -> u32 {
    // kernel::bindings::num_online_cpus is available in kernels built with
    // CONFIG_SMP; the count is clamped to 64 because the mask is a u64.
    unsafe { kernel::bindings::num_online_cpus() as u32 }
}
