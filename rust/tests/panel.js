(() => {
  const pause = ms => new Promise(resolve => setTimeout(resolve, ms));
  const el = selector => document.querySelector(selector);
  const row = name => [...document.querySelectorAll("tbody tr")].find(r => r.querySelector(".proc-name")?.textContent.trim() === name);
  const button = (root, label) => [...(root?.querySelectorAll("button") ?? [])].find(b => !b.disabled && b.textContent.trim() === label);
  const wait = async (label, predicate) => {
    const end = Date.now() + 16000;
    while (Date.now() < end) {
      const found = predicate();
      if (found) return found;
      await pause(80);
    }
    throw new Error(label);
  };
  const click = async (label, root = () => document) => {
    const b = await wait(label, () => button(root(), label));
    b.click();
    await pause(100);
  };
  const input = (selector, text) => {
    const field = el(selector);
    Object.getOwnPropertyDescriptor(Object.getPrototypeOf(field), "value").set.call(field, text);
    field.dispatchEvent(new Event("input", { bubbles: true }));
  };
  const report = (ok, step) => window.oxDesktop.postMessage({ id: 0, method: "observed", payload: { ok, step } });
  window.addEventListener("load", async () => {
    try {
      await wait("连接", () => el(".live")?.textContent.includes("已连接"));
      const mode = "__TEST_MODE__";
      if (["owned", "window", "all"].includes(mode)) {
        await wait("已有服务", () => row("external")?.textContent.includes("运行中"));
        if (mode === "owned") {
          await click("启动", () => row("owned"));
          await wait("本次服务", () => row("owned")?.textContent.includes("运行中"));
        }
        window.dispatchEvent(new Event("ox-close"));
        await wait("退出列表", () => el(".exit-overlay")?.textContent.includes("external"));
        const label = { owned: "停止本次并关闭", window: "仅关闭窗口", all: "全部停止并退出" }[mode];
        await click(label, () => el(".exit-overlay"));
        return;
      }
      await click("添加服务");
      input("#name", "ui-probe");
      input("#program", "cmd.exe");
      input("#args", "/d /c mixed.cmd");
      input("#namespace", "存储");
      input("#start-order", "20");
      input("#env", "GREETING=你好 $$100");
      await click("保存配置");
      const probe = () => row("ui-probe");
      await wait("仅保存", () => probe()?.textContent.includes("已停止"));
      await click("编辑", probe);
      await click("复制配置");
      input("#start-order", "10");
      await click("保存配置");
      await wait("复制", () => row("ui-probe-copy"));
      await wait("排序", () => el("tbody .proc-name")?.textContent === "ui-probe-copy");
      const groups = el(".select-label select");
      groups.value = "namespace";
      groups.dispatchEvent(new Event("change", { bubbles: true }));
      await wait("分组", () => el("tbody")?.textContent.includes("存储"));
      await click("编辑", () => row("ui-probe-copy"));
      input("#name", "copy-renamed");
      await click("保存配置");
      await wait("改名", () => row("copy-renamed") && !row("ui-probe-copy"));
      await click("编辑", () => row("copy-renamed"));
      await click("删除");
      await click("确认删除");
      await wait("删除", () => !row("copy-renamed"));
      await click("启动", probe);
      await wait("运行", () => probe()?.textContent.includes("运行中"));
      await click("编辑", probe);
      input("#env", "GREETING=修改后");
      await click("保存配置");
      await wait("待应用", () => probe()?.textContent.includes("重启后生效"));
      await click("重启", probe);
      await click("重启", () => el('[role="alertdialog"]'));
      await wait("已重启", () => probe()?.textContent.includes("运行中") && !probe()?.querySelector(".pending-change") && !el('[role="alertdialog"]'));
      await click("日志", probe);
      await wait("合并日志", () => el(".terminal-lines .log-line.stdout .log-source") && el(".terminal-lines .log-line.stderr .log-source"));
      input(".terminal-bar input[type=text], .terminal-bar .search input", "unique-stderr");
      await wait("筛选", () => !el(".terminal-lines")?.textContent.includes("unique-stdout") && el(".terminal-lines")?.textContent.includes("unique-stderr"));
      await click("导出当前日志");
      await click("清屏");
      el('.drawer [aria-label="关闭"]').click();
      window.dispatchEvent(new Event("ox-close"));
      await wait("本次窗口", () => el(".exit-overlay")?.textContent.includes("本次窗口启动了 ui-probe"));
      await click("取消", () => el(".exit-overlay"));
      await click("停止", probe);
      await click("停止", () => el('[role="alertdialog"]'));
      await wait("停止", () => probe()?.textContent.includes("已停止"));
      await click("编辑", probe);
      await click("删除");
      await click("确认删除");
      await wait("移除", () => !probe() && !el(".service-editor"));
      report(true, "完成");
    } catch (error) {
      report(false, String(error.message));
    }
  });
})();
