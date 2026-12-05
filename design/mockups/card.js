// Book card shared by the wizard (KOReader books) and the PocketBook import:
// the card, book and edition pickers, rating SpinWidget.
const Card = (() => {
  const { titlebar, steps, buttons, spin, num } = Kit;
  const STATUSES = [["want", "To read"], ["reading", "Reading"], ["read", "Read"], ["dnf", "Abandoned"]];
  const STATUS_NAME = Object.fromEntries(STATUSES);
  const METHOD = { isbn: ["solid", "by ISBN"], title: ["dash", "by title – check"], linked: ["", "linked earlier"] };

  const pct = b => Math.round(b.read / b.pages * 100);
  const hours = m => `${Math.floor(m / 60)} h ${m % 60} min`;
  const pages = n => n === 1 ? "1 page" : `${n} pages`;
  const days = n => n === 1 ? "1 day" : `${n} days`;
  const stat = (label, value) => `<div><span class="tiny">${label}</span><b>${value}</b></div>`;
  const field = (text, cls = "", act = "") =>
    `<button class="field ${cls}" ${act ? `data-act="${act}"` : ""}><b>${text}</b></button>`;

  const initial = b => ({ status: b.suggest, rating: b.rating || 0, daily: b.src === "ko", skip: false, confirmed: b.hc.method === "isbn" });
  const needsConfirm = (b, s) => (b.hc.method === "title" || !!b.wrongLink) && !s.confirmed;
  const blocked = (b, s) => s.skip || needsConfirm(b, s);
  const rateable = s => s.status === "read" || s.status === "dnf";
  // A wrong legacy link is fixed by picking another book; the card then shows that pick.
  const shown = (b, s) => b.wrongLink && s.confirmed ? b.fix : b.hc;
  const finish = b => b.end || b.last;

  function matchBox(b, s) {
    const hc = shown(b, s), wrong = b.wrongLink && !s.confirmed;
    const [cls, text] = s.confirmed && b.hc.method !== "isbn" ? ["solid", "confirmed"] : METHOD[b.hc.method];
    return `<div>
      <div class="label">ON HARDCOVER</div>
      ${wrong ? `<div class="warn">${b.wrongLink}</div>` : ""}
      <div class="box match">
        <div class="cover sm">${hc.title}</div>
        <div class="grow">
          <div class="strong">${hc.title} <span class="tiny">${hc.year}</span></div>
          <div class="tiny">${hc.edition}${hc.pages ? ` · ${pages(hc.pages)}` : ""}</div>
          <span class="badge ${cls}">${text}</span>${hc.pages ? "" : `<span class="badge dash">no page count</span>`}
          <div class="chips">
            ${b.hc.method === "title" && !s.confirmed ? `<button class="chip on" data-act="confirm">This is it</button>` : ""}
            <button class="chip ${wrong ? "on" : ""}" data-act="sub:candidates">Another book</button>
            <button class="chip" data-act="sub:editions">Edition</button>
          </div>
        </div>
      </div>
    </div>`;
  }

  function dailyToggle(b, s) {
    return b.src === "ko"
      ? `<div class="box toggle" data-act="daily"><div class="strong">Daily progress: ${days(b.days)}, ${b.start}-${b.last}</div>
          <span class="check ${s.daily ? "on" : ""}"></span></div>`
      : `<div class="box toggle off"><div class="strong">Daily progress: no daily data</div><span class="check"></span></div>`;
  }

  function card(b, s, i, total) {
    const read = s.status === "read";
    return titlebar(`Book ${i + 1} of ${total}`, b.author) + steps(total, i) + `
    <div class="body tight">
      <div class="row">
        <div class="cover">${b.title}</div>
        <div class="grow">
          <p class="book-title">${b.title}</p>
          <div class="muted">${b.author}${b.series ? " · " + b.series : ""}</div>
          <div class="bar"><span style="width:${pct(b)}%"></span></div>
          <div class="stats">${stat("read", pct(b) + "%")}${b.src === "ko"
            ? stat("days", b.days) + stat("time", hours(b.minutes))
            : stat("opened", b.last) + stat("source", "PocketBook")}</div>
        </div>
      </div>
      ${matchBox(b, s)}
      <div>
        <div class="label">STATUS</div>
        <div class="seg">${STATUSES.map(([k, t]) => `<button data-act="status:${k}" class="${s.status === k ? "on" : ""}">${t}</button>`).join("")}</div>
        <div class="tiny mt">Suggested: ${STATUS_NAME[b.suggest]}. ${b.why}</div>
      </div>
      <div class="fields">
        ${field(`Start ${b.start || "–"}`, b.start ? "" : "empty")}
        ${field(`Finish ${read ? finish(b) : "–"}`, read ? "" : "off")}
        ${field(`Rating ${s.rating && rateable(s) ? num(s.rating) : "–"}`, rateable(s) ? "" : "off", rateable(s) ? "sub:rating" : "")}
      </div>
      ${dailyToggle(b, s)}
    </div>` + buttons([["Skip", "skip"], ["Back", "prev", "", i === 0], [i === total - 1 ? "To summary" : "Next", "next", "primary", needsConfirm(b, s)]]);
  }

  function candidates(b) {
    const list = b.candidates || [
      [b.hc.title, `${b.author} · ${b.hc.year}`, b.hc.pages ? pages(b.hc.pages) : "no pages", true],
      [b.hc.title + " (omnibus)", `${b.author} · ${b.hc.year + 1}`, "no pages"],
    ];
    return titlebar("Pick a book", b.title) + `
    <div class="body">
      <div class="search"><span>${b.title}</span><span class="tiny">Search</span></div>
      <div class="tiny">Found by title and author${b.isbn ? "" : ". The file has no ISBN"}.</div>
      <div class="list">${list.map(([t, meta, pages, best]) => `
        <div class="item" data-act="pick"><div class="cover sm">${t}</div>
          <div class="grow"><div class="t">${t}</div><div class="tiny">${meta}</div>${best ? `<span class="badge solid">best match</span>` : ""}</div>
          <div class="r">${pages}</div></div>`).join("")}
      </div>
      <div class="kb">${"qwertyuiopasdfghjklzxcvbnm".split("").map(c => `<span>${c}</span>`).join("")}</div>
    </div>` + buttons([["Cancel", "subclose"], ["Search", "noop"]]);
  }

  function editions(b, s) {
    const p = shown(b, s).pages || 704;
    const list = [
      ["Ebook, English · 2021", p, true],
      ["Hardcover, English · 2019", p + 32],
      ["Ebook, Russian", Math.round(p * 1.3)],
      ["Audiobook, English · 2020", null],
    ];
    return titlebar("Edition", b.title) + `
    <div class="body">
      <div class="tiny">The page count maps ${b.src === "ko" ? `KOReader pages (${b.pages})` : "file pages"} to book pages.</div>
      <div class="list">${list.map(([t, n, cur]) => `
        <div class="item ${n ? "" : "off"}" ${n ? `data-act="pick"` : ""}>
          <span class="check round ${cur ? "on" : ""}"></span>
          <div class="grow"><div class="t">${t}</div></div>
          <div class="r">${n ? pages(n) : "no pages"}</div></div>`).join("")}
      </div>
      <div class="box pad">
        <div class="label">Page mapping</div>
        <div class="tiny">page 1000 of ${b.pages} → page ${Math.round(1000 / b.pages * p)} of ${p}</div>
      </div>
    </div>` + buttons([["Cancel", "subclose"], ["Apply", "pick", "primary"]]);
  }

  const spinValue = s => s.spin ?? (s.rating || 4);

  const rating = s => spin({
    title: "Rating", value: spinValue(s).toFixed(1), hint: "From 0.5 to 5, step 0.5", act: "rate",
    max: spinValue(s) === 5, min: spinValue(s) === 0.5,
    buttonRows: buttons([["No rating", "unrate"]]) + buttons([["Cancel", "subclose"], ["Apply", "rate-apply", "primary"]]),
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
    candidates: { name: "Pick a book (from the card)", host: "book" },
    editions: { name: "Pick an edition (from the card)", host: "book" },
    rating: { name: "Rating (from the card)", host: "book", overlay: true },
  };

  const NOTES = {
    candidates: [
      "Candidates: by ISBN first, then by title and author. Manual search opens the stock KOReader input dialog with the keyboard.",
      "Each candidate shows whether it has an edition with a page count: without one, pages can't be mapped.",
    ],
    editions: [
      "Editions of the chosen book. Ebooks and editions with a page count go on top, the file's language first.",
      "Without a page count, status and dates still go out; daily progress waits until an edition is picked.",
    ],
    rating: [
      "Stock KOReader SpinWidget with a 0.5 step over the card. A star widget with half stars is v2.",
      "Rating is available for Read and Abandoned.",
    ],
  };

  return { STATUS_NAME, initial, blocked, finish, views, act, SUBS, NOTES };
})();
