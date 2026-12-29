fn main() {
    println!("cargo:rerun-if-changed=Cargo.toml");
    let manifest: toml::Table = include_str!("Cargo.toml").parse().expect("Cargo.toml");
    let version = manifest["package"]["metadata"]["oxmgr"]["version"]
        .as_str()
        .expect("package.metadata.oxmgr.version");
    println!("cargo:rustc-env=OXMGR_BUILD_VERSION={version}");
}
