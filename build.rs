fn main() {
    println!("cargo:rerun-if-changed=upstream.json");
    println!("cargo:rerun-if-changed=upstream/src/modules.rs");
    assert!(
        std::path::Path::new("upstream/src/modules.rs").is_file(),
        "Run 'pwsh -NoProfile -File ./build.ps1 -PrepareOnly' from the repository root first"
    );
    let pin: serde_json::Value = serde_json::from_str(include_str!("upstream.json")).unwrap();
    println!(
        "cargo:rustc-env=OXMGR_BUILD_VERSION={}",
        pin["version"].as_str().unwrap()
    );
}
