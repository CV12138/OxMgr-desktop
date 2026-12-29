#![windows_subsystem = "windows"]
#![allow(dead_code)]
mod desktop;

include!("../upstream/src/modules.rs");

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
