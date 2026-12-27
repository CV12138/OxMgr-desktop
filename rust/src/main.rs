#![windows_subsystem = "windows"]
#![allow(dead_code)]
mod bundle;
mod cgroup;
mod cli;
mod commands;
mod config;
mod daemon;
#[path = "../../src/desktop/mod.rs"]
mod desktop;
mod ecosystem;
mod env_expand;
mod errors;
mod events;
mod hash;
mod history;
mod ipc;
mod js_config;
mod logging;
mod notify;
mod oxfile;
mod process;
mod process_manager;
mod schedule;
mod storage;
mod ui;

fn main() {
    let args = std::env::args().skip(1).collect::<Vec<_>>();
    if let Err(error) = desktop::run(&args) {
        if args.is_empty() {
            desktop::show_error(&format!("{error:#}"));
        }
        eprintln!("{error:#}");
        std::process::exit(1);
    }
}
