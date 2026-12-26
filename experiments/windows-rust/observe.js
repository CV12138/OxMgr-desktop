(() => {
  const timer = setInterval(() => {
    const rows = Array.from(document.querySelectorAll("tbody tr"));
    const includes = (row, value) => row.textContent.includes(value);
    const running = rows.some(row => includes(row, "probe") && includes(row, "运行中")
      && Array.from(row.cells).some(cell => cell.textContent.trim() === String(__PROBE_PID__)));
    const stopped = ["Redis", "MinIO"].every(name =>
      rows.some(row => includes(row, name) && includes(row, "已停止")));
    if (document.querySelector(".live")?.textContent.includes("已连接") && running && stopped) {
      clearInterval(timer);
      window.oxDesktop.postMessage({ method: "observed" });
    }
  }, 100);
})();
