use super::lifecycle;
use crate::{
    commands,
    hash::sha256_hex,
    oxfile,
    process::{ManagedProcess, RestartPolicy, StartProcessSpec},
};
use anyhow::{ensure, Context, Result};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::{
    collections::{BTreeMap, HashSet},
    fs,
    io::Write,
    path::Path,
};
use toml_edit::{value, ArrayOfTables, DocumentMut, Item, Table};

pub const FILE: &str = "oxfile.toml";
const DESKTOP_DIR: &str = "${OXMGR_DESKTOP_DIR}";

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct App {
    pub name: String,
    program: String,
    args: String,
    cwd: String,
    env: BTreeMap<String, String>,
    restart_policy: RestartPolicy,
    #[serde(default)]
    namespace: String,
    #[serde(default)]
    start_order: Option<i32>,
    #[serde(default)]
    stop_timeout_secs: Option<u64>,
    #[serde(default)]
    desktop_stop_command: String,
    #[serde(default)]
    allow_force_kill: bool,
    #[serde(default)]
    desktop_port: Option<u16>,
    #[serde(default)]
    schedule: Option<String>,
    #[serde(default)]
    cron_restart: Option<String>,
    #[serde(default)]
    health_cmd: Option<String>,
    #[serde(default)]
    health_interval_secs: Option<u64>,
    #[serde(default)]
    health_timeout_secs: Option<u64>,
    #[serde(default)]
    health_max_failures: Option<u32>,
    #[serde(default)]
    max_restarts: Option<u32>,
    #[serde(default)]
    pending: bool,
}

impl App {
    pub(super) fn same_automation(&self, other: &Self) -> bool {
        self.schedule == other.schedule
            && self.cron_restart == other.cron_restart
            && self.health_cmd == other.health_cmd
    }
}

pub struct Config {
    raw: String,
    doc: DocumentMut,
    pub apps: Vec<App>,
    pub specs: Vec<StartProcessSpec>,
}

pub fn replace(path: &Path, data: &[u8]) -> Result<()> {
    let mut tmp = tempfile::NamedTempFile::new_in(path.parent().context("缺少配置目录")?)?;
    tmp.write_all(data)?;
    tmp.as_file().sync_all()?;
    tmp.persist(path)?;
    Ok(())
}

fn valid_keys<'a>(keys: impl Iterator<Item = &'a String>) -> Result<()> {
    let mut checked = HashSet::new();
    for key in keys {
        ensure!(!lifecycle::reserved(key), "环境变量名由管理器保留");
        ensure!(
            !key.trim().is_empty()
                && !key.contains(['\0', '\r', '\n', '='])
                && checked.insert(key.to_uppercase()),
            "环境变量名无效或重复，请检查大小写"
        );
    }
    Ok(())
}

pub(super) fn valid_name(name: &str) -> Result<()> {
    ensure!(
        !name.eq_ignore_ascii_case("all")
            && !name.starts_with('-')
            && name.bytes().any(|b| !b.is_ascii_digit())
            && name
                .bytes()
                .all(|b| b.is_ascii_alphanumeric() || b == b'-' || b == b'_'),
        "名称可用英文字母、数字、短横线或下划线，不能以短横线开头，不能是 all 或纯数字"
    );
    Ok(())
}

impl Config {
    pub fn read(path: &Path) -> Result<Self> {
        Self::parse(
            path,
            fs::read_to_string(path).context("无法读取 oxfile.toml")?,
        )
    }

    fn parse(path: &Path, raw: String) -> Result<Self> {
        let text = raw.trim_start_matches('\u{feff}');
        let doc = text.parse::<DocumentMut>().map_err(|e| {
            let line = e
                .span()
                .map(|span| text[..span.start].lines().count().max(1))
                .unwrap_or(1);
            anyhow::anyhow!("oxfile.toml 第 {line} 行附近存在语法错误")
        })?;
        ensure!(
            doc.get("version").and_then(Item::as_integer) == Some(1),
            "oxfile.toml 需要 version = 1"
        );
        ensure!(
            doc.iter()
                .all(|(k, _)| matches!(k, "version" | "defaults" | "apps")),
            "oxfile.toml 顶层只支持 version、defaults 和 apps"
        );
        if let Some(timeout) = doc.get("defaults").and_then(|d| d.get("stop_timeout_secs")) {
            ensure!(
                timeout.as_integer().is_some_and(|s| (1..=60).contains(&s)),
                "默认停止等待时间需为 1 到 60 秒"
            );
        }
        let empty = doc
            .get("apps")
            .is_none_or(|v| v.as_array().is_some_and(|a| a.is_empty()));
        let mut specs = if empty {
            vec![]
        } else {
            let resolved = oxfile::parse_with_profile(path, text, None).map_err(|_| {
                anyhow::anyhow!("无法解析 oxfile.toml，请检查字段类型、重启策略和环境变量引用")
            })?;
            ensure!(
                resolved
                    .iter()
                    .all(|r| r.instances == 1 && r.name.is_some()),
                "桌面服务必须指定名称且只能有一个实例"
            );
            commands::validate::check_desktop(&resolved).context("服务配置未通过 OxMgr 校验")?;
            commands::common::expand_specs_with_deterministic_names(resolved, "desktop")?
        };
        let mut apps = vec![];
        let mut names = HashSet::new();
        if !empty {
            let tables = doc["apps"]
                .as_array_of_tables()
                .context("请使用 [[apps]] 分段登记服务")?;
            ensure!(
                tables.len() == specs.len(),
                "暂不支持 disabled 条目，请直接编辑文件"
            );
            for (row, spec) in tables.iter().zip(&mut specs) {
                let name = spec.name.clone().context("缺少服务名")?;
                valid_name(&name)?;
                ensure!(
                    names.insert(name.to_ascii_lowercase()),
                    "服务名重复，请检查大小写"
                );
                let words = shell_words::split(&spec.command)?;
                let stop_timeout_secs = row.get("stop_timeout_secs").and_then(Item::as_integer);
                ensure!(
                    stop_timeout_secs.is_none_or(|s| (1..=60).contains(&s)),
                    "{name} 的停止等待时间需为 1 到 60 秒"
                );
                let (program, args) = words.split_first().context("缺少程序")?;
                if spec.command.contains(DESKTOP_DIR) {
                    let base = path
                        .parent()
                        .and_then(Path::to_str)
                        .context("无法定位程序目录")?
                        .replace('\\', "/");
                    spec.command = shell_words::join(
                        words.iter().map(|part| part.replace(DESKTOP_DIR, &base)),
                    );
                }
                ensure!(
                    !program.trim().is_empty() && !spec.command.contains(['\0', '\r', '\n']),
                    "程序或参数无效"
                );
                let mut env = BTreeMap::new();
                if let Some(item) = row.get("env") {
                    for (key, val) in item.as_table_like().context("env 需要键值表")?.iter() {
                        env.insert(
                            key.to_string(),
                            val.as_str().context("环境变量值需要字符串")?.to_string(),
                        );
                    }
                }
                valid_keys(spec.env.keys())?;
                ensure!(
                    spec.env.values().all(|s| !s.contains('\0')),
                    "环境变量含有无效字符"
                );
                let desktop_stop_command = row
                    .get("desktop_stop_command")
                    .map(|v| v.as_str().context("停止命令需要字符串"))
                    .transpose()?
                    .unwrap_or_default()
                    .trim()
                    .to_owned();
                let allow_force_kill = row
                    .get("allow_force_kill")
                    .map(|item| {
                        item.as_bool()
                            .context("allow_force_kill 需要布尔值 true 或 false")
                    })
                    .transpose()?
                    .unwrap_or(false);
                if allow_force_kill {
                    spec.env
                        .insert(lifecycle::FORCE.to_owned(), "1".to_string());
                }
                let desktop_port = row
                    .get("desktop_port")
                    .map(|v| {
                        v.as_integer()
                            .and_then(|n| u16::try_from(n).ok())
                            .filter(|n| *n > 0)
                            .context("服务端口需为 1 到 65535")
                    })
                    .transpose()?;
                if let Some(port) = desktop_port {
                    spec.env
                        .insert(lifecycle::PORT.to_owned(), port.to_string());
                }
                if !desktop_stop_command.is_empty() {
                    ensure!(
                        desktop_port.is_some()
                            || !desktop_stop_command.contains("${OXMGR_SERVICE_PORT}"),
                        "{name} 的停止命令使用端口变量，请填写本机 TCP 端口"
                    );
                    ensure!(
                        !desktop_stop_command.contains(['\0', '\n', '\r']),
                        "停止命令只能填写一行"
                    );
                    let tokens = shell_words::split(&desktop_stop_command)
                        .context("停止命令的引号不匹配")?;
                    let exe = tokens.first().context("缺少停止程序")?;
                    ensure!(
                        Path::new(exe).components().count() > 1
                            && exe.to_ascii_lowercase().ends_with(".exe"),
                        "停止程序需填写含目录的 EXE 路径，脚本请显式指定解释器"
                    );
                    let base = path
                        .parent()
                        .and_then(Path::to_str)
                        .context("无法定位程序目录")?
                        .replace('\\', "/");
                    let line = shell_words::join(
                        tokens.iter().map(|part| part.replace(DESKTOP_DIR, &base)),
                    );
                    spec.env.insert(lifecycle::STOP.to_owned(), line);
                }
                let health_cmd = spec.health_check.as_ref().map(|h| h.command.clone());
                if let Some(check) = &mut spec.health_check {
                    ensure!(
                        spec.schedule.is_none(),
                        "定时任务按退出码记录结果，不能配置持续健康检查"
                    );
                    ensure!(
                        !check.command.contains(['\0', '\n', '\r']),
                        "健康检查命令只能填写一行"
                    );
                    for key in [
                        "health_interval_secs",
                        "health_timeout_secs",
                        "health_max_failures",
                    ] {
                        if let Some(v) = row
                            .get(key)
                            .or_else(|| doc.get("defaults").and_then(|t| t.get(key)))
                        {
                            ensure!(
                                v.as_integer()
                                    .is_some_and(|n| (1..=i64::from(u32::MAX)).contains(&n)),
                                "{key} 需为 1 到 4294967295 的整数"
                            );
                        }
                    }
                    if check.command.contains(DESKTOP_DIR) {
                        let tokens =
                            shell_words::split(&check.command).context("无效健康检查命令")?;
                        let base = path
                            .parent()
                            .and_then(Path::to_str)
                            .context("无法定位程序目录")?
                            .replace('\\', "/");
                        check.command =
                            shell_words::join(tokens.iter().map(|v| v.replace(DESKTOP_DIR, &base)));
                    }
                }
                let health = spec.health_check.as_ref();
                apps.push(App {
                    health_cmd,
                    health_interval_secs: health.map(|h| h.interval_secs),
                    health_timeout_secs: health.map(|h| h.timeout_secs),
                    health_max_failures: health.map(|h| h.max_failures),
                    max_restarts: Some(spec.max_restarts),
                    name,
                    desktop_stop_command,
                    allow_force_kill,
                    desktop_port,
                    schedule: spec.schedule.clone(),
                    cron_restart: spec.cron_restart.clone(),
                    stop_timeout_secs: stop_timeout_secs.map(|s| s as u64),
                    namespace: spec.namespace.clone().unwrap_or_default(),
                    start_order: row
                        .get("start_order")
                        .and_then(Item::as_integer)
                        .and_then(|x| i32::try_from(x).ok()),
                    program: program.clone(),
                    args: shell_words::join(args),
                    cwd: row
                        .get("cwd")
                        .and_then(Item::as_str)
                        .unwrap_or_default()
                        .to_owned(),
                    env,
                    restart_policy: spec.restart_policy.clone(),
                    pending: false,
                });
            }
        }
        Ok(Self {
            raw,
            doc,
            apps,
            specs,
        })
    }

    pub fn revision(&self) -> String {
        sha256_hex(self.raw.as_bytes())
    }

    pub fn check(&self, revision: &str) -> Result<()> {
        ensure!(self.revision() == revision, "配置已被修改，请刷新后重试");
        Ok(())
    }

    pub fn snapshot(mut self, live: &[ManagedProcess], message: &str) -> Value {
        for (app, spec) in self.apps.iter_mut().zip(&self.specs) {
            app.pending = live.iter().any(|p| {
                p.name == app.name
                    && super::active(p)
                    && p.config_fingerprint != spec.config_fingerprint()
            });
        }
        json!({"revision":self.revision(),"apps":self.apps,"message":message})
    }

    pub fn edit(mut self, path: &Path, original: &str, app: Option<&App>) -> Result<Self> {
        let index = if original.is_empty() {
            None
        } else {
            Some(
                self.apps
                    .iter()
                    .position(|a| a.name == original)
                    .context("原服务不存在")?,
            )
        };
        if self.apps.is_empty() {
            self.doc["apps"] = Item::ArrayOfTables(ArrayOfTables::new());
        }
        let rows = self.doc["apps"]
            .as_array_of_tables_mut()
            .context("缺少服务表")?;
        if let Some(a) = app {
            valid_name(&a.name)?;
            valid_keys(a.env.keys())?;
            ensure!(
                !a.program.trim().is_empty() && !a.program.contains(['\0', '\n', '\r', '"']),
                "请填写不带引号的程序路径"
            );
            shell_words::split(&a.args).context("请检查参数的引号是否配对")?;
            let prev = index.map(|i| &self.apps[i]);
            let i = index.unwrap_or_else(|| {
                rows.push(Table::new());
                rows.len() - 1
            });
            let row = rows.get_mut(i).context("服务位置已变更")?;
            if prev.is_none_or(|p| p.name != a.name) {
                row["name"] = value(&a.name);
            }
            if prev.is_none_or(|p| p.namespace != a.namespace) {
                if a.namespace.trim().is_empty() {
                    row.remove("namespace");
                } else {
                    ensure!(!a.namespace.contains(['\0', '\r', '\n']), "分组名称无效");
                    row["namespace"] = value(a.namespace.trim());
                }
            }
            if prev.is_none_or(|p| p.start_order != a.start_order) {
                if let Some(order) = a.start_order {
                    row["start_order"] = value(i64::from(order));
                } else {
                    row.remove("start_order");
                }
            }
            if prev.is_none_or(|p| p.stop_timeout_secs != a.stop_timeout_secs) {
                if let Some(seconds) = a.stop_timeout_secs {
                    ensure!((1..=60).contains(&seconds), "停止等待时间需为 1 到 60 秒");
                    row["stop_timeout_secs"] = value(seconds as i64);
                } else {
                    row.remove("stop_timeout_secs");
                }
            }
            for (key, prior, next) in [
                (
                    "health_interval_secs",
                    prev.and_then(|p| p.health_interval_secs),
                    a.health_interval_secs,
                ),
                (
                    "health_timeout_secs",
                    prev.and_then(|p| p.health_timeout_secs),
                    a.health_timeout_secs,
                ),
                (
                    "health_max_failures",
                    prev.and_then(|p| p.health_max_failures).map(u64::from),
                    a.health_max_failures.map(u64::from),
                ),
                (
                    "max_restarts",
                    prev.and_then(|p| p.max_restarts).map(u64::from),
                    a.max_restarts.map(u64::from),
                ),
            ] {
                if prior == next {
                    continue;
                }
                if let Some(number) = next {
                    row[key] = value(i64::try_from(number).context("数值过大")?);
                } else {
                    row.remove(key);
                }
            }
            for (key, prior, next) in [
                (
                    "health_cmd",
                    prev.and_then(|p| p.health_cmd.as_deref()),
                    a.health_cmd.as_deref(),
                ),
                (
                    "schedule",
                    prev.and_then(|p| p.schedule.as_deref()),
                    a.schedule.as_deref(),
                ),
                (
                    "cron_restart",
                    prev.and_then(|p| p.cron_restart.as_deref()),
                    a.cron_restart.as_deref(),
                ),
            ] {
                if prior == next {
                    continue;
                }
                if let Some(expr) = next.map(str::trim).filter(|v| !v.is_empty()) {
                    row[key] = value(expr);
                } else {
                    row.remove(key);
                }
            }
            row.remove("stop_method");
            if prev.is_none_or(|p| p.allow_force_kill != a.allow_force_kill) {
                row["allow_force_kill"] = value(a.allow_force_kill);
            }
            if prev.is_none_or(|p| p.desktop_stop_command != a.desktop_stop_command) {
                if a.desktop_stop_command.trim().is_empty() {
                    row.remove("desktop_stop_command");
                } else {
                    row["desktop_stop_command"] = value(a.desktop_stop_command.trim());
                }
            }
            if prev.is_none_or(|p| p.desktop_port != a.desktop_port) {
                if let Some(port) = a.desktop_port {
                    row["desktop_port"] = value(i64::from(port));
                } else {
                    row.remove("desktop_port");
                }
            }
            if prev.is_none_or(|p| p.program != a.program || p.args != a.args) {
                let program = a.program.replace('\\', "/");
                let command = format!("{} {}", shell_words::quote(&program), a.args);
                row["command"] = value(command.trim_end());
            }
            if prev.is_none_or(|p| p.cwd != a.cwd) {
                if a.cwd.is_empty() {
                    row.remove("cwd");
                } else {
                    row["cwd"] = value(a.cwd.replace('\\', "/"));
                }
            }
            if prev.is_none_or(|p| p.restart_policy != a.restart_policy) {
                row["restart_policy"] = value(a.restart_policy.to_string().replace('-', "_"));
            }
            if prev.is_none_or(|p| p.env != a.env) {
                if a.env.is_empty() {
                    row.remove("env");
                } else {
                    if !row.contains_key("env") {
                        row["env"] = Item::Table(Table::new());
                    }
                    let env = row["env"].as_table_like_mut().context("无效环境变量")?;
                    let removed = env
                        .iter()
                        .filter(|(k, _)| !a.env.contains_key(*k))
                        .map(|(k, _)| k.to_owned())
                        .collect::<Vec<_>>();
                    for k in removed {
                        env.remove(&k);
                    }
                    for (k, v) in &a.env {
                        if env.get(k).and_then(Item::as_str) != Some(v.as_str()) {
                            env.insert(k, value(v));
                        }
                    }
                }
            }
        } else {
            rows.remove(index.context("请指定待删除服务")?);
            if rows.is_empty() {
                self.doc.remove("apps");
            }
        }
        let mut raw = self.doc.to_string();
        if self.raw.starts_with('\u{feff}') {
            raw.insert(0, '\u{feff}');
        }
        if self.raw.contains("\r\n") {
            raw = raw.replace("\r\n", "\n").replace('\n', "\r\n");
        }
        let updated = Self::parse(path, raw)?;
        if let Some(a) = app.filter(|_| index.is_some()) {
            let saved = updated
                .apps
                .iter()
                .find(|v| v.name == a.name)
                .context("服务未保存")?;
            ensure!(
                saved.same_automation(a),
                "计划或健康命令继承自 [defaults]，请在 oxfile.toml 中调整默认值"
            );
        }
        ensure!(
            fs::read_to_string(path)? == self.raw,
            "配置已被修改，请刷新后重试"
        );
        replace(&path.with_extension("toml.bak"), self.raw.as_bytes())?;
        ensure!(
            fs::read_to_string(path)? == self.raw,
            "配置已被修改，请刷新后重试"
        );
        replace(path, updated.raw.as_bytes()).context("保存失败，原配置已备份")?;
        Ok(updated)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn service() -> App {
        App {
            name: "test".into(),
            program: r"C:\含 空格\app.exe".into(),
            args: "--data '中文 路径'".into(),
            cwd: "中文 目录".into(),
            env: BTreeMap::from([("KEY".into(), "值 $$100".into())]),
            restart_policy: RestartPolicy::Never,
            namespace: String::new(),
            start_order: None,
            stop_timeout_secs: None,
            desktop_stop_command: String::new(),
            allow_force_kill: false,
            desktop_port: None,
            schedule: None,
            cron_restart: None,
            health_cmd: None,
            health_interval_secs: None,
            health_timeout_secs: None,
            health_max_failures: None,
            max_restarts: None,
            pending: false,
        }
    }

    #[test]
    fn templates_and_unicode_roundtrip() -> Result<()> {
        let d = tempfile::tempdir()?;
        let path = d.path().join(FILE);
        for raw in ["version = 1\n", "\u{feff}version = 1\r\napps = []\r\n"] {
            fs::write(&path, raw)?;
            let f = Config::read(&path)?.edit(&path, "", Some(&service()))?;
            assert_eq!(f.apps[0].program, "C:/含 空格/app.exe");
            assert_eq!(f.apps[0].env["KEY"], "值 $$100");
            assert_eq!(f.specs[0].env["KEY"], "值 $100");
            assert_eq!(f.specs[0].cwd, Some(d.path().join("中文 目录")));
            assert_eq!(shell_words::split(&f.specs[0].command)?[2], "中文 路径");
            assert_eq!(fs::read_to_string(path.with_extension("toml.bak"))?, raw);
            assert!(f.edit(&path, "test", None)?.apps.is_empty());
        }
        Ok(())
    }

    #[test]
    fn preserves_defaults_comments_and_environment_tables() -> Result<()> {
        let d = tempfile::tempdir()?;
        let path = d.path().join(FILE);
        for extra in [
            "env = { OLD='x', KEEP='y' }",
            "[apps.env]\nOLD='x'\nKEEP='y'",
        ] {
            let raw=format!("version=1\n[defaults]\nrestart_policy='never'\n[[apps]]\nname='test'\ncommand='ping.exe'\n# custom\nmax_restarts=7\n{extra}\n");
            fs::write(&path, &raw)?;
            let f = Config::read(&path)?;
            let mut app = f.apps[0].clone();
            app.env.remove("OLD");
            app.env.insert("NEW".into(), "a=b".into());
            let saved = f.edit(&path, "test", Some(&app))?;
            assert_eq!(saved.specs[0].max_restarts, 7);
            assert_eq!(saved.specs[0].env["NEW"], "a=b");
            assert_eq!(saved.apps[0].restart_policy, RestartPolicy::Never);
            assert!(!saved.specs[0].env.contains_key("OLD"));
            assert!(saved.raw.contains("# custom"));
            assert_eq!(saved.raw.matches("restart_policy").count(), 1);
        }
        Ok(())
    }

    #[test]
    fn portable_command_is_expanded_after_splitting() -> Result<()> {
        let d = tempfile::tempdir()?;
        let mut app = service();
        app.program = format!("{DESKTOP_DIR}/含 空格/app.exe");
        app.args = format!("--config '{DESKTOP_DIR}/配置 文件.toml'");
        for directory in ["设备 一", "设备 '二'"] {
            let base = d.path().join(directory);
            fs::create_dir_all(&base)?;
            let path = base.join(FILE);
            fs::write(&path, "version=1\n")?;
            let file = Config::read(&path)?.edit(&path, "", Some(&app))?;
            let words = shell_words::split(&file.specs[0].command)?;
            assert_eq!(words.len(), 3);
            assert_eq!(Path::new(&words[0]), base.join("含 空格/app.exe"));
            assert_eq!(Path::new(&words[2]), base.join("配置 文件.toml"));
            assert_eq!(file.apps[0].program, app.program);
            assert_eq!(file.raw.matches(DESKTOP_DIR).count(), 2);
            assert!(!file.raw.contains(directory));
        }
        Ok(())
    }

    #[test]
    fn optional_stop_policy_roundtrip() -> Result<()> {
        use lifecycle::{Method, StopState};
        let dir = tempfile::tempdir()?;
        let path = dir.path().join(FILE);
        let raw = "version=1\n[[apps]]\nname='test'\ncommand='probe.exe'\n";
        fs::write(&path, raw)?;
        let old = Config::read(&path)?;
        let mut app = old.apps[0].clone();
        assert_eq!(
            StopState::from_env(&old.specs[0].env).stop_method,
            Method::Generic
        );
        assert!(!app.allow_force_kill);
        app.allow_force_kill = true;
        app.stop_timeout_secs = Some(3);
        let new = old.edit(&path, "test", Some(&app))?;
        assert!(new.raw.contains("allow_force_kill = true"));
        assert_eq!(new.specs[0].env[lifecycle::FORCE], "1");
        app.allow_force_kill = false;
        app.desktop_stop_command = "./control.exe stop".into();
        let custom = new.edit(&path, "test", Some(&app))?;
        assert_eq!(
            StopState::from_env(&custom.specs[0].env).stop_method,
            Method::Custom
        );
        assert!(!custom.specs[0].env.contains_key(lifecycle::FORCE));
        assert!(!custom.raw.contains("stop_method"));
        app.desktop_stop_command = "   ".into();
        let cleared = custom.edit(&path, "test", Some(&app))?;
        assert!(!cleared.raw.contains("desktop_stop_command"));
        assert_eq!(
            StopState::from_env(&cleared.specs[0].env).stop_method,
            Method::Generic
        );
        let legacy = Config::parse(
            &path,
            format!("{raw}desktop_stop_command='./control.exe'\n"),
        )?;
        assert_eq!(
            StopState::from_env(&legacy.specs[0].env).stop_method,
            Method::Custom
        );
        for bad in [
            "allow_force_kill='false'",
            "desktop_stop_command='./control.exe -p ${OXMGR_SERVICE_PORT}'",
            "env={oxmgr_desktop_internal_force_v1='1'}",
        ] {
            assert!(
                Config::parse(&path, format!("{raw}{bad}\n")).is_err(),
                "{bad}"
            );
        }
        Ok(())
    }

    #[test]
    fn stop_command_uses_explicit_service_port() -> Result<()> {
        let dir = tempfile::tempdir()?;
        let path = dir.path().join(FILE);
        fs::write(&path, "version=1\n")?;
        let mut app = service();
        app.desktop_stop_command = "./tool.exe --port ${OXMGR_SERVICE_PORT}".to_string();
        let err = Config::read(&path)?
            .edit(&path, "", Some(&app))
            .err()
            .context("accepted missing port")?;
        assert!(err.to_string().contains("TCP 端口"));
        assert_eq!(fs::read_to_string(&path)?, "version=1\n");
        app.desktop_port = Some(31870);
        let file = Config::read(&path)?.edit(&path, "", Some(&app))?;
        assert_eq!(file.apps[0].desktop_stop_command, app.desktop_stop_command);
        assert_eq!(lifecycle::port(&file.specs[0].env)?, app.desktop_port);
        assert!(!file.raw.contains("stop_method"));
        Ok(())
    }

    #[test]
    fn rejects_invalid_desktop_controls_before_writing() -> Result<()> {
        let d = tempfile::tempdir()?;
        let path = d.path().join(FILE);
        let raw = "version=1\n";
        fs::write(&path, raw)?;
        let mut app = service();
        app.desktop_port = Some(0);
        assert!(Config::read(&path)?.edit(&path, "", Some(&app)).is_err());
        app.desktop_port = Some(65535);
        app.program = "demo.exe".into();
        for line in ["stop.exe", "./stop.cmd", "./stop.exe\nx", "a '"] {
            app.desktop_stop_command = line.into();
            assert!(Config::read(&path)?.edit(&path, "", Some(&app)).is_err());
        }
        app.desktop_stop_command = "./bin/stop.exe".into();

        app.env.insert(lifecycle::STOP.to_lowercase(), "x".into());
        assert!(Config::read(&path)?.edit(&path, "", Some(&app)).is_err());
        assert_eq!(fs::read_to_string(path)?, raw);
        Ok(())
    }

    #[test]
    fn inherited_automation_requires_explicit_removal_from_defaults() -> Result<()> {
        let temp = tempfile::tempdir()?;
        let path = temp.path().join(FILE);
        fs::write(
            &path,
            "version=1\n[defaults]\nhealth_cmd='ping.exe'\nhealth_interval_secs=19\n",
        )?;
        let file = Config::read(&path)?.edit(&path, "", Some(&service()))?;
        let mut app = file.apps[0].clone();
        assert_eq!(app.health_interval_secs, Some(19));
        assert_eq!(app.health_cmd.as_deref(), Some("ping.exe"));
        app.health_cmd = None;
        assert!(file.edit(&path, "test", Some(&app)).is_err());
        assert_eq!(Config::read(&path)?.apps[0].health_interval_secs, Some(19));
        Ok(())
    }

    #[test]
    fn rejects_unsafe_automation_settings() -> Result<()> {
        let dir = tempfile::tempdir()?;
        for field in [
            "schedule='bad'",
            "cron_restart='bad'",
            "schedule='* * * * *'\nhealth_cmd='ping.exe'",
            "health_cmd='ping.exe'\nhealth_timeout_secs=0",
            "health_cmd='ping.exe'\nhealth_interval_secs=4294967296",
            "health_cmd='ping.exe'\nhealth_max_failures=0",
            "env={oxmgr_service_port='8000'}",
            "env={OXMGR_SERVICE_PID='1'}",
        ] {
            let raw = format!("version=1\n[[apps]]\nname='test'\ncommand='ping.exe'\n{field}\n");
            assert!(
                Config::parse(&dir.path().join(FILE), raw).is_err(),
                "{field}"
            );
        }
        Ok(())
    }

    #[test]
    fn stop_timeout_override_and_inheritance() -> Result<()> {
        let d = tempfile::tempdir()?;
        let path = d.path().join(FILE);
        fs::write(&path, "version=1\n[defaults]\nstop_timeout_secs=12\n")?;
        let mut app = service();
        let mut file = Config::read(&path)?.edit(&path, "", Some(&app))?;
        assert_eq!(file.specs[0].stop_timeout_secs, 12);
        assert_eq!(file.apps[0].stop_timeout_secs, None);
        for seconds in [1, 60] {
            app.stop_timeout_secs = Some(seconds);
            file = file.edit(&path, "test", Some(&app))?;
            assert_eq!(file.specs[0].stop_timeout_secs, seconds);
            assert_eq!(file.apps[0].stop_timeout_secs, Some(seconds));
        }
        let raw = fs::read_to_string(&path)?;
        for invalid in [0, 61, u64::MAX] {
            app.stop_timeout_secs = Some(invalid);
            assert!(Config::read(&path)?
                .edit(&path, "test", Some(&app))
                .is_err());
            assert_eq!(fs::read_to_string(&path)?, raw);
        }
        app.stop_timeout_secs = None;
        file = file.edit(&path, "test", Some(&app))?;
        assert_eq!(file.specs[0].stop_timeout_secs, 12);
        assert_eq!(file.raw.matches("stop_timeout_secs").count(), 1);
        Ok(())
    }

    #[test]
    fn rejects_conflicts_and_invalid_input_without_writes() -> Result<()> {
        let d = tempfile::tempdir()?;
        let path = d.path().join(FILE);
        fs::write(&path, "version=1\n")?;
        let mut app = service();
        let first = Config::read(&path)?.edit(&path, "", Some(&app))?;
        app.name = "TEST".into();
        assert!(Config::read(&path)?.edit(&path, "", Some(&app)).is_err());
        app.name = "other".into();
        app.env.insert("key".into(), "xx".into());
        assert!(Config::read(&path)?.edit(&path, "", Some(&app)).is_err());
        assert_eq!(fs::read_to_string(&path)?, first.raw);
        let outside = "version=1\n# external\n";
        fs::write(&path, outside)?;
        assert!(first.edit(&path, "test", None).is_err());
        assert_eq!(fs::read_to_string(&path)?, outside);
        for name in ["", "123", "all", "ALL", "../foo", "-bad"] {
            assert!(valid_name(name).is_err())
        }
        for text in ["version=2", "bad=[", "version=1\napps='invalid'"] {
            assert!(Config::parse(&path, text.into()).is_err())
        }
        Ok(())
    }
}
