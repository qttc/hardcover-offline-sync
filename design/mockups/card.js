// Book card shared by the wizard (KOReader books) and the PocketBook import:
// the card, book and edition pickers, rating SpinWidget.
const Card = (() => {
  const { titlebar, steps, buttons, spin, num } = Kit;
  const STATUSES = [["want", "Хочу"], ["reading", "Читаю"], ["read", "Прочитано"], ["dnf", "Брошено"]];
  const STATUS_NAME = Object.fromEntries(STATUSES);
  const METHOD = { isbn: ["solid", "по ISBN"], title: ["dash", "по названию – проверь"], linked: ["", "привязана раньше"] };

  const pct = b => Math.round(b.read / b.pages * 100);
  const hours = m => `${Math.floor(m / 60)} ч ${m % 60} мин`;
  const stat = (label, value) => `<div><span class="tiny">${label}</span><b>${value}</b></div>`;
  const field = (label, value, cls = "", act = "") =>
    `<button class="field ${cls}" ${act ? `data-act="${act}"` : ""}><span class="tiny">${label}</span><b>${value}</b></button>`;

  const initial = b => ({ status: b.suggest, rating: b.rating || 0, daily: b.src === "ko", skip: false, confirmed: b.hc.method === "isbn" });
  const needsConfirm = (b, s) => (b.hc.method === "title" || !!b.wrongLink) && !s.confirmed;
  const blocked = (b, s) => s.skip || needsConfirm(b, s);
  const rateable = s => s.status === "read" || s.status === "dnf";
  // A wrong legacy link is fixed by picking another book; the card then shows that pick.
  const shown = (b, s) => b.wrongLink && s.confirmed ? b.fix : b.hc;
  const finish = b => b.end || b.last;

  function matchBox(b, s) {
    const hc = shown(b, s), wrong = b.wrongLink && !s.confirmed;
    const [cls, text] = s.confirmed && b.hc.method !== "isbn" ? ["solid", "подтверждено"] : METHOD[b.hc.method];
    return `<div>
      <div class="label">На Hardcover</div>
      ${wrong ? `<div class="warn">${b.wrongLink}</div>` : ""}
      <div class="box match">
        <div class="cover sm">${hc.title}</div>
        <div class="grow">
          <div class="strong">${hc.title} <span class="tiny">${hc.year}</span></div>
          <div class="tiny">${hc.edition}${hc.pages ? ` · ${hc.pages} стр.` : ""}</div>
          <span class="badge ${cls}">${text}</span>${hc.pages ? "" : `<span class="badge dash">нет числа страниц</span>`}
          <div class="chips">
            ${b.hc.method === "title" && !s.confirmed ? `<button class="chip on" data-act="confirm">Это она</button>` : ""}
            <button class="chip ${wrong ? "on" : ""}" data-act="sub:candidates">Другая книга</button>
            <button class="chip" data-act="sub:editions">Издание</button>
          </div>
        </div>
      </div>
    </div>`;
  }

  function dailyToggle(b, s) {
    return b.src === "ko"
      ? `<div class="box toggle" data-act="daily"><div><div class="strong">Прогресс по дням</div>
          <div class="tiny">${b.days} записей с прошлыми датами, ${b.start} – ${b.last}</div></div>
          <span class="check ${s.daily ? "on" : ""}"></span></div>`
      : `<div class="box toggle off"><div><div class="strong">Прогресс по дням</div>
          <div class="tiny">Нет: штатная читалка хранит только итог по книге</div></div><span class="check"></span></div>`;
  }

  function card(b, s, i, total) {
    const read = s.status === "read";
    return titlebar(`Книга ${i + 1} из ${total}`, b.author) + steps(total, i) + `
    <div class="body tight">
      <div class="row">
        <div class="cover">${b.title}</div>
        <div class="grow">
          <p class="book-title">${b.title}</p>
          <div class="muted">${b.author}${b.series ? " · " + b.series : ""}</div>
          <div class="bar"><span style="width:${pct(b)}%"></span></div>
          <div class="stats">${stat("прочитано", pct(b) + "%")}${b.src === "ko"
            ? stat("дней", b.days) + stat("время", hours(b.minutes))
            : stat("открыта", b.last) + stat("источник", "PocketBook")}</div>
        </div>
      </div>
      ${matchBox(b, s)}
      <div>
        <div class="label">Статус</div>
        <div class="seg">${STATUSES.map(([k, t]) => `<button data-act="status:${k}" class="${s.status === k ? "on" : ""}">${t}<span class="hint">${b.suggest === k ? "предложено" : "&nbsp;"}</span></button>`).join("")}</div>
        <div class="tiny mt">${b.why}</div>
      </div>
      <div class="fields">
        ${field("Начало", b.start || "–", b.start ? "" : "empty")}
        ${field("Окончание", read ? finish(b) : "–", read ? "" : "off")}
        ${field("Оценка", s.rating && rateable(s) ? num(s.rating) : "–", rateable(s) ? "" : "off", rateable(s) ? "sub:rating" : "")}
      </div>
      ${dailyToggle(b, s)}
    </div>` + buttons([["Пропустить", "skip"], ["Назад", "prev", "", i === 0], [i === total - 1 ? "К сводке" : "Дальше", "next", "primary", needsConfirm(b, s)]]);
  }

  function candidates(b) {
    const list = b.candidates || [
      [b.hc.title, `${b.author} · ${b.hc.year}`, b.hc.pages ? b.hc.pages + " стр." : "нет страниц", true],
      [b.hc.title + " (сборник)", `${b.author} · ${b.hc.year + 1}`, "нет страниц"],
    ];
    return titlebar("Выбор книги", b.title) + `
    <div class="body">
      <div class="search"><span>${b.title}</span><span class="tiny">поиск</span></div>
      <div class="tiny">Найдено по названию и автору${b.isbn ? "" : ". ISBN в файле нет"}.</div>
      <div class="list">${list.map(([t, meta, pages, best]) => `
        <div class="item" data-act="pick"><div class="cover sm">${t}</div>
          <div class="grow"><div class="t">${t}</div><div class="tiny">${meta}</div>${best ? `<span class="badge solid">лучшее совпадение</span>` : ""}</div>
          <div class="r">${pages}</div></div>`).join("")}
      </div>
      <div class="kb">${"йцукенгшщзхфывапролджэячсмитьб".split("").map(c => `<span>${c}</span>`).join("")}</div>
    </div>` + buttons([["Отмена", "subclose"], ["Искать по-английски", "noop"]]);
  }

  function editions(b, s) {
    const p = shown(b, s).pages || 704;
    const list = [
      ["Электронная книга", "рус. · 2021", p, true],
      ["Твёрдая обложка", "рус. · 2019", p + 32],
      ["Электронная книга", "англ.", Math.round(p * 1.3)],
      ["Аудиокнига", "рус. · 2020", null],
    ];
    return titlebar("Издание", b.title) + `
    <div class="body">
      <div class="tiny">Число страниц нужно, чтобы пересчитать страницы ${b.src === "ko" ? `KOReader (${b.pages})` : "файла"} в страницы книги.</div>
      <div class="list">${list.map(([t, meta, pages, cur]) => `
        <div class="item ${pages ? "" : "off"}" ${pages ? `data-act="pick"` : ""}>
          <span class="check round ${cur ? "on" : ""}"></span>
          <div class="grow"><div class="t">${t}</div><div class="tiny">${meta}</div></div>
          <div class="r">${pages ? pages + " стр." : "нет страниц"}</div></div>`).join("")}
      </div>
      <div class="box pad">
        <div class="label">Пересчёт</div>
        <div class="tiny">Страница 1000 из ${b.pages} → стр. ${Math.round(1000 / b.pages * p)} из ${p}</div>
      </div>
    </div>` + buttons([["Отмена", "subclose"], ["Выбрать", "pick", "primary"]]);
  }

  const spinValue = s => s.spin ?? (s.rating || 4);

  const rating = s => spin({
    title: "Оценка", value: num(spinValue(s)), hint: "От 0,5 до 5, шаг 0,5", act: "rate",
    max: spinValue(s) === 5, min: spinValue(s) === 0.5,
    buttonRows: buttons([["Без оценки", "unrate"]]) + buttons([["Отмена", "subclose"], ["Применить", "rate-apply", "primary"]]),
  });

  // Card actions; returns false for anything Kit handles by default.
  function act(name, arg, s) {
    switch (name) {
      case "status": s.status = arg; break;
      case "daily": s.daily = !s.daily; break;
      case "confirm": s.confirmed = true; break;
      case "pick": s.confirmed = true; Kit.state.sub = null; break;
      case "skip": s.skip = true; Kit.move(1); break;
      case "rate": s.spin = spinValue(s) + (arg === "up" ? 0.5 : -0.5); break;
      case "rate-apply": s.rating = spinValue(s); delete s.spin; Kit.state.sub = null; break;
      case "unrate": s.rating = 0; delete s.spin; Kit.state.sub = null; break;
      case "subclose": delete s.spin; return false;
      default: return false;
    }
    return true;
  }

  // Views and side-panel entries for a page that shows cards over `books` with `states`.
  const views = (books, states) => ({
    book: sc => card(books[sc.i], states[sc.i], sc.i, books.length),
    candidates: sc => candidates(books[sc.i]),
    editions: sc => editions(books[sc.i], states[sc.i]),
    rating: sc => rating(states[sc.i]),
  });

  const SUBS = {
    candidates: { name: "Выбор книги (из карточки)", host: "book" },
    editions: { name: "Выбор издания (из карточки)", host: "book" },
    rating: { name: "Оценка (из карточки)", host: "book", overlay: true },
  };

  const NOTES = {
    candidates: [
      "Кандидаты: сначала по ISBN, потом по названию и автору. Поиск руками – клавиатура KOReader, это штатный search_dialog.lua.",
      "У каждого кандидата видно, есть ли издание с числом страниц: без него страницы не пересчитать.",
    ],
    editions: [
      "Издания выбранной книги. Электронные и с числом страниц сверху, язык файла первым.",
      "Без числа страниц уходят статус и даты, прогресс по дням ждёт выбора издания.",
    ],
    rating: [
      "Штатный SpinWidget KOReader с шагом 0,5 поверх карточки. Виджет звёзд с половинками – v2.",
      "Оценка доступна для «Прочитано» и «Брошено».",
    ],
  };

  return { STATUS_NAME, initial, blocked, finish, views, act, SUBS, NOTES };
})();
