use super::{execute_health_check, now_epoch_secs, ProcessManager};
use crate::{
    desktop::platform::Process,
    events::{BusEvent, EventProcessInfo},
    process::{DesiredState, HealthStatus, ProcessStatus},
};
use anyhow::Result;

pub(crate) struct Report {
    name: String,
    pid: u32,
    instance: Process,
    result: Result<()>,
}

impl ProcessManager {
    pub(super) fn start_checks(&mut self) {
        let now = now_epoch_secs();
        for process in self.processes.values_mut() {
            if process.status != ProcessStatus::Running
                || process.desired_state != DesiredState::Running
                || process.next_health_check.is_none_or(|at| at > now)
            {
                continue;
            }
            let (Some(check), Some(pid)) = (process.health_check.clone(), process.pid) else {
                process.next_health_check = None;
                continue;
            };
            let Some(instance) = self.children.get(&pid).and_then(|h| h.duplicate().ok()) else {
                process.next_health_check = Some(now.saturating_add(check.interval_secs));
                process.health_status = HealthStatus::Unknown;
                process.last_health_error = Some("无法核对受管进程，跳过检查".into());
                continue;
            };
            process.next_health_check = None;
            let snapshot = process.clone();
            self.checks.spawn(async move {
                let result = match instance.running() {
                    Ok(true) => execute_health_check(&snapshot, &check).await,
                    _ => Err(anyhow::anyhow!("实例已退出")),
                };
                Report {
                    name: snapshot.name,
                    pid,
                    instance,
                    result,
                }
            });
        }
    }

    pub(crate) async fn finish_check(&mut self, report: Report) -> Result<()> {
        let Report {
            name,
            pid,
            instance,
            result,
        } = report;
        let Some(p) = self.processes.get_mut(&name) else {
            return Ok(());
        };
        if p.pid != Some(pid) || p.status != ProcessStatus::Running || !instance.running()? {
            return Ok(());
        }
        let Some(check) = p.health_check.as_ref() else {
            return Ok(());
        };
        let now = now_epoch_secs();
        p.last_health_check = Some(now);
        p.next_health_check = Some(now.saturating_add(check.interval_secs.max(1)));
        let mut recover = false;
        let event = match result {
            Ok(()) => {
                p.health_status = HealthStatus::Healthy;
                p.health_failures = 0;
                p.last_health_error = None;
                BusEvent::health_healthy(EventProcessInfo::from(&*p))
            }
            Err(err) => {
                p.health_status = HealthStatus::Unhealthy;
                p.health_failures = p.health_failures.saturating_add(1);
                p.last_health_error = Some(err.to_string());
                recover =
                    p.health_failures >= check.max_failures.max(1) && !self.paused.contains(&p.id);
                BusEvent::health_unhealthy(
                    EventProcessInfo::from(&*p),
                    err.to_string(),
                    p.health_failures,
                )
            }
        };
        let count = p.restart_count;
        let exhausted = count >= p.max_restarts;
        self.emit(event);
        if recover {
            if exhausted {
                match self.stop_process(&name).await {
                    Ok(_) => {
                        if let Some(p) = self.processes.get_mut(&name) {
                            p.status = ProcessStatus::Errored;
                            let result = p
                                .desktop_stop
                                .last_stop_method
                                .map(|m| m.description())
                                .unwrap_or("已停止");
                            p.last_error =
                                Some(format!("健康检查连续失败，已达重启上限，服务{result}"));
                        }
                    }
                    Err(err) => self.pause_automation(
                        &name,
                        format!("健康检查已达重启上限，停机失败。{err:#}"),
                    ),
                }
            } else {
                match self.restart_process_internal(&name, false).await {
                    Ok(_) => {
                        if let Some(p) = self.processes.get_mut(&name) {
                            p.restart_count = count.saturating_add(1);
                        }
                    }
                    Err(err) => {
                        self.pause_automation(&name, format!("健康检查触发重启失败。{err:#}"))
                    }
                }
            }
        }
        self.save()
    }
}
