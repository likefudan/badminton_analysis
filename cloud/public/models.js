"use strict";
// 「模型管理」页（#/models，超级管理员和管理员）：App 用的分析模型。内容来自 GET /models/releases：
// 每个发布版本的发布记录（scripts/model_release.py 写、发布时一起传上来）和线上当前的版本。
// 上半部分按类型（人体检测、骨架、找球……）列出每个模型的各个版本；下半部分是每个发布版本包含哪些模型版本。
// 第一版只读：切换当前版本、回退在第二批做。用到 app.js 里的 api、el、$。

const Models = (() => {
  let data = null;
  let error = "";

  const day = (iso) => (iso ? new Date(iso).toLocaleDateString("zh-CN", { year: "numeric", month: "numeric", day: "numeric" }) : "");
  const mb = (b) => (b ? (b / 2 ** 20).toFixed(1) + " MB" : "");

  function card(title) {
    const c = el("section", "card");
    if (title) c.append(el("h2", "", title));
    return c;
  }

  function tag(text, cls) {
    return el("span", "tag" + (cls ? " " + cls : ""), text);
  }

  // 一个模型版本的测速：Mac（这台 M5）和真机
  function speed(checks) {
    const parts = [];
    const ms = (x) => (x == null ? "" : `${x} ms`);
    const files = Object.entries((checks && checks.mac_ms) || {});
    for (const [f, t] of files) {
      const b = f.match(/_b(\d)_/);
      const who = b ? `${b[1]} 人` : files.length > 1 ? f : "";
      const unit = checks.units === "cpu" ? "CPU" : "神经引擎";
      parts.push(`Mac ${who ? who + " " : ""}${unit} ${ms(t.app_unit)}${t.gpu != null ? ` · GPU ${ms(t.gpu)}` : ""}`);
    }
    const ip = checks && checks.iphone_ms;
    if (ip) {
      const vals = Object.entries(ip).filter(([k]) => k !== "note").map(([k, v]) => (k === "app_unit" ? "" : k + " ") + ms(v));
      parts.push(`iPhone ${vals.join("，")}${ip.note ? "（" + ip.note + "）" : ""}`);
    }
    return parts.join("\n") || "—";
  }

  function offUnit(checks) {
    const off = (checks && checks.ops_off_unit) || {};
    const n = Object.values(off).reduce((a, o) => a + Object.values(o).reduce((x, y) => x + y, 0), 0);
    return n ? tag(`${n} 个操作不在神经引擎上`, "warn") : null;
  }

  // 类型 -> 模型名 -> 版本 -> {model, releases: [发布版本]}，按发布记录从旧到新汇总
  function byKind(releases) {
    const kinds = new Map();
    for (const r of [...releases].reverse()) {
      for (const k of r.kinds || []) {
        if (!kinds.has(k.kind)) kinds.set(k.kind, { label: k.label, models: new Map() });
        const kk = kinds.get(k.kind);
        for (const m of k.models || []) {
          if (!kk.models.has(m.name)) kk.models.set(m.name, { label: m.label, versions: new Map() });
          const vs = kk.models.get(m.name).versions;
          if (!vs.has(m.version)) vs.set(m.version, { model: m, releases: [] });
          vs.get(m.version).releases.push(r.version);
        }
      }
    }
    return kinds;
  }

  function details(summary, obj) {
    const d = el("details");
    d.append(el("summary", "quiet", summary), el("pre", "", JSON.stringify(obj, null, 1)));
    return d;
  }

  function modelsSection(releases, current) {
    const out = [];
    const live = releases.find((r) => r.version === current);
    const liveVersions = new Set((live ? live.kinds : []).flatMap((k) => k.models.map((m) => m.name + "@" + m.version)));
    for (const [, k] of byKind(releases)) {
      const c = card(k.label);
      for (const [name, m] of k.models) {
        c.append(el("h3", "", m.label || name));
        const t = el("table");
        const head = el("tr");
        for (const h of ["版本", "来源和许可证", "测速", "说明"]) head.append(el("th", "", h));
        t.append(head);
        for (const [ver, v] of [...m.versions].reverse()) {
          const x = v.model;
          const tr = el("tr");
          const vcell = el("td");
          vcell.append(el("div", "ver", ver));
          if (liveVersions.has(name + "@" + ver)) vcell.append(tag("线上", "live"));
          const warn = offUnit(x.checks);
          if (warn) vcell.append(warn);
          vcell.append(el("div", "quiet", `${mb(x.bytes)} · 在 ${v.releases.join("、")}`));
          const src = el("td");
          const s = x.source || {};
          src.append(el("div", "", s.license || ""), el("div", "quiet", s.training_data || ""));
          if (s.upstream) {
            const a = el("a", "quiet", /^https?:/.test(s.upstream) ? "下载地址" : s.upstream);
            if (/^https?:/.test(s.upstream)) { a.href = s.upstream; a.target = "_blank"; a.rel = "noopener"; }
            src.append(el("div", "", ""), a);
          }
          const sp = el("td");
          sp.style.whiteSpace = "pre-line";
          sp.textContent = speed(x.checks);
          const note = el("td");
          note.append(el("div", "", x.notes || ""));
          const ex = x.export || {};
          note.append(el("div", "quiet", [ex.script, ex.precision, ex.rewrites && `改写：${ex.rewrites}`, ex.commit && `commit ${ex.commit.slice(0, 7)}`].filter(Boolean).join(" · ")));
          note.append(details("全部细节", x));
          tr.append(vcell, src, sp, note);
          t.append(tr);
        }
        c.append(t);
      }
      out.push(c);
    }
    return out;
  }

  function releasesSection(releases, current) {
    const c = card("发布的版本");
    c.append(el("p", "quiet", "App 下载的是线上版本。一个模型没变就沿用原来的版本号。"));
    const t = el("table");
    const head = el("tr");
    for (const h of ["版本", "包含的模型", "说明"]) head.append(el("th", "", h));
    t.append(head);
    for (const r of releases) {
      const tr = el("tr");
      const v = el("td");
      v.append(el("div", "ver", r.version));
      if (r.version === current) v.append(tag("线上", "live"));
      if (r.backfilled) v.append(tag("补的记录"));
      v.append(el("div", "quiet", day(r.created)));
      const ms = el("td");
      for (const k of r.kinds || []) {
        for (const m of k.models || []) {
          const line = el("div", "");
          line.append(el("span", "quiet", k.label + "："), el("span", "", (m.label || m.name) + " "), el("span", "ver", m.version));
          if (m.changed && r.previous) line.append(tag("新"));
          ms.append(line);
        }
      }
      const n = el("td");
      n.append(el("div", "", r.note || ""));
      n.append(el("div", "quiet", [r.previous && `上一版 ${r.previous}`, r.git_commit && `commit ${r.git_commit.slice(0, 7)}`,
        r.storage && `文件在 ${r.storage.provider}`].filter(Boolean).join(" · ")));
      tr.append(v, ms, n);
      t.append(tr);
    }
    c.append(t);
    return c;
  }

  function render() {
    const box = $("modelsBody");
    box.replaceChildren();
    if (error) { box.append(el("p", "err", error)); return; }
    if (!data) { box.append(el("p", "quiet", "读取中…")); return; }
    const releases = data.releases || [];
    if (!releases.length) {
      box.append(el("p", "quiet", data.current ? `线上版本 ${data.current} 还没有发布记录。` : "还没有发布过模型。"));
      return;
    }
    if (data.current && !releases.some((r) => r.version === data.current)) {
      box.append(el("p", "err", `线上版本 ${data.current} 没有发布记录`));
    }
    box.append(releasesSection(releases, data.current), ...modelsSection(releases, data.current));
  }

  async function open() {
    error = "";
    render();
    try {
      data = await api("/models/releases");
    } catch (e) {
      error = "读取失败：" + e.message;
    }
    if (location.hash === "#/models") render();
  }

  return { open };
})();
