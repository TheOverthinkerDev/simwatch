/* Phần dùng chung cho WebUI của SimWatch và K40S Fixes: gọi lệnh root qua ksu.exec, định dạng, nút xác nhận hai bước. */
(function (w) {
  "use strict";
  let seq = 0;
  const MARK = "@@k40@@";

  const hasKsu = () => typeof w.ksu !== "undefined" && typeof w.ksu.exec === "function";

  function run(cmd) {
    return new Promise(res => {
      if (!hasKsu()) return res({ code: -1, out: "", err: "no-ksu" });
      const cb = "__k40cb" + (seq++);
      w[cb] = (code, out, err) => { delete w[cb]; res({ code, out: out || "", err: err || "" }); };
      try { w.ksu.exec(cmd, "{}", cb); } catch (e) { delete w[cb]; res({ code: -1, out: "", err: String(e) }); }
    });
  }

  // Nhiều lệnh trong một lần gọi su: { tên: lệnh } -> { tên: đầu ra }. Mỗi lần gọi su mất vài chục mili giây.
  async function batch(cmds) {
    const script = Object.entries(cmds).map(([k, c]) => `echo "${MARK}${k}"; ${c}`).join("\n");
    const r = await run(script);
    const res = { ok: r.code === 0 || r.out.includes(MARK), err: r.err };
    let cur = null;
    for (const line of r.out.split("\n")) {
      if (line.startsWith(MARK)) { cur = line.slice(MARK.length).trim(); res[cur] = []; }
      else if (cur) res[cur].push(line);
    }
    for (const k of Object.keys(cmds)) res[k] = (res[k] || []).join("\n").trim();
    return res;
  }

  const $ = (sel, root) => (root || document).querySelector(sel);
  const esc = s => String(s == null ? "" : s).replace(/[&<>"]/g, c => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;" }[c]));
  const pad = n => String(n).padStart(2, "0");

  // 922 -> "15 phút 22 giây"; 14266 -> "3 giờ 57 phút"
  function dur(sec) {
    sec = Math.max(0, Math.round(+sec || 0));
    if (sec < 60) return sec + " giây";
    const h = Math.floor(sec / 3600), m = Math.floor(sec % 3600 / 60), s = sec % 60;
    if (h) return h + " giờ" + (m ? " " + m + " phút" : "");
    return m + " phút" + (s ? " " + s + " giây" : "");
  }
  // Số lớn + đơn vị nhỏ cho ô số liệu: 14266 -> ["3,9", "giờ"]
  function durParts(sec) {
    sec = Math.max(0, +sec || 0);
    if (sec < 60) return [String(Math.round(sec)), "giây"];
    if (sec < 3600) return [String(Math.round(sec / 60)), "phút"];
    return [(sec / 3600).toFixed(1).replace(".", ","), "giờ"];
  }
  function ago(sec) {
    sec = Math.max(0, Math.round(sec));
    if (sec < 60) return sec + " giây trước";
    if (sec < 3600) return Math.floor(sec / 60) + " phút trước";
    if (sec < 86400) return Math.floor(sec / 3600) + " giờ trước";
    return Math.floor(sec / 86400) + " ngày trước";
  }
  const hm = d => pad(d.getHours()) + ":" + pad(d.getMinutes());
  const dm = d => pad(d.getDate()) + "/" + pad(d.getMonth() + 1);

  // Nút nguy hiểm bấm hai bước ngay tại chỗ, không dùng hộp thoại confirm() (WebView của trình quản lý có thể không hiện).
  // box: phần tử chứa; idle: nhãn nút đầu; ask: nhãn nút xác nhận; go(): việc cần làm.
  function confirmAction(box, { idle, ask, danger, go }) {
    const render = step => {
      box.innerHTML = step
        ? `<div class="btn-row"><button class="btn btn--secondary" data-no>Huỷ</button><button class="btn btn--primary${danger ? " is-danger" : ""}" data-yes>${esc(ask)}</button></div>`
        : `<button class="btn btn--secondary${danger ? " is-danger" : ""}" data-ask>${esc(idle)}</button>`;
      const q = k => box.querySelector(`[data-${k}]`);
      if (step) {
        q("no").onclick = () => { render(false); q("ask").focus(); };
        q("yes").onclick = async () => { q("yes").disabled = q("no").disabled = true; await go(); render(false); };
        q("no").focus();
      } else q("ask").onclick = () => render(true);
    };
    render(false);
  }

  const ICON = {
    back: '<svg class="back" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M10 3 5 8l5 5"/></svg>',
    go: '<svg class="go" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="m6 3 5 5-5 5"/></svg>',
    turn: '<svg class="turn" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M13.5 8a5.5 5.5 0 1 1-1.6-3.9"/><path d="M13.5 2.5v3h-3"/></svg>',
  };

  w.K40 = { hasKsu, run, batch, $, esc, pad, dur, durParts, ago, hm, dm, confirmAction, ICON };
})(window);
