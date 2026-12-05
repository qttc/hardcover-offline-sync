// Shared mockup runtime: screen list in the side panel, notes, click and ←/→ navigation, KOReader building blocks.
// Actions are written as data-act="name" or data-act="name:arg".
const Kit = (() => {
  const $ = s => document.querySelector(s);
  const state = { screen: 0, sub: null };
  let cfg;

  // Card rating as CardDraft.formatRating prints it: 4, 4,5.
  const num = n => String(n).replace(".", ",");

  const titlebar = (title, sub, { back = true, close = true, left = false } = {}) => `<div class="titlebar ${left ? "left" : ""}">
    <button class="icon-btn" data-act="back" ${back ? "" : "disabled"} aria-label="Back">‹</button>
    <h1>${title}${sub ? `<span class="sub">${sub}</span>` : ""}</h1>
    <button class="icon-btn" data-act="close" ${close ? "" : "disabled"} aria-label="Close">✕</button>
  </div>`;

  // list: [text, act, class, disabled]
  const buttons = list => `<div class="buttons">${list.map(([text, act, cls = "", disabled]) =>
    `<button class="${cls}" data-act="${act}" ${disabled ? "disabled" : ""}>${text}</button>`).join("")}</div>`;

  const steps = (count, cur) => `<div class="steps">${Array.from({ length: count }, (_, i) =>
    `<i class="${i < cur ? "done" : i === cur ? "cur" : ""}"></i>`).join("")}</div>`;

  const item = (title, sub, right = "", act = "", cls = "") =>
    `<div class="item ${cls}" ${act ? `data-act="${act}"` : ""}><div class="grow"><div class="t">${title}</div>${sub ? `<div class="tiny">${sub}</div>` : ""}</div>${right ? `<div class="r">${right}</div>` : ""}</div>`;

  const overlay = html => `<div class="overlay">${html}</div>`;

  const dialog = (title, body, buttonRows) => `<div class="dialog">
    ${title ? `<div class="dialog-title">${title}</div>` : ""}
    <div class="dialog-body">${body}</div>${buttonRows}</div>`;

  // KOReader SpinWidget: value between ▲ and ▼, buttons below. act receives :up / :down.
  const spin = ({ title, value, hint, act, min, max, buttonRows }) => dialog(title, `<div class="spin">
      <button data-act="${act}:up" ${max ? "disabled" : ""}>▲</button>
      <div class="spin-value">${value}</div>
      <button data-act="${act}:down" ${min ? "disabled" : ""}>▼</button>
    </div><div class="tiny center">${hint}</div>`, buttonRows);

  // The engine's progress screen, shared by the wizard and the regular sync.
  const sending = ({ head, sub, pct, rows }) => titlebar("Sending", "Wi-Fi on", { back: false, close: false }) + `
    <div class="body">
      <div class="center lead-in"><div class="big">${head}</div><div class="muted">${sub}</div></div>
      <div class="meter"><span style="width:${pct}%"></span></div>
      <div class="list">${rows.map(([t, sub, mark]) => item(t, sub, mark)).join("")}</div>
    </div>` + buttons([["Stop", "close"], ["Done", "next", "primary", true]]);

  function move(delta) {
    state.sub = null;
    state.screen = Math.min(Math.max(state.screen + delta, 0), cfg.screens.length - 1);
  }

  function openSub(key) {
    const host = cfg.subs[key].host;
    if (cfg.screens[state.screen].key !== host) state.screen = cfg.screens.findIndex(s => s.key === host);
    state.sub = key;
  }

  function defaultAct(name, arg) {
    switch (name) {
      case "go": state.screen = +arg; state.sub = null; break;
      case "sub": openSub(arg); break;
      case "subclose": state.sub = null; break;
      case "next": move(1); break;
      case "prev": case "back": state.sub ? state.sub = null : move(-1); break;
      case "close": state.screen = 0; state.sub = null; break;
      case "link": location.href = arg; break;
    }
  }

  const navButton = (name, act, cur) => `<li><button data-act="${act}" class="${cur ? "cur" : ""}">${name}</button></li>`;

  function render() {
    const sc = cfg.screens[state.screen];
    const sub = state.sub && cfg.subs[state.sub];
    const html = cfg.views[sc.key](sc);
    $("#device").innerHTML = !sub ? html : sub.overlay ? html + overlay(cfg.views[state.sub](sc)) : cfg.views[state.sub](sc);
    $("#nav").innerHTML = cfg.screens.map((s, i) => navButton(s.name, `go:${i}`, i === state.screen && !state.sub)).join("")
      + Object.entries(cfg.subs || {}).map(([k, s]) => navButton(s.name, `sub:${k}`, state.sub === k)).join("");
    $("#note").innerHTML = (cfg.notes[state.sub || sc.key] || [])
      .map(t => `<p class="${t.startsWith("Question:") ? "q" : ""}">${t}</p>`).join("");
  }

  // cfg: { screens: [{key, name}], views: {key: screen => html}, subs: {key: {name, host, overlay}}, notes: {key: [text]}, onAct }
  // onAct(name, arg, screen) returns true when it handled the action itself.
  function start(config) {
    cfg = config;
    const thumb = location.hash.match(/^#thumb=(\d+)/);
    if (thumb) { document.body.classList.add("thumb"); state.screen = +thumb[1]; }
    document.addEventListener("click", e => {
      const el = e.target.closest("[data-act]");
      if (!el) return;
      const [name, arg] = el.dataset.act.split(":");
      if (!cfg.onAct?.(name, arg, cfg.screens[state.screen])) defaultAct(name, arg);
      render();
    });
    document.addEventListener("keydown", e => {
      if (e.key === "ArrowRight" || e.key === "ArrowLeft") { move(e.key === "ArrowRight" ? 1 : -1); render(); }
    });
    render();
  }

  return { state, start, move, num, titlebar, buttons, steps, item, overlay, dialog, spin, sending };
})();
