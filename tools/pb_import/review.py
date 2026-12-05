"""PocketBook -> Hardcover import: review page from candidates.json.

Usage: python3 -I review.py <dir with candidates.json>   ->  <dir>/review.html

The page works offline from file://: books are grouped by what has to be checked, every decision is edited in the
browser and «Скачать решения» saves decisions.json, which push.py reads. Nothing is sent from the page.
"""
import json
import os
import sys

PAGE = r"""<!doctype html>
<html lang="ru"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>PocketBook в Hardcover</title>
<style>
:root{--bg:#f6f5f2;--card:#fff;--fg:#1d1d1b;--muted:#6f6d68;--line:#e2dfd8;--accent:#2f5d8a;--warn:#8a5a00;--warn-bg:#fdf3dc;--ok:#246b3d}
*{box-sizing:border-box}
body{margin:0;background:var(--bg);color:var(--fg);font:15px/1.5 -apple-system,system-ui,sans-serif}
main{max-width:1040px;margin:0 auto;padding:28px 16px 110px}
h1{font-size:24px;margin:0 0 16px}
h2{font-size:18px;margin:0}
a{color:var(--accent)}
.todo{background:var(--card);border:1px solid var(--line);border-radius:10px;padding:16px 20px;margin-bottom:28px}
.todo ol{margin:6px 0 12px;padding-left:22px}
.todo .counts{display:grid;grid-template-columns:repeat(auto-fill,minmax(300px,1fr));gap:2px 24px;color:var(--muted);font-size:14px}
.todo .counts b{color:var(--fg)}
section{margin-bottom:32px}
.head{display:flex;justify-content:space-between;align-items:baseline;gap:16px;border-bottom:2px solid var(--fg);padding-bottom:6px}
.head .why{color:var(--muted);font-size:14px;margin:6px 0 12px}
.toggle{font-size:14px;white-space:nowrap}
.toggle button{background:none;border:0;color:var(--accent);cursor:pointer;font:inherit;padding:0 4px;text-decoration:underline}
.card{display:grid;grid-template-columns:minmax(0,2fr) minmax(0,3fr);gap:20px;background:var(--card);border:1px solid var(--line);border-radius:10px;padding:14px 18px;margin-bottom:10px}
.card.off{opacity:.6}
.title{font-weight:600}
.m{color:var(--muted);font-size:13px}
.send{display:flex;gap:12px;align-items:flex-start}
.send input[type=checkbox]{width:22px;height:22px;margin:2px 0 0;flex:none;accent-color:var(--accent)}
.send label{cursor:pointer}
.what{font-weight:600}
.check{display:inline-block;background:var(--warn-bg);color:var(--warn);border-radius:4px;padding:1px 8px;font-size:12px;font-weight:600;margin-right:6px}
.note{color:var(--warn);font-size:13px;margin-top:4px}
.match{margin-top:6px;font-size:14px}
.match.big{font-size:16px;font-weight:600;background:var(--warn-bg);border-radius:6px;padding:6px 10px}
details.edit{margin-top:8px;font-size:14px}
details.edit summary{cursor:pointer;color:var(--accent);width:max-content}
.form{display:grid;grid-template-columns:110px minmax(0,1fr);gap:6px 10px;align-items:center;margin-top:8px}
select,input[type=text],input[type=date]{font:inherit;font-size:14px;width:100%;padding:4px 6px;border:1px solid var(--line);border-radius:5px;background:#fff;color:var(--fg)}
details.group summary{cursor:pointer;font-size:18px;font-weight:600;border-bottom:2px solid var(--fg);padding-bottom:6px}
.bar{position:fixed;left:0;right:0;bottom:0;background:var(--fg);color:#fff}
.bar div{max-width:1040px;margin:0 auto;padding:12px 16px;display:flex;justify-content:space-between;align-items:center;gap:16px}
.bar button{font:inherit;font-weight:600;padding:9px 18px;border:0;border-radius:7px;background:#fff;color:var(--fg);cursor:pointer}
</style></head><body><main>
<h1>PocketBook → Hardcover</h1>
<div class="todo"><b>Что сделать</b>
<ol><li>Пролистай группы. Проверять нужно только карточки с пометкой <span class="check">проверь</span>, остальное уже решено.</li>
<li>Нажми «Скачать решения» внизу экрана – сохранится файл decisions.json.</li>
<li>Напиши в чат «готово».</li></ol>
<div class="counts" id="counts"></div></div>
<div id="groups"></div>
</main>
<div class="bar"><div><span id="total"></span><button id="dl">Скачать решения</button></div></div>
<script>
const DATA = __DATA__;
const STATUS = {read:"Прочитано", dnf:"Брошено", paused:"Отложена", want:"Хочу прочитать", add_dates:"Добавить даты к полке", skip:"не отправлять"};
const SHELF_STATUS = {1:"Хочу прочитать",2:"Читаю",3:"Прочитано",4:"Отложена",5:"Брошено"};
const METHOD = {isbn:"по ISBN", isbn_search:"по ISBN", title:"по названию и автору", author:"только по автору", isbn_suspect:"ISBN ведёт на другую книгу", weak:"слабое", alias:"по оригинальному названию"};
const SURE = m => ["isbn","isbn_search","title"].includes(m);
const GROUPS = [
 ["A","Уже на полке без дат","Книга на полке, но без дат чтения. Добавится только чтение с датами из PocketBook, статус и оценка не меняются."],
 ["B","Прочитаны, нет на полке","Найдены по ISBN или по названию и автору. Уйдут на полку как «Прочитано» с датами."],
 ["C","Проверь совпадение","Подобрана самая похожая книга. Открой ссылку и отметь «Это она», если книга та; если нет – вставь ссылку в «изменить»."],
 ["D","Не найдены","На Hardcover ничего похожего. Найди книгу по ссылке поиска и вставь её адрес в «изменить» – или пропусти."],
 ["E","Начаты и брошены","Уйдут как «Брошено» с процентом прогресса и датой последнего открытия. Если собираешься дочитать – поменяй статус на «Отложена»."],
 ["F","Не открывались","Можно добавить в «Хочу прочитать»."],
 ["G","Уже на полке с датами – ничего не нужно","Только для сведения, не отправляются."]];
const esc = s => String(s ?? "").replace(/[&<>"]/g, c => ({"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;"}[c]));
const ru = d => d ? d.split("-").reverse().join(".") : "?";
const range = (a,b) => { if (!a) return ru(b); const [x,y] = [ru(a),ru(b)]; return x.slice(6)===y.slice(6) ? `${x.slice(0,5)}–${y}` : `${x}–${y}`; };
const dated = s => s && s.reads.some(r => r.started_at || r.finished_at);
const state = {};

function groupOf(b){
  const o = b.options[0];
  if (o && o.on_shelf) return dated(o.on_shelf) || b.state==="never_opened" ? "G" : "A";
  if (b.state==="started") return "E";
  if (b.state==="never_opened") return "F";
  return !o || o.method==="weak" ? "D" : SURE(o.method) && !b.same_target ? "B" : "C";
}
function initState(b){
  const g = groupOf(b), o = b.options[0];
  const choice = o && o.method!=="weak" ? 0 : -1;  // a hit without the author is noise, not a guess
  const status = {A:"add_dates",B:"read",C:"read",D:"read",E:"dnf",F:"want",G:"skip"}[g];
  const send = ["A","B","E"].includes(g) && SURE(o && o.method) && !b.same_target;
  return {group:g, send, choice, status, manual:"", started_at:b.started_at||"", finished_at:b.finished_at||"", rating:""};
}
function target(b, st){ return st.manual ? {manual:st.manual} : b.options[st.choice] || null; }
function needsCheck(b, st){
  const t = target(b, st);
  return st.group!=="G" && (!t || (!t.manual && !SURE(t.method)) || !!b.same_target);
}
function pbText(b){
  if (b.state==="finished") return `PocketBook: прочитана ${ru(b.finished_at)}, добавлена ${ru(b.date_added)}`;
  if (b.state==="started") return `PocketBook: ${Math.round(b.pct*100)}% (${b.cpage} из ${b.npage}), открыта ${ru(b.first_open)}, последний раз ${ru(b.last_open)}`;
  return `PocketBook: не открывалась, добавлена ${ru(b.date_added)}`;
}
function whatText(b, st){
  const t = target(b, st);
  if (!t || st.status==="skip") return "Ничего не отправится: книга не выбрана";
  const approx = b.started_rule==="prev_finish" || b.started_rule==="added" ? " (начало ≈)" : "";
  const dates = range(st.started_at, st.finished_at);
  const stars = st.rating ? `, оценка ★${st.rating}` : "";
  const pages = t.edition_pages ? ` ≈ ${Math.floor(b.pct*t.edition_pages)} стр.` : "";
  if (st.status==="add_dates") return b.state==="finished"
    ? `Добавить даты чтения ${dates}${approx} к книге на полке` : `Добавить чтение с ${ru(st.started_at)}, прогресс ${Math.round(b.pct*100)}%, к книге на полке`;
  if (st.status==="read") return `На полку: Прочитано, ${dates}${approx}${stars}`;
  if (st.status==="want") return `На полку: Хочу прочитать${stars}`;
  return `На полку: ${STATUS[st.status]}, начата ${ru(st.started_at)}, прогресс ${Math.round(b.pct*100)}%${pages}${stars}`;
}
function matchHtml(b, st){
  const t = target(b, st);
  const search = `<a href="https://hardcover.app/search?q=${encodeURIComponent(b.title.split("|")[0].replace(/\(ЛП\)/,"").trim())}&type=Books" target="_blank">искать на Hardcover</a>`;
  if (!t) return `<div class="match">Совпадение не выбрано · ${search}</div>`;
  if (t.manual) return `<div class="match">Hardcover: <a href="${esc(/^https?:/.test(t.manual) ? t.manual : "https://hardcover.app/books/"+t.manual)}" target="_blank">${esc(t.manual)}</a> (вставлено вручную)</div>`;
  const shelf = t.on_shelf ? `<div class="m">на полке: ${SHELF_STATUS[t.on_shelf.status_id]||""}${t.on_shelf.rating ? ", ★"+t.on_shelf.rating : ""}${dated(t.on_shelf) ? ", "+t.on_shelf.reads.filter(r=>r.started_at||r.finished_at).map(r=>range(r.started_at,r.finished_at)).join("; ") : ", без дат"}</div>` : "";
  const big = st.group==="C" ? " big" : "";
  const extra = SURE(t.method) ? "" : ` · ${search}`;
  return `<div class="match${big}">Hardcover: <a href="https://hardcover.app/books/${esc(t.slug)}" target="_blank">${esc(t.title)}</a>
    <span class="m">${esc((t.authors||[]).join(", "))} · ${t.year||"?"} · ${METHOD[t.method]}</span>${extra}</div>${shelf}`;
}
function editHtml(b, st){
  const id = b.pb_id, isA = st.group==="A";
  const opt = (v,l,cur) => `<option value="${v}" ${String(v)===String(cur)?"selected":""}>${esc(l)}</option>`;
  const matches = b.options.map((o,i) => opt(i, `${o.title} · ${o.year||"?"} · ${o.edition_pages||"?"} стр. · ${METHOD[o.method]}${o.on_shelf?" · на полке":""}`, st.choice)).join("") + opt(-1,"не отправлять",st.choice);
  const statuses = (isA ? ["add_dates","skip"] : ["read","dnf","paused","want","skip"]).map(s => opt(s, STATUS[s], st.status)).join("");
  const ratings = [opt("","без оценки",st.rating)].concat([...Array(10)].map((_,i) => opt((i+1)/2, "★ "+(i+1)/2, st.rating))).join("");
  return `<details class="edit" ${st.open?"open":""}><summary>изменить</summary><div class="form">
    <label for="c${id}">Книга</label><select id="c${id}" data-k="choice">${matches}</select>
    <label for="u${id}">или ссылка</label><input id="u${id}" type="text" data-k="manual" placeholder="https://hardcover.app/books/…" value="${esc(st.manual)}">
    <label for="s${id}">Статус</label><select id="s${id}" data-k="status">${statuses}</select>
    <label for="a${id}">Начало</label><input id="a${id}" type="date" data-k="started_at" value="${st.started_at}">
    <label for="f${id}">Конец</label><input id="f${id}" type="date" data-k="finished_at" value="${st.finished_at}">
    ${isA ? "" : `<label for="r${id}">Оценка</label><select id="r${id}" data-k="rating">${ratings}</select>`}</div></details>`;
}
function card(b){
  const st = state[b.pb_id];
  const series = b.series ? ` · ${esc(b.series)}${b.numinseries ? " #"+b.numinseries : ""}` : "";
  const notes = [];
  if (b.same_target) notes.push(`та же книга Hardcover, что у «${b.same_target.map(i => DATA.candidates.find(x=>x.pb_id===i).title).join("», «")}»`);
  if (b.volumes) notes.push(`${b.volumes.length} тома в PocketBook – одно чтение от начала первого до конца последнего`);
  if (b.duplicates) notes.push("в библиотеке PocketBook дважды, взята копия с прогрессом");
  const t = target(b, st);
  if (t && !t.manual && !t.edition_pages && ["dnf","paused"].includes(st.status)) notes.push("у издания нет числа страниц – прогресс не уйдёт");
  if (st.group==="G") return `<div class="card off"><div><div class="title">${esc(b.title)}</div><div class="m">${esc(b.author)}${series}</div><div class="m">${pbText(b)}</div></div><div>${matchHtml(b, st)}</div></div>`;
  const label = st.group==="C" ? "Это она – отправить" : "отправить";
  return `<div class="card ${st.send?"":"off"}" data-id="${b.pb_id}">
    <div><div class="title">${esc(b.title)}</div><div class="m">${esc(b.author)}${series}</div>
      <div class="m">${pbText(b)}</div><div class="m">ISBN ${b.isbns.join(", ") || "нет"}</div></div>
    <div><div class="send"><input type="checkbox" id="x${b.pb_id}" data-k="send" ${st.send?"checked":""}>
      <label for="x${b.pb_id}">${needsCheck(b, st) ? '<span class="check">проверь</span>' : ""}<span class="what">${esc(whatText(b, st))}</span><br><span class="m">${label}</span></label></div>
      ${matchHtml(b, st)}${notes.map(n => `<div class="note">${esc(n)}</div>`).join("")}${editHtml(b, st)}</div></div>`;
}
function render(){
  document.getElementById("groups").innerHTML = GROUPS.map(([g,title,why]) => {
    const list = DATA.candidates.filter(b => state[b.pb_id].group===g);
    if (!list.length) return "";
    if (g==="G") return `<section><details class="group"><summary>${title} · ${list.length}</summary><p class="m">${why}</p>${list.map(card).join("")}</details></section>`;
    return `<section data-g="${g}"><div class="head"><h2>${title} · ${list.length}</h2>
      <span class="toggle"><button data-all="1">выбрать все</button>/<button data-all="0">снять все</button></span></div>
      <div class="why m">${why}</div>${list.map(card).join("")}</section>`;
  }).join("");
  renderCounts();
}
function renderCounts(){
  const all = Object.values(state);
  document.getElementById("counts").innerHTML = GROUPS.map(([g,title]) => {
    const list = all.filter(s => s.group===g);
    return list.length ? `<div>${title}: <b>${list.length}</b>${g!=="G" ? `, отмечено ${list.filter(s=>s.send).length}` : ""}</div>` : "";
  }).join("");
  const n = all.filter(s => s.send).length;
  document.getElementById("total").textContent = `К отправке: ${n} ${n%10===1&&n%100!==11?"книга":n%10>=2&&n%10<=4&&(n%100<10||n%100>=20)?"книги":"книг"}`;
}
function rerender(id){
  const b = DATA.candidates.find(x => x.pb_id===id);
  document.querySelector(`.card[data-id="${id}"]`).outerHTML = card(b);
  renderCounts();
}
document.getElementById("groups").addEventListener("change", e => {
  const k = e.target.dataset.k, el = e.target.closest(".card"); if (!k || !el) return;
  const id = +el.dataset.id, st = state[id], b = DATA.candidates.find(x => x.pb_id===id);
  st.open = k!=="send";
  if (k==="send") st.send = e.target.checked;
  else if (k==="choice") { st.choice = +e.target.value; if (st.choice<0 && !st.manual) st.send = false; }
  else if (k==="manual") { st.manual = e.target.value.trim(); if (st.manual) st.choice = -1; }
  else st[k] = e.target.value;
  if (st.status==="skip" || !target(b, st)) st.send = false;
  rerender(id);
});
document.getElementById("groups").addEventListener("click", e => {
  const all = e.target.dataset.all; if (all===undefined) return;
  const g = e.target.closest("section").dataset.g;
  DATA.candidates.forEach(b => { const st = state[b.pb_id];
    if (st.group===g) st.send = all==="1" && st.status!=="skip" && !!target(b, st); });
  render();
});
function decisions(){
  return DATA.candidates.map(b => {
    const st = state[b.pb_id], o = st.manual ? null : b.options[st.choice] || null;
    // a pasted link wins over the dropdown; push.py resolves its slug or id to a book and edition
    return {pb_id:b.pb_id, title:b.title, author:b.author, group: st.group,
      send: st.send && (!!o || !!st.manual) && st.status!=="skip", status: st.status, manual: st.manual || null,
      book_id: o && o.book_id, slug: o && o.slug, edition_id: o && o.edition_id, edition_pages: o && o.edition_pages,
      on_shelf: o && o.on_shelf, started_at: st.started_at || null, finished_at: st.finished_at || null,
      rating: st.rating==="" || st.group==="A" ? null : +st.rating, pct: b.pct, date_added: b.date_added, ts_added: b.ts_added,
      last_open_iso: b.last_open_iso, finished_iso: b.finished_iso, pb_state: b.state};
  });
}
document.getElementById("dl").onclick = () => {
  const body = {generated_at: new Date().toISOString(), source_generated_at: DATA.generated_at,
                account_privacy_setting_id: DATA.account_privacy_setting_id, user_id: DATA.user_id, books: decisions()};
  const a = document.createElement("a");
  a.href = URL.createObjectURL(new Blob([JSON.stringify(body, null, 1)], {type:"application/json"}));
  a.download = "decisions.json"; document.body.appendChild(a); a.click(); a.remove();
  setTimeout(() => URL.revokeObjectURL(a.href), 1000);
};
DATA.candidates.forEach(b => state[b.pb_id] = initState(b));
render();
</script></body></html>
"""


def main():
    folder = sys.argv[1]
    with open(os.path.join(folder, "candidates.json"), encoding="utf-8") as f:
        data = json.load(f)
    payload = json.dumps(data, ensure_ascii=False).replace("</", "<\\/")
    path = os.path.join(folder, "review.html")
    with open(path, "w", encoding="utf-8") as f:
        f.write(PAGE.replace("__DATA__", payload))
    print(path)


if __name__ == "__main__":
    main()
