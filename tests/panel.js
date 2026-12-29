(() => {
  const pause = ms => new Promise(resolve => setTimeout(resolve, ms));
  const el = selector => document.querySelector(selector);
  const row = name => [...document.querySelectorAll("tbody tr")].find(r => r.querySelector(".proc-name")?.firstChild?.textContent.trim() === name);
  const button = (root, label) => [...(root?.querySelectorAll("button") ?? [])].find(b => !b.disabled && b.textContent.trim() === label);
  const wait = async (label, predicate) => {
    const end = Date.now() + 16000;
    while (Date.now() < end) {
      const found = predicate();
      if (found) return found;
      await pause(80);
    }
    throw new Error(label + " " + (el(".batch-dialog")?.textContent ?? ""));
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
  const help = field => el('label[for="' + field + '"] + .field-help button');
  const verifyTip = async (trigger, expected) => {
    const tip = await wait("帮助内容 " + expected, () => {
      const element = document.getElementById(trigger.getAttribute("aria-describedby"));
      return element?.getAttribute("role") === "tooltip" && element.textContent.includes(expected) && element;
    });
    const rect = tip.getBoundingClientRect();
    if (rect.left < 0 || rect.top < 0 || rect.right > innerWidth || rect.bottom > innerHeight ||
        !rect.width || !rect.height || tip.closest(".edit-scroll") ||
        !tip.contains(document.elementFromPoint(rect.left + rect.width / 2, rect.top + rect.height / 2))) {
      throw new Error("帮助气泡被裁切或遮挡 " + expected);
    }
  };
  const verifyEditor = async () => {
    const scroll = el(".service-editor .edit-scroll");
    const actions = el(".service-editor .dialog-actions").getBoundingClientRect();
    if (scroll.scrollWidth > scroll.clientWidth + 1 || actions.bottom > innerHeight ||
        (innerHeight >= 730 && innerWidth >= 820 && scroll.scrollHeight > scroll.clientHeight + 1)) {
      throw new Error("默认表单布局越界 " + [innerWidth, innerHeight, scroll.scrollHeight, scroll.clientHeight].join("/"));
    }
    const command = el("#stop-command");
    if (el(".service-editor .hint") || el(".automation").open || el("#stop-method") ||
        !command?.offsetWidth || command.required || command.value || !command.placeholder.includes("通用停机") ||
        !el("#stop-warning").textContent.includes("Ctrl+C") || el("#allow-force-kill").checked ||
        el("#allow-force-kill").getAttribute("role") !== "switch") {
      throw new Error("默认停机方式、强制结束开关或高级配置初始状态错误");
    }
    const name = help("name");
    name.dispatchEvent(new MouseEvent("mouseover", { bubbles: true }));
    await verifyTip(name, "英文字母");
    name.dispatchEvent(new MouseEvent("mouseout", { bubbles: true }));
    await wait("移开关闭帮助", () => !el(".field-tooltip"));
    const stop = help("stop-command");
    stop.focus();
    await verifyTip(stop, "${OXMGR_SERVICE_PID}");
    stop.blur();
    await wait("停止命令帮助失焦", () => !el(".field-tooltip"));
    const force = help("allow-force-kill");
    force.focus();
    if (document.activeElement !== force || force.tabIndex < 0) throw new Error("帮助按钮不能获得焦点");
    await verifyTip(force, "数据可能丢失");
    force.dispatchEvent(new KeyboardEvent("keydown", { key: "Escape", bubbles: true, cancelable: true }));
    await wait("Escape 只关闭帮助", () => !el(".field-tooltip") && el(".service-editor"));
    el("#name").focus();
  };
  const report = (ok, step) => window.oxDesktop.postMessage({ id: 0, method: "observed", payload: { ok, step } });
  window.addEventListener("load", async () => {
    try {
      await wait("连接", () => el(".live")?.textContent.includes("已连接"));
      const mode = "__TEST_MODE__";
      if (mode === "batch") {
        await wait("批量列表", () => row("batch-a") && row("batch-b") && row("bad-path"));
        await click("打开 oxfile.toml");
        row("batch-a").click();
        await click("打开工作目录");
        await click("打开日志目录");
        el('.drawer [aria-label="关闭"]').click();
        for (const verb of ["启动", "重启", "停止"]) {
          const pid = (name) => row(name)?.cells[2].textContent;
          const before = ["batch-a", "batch-b"].map(pid);
          const modal = () => el(".batch-dialog");
          await click("批量操作");
          await click(verb, modal);
          await wait("全选", () => el(".batch-dialog .check input:not([disabled])"));
          el(".batch-dialog .check input").click();
          await click("下一步", modal);
          if (verb !== "启动" && !modal().querySelector(".force-warning")?.textContent.includes("batch-b")) {
            throw new Error("批量操作缺少强制结束风险提示");
          }
          await click("确认" + verb, modal);
          if (verb === "重启") {
            window.dispatchEvent(new Event("ox-close"));
            await click("取消退出", () => el(".exit-overlay"));
          }
          const outcome = verb === "启动" ? "成功 2 项，失败 1 项" : "成功 2 项，失败 0 项";
          await wait("批量" + verb, () => modal()?.textContent.includes(outcome));
          if (verb !== "启动" && !modal().querySelector(".batch-list")?.textContent.includes("强制")) {
            throw new Error("批量报告未区分强制结束");
          }
          await click("完成", modal);
          if (verb === "停止") {
            await wait("强制停机结果", () => row("batch-b")?.textContent.includes("上次强制结束"));
            if (row("batch-a")?.querySelector(".forced-stop")) throw new Error("正常停机显示为强制或中断退出");
          }
          if (verb === "重启") {
            await wait("两个进程 PID 已变更", () => ["batch-a", "batch-b"].every((name, i) => pid(name) !== before[i] && pid(name) !== "-"));
          }
          await wait("状态" + verb, () => ["batch-a", "batch-b"].every((name) => row(name)?.textContent.includes(verb === "停止" ? "已停止" : "运行中")));
        }
        await click("日志", () => row("batch-b"));
        await click("清理磁盘日志");
        await click("取消", () => el(".terminal-bar[role=alert]"));
        await click("清理磁盘日志");
        await click("确认清空");
        await wait("清理", () => el(".terminal-bar[role=status]")?.textContent.includes("已清空"));
        report(true, "批量成功和部分失败");
        return;
      }
      if (mode === "forget") {
        for (const name of ["batch-a", "batch-b"]) {
          await click("移除记录", () => row(name));
          await click("移除记录", () => el('[role="alertdialog"]'));
          await wait("旧记录", () => !row(name));
        }
        report(true, "旧记录已移除");
        return;
      }
      if (["owned", "window", "all"].includes(mode)) {
        await wait("已有服务", () => row("external")?.textContent.includes("运行中"));
        if (mode === "owned") {
          await click("启动", () => row("owned"));
          await wait("本次服务", () => row("owned")?.textContent.includes("运行中"));
        }
        window.dispatchEvent(new Event("ox-close"));
        await wait("退出列表", () => el(".exit-overlay")?.textContent.includes("external"));
        if (mode === "owned" && !el(".exit-overlay .force-warning")?.textContent.includes("owned")) {
          throw new Error("退出前未显示强制结束范围");
        }
        if (mode === "owned" && !el(".exit-overlay").textContent.includes("Ctrl+C")) {
          throw new Error("退出前未提示通用控制台中断风险");
        }
        const label = { owned: "停止本次并关闭", window: "仅关闭窗口", all: "全部停止并退出" }[mode];
        await click(label, () => el(".exit-overlay"));
        return;
      }
      if (mode === "compact") {
        await click("检查更新");
        await wait("无发行版提示", () => button(document, "暂无正式版") && !el(".toast.update"));
      }
      await click("添加服务");
      await verifyEditor();
      input("#name", "ui-probe");
      input("#program", "./probe.exe");
      input("#args", "serve");
      input("#stop-command", "stop.exe");
      await click("保存配置");
      await wait("停止命令缺少目录", () => el(".service-editor [role=alert]")?.textContent.includes("目录"));
      input("#stop-command", "./probe.exe stop ${OXMGR_SERVICE_PORT}");
      await click("保存配置");
      await wait("使用端口变量需要本机端口", () => el(".service-editor [role=alert]")?.textContent.includes("TCP 端口"));
      input("#stop-command", "  ./probe.exe stop  ");
      await wait("自定义命令风险提示", () => el("#stop-warning")?.textContent.includes("当前实例"));
      el(".automation summary").click();
      input("#cron-restart", "0 0 1 1 *");
      input("#health-command", "./probe.exe check");
      await pause(90);
      input("#health-interval", "1");
      input("#health-timeout", "3");
      input("#health-failures", "2");
      input("#max-restarts", "3");
      const limitHelp = help("max-restarts");
      limitHelp.scrollIntoView({ block: "end" });
      limitHelp.focus();
      await verifyTip(limitHelp, "手动重启");
      limitHelp.blur();
      await wait("帮助失焦", () => !el(".field-tooltip"));
      if (mode === "compact") {
        const scroll = el(".service-editor .edit-scroll");
        const actions = el(".service-editor .dialog-actions").getBoundingClientRect();
        if (innerWidth > 860 || innerHeight > 580 || !scroll.scrollTop || scroll.scrollWidth > scroll.clientWidth + 1 ||
            actions.bottom > innerHeight || actions.top < scroll.getBoundingClientRect().bottom - 1) {
          throw new Error("小窗口编辑器滚动异常 " + [innerWidth, innerHeight, scroll.scrollTop, scroll.scrollWidth, scroll.clientWidth].join("/"));
        }
        report(true, "最小窗口布局");
        return;
      }
      input("#namespace", "存储");
      input("#start-order", "20");
      input("#cwd", ".");
      await click("使用独立临时目录");
      if (!el("#env").value.includes("TEMP=${OXMGR_DESKTOP_DIR}/./tmp")) throw new Error("独立临时目录未使用程序目录变量");
      input("#stop-timeout", "2");
      input("#env", "GREETING=你好 $$100");
      await click("保存配置");
      const probe = () => row("ui-probe");
      await wait("仅保存", () => probe()?.textContent.includes("已停止"));
      await click("编辑", probe);
      if (el("#stop-timeout").value !== "2" || el("#stop-method") ||
          el("#stop-command").value !== "./probe.exe stop" || el("#allow-force-kill").checked) {
        throw new Error("自定义停机、强制结束开关或等待时间未保存");
      }
      if (el("#health-command").value !== "./probe.exe check" || el("#health-interval").value !== "1"
        || el("#cron-restart").value !== "0 0 1 1 *" || el("#max-restarts").value !== "3") throw new Error("自动化配置未保存");
      await click("复制配置");
      input("#port", "39337");
      el("#allow-force-kill").click();
      await wait("强制结束风险", () => el("#stop-warning")?.textContent.includes("数据丢失"));
      if (!el("#stop-warning").textContent.includes("78")) throw new Error("自定义工具缺少身份核验失败保护提示");
      input("#stop-command", "./tools/stop.exe --local");
      if (el("#stop-timeout").value !== "2") throw new Error("停止等待时间未复制");
      input("#start-order", "10");
      await click("保存配置");
      await wait("复制", () => row("ui-probe-copy"));
      await wait("排序", () => el("tbody .proc-name")?.textContent === "ui-probe-copy");
      const groups = el(".select-label select");
      groups.value = "namespace";
      groups.dispatchEvent(new Event("change", { bubbles: true }));
      await wait("分组", () => el("tbody")?.textContent.includes("存储"));
      await click("编辑", () => row("ui-probe-copy"));
      if (el("#port").value !== "39337" || el("#stop-command").value !== "./tools/stop.exe --local") throw new Error("启停配置未保存");
      if (!el("#allow-force-kill").checked) throw new Error("强制结束开关未保存");
      el("#allow-force-kill").click();
      input("#stop-command", "   ");
      await wait("清空自定义停止命令", () => el("#stop-warning")?.textContent.includes("移除原自定义停止命令") &&
        el("#stop-warning").textContent.includes("Ctrl+C"));
      input("#port", "");
      input("#name", "copy-renamed");
      await click("保存配置");
      const renamed = () => row("copy-renamed");
      await wait("改名", () => renamed() && !row("ui-probe-copy"));
      await click("启动", renamed);
      await wait("通用停机副本运行", () => renamed()?.querySelector(".health.healthy"));
      await click("停止", renamed);
      await wait("通用停机确认", () => el('[role="alertdialog"]')?.textContent.includes("Ctrl+C"));
      await click("停止", () => el('[role="alertdialog"]'));
      await wait("通用停机副本停止", () => renamed()?.textContent.includes("已停止"));
      await click("编辑", renamed);
      if (el("#stop-method") || el("#allow-force-kill").checked || el("#stop-command").value ||
          el("#port").value || !el("#stop-warning").textContent.includes("Ctrl+C")) throw new Error("清空命令后未恢复通用停机");
      await click("删除");
      await click("确认删除");
      await wait("删除", () => !row("copy-renamed"));
      await click("启动", probe);
      await wait("运行", () => probe()?.textContent.includes("运行中"));
      await wait("周期检测成功", () => probe()?.querySelector(".health.healthy"));
      await click("编辑", probe);
      if (el("#allow-force-kill").checked) throw new Error("副本的开关影响了原服务");
      input("#env", "GREETING=修改后");
      input("#stop-timeout", "1");
      await click("保存配置");
      await wait("待应用", () => probe()?.textContent.includes("重启后生效"));
      await click("重启", probe);
      await wait("自定义停机确认", () => el('[role="alertdialog"]')?.textContent.includes("自定义停止命令"));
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
      probe().click();
      await wait("正常停机结果", () => el(".drawer .kv")?.textContent.includes("正常停机"));
      el('.drawer [aria-label="关闭"]').click();
      await click("编辑", probe);
      await click("删除");
      await click("确认删除");
      await wait("移除", () => !probe() && !el(".service-editor"));
      await click("添加服务");
      input("#name", "ui-job");
      input("#program", "./probe.exe");
      input("#args", "job 120");
      el(".automation summary").click();
      input("#schedule", "*/5 * * * * *");
      await click("保存配置");
      const job = () => row("ui-job");
      await click("启用计划", job);
      if (el('[role="alertdialog"]')) throw new Error("通用停机不应要求用户配置命令");
      await wait("定时执行", () => job()?.textContent.includes("成功") && job()?.textContent.includes("已计划"));
      window.dispatchEvent(new Event("ox-close"));
      await wait("计划仍属本次窗口", () => el(".exit-overlay")?.textContent.includes("本次窗口启动了 ui-job"));
      await click("取消", () => el(".exit-overlay"));
      await click("暂停计划", job);
      await click("暂停计划", () => el('[role="alertdialog"]'));
      await wait("暂停", () => job()?.querySelector(".pill")?.textContent.includes("暂停"));
      await click("编辑", job);
      if (el("#schedule").value !== "*/5 * * * * *" || el("#stop-command").value || el("#allow-force-kill").checked) {
        throw new Error("任务计划或通用停机配置未保留");
      }
      await click("删除");
      await click("确认删除");
      await wait("删除任务", () => !job() && !el(".service-editor"));
      report(true, "完成");
    } catch (error) {
      report(false, String(error.message));
    }
  });
})();
