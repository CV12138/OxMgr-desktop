use super::platform::{owner, Process};
use anyhow::{ensure, Context, Result};
use std::{fs, path::Path, time::Duration};
use tokio::{
    io::{AsyncReadExt, AsyncWriteExt},
    net::TcpStream,
    time::{sleep, timeout},
};

pub struct Redis {
    port: u16,
    password: String,
}

impl Redis {
    pub fn read(cwd: &Path, args: &[String]) -> Result<Self> {
        ensure!(
            args.len() == 1 && !args[0].starts_with('-'),
            "Redis 只支持一个配置文件参数"
        );
        let text = fs::read_to_string(cwd.join(&args[0]))
            .context("Redis 配置不可读，请核对工作目录和 UTF-8 编码")?;
        Self::parse(&text)
    }

    fn parse(text: &str) -> Result<Self> {
        let mut bind = String::new();
        let mut port = 6379;
        let mut password = String::new();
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
            match key.as_str() {
                "include" | "rename-command" | "aclfile" | "user" | "replicaof" | "slaveof"
                | "cluster-enabled" | "daemonize" => {
                    ensure!(
                        matches!(key.as_str(), "daemonize" | "cluster-enabled")
                            && line[key.len()..].trim().eq_ignore_ascii_case("no"),
                        "暂不支持此 Redis 配置项 {key}"
                    );
                }
                "bind" | "port" | "requirepass" => {
                    let raw_value = line[key.len()..].trim();
                    ensure!(
                        !raw_value.contains(['\\', '\0']),
                        "Redis {key} 只支持简单值"
                    );
                    let values = shell_words::split(raw_value).context("Redis 配置引号错误")?;
                    ensure!(values.len() == 1, "Redis {key} 需要一个值");
                    match key.as_str() {
                        "port" => {
                            port = values[0].parse::<u16>().context("Redis 端口无效")?;
                            ensure!(port != 0, "Redis 端口无效");
                        }
                        "bind" => bind = values[0].clone(),
                        _ => password = values[0].clone(),
                    }
                }
                _ => {}
            }
        }
        ensure!(bind == "127.0.0.1", "Redis 需要显式设置 bind 127.0.0.1");
        Ok(Self { port, password })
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
        let verify = || -> Result<()> {
            ensure!(
                process.running()? && owner(self.port)? == Some(pid),
                "无法确认 Redis 端口 {} 属于登记的进程，已取消操作",
                self.port
            );
            Ok(())
        };
        verify()?;
        let mut socket = timeout(Duration::from_secs(5), async {
            let mut socket = TcpStream::connect(("127.0.0.1", self.port)).await?;
            verify()?;
            if !self.password.is_empty() {
                send(&mut socket, &["AUTH", &self.password]).await?;
                let mut reply = [0; 5];
                socket
                    .read_exact(&mut reply)
                    .await
                    .context("Redis 认证未收到响应")?;
                ensure!(&reply == b"+OK\r\n", "Redis 认证失败，请核对 requirepass");
            }
            send(&mut socket, &["PING"]).await?;
            let mut reply = [0; 7];
            socket.read_exact(&mut reply).await?;
            ensure!(
                &reply == b"+PONG\r\n",
                "Redis 未正确响应 PING，请检查密码和日志"
            );
            if shutdown {
                verify()?;
                send(&mut socket, &["SHUTDOWN", "SAVE"]).await?;
            }
            Ok::<_, anyhow::Error>(socket)
        })
        .await
        .context("Redis 连接超时")??;
        if shutdown {
            let mut response = [0];
            if let Ok(Ok(1)) = timeout(Duration::from_secs(1), socket.read(&mut response)).await {
                anyhow::bail!("Redis 拒绝保存退出，未强制终止，请检查日志")
            }
            for _ in 0..300 {
                if !process.running()? {
                    ensure!(process.successful()?, "Redis 退出码异常，请检查数据和日志");
                    return Ok(());
                }
                sleep(Duration::from_millis(100)).await;
            }
            anyhow::bail!("Redis 等待保存退出超时，未强制终止，请检查日志")
        }
        Ok(())
    }
}

async fn send(socket: &mut TcpStream, tokens: &[&str]) -> Result<()> {
    let mut data = format!("*{}\r\n", tokens.len());
    for t in tokens {
        data.push('$');
        data.push_str(&format!("{}\r\n{t}\r\n", t.len()));
    }
    socket.write_all(data.as_bytes()).await?;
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
            "include other.conf",
            "rename-command SHUTDOWN stop",
            "port 0",
            "port 65536",
            "daemonize yes",
            "requirepass 'abc\\123'",
        ] {
            assert!(Redis::parse(&format!("{base}{extra}")).is_err());
        }
        assert!(Redis::parse("port 1234").is_err());
        let cfg = Redis::parse(&format!("{base}port 6381\nrequirepass \"space test\""))?;
        assert_eq!(cfg.port, 6381);
        assert_eq!(cfg.password, "space test");
        Ok(())
    }
}
