// Book card shared by the wizard (KOReader books) and the PocketBook import: a settings-like screen with a header
// and value rows; each row opens a full-screen chooser (book, edition, status, dates, rating).
const Card = (() => {
  const { titlebar, buttons, num, dialog } = Kit;
  const STATUSES = [["want", "To read"], ["reading", "Reading"], ["read", "Read"], ["dnf", "Abandoned"]];
  const STATUS_NAME = Object.fromEntries(STATUSES);
  const RATINGS = [5, 4.5, 4, 3.5, 3, 2.5, 2, 1.5, 1, 0.5];

  const pct = b => Math.round(b.read / b.pages * 100);
  const pages = n => n === 1 ? "1 page" : `${n} pages`;
  const days = n => n === 1 ? "1 day" : `${n} days`;
  const records = n => n === 1 ? "1 record" : `${n} records`;

  const initial = b => ({ status: b.suggest, rating: b.rating || 0, daily: b.src === "ko", skip: false,
    confirmed: b.hc.method === "isbn" || b.hc.method === "linked" && !b.wrongLink, volume: false });
  const needsConfirm = (b, s) => (b.hc.method === "title" || !!b.wrongLink) && !s.confirmed;
  const blocked = (b, s) => s.skip || needsConfirm(b, s);
  const rateable = s => s.status === "read" || s.status === "dnf";
  // A wrong legacy link is fixed by picking another book; the card then shows that pick.
  const shown = (b, s) => s.volume ? b.volumes.hc : b.wrongLink && s.confirmed ? b.fix : b.hc;
  const finish = b => b.end || b.last;
  const dates = (b, s) => s.status === "read" ? `${b.start || "–"} – ${finish(b)}` : b.start ? `from ${b.start}` : "–";

  // KOReader settings row: label left, value right, › for a chooser, a check box for a toggle.
  const row = (label, value, act, mark = "›", cls = "") => `<div class="mi ${cls}" ${act ? `data-act="${act}"` : ""}>
    <span class="l">${label}</span><span class="v">${value}</span>${mark === "check" ? `<span class="check ${cls.includes("on") ? "on" : ""}"></span>`
      : mark ? `<span class="arrow">${mark}</span>` : ""}</div>`;

  function header(b, s) {
    const stats = b.src === "ko" ? `Read ${pct(b)}% · ${days(b.days)} · ${b.start} – ${b.last}`
      : `Read ${pct(b)}% · opened ${b.last} · PocketBook`;
    return `<div class="head">
      <p class="head-title">${b.title}</p>
      <div>${b.author}</div>
      ${s.volume ? `<div>Volume ${b.volumes.index} of 2 · ${b.volumes.hc.title}</div>` : ""}
      <div>${stats}</div>
      ${b.wrongLink && !s.confirmed ? `<div class="strong">${b.wrongLink}</div>` : ""}
    </div>`;
  }

  function rows(b, s) {
    const hc = shown(b, s), check = needsConfirm(b, s);
    const status = STATUS_NAME[s.status] + (s.status === b.suggest ? " · suggested" : "");
    const shelf = b.shelf ? row("On your shelf", b.shelf, "", "", "info") : "";
    return `<div class="rows">
      ${row("Hardcover book", (check ? "check · " : "") + hc.title, "sub:candidates")}
      ${row("Edition", hc.edition.startsWith("No edition") ? "Not selected" : `${hc.edition}, ${pages(hc.pages)}`, "sub:editions")}
      ${row("Status", status, "sub:status")}
      ${row("Dates", dates(b, s), "sub:dates")}
      ${row("Rating", rateable(s) && s.rating ? num(s.rating) : "–", rateable(s) ? "sub:rating" : "", "›", rateable(s) ? "" : "off")}
      ${b.src === "ko" ? row("Daily progress", records(b.days), "daily", "check", s.daily ? "on" : "")
        : row("Daily progress", "no daily data", "", "check", "off")}
      ${shelf}
    </div>`;
  }

  function card(b, s, i, total) {
    return titlebar(`Book ${i + 1} of ${total}`, "", { back: false, left: true }) + `
    <div class="body flush">${header(b, s)}${rows(b, s)}</div>`
      + buttons([["Skip", "skip"], ["Back", "prev", "", i === 0], needsConfirm(b, s) ? ["Yes, this book", "confirm", "primary"]
        : [i === total - 1 ? "To summary" : "Next", "next", "primary"]]);
  }

  // Menu-style chooser: large rows, the current value marked ✓, Back via the title bar ‹.
  const chooser = (title, sub, list) => titlebar(title, sub) + `<div class="body flush"><div class="rows">${list}</div></div>`;

  function candidates(b) {
    const list = b.candidates || [
      [b.hc.title, `${b.author} · ${b.hc.year}`, b.hc.pages ? pages(b.hc.pages) : "no pages", b.hc.method === "linked" ? "Linked" : "best match"],
      [b.hc.title + " (omnibus)", `${b.author} · ${b.hc.year + 1}`, "no pages"],
    ];
    return chooser("Pick a book", b.title, row("Search on Hardcover…", "", "noop", "", "bold") + list.map(([t, meta, p, label, act]) =>
      row(`${t} (${meta.split(" · ")[1]})`, label ? `${label} · ${p}` : p, act || "pick")).join(""));
  }

  function editions(b, s) {
    const p = shown(b, s).pages || 704;
    const list = [["Ebook, English · 2021", p], ["Hardcover, English · 2019", p + 32], ["Ebook, Russian", Math.round(p * 1.3)],
      ["Audiobook, English · 2020", null]];
    const map = b.src === "ko" ? row("Page mapping", `page 1000 of ${b.pages} → page ${Math.round(1000 / b.pages * p)} of ${p}`, "", "", "info") : "";
    return chooser("Edition", b.title, map + list.map(([t, n]) => row(t, n ? pages(n) : "no pages", n ? "pick-edition" : "", "", n ? "" : "off")).join(""));
  }

  const status = (b, s) => chooser("Status", b.title, `<div class="mi info"><span class="l">${b.why}</span></div>` + STATUSES.map(([k, t]) =>
    row(t, [k === b.suggest ? "suggested" : "", s.status === k ? "✓" : ""].filter(Boolean).join(" · "), `status:${k}`, "")).join(""));

  const datesView = (b, s) => chooser("Dates", b.title, row("Start", b.start || "–", "noop")
    + row("Finish", s.status === "read" ? finish(b) : "–", s.status === "read" ? "noop" : "", "›", s.status === "read" ? "" : "off"));

  const rating = (b, s) => chooser("Rating", b.title, RATINGS.map(r => row(num(r), s.rating === r ? "✓" : "", `rate:${r}`, "")).join("")
    + row("No rating", s.rating ? "" : "✓", "rate:0", ""));

  const volumes = () => dialog("", `<p class="dialog-text">These are volumes of one book?</p>
    <p class="dialog-text">The Wise Man's Fear is already linked to The Wise Man's Fear, vol. 2. Volumes go out as one read.</p>`,
    buttons([["No", "volumes-no"], ["Yes", "volumes-yes", "primary"]]));

  // Card actions; returns false for anything Kit handles by default.
  function act(name, arg, s) {
    switch (name) {
      case "status": s.status = arg; Kit.state.sub = null; break;
      case "daily": s.daily = !s.daily; break;
      case "pick": case "pick-edition": s.confirmed = true; Kit.state.sub = null; break;
      case "pick-volume": Kit.state.sub = "volumes"; break;
      case "volumes-yes": s.volume = true; s.confirmed = true; Kit.state.sub = null; break;
      case "volumes-no": s.confirmed = true; Kit.state.sub = null; break;
      case "confirm": s.confirmed = true; Kit.move(1); break;
      case "skip": s.skip = true; Kit.move(1); break;
      case "rate": s.rating = +arg; Kit.state.sub = null; break;
      case "noop": break;
      default: return false;
    }
    return true;
  }

  // Views and side-panel entries for a page that shows cards over `books` with `states`.
  const views = (books, states) => ({
    book: sc => card(books[sc.i], states[sc.i], sc.i, books.length),
    candidates: sc => candidates(books[sc.i]),
    editions: sc => editions(books[sc.i], states[sc.i]),
    status: sc => status(books[sc.i], states[sc.i]),
    dates: sc => datesView(books[sc.i], states[sc.i]),
    rating: sc => rating(books[sc.i], states[sc.i]),
    volumes: () => volumes(),
  });

  const SUBS = {
    candidates: { name: "Hardcover book (from the card)", host: "book" },
    editions: { name: "Edition (from the card)", host: "book" },
    status: { name: "Status (from the card)", host: "book" },
    dates: { name: "Dates (from the card)", host: "book" },
    rating: { name: "Rating (from the card)", host: "book" },
    volumes: { name: "Volumes of one book (after a pick)", host: "book", overlay: true },
  };

  const NOTES = {
    candidates: [
      "The first row opens the stock KOReader input dialog: the search icon in the title bar is invisible on e-ink.",
      "The current link comes first as Linked, otherwise the best match. Picking the current title match confirms it.",
      "Each candidate shows whether it has an edition with a page count: without one, pages can't be mapped.",
    ],
    editions: [
      "Editions of the chosen book. The Page mapping row shows what the furthest page read becomes.",
      "Without a page count, status and dates still go out; daily progress waits until an edition is picked.",
    ],
    status: [
      "A radio list. The suggestion is marked suggested, the reason is the first row.",
      "Picking a status closes the list; Dates and Rating on the card follow it.",
    ],
    dates: [
      "Each row opens the stock DateTimeWidget. Finish is for Read only.",
      "A book already Read on Hardcover without dates also gets an Add reading dates toggle here.",
    ],
    rating: [
      "A radio list instead of the SpinWidget: one tap, large rows. Rating is available for Read and Abandoned.",
    ],
    volumes: [
      "Asked when the picked Hardcover book is already linked to another book on the reader.",
      "Yes joins the volume group: one read from the first day of volume 1 to the last day of the last volume. No keeps both cards in Needs attention.",
    ],
  };

  return { STATUS_NAME, initial, blocked, finish, dates, records, views, act, SUBS, NOTES };
})();
