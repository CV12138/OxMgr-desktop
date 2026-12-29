"""Verify a disposable Windows Qdrant instance in a private console."""

import argparse
import http.client
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import time


SIGNAL = """
import ctypes as ct
import os
import sys
import time

api = ct.WinDLL("kernel32", use_last_error=True)
pid = int(sys.argv[1])
api.FreeConsole()
if not api.AttachConsole(pid):
    raise ct.WinError(ct.get_last_error())
try:
    if not api.SetConsoleCtrlHandler(None, True):
        raise ct.WinError(ct.get_last_error())
    members = (ct.c_ulong * 8)()
    n = api.GetConsoleProcessList(members, len(members))
    if n != 2 or set(members[:n]) != {pid, os.getpid()}:
        raise RuntimeError("Refusing to signal a shared console")
    if not api.GenerateConsoleCtrlEvent(0, 0):
        raise ct.WinError(ct.get_last_error())
    time.sleep(0.2)
finally:
    api.FreeConsole()
"""


def verify_ports(port, owner=None):
    script = (
        f"$ports = {port},{port + 1}\n"
        "$listeners = @(Get-NetTCPConnection -State Listen -ErrorAction Stop | "
        "Where-Object { $_.LocalPort -in $ports })\n"
    )
    if owner is None:
        script += "if ($listeners) { throw 'Test port occupied' }"
    else:
        script += (
            "if ($listeners.Count -ne 2 -or "
            "($listeners.LocalPort | Sort-Object -Unique).Count -ne 2 -or "
            "($listeners | Where-Object { $_.LocalAddress -ne '127.0.0.1' "
            f"-or $_.OwningProcess -ne {owner} }})) {{ throw 'Unexpected listener' }}"
        )
    powershell = Path(os.environ["SystemRoot"]) / "System32/WindowsPowerShell/v1.0/powershell.exe"
    subprocess.run(
        [powershell, "-NoProfile", "-NonInteractive", "-Command", script],
        check=True, timeout=20, creationflags=subprocess.CREATE_NO_WINDOW,
    )


def request(port, path, body=None):
    connection = http.client.HTTPConnection("127.0.0.1", port, timeout=5)
    try:
        connection.request(
            "GET" if body is None else "PUT", path,
            None if body is None else json.dumps(body),
            {"Content-Type": "application/json"},
        )
        reply = connection.getresponse()
        content = reply.read()
        if reply.status != 200:
            raise RuntimeError(f"{path} returned HTTP {reply.status}")
        if path != "/readyz":
            return json.loads(content)["result"]
    finally:
        connection.close()


def check_data(port, cycle):
    path = "/collections/oxprobe"
    vector = [1.0, 2.0, 3.0, 4.0]
    payload = {"note": "便携测试"}
    if cycle == 1:
        request(port, path, {"vectors": {"size": 4, "distance": "Dot"}})
        result = request(port, path + "/points?wait=true", {
            "points": [{"id": 42, "vector": vector, "payload": payload}],
        })
        if result["status"] != "completed":
            raise RuntimeError("Write not completed")
    point = request(port, path + "/points/42")
    if point["vector"] != vector or point["payload"] != payload or point["id"] != 42:
        raise RuntimeError("Incorrect point")


def run_cycle(binary, env, port, cycle):
    verify_ports(port)
    startup = subprocess.STARTUPINFO()
    startup.dwFlags |= subprocess.STARTF_USESHOWWINDOW
    startup.wShowWindow = subprocess.SW_HIDE
    with (binary.parent / f"server-{cycle}.log").open("wb") as log:
        service = subprocess.Popen(
            [binary], cwd=binary.parent, env=env, stdin=subprocess.DEVNULL,
            stdout=log, stderr=subprocess.STDOUT, startupinfo=startup,
            creationflags=subprocess.CREATE_NEW_CONSOLE,
        )
        try:
            for _ in range(100):
                if service.poll() is not None:
                    raise RuntimeError(f"Server failed on startup ({service.returncode})")
                try:
                    request(port, "/readyz")
                    break
                except (OSError, http.client.HTTPException, RuntimeError):
                    time.sleep(0.2)
            else:
                raise RuntimeError("Server not ready")
            verify_ports(port, service.pid)
            check_data(port, cycle)
        finally:
            if service.poll() is None:
                try:
                    subprocess.run(
                        [sys.executable, "-I", "-c", SIGNAL, str(service.pid)],
                        check=True, timeout=10, creationflags=subprocess.CREATE_NO_WINDOW,
                        stdin=subprocess.DEVNULL, stdout=log, stderr=log,
                    )
                    service.wait(timeout=45)
                finally:
                    if service.poll() is None:
                        print(f"Check test PID {service.pid}. No forced stop was attempted.")
    verify_ports(port)
    if service.returncode:
        raise RuntimeError(f"Unexpected exit 0x{service.returncode:08x}")
    if b"starting forced shutdown" in Path(log.name).read_bytes():
        print("WARNING Actix forced HTTP shutdown. In-flight requests may be aborted.")
    print(f"PASS cycle {cycle}, point verified, Ctrl+C exit 0, ports released")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("server", type=Path)
    parser.add_argument("--port", type=int, default=39333)
    args = parser.parse_args()
    if sys.platform != "win32" or not 1024 <= args.port <= 65534:
        parser.error("Use Windows and a port from 1024 to 65534")
    lab = Path(__file__).resolve().parents[1] / ".lab"
    lab.mkdir(exist_ok=True)
    work = Path(tempfile.mkdtemp(dir=lab, prefix="qdrant-test-"))
    print(work, flush=True)
    binary = work / "qdrant.exe"
    shutil.copyfile(args.server, binary)
    env = {k: v for k, v in os.environ.items() if k.upper() in (
        "SYSTEMROOT", "WINDIR", "PROCESSOR_ARCHITECTURE", "NUMBER_OF_PROCESSORS",
    )}
    env.update({k: str(work) for k in ("HOME", "USERPROFILE", "TEMP", "TMP", "APPDATA", "LOCALAPPDATA")})
    env.update(
        QDRANT__SERVICE__HOST="127.0.0.1",
        QDRANT__SERVICE__HTTP_PORT=str(args.port),
        QDRANT__SERVICE__GRPC_PORT=str(args.port + 1),
        QDRANT__TELEMETRY_DISABLED="true",
        QDRANT__CLUSTER__ENABLED="false",
    )
    for cycle in (1, 2):
        run_cycle(binary, env, args.port, cycle)


if __name__ == "__main__":
    main()
