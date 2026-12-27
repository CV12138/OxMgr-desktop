fn main() {
    println!("cargo:rerun-if-changed=upstream.json");
    let pin: serde_json::Value = serde_json::from_str(include_str!("upstream.json")).unwrap();
    println!(
        "cargo:rustc-env=OXMGR_BUILD_VERSION={}",
        pin["version"].as_str().unwrap()
    );
}
