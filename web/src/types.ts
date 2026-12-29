// Shapes sent by the daemon (src/daemon/dashboard.rs, src/process.rs, src/events.rs).

export type ProcessStatus = "running" | "stopped" | "crashed" | "restarting" | "errored" | "scheduled";
export type StopMethod = "generic" | "custom" | "redis";
export type HealthStatus = "unknown" | "healthy" | "unhealthy";

export interface ManagedProcess {
  configured?: boolean;
  stop_method?: StopMethod;
  allow_force_kill?: boolean;
  last_stop_method?: "normal" | "forced" | "interrupted" | null;
  last_stop_code?: number | null;
  pending?: boolean;
  id: number;
  name: string;
  command: string;
  args: string[];
  cwd: string | null;
  namespace: string | null;
  pid: number | null;
  status: ProcessStatus;
  desired_state: "running" | "stopped";
  restart_count: number;
  max_restarts: number;
  last_exit_code: number | null;
  stdout_log: string;
  stderr_log: string;
  health_status: HealthStatus;
  health_check?: { interval_secs: number; timeout_secs: number; max_failures: number } | null;
  last_health_check?: number | null;
  next_health_check?: number | null;
  health_failures?: number;
  last_health_error: string | null;
  last_error: string | null;
  cpu_percent: number;
  memory_bytes: number;
  last_started_at: number | null;
  last_stopped_at: number | null;
  cluster_mode: boolean;
  cluster_instances: number | null;
  watch: boolean;
  cron_restart: string | null;
  next_cron_restart?: number | null;
  /** Cron expression of a scheduled job; null for services. */
  schedule?: string | null;
  next_run_at?: number | null;
  job_runs?: JobRun[];
}

export interface JobRun {
  started_at: number;
  finished_at: number;
  duration_secs: number;
  exit_code: number | null;
  signal?: string | null;
  success: boolean;
  trigger: "schedule" | "manual";
}

export interface Session {
  authenticated: boolean;
  auth_required: boolean;
  version: string;
  label: string | null;
  label_color: string | null;
  interval_ms: number;
}

export interface EventProcessInfo {
  id: number;
  name: string;
  namespace: string | null;
  pid: number | null;
}

export interface BusEvent {
  event: string;
  at: number;
  process?: EventProcessInfo;
  data?: {
    status?: string;
    exit_code?: number | null;
    signal?: string | null;
    restart_count?: number;
    delay_secs?: number;
    error?: string;
    uptime_secs?: number;
    failures?: number;
    stderr_tail?: string[];
    // job:finished
    success?: boolean;
    duration_secs?: number;
    trigger?: string;
    next_run_at?: number | null;
  };
}

export interface LogLine {
  /** Monotonic key for React lists. */
  key: number;
  stamp?: string;
  time: string;
  text: string;
  stream: "stdout" | "stderr";
}

export type ServerMessage =
  | { type: "hello"; version: string; label: string | null; label_color: string | null; interval_ms: number }
  | { type: "processes"; now: number; data: ManagedProcess[] }
  | { type: "event"; data: BusEvent }
  | { type: "log"; process: string; stream: "stdout" | "stderr"; at: number; line: string };

export type Action = "restart" | "stop" | "start";
