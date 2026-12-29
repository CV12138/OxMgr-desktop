use std::process::Command;

fn prepare_dashboard() {
    for path in [
        "prepare.mjs",
        "package.json",
        "package-lock.json",
        "tsconfig.json",
        "vite.config.ts",
        "index.html",
        "src",
        "public",
        "dist/index.html",
        "dist/assets/app.js",
        "dist/assets/app.css",
        "dist/favicon.svg",
        "node_modules/.oxmgr-dashboard",
    ] {
        println!("cargo:rerun-if-changed=web/{path}");
    }

    let status = Command::new("node")
        .arg("web/prepare.mjs")
        .status()
        .expect("无法运行 node，请安装 Node.js 22.12 或更新的 22.x 和 npm 并检查 PATH");
    assert!(
        status.success(),
        "面板构建失败，请检查 Node.js、npm 和上面的错误信息"
    );
}

fn main() {
    prepare_dashboard();
    println!("cargo:rerun-if-changed=Cargo.toml");
    let manifest: toml::Table = include_str!("Cargo.toml").parse().expect("Cargo.toml");
    let version = manifest["package"]["metadata"]["oxmgr"]["version"]
        .as_str()
        .expect("package.metadata.oxmgr.version");
    println!("cargo:rustc-env=OXMGR_BUILD_VERSION={version}");
}
