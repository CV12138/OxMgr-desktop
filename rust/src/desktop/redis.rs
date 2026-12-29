use super::platform::{connection_owner, owner, Process};
use anyhow::{ensure, Context, Result};
use std::{fs, io::ErrorKind, path::Path, time::Duration};
use tokio::{
    io::{AsyncBufReadExt, AsyncReadExt, AsyncWriteExt, BufReader},
    net::TcpStream,
    time::{sleep, timeout},
};

pub struct Redis {
    port: u16,
    password: String,
}

pub struct PreparedShutdown {
    socket: BufReader<TcpStream>,
    process: Process,
    port: u16,
    pid: u32,
}

#[derive(Debug, thiserror::Error)]
#[error("无法确认当前 Redis 连接属于原进程，已取消操作")]
struct IdentityError;

pub fn is_identity_error(err: &anyhow::Error) -> bool {
    err.is::<IdentityError>()
}

impl PreparedShutdown {
    fn verify(&self) -> Result<()> {
        let client_port = self.socket.get_ref().local_addr()?.port();
        ensure!(
            owner(self.port)? == Some(self.pid)
                && connection_owner(self.port, client_port)? == Some(self.pid)
                && self.process.running()?,
            "Redis 端口 {} 或连接的归属不符",
            self.port
        );
        Ok(())
    }

    pub async fn shutdown(mut self) -> Result<()> {
        self.verify().context(IdentityError)?;
        send(&mut self.socket, &["SHUTDOWN", "SAVE"]).await?;
        match self.socket.read_u8().await {
            Err(err)
                if matches!(
                    err.kind(),
                    ErrorKind::UnexpectedEof | ErrorKind::ConnectionReset
                ) =>
            {
                Ok(())
            }
            Err(err) => Err(err).context("等待 Redis 保存退出时连接异常"),
            Ok(_) => anyhow::bail!("Redis 拒绝 SHUTDOWN SAVE，请检查数据目录写权限和服务日志"),
        }
    }
}

impl Redis {
    pub fn read(cwd: &Path, args: &[String]) -> Result<Self> {
        ensure!(
            args.len() == 1 && !args[0].starts_with('-') && !args[0].is_empty(),
            "Redis 原生停机需要一个配置文件路径作为唯一启动参数"
        );
        let text = fs::read_to_string(cwd.join(&args[0]))
            .context("Redis 配置不可读，请核对工作目录和 UTF-8 编码")?;
        Self::parse(&text)
    }

    fn parse(text: &str) -> Result<Self> {
        let mut bind = None;
        let mut port = None;
        let mut password = None;
        for raw in text.lines() {
            let line = raw.trim();
            if line.is_empty() || line.starts_with('#') {
                continue;
            }
            let key = line
                .split_whitespace()
                .next()
                .unwrap_or_default()
                .to_ascii_lowercase();
            ensure!(
                key.bytes()
                    .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'-' | b'_' | b'.')),
                "Redis 配置项名称格式不支持"
            );
            let value = line[key.len()..].trim();
            match key.as_str() {
                "include" | "rename-command" | "aclfile" | "user" | "replicaof" | "slaveof"
                | "cluster-enabled" | "daemonize" | "sentinel" => {
                    ensure!(
                        matches!(key.as_str(), "daemonize" | "cluster-enabled")
                            && value.eq_ignore_ascii_case("no"),
                        "暂不支持此 Redis 配置项 {key}"
                    );
                }
                "bind" | "port" | "requirepass" => {
                    let value = simple_value(value)
                        .with_context(|| format!("Redis {key} 需要单个简单值，不支持反斜杠转义"))?;
                    let duplicate = match key.as_str() {
                        "port" => {
                            let n = value.parse::<u16>().context("Redis 端口无效")?;
                            ensure!(n != 0, "Redis 端口无效");
                            port.replace(n).is_some()
                        }
                        "bind" => bind.replace(value).is_some(),
                        _ => password.replace(value).is_some(),
                    };
                    ensure!(!duplicate, "Redis 配置包含重复的 {key}，请核对");
                }
                _ => {}
            }
        }
        ensure!(
            bind == Some("127.0.0.1"),
            "Redis 需要显式设置 bind 127.0.0.1"
        );
        Ok(Self {
            port: port.unwrap_or(6379),
            password: password.unwrap_or_default().to_owned(),
        })
    }

    pub fn port(&self) -> u16 {
        self.port
    }

    pub fn check_port(&self, current: Option<u32>) -> Result<()> {
        if let Some(pid) = owner(self.port)? {
            ensure!(
                Some(pid) == current,
                "Redis 端口 {} 已被 PID {pid} 占用",
                self.port
            );
        }
        Ok(())
    }

    pub async fn connect(&self, pid: u32, shutdown: bool) -> Result<()> {
        let process = Process::open(pid)?.context("Redis 已退出，请检查日志")?;
        if !shutdown {
            for _ in 0..100 {
                if owner(self.port)?.is_some() || !process.running()? {
                    break;
                }
                sleep(Duration::from_millis(100)).await;
            }
        }
        let prepared = timeout(Duration::from_secs(5), self.prepare_shutdown(pid))
            .await
            .context("等待 Redis 就绪超时，请检查数据加载和服务日志")??;
        if shutdown {
            prepared.shutdown().await?;
        }
        Ok(())
    }

    pub async fn prepare_shutdown(&self, pid: u32) -> Result<PreparedShutdown> {
        let process = Process::open(pid)?.context("Redis 已退出，请检查日志")?;
        ensure!(
            owner(self.port)? == Some(pid),
            "无法确认 Redis 端口 {} 属于登记的进程，已取消操作",
            self.port
        );
        let connection = TcpStream::connect(("127.0.0.1", self.port))
            .await
            .context("无法连接本机 Redis")?;
        let mut instance = PreparedShutdown {
            socket: BufReader::new(connection),
            process,
            port: self.port,
            pid,
        };
        instance.verify().context(IdentityError)?;
        let socket = &mut instance.socket;
        if !self.password.is_empty() {
            send(socket, &["AUTH", &self.password]).await?;
            ensure!(
                reply_line(socket).await? == b"+OK",
                "Redis 认证失败，请核对配置文件中的 requirepass"
            );
        }
        loop {
            send(socket, &["PING"]).await?;
            let response = reply_line(socket).await?;
            if response.starts_with(b"-LOADING ") {
                sleep(Duration::from_millis(100)).await;
                continue;
            }
            ensure!(
                response == b"+PONG",
                "Redis 未正确响应 PING，请检查密码和日志"
            );
            break;
        }
        send(socket, &["INFO", "server"]).await?;
        let size = info_length(&reply_line(socket).await?)?;
        let mut body = vec![0; size + 2];
        socket.read_exact(&mut body).await?;
        ensure!(body.ends_with(b"\r\n"), "Redis INFO 响应不完整");
        verify_info(&body[..size], pid, self.port).context(IdentityError)?;
        instance.verify().context(IdentityError)?;
        Ok(instance)
    }
}

fn simple_value(value: &str) -> Option<&str> {
    if value.contains(['\\', '\0']) {
        return None;
    }
    for quote in ['\'', '"'] {
        if let Some(rest) = value.strip_prefix(quote) {
            let inner = rest.strip_suffix(quote)?;
            return (!inner.contains(quote)).then_some(inner);
        }
    }
    (!value.is_empty() && !value.contains(['\'', '"']) && !value.contains(char::is_whitespace))
        .then_some(value)
}

async fn reply_line(socket: &mut BufReader<TcpStream>) -> Result<Vec<u8>> {
    let mut response = Vec::new();
    socket.take(1024).read_until(b'\n', &mut response).await?;
    ensure!(response.ends_with(b"\r\n"), "Redis 响应超长或不完整");
    response.truncate(response.len() - 2);
    Ok(response)
}

fn info_length(header: &[u8]) -> Result<usize> {
    header
        .strip_prefix(b"$")
        .and_then(|len| std::str::from_utf8(len).ok())
        .and_then(|len| len.parse::<usize>().ok())
        .filter(|len| (1..=65536).contains(len))
        .context("Redis 未返回有效的 INFO server，请核对配置和权限")
}

fn verify_info(body: &[u8], pid: u32, port: u16) -> Result<()> {
    let field = |key: &[u8]| -> Option<&[u8]> {
        let mut values = body
            .split(|&b| b == b'\n')
            .filter_map(|line| line.strip_prefix(key))
            .map(|value| value.strip_suffix(b"\r").unwrap_or(value));
        let value = values.next()?;
        values.next().is_none().then_some(value)
    };
    ensure!(
        field(b"process_id:") == Some(pid.to_string().as_bytes())
            && field(b"tcp_port:") == Some(port.to_string().as_bytes())
            && field(b"redis_mode:") == Some(b"standalone"),
        "Redis INFO 中的 PID、端口或单机模式不符合预期"
    );
    Ok(())
}

async fn send(socket: &mut BufReader<TcpStream>, tokens: &[&str]) -> Result<()> {
    let mut data = format!("*{}\r\n", tokens.len());
    for t in tokens {
        data.push('$');
        data.push_str(&format!("{}\r\n{t}\r\n", t.len()));
    }
    socket.get_mut().write_all(data.as_bytes()).await?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn require_loopback_and_simple_local_settings() -> Result<()> {
        let base = "bind 127.0.0.1\n";
        for extra in [
            "bind 0.0.0.0",
            "bind 127.0.0.1",
            "include other.conf",
            "rename-command SHUTDOWN stop",
            "port 0",
            "port 65536",
            "port 6380\nport 6381",
            "daemonize yes",
            "cluster-enabled yes",
            "replicaof 127.0.0.1 6379",
            "requirepass 'abc\\123'",
            "requirepass one\nrequirepass two",
        ] {
            assert!(Redis::parse(&format!("{base}{extra}")).is_err());
        }
        assert!(Redis::parse("port 1234").is_err());
        let cfg = Redis::parse(&format!("{base}port 6381\nrequirepass \"space test\""))?;
        assert_eq!(cfg.port(), 6381);
        assert_eq!(cfg.password, "space test");
        assert_eq!(Redis::parse(base)?.port(), 6379);
        Ok(())
    }

    #[test]
    fn rejects_mismatched_or_missing_redis_identity() -> Result<()> {
        let valid = "process_id:51\r\ntcp_port:6381\r\nredis_mode:standalone\r\n";
        verify_info(valid.as_bytes(), 51, 6381)?;
        assert!(verify_info(valid.as_bytes(), 52, 6381).is_err());
        assert!(verify_info(valid.as_bytes(), 51, 6382).is_err());
        assert!(verify_info(b"tcp_port:6381\r\n", 51, 6381).is_err());
        let duplicate = format!("{valid}process_id:51\r\n");
        assert!(verify_info(duplicate.as_bytes(), 51, 6381).is_err());
        let cluster = valid.replace("standalone", "cluster");
        assert!(verify_info(cluster.as_bytes(), 51, 6381).is_err());
        Ok(())
    }

    #[test]
    fn rejects_unbounded_or_error_replies_without_echoing_secrets() -> Result<()> {
        assert_eq!(info_length(b"$4096")?, 4096);
        for header in ["$0", "$-1", "$65537", "-ERR secret"] {
            let err = info_length(header.as_bytes()).unwrap_err();
            assert!(!format!("{err:#}").contains("secret"));
        }
        let error = Redis::parse("bind 127.0.0.1\nrequirepass 'secret")
            .err()
            .context("malformed password accepted")?;
        assert!(!format!("{error:#}").contains("secret"));
        Ok(())
    }
}
