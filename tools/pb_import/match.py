"""PocketBook -> Hardcover import, phase 1: read-only matching.

Reads a copy of the PocketBook library (explorer-3.db) and KOReader statistics, matches every candidate book
against Hardcover (ISBN first, then title + author search), compares with the user's shelf and writes
<out>/candidates.json. Only GraphQL queries are sent; a request containing a mutation is refused.

Usage:
  python3 -I match.py --helper <dir with hc.py> --db <copy of explorer-3.db> --koreader <statistics.sqlite3> --out <dir>

hc.py exposes q(query, variables) doing the authenticated POST; the token never passes through this script.
Nothing private is written next to this file: all output goes to --out.
"""
import argparse
import datetime as dt
import json
import os
import re
import sqlite3
import sys
import time
import unicodedata
import urllib.error

DEMO_EXT = {"txt", "html", "htm"}
REQUEST_GAP = 1.1

STATE_FINISHED, STATE_STARTED, STATE_NEW = "finished", "started", "never_opened"


# ---------- Hardcover, read-only ----------

class Api:
    def __init__(self, helper_dir, cache_path):
        self.cache_path = cache_path
        self.cache = json.load(open(cache_path, encoding="utf-8")) if os.path.exists(cache_path) else {}
        sys.path.insert(0, helper_dir)
        import hc  # noqa: E402
        self.hc = hc
        self.last = 0.0
        self.count = 0

    def cached(self, query, variables):
        """Search answers are cached in --out so a rerun after a fix does not repeat 40 searches."""
        key = query + json.dumps(variables, ensure_ascii=False, sort_keys=True)
        if key not in self.cache:
            self.cache[key] = self.q(query, variables)
            with open(self.cache_path, "w", encoding="utf-8") as f:
                json.dump(self.cache, f, ensure_ascii=False)
        return self.cache[key]

    def q(self, query, variables=None):
        if re.search(r"\bmutation\b", query):
            raise SystemExit("refused: mutation in a read-only phase")
        wait = REQUEST_GAP - (time.time() - self.last)
        if wait > 0:
            time.sleep(wait)
        self.last = time.time()
        self.count += 1
        for attempt in range(4):
            try:
                result = self.hc.q(query, variables or {})
                break
            except urllib.error.HTTPError as e:
                if e.code != 429 or attempt == 3:
                    raise SystemExit(f"HTTP {e.code}: {e.read()[:300]!r}")
                time.sleep(10 * (attempt + 1))
        if result.get("errors"):
            raise SystemExit("Hardcover error: " + json.dumps(result["errors"], ensure_ascii=False)[:500])
        return result["data"]


# ---------- local data ----------

def norm(text):
    text = (text or "").lower().replace("ё", "е")
    text = re.sub(r"\((лп|сборник)\)", " ", text)
    return re.sub(r"[^\w]+", " ", text).strip()


def stems(text):
    return {w[:5] for w in norm(text).split() if len(w) > 2}


def clean_title(title):
    title = re.sub(r"\s*\((ЛП|лп)\)\s*", " ", title or "")
    return title.split("|")[0].strip()


def isbns_of(raw):
    out = []
    for part in re.split(r"[,;\s]+", raw or ""):
        digits = re.sub(r"[^0-9Xx]", "", part).upper()
        if len(digits) in (10, 13):
            out.append(digits)
    return out


def isbn_variants(isbns):
    """ISBN-13 with the 978 prefix and its ISBN-10: Hardcover editions often carry only one of them."""
    out = list(isbns)
    for i in isbns:
        if len(i) == 13 and i.startswith("978"):
            core = i[3:12]
            check = (11 - sum((10 - n) * int(c) for n, c in enumerate(core)) % 11) % 11
            out.append(core + ("X" if check == 10 else str(check)))
        elif len(i) == 10:
            core = "978" + i[:9]
            out.append(core + str((10 - sum((3 if n % 2 else 1) * int(c) for n, c in enumerate(core)) % 10) % 10))
    return list(dict.fromkeys(out))


def local_date(ts):
    return dt.datetime.fromtimestamp(ts).strftime("%Y-%m-%d") if ts else None


def local_iso(ts):
    return dt.datetime.fromtimestamp(ts).astimezone().isoformat(timespec="seconds") if ts else None


def load_pocketbook(db_path):
    con = sqlite3.connect("file:" + db_path + "?mode=ro", uri=True)
    con.row_factory = sqlite3.Row
    first_day = con.execute("select min(date(ts_added,'unixepoch')) from books_impl").fetchone()[0]
    rows = con.execute("""
        select b.id, b.title, b.author, b.series, b.numinseries, b.isbn, b.ts_added,
               (select group_concat(lower(ext)) from files f where f.book_id = b.id) exts,
               (select fo.name from files f join folders fo on fo.id = f.folder_id where f.book_id = b.id limit 1) folder,
               s.cpage, s.npage, s.completed, s.completed_ts, s.opentime
        from books_impl b
        left join books_settings s on s.bookid = b.id
        where date(b.ts_added,'unixepoch') > ?
        order by b.ts_added, b.id""", (first_day,)).fetchall()
    con.close()
    books, skipped = [], []
    for r in rows:
        exts = set((r["exts"] or "").split(",")) - {""}
        if exts and exts <= DEMO_EXT or not (r["title"] or "").strip():
            skipped.append({"pb_id": r["id"], "title": r["title"], "why": "служебный файл"})
            continue
        cpage, npage = r["cpage"] or 0, r["npage"] or 0
        if r["completed"] == 1:
            state = STATE_FINISHED
        elif cpage > 1:
            state = STATE_STARTED
        else:
            state = STATE_NEW
        books.append({
            "pb_id": r["id"], "title": r["title"], "author": r["author"] or "", "series": r["series"] or "",
            "numinseries": r["numinseries"] or 0, "isbns": isbns_of(r["isbn"]), "folder": r["folder"] or "",
            "ts_added": r["ts_added"], "date_added": local_date(r["ts_added"]),
            "isbn_keys": isbn_variants(isbns_of(r["isbn"])), "cpage": cpage, "npage": npage, "pct": round(cpage / npage, 4) if npage else 0,
            "state": state,
            # completed_ts: finish time for finished books, first open for the others (insert trigger)
            "finished_at": local_date(r["completed_ts"]) if state == STATE_FINISHED else None,
            "first_open": local_date(r["completed_ts"]) if state == STATE_STARTED else None,
            "last_open": local_date(r["opentime"]) if state != STATE_NEW else None,
            "last_open_iso": local_iso(r["opentime"]) if state != STATE_NEW else None,
            "finished_iso": local_iso(r["completed_ts"]) if state == STATE_FINISHED else None,
        })
    return books, skipped, first_day


def koreader_titles(path):
    con = sqlite3.connect("file:" + path + "?mode=ro", uri=True)
    titles = [r[0] for r in con.execute("select title from book") if r[0]]
    con.close()
    return titles


def tracked_by_koreader(book, ko_titles):
    mine = stems(clean_title(book["title"]))
    return next((t for t in ko_titles if mine and mine <= stems(t)), None)


RANK = {STATE_FINISHED: 2, STATE_STARTED: 1, STATE_NEW: 0}


def dedupe(books):
    """Same ISBN or same title + author added twice: keep the copy with the most progress."""
    kept, dropped = {}, []
    for b in books:
        key = (b["isbns"][0] if b["isbns"] else None) or (norm(b["title"]) + "|" + norm(b["author"]))
        other = kept.get(key)
        if other is None:
            kept[key] = b
            continue
        win, lose = (b, other) if (RANK[b["state"]], b["cpage"]) > (RANK[other["state"]], other["cpage"]) else (other, b)
        win.setdefault("duplicates", []).append(lose["pb_id"])
        kept[key] = win
        dropped.append(lose)
    return list(kept.values()), dropped


def start_heuristic(books):
    """Finished books: start = previous finished book's finish date, not before the book was added.
    Started books: first open (insert trigger) is the start."""
    finished = sorted((b for b in books if b["state"] == STATE_FINISHED), key=lambda b: (b["finished_iso"], b["pb_id"]))
    prev = None
    for b in finished:
        start = max(prev, b["date_added"]) if prev else b["date_added"]
        b["started_at"] = min(start, b["finished_at"])
        b["started_rule"] = "prev_finish" if prev and prev >= b["date_added"] else "added"
        prev = b["finished_at"]
    for b in books:
        if b["state"] == STATE_STARTED:
            b["started_at"], b["started_rule"] = b["first_open"], "first_open"
        elif b["state"] == STATE_NEW:
            b["started_at"], b["started_rule"] = None, None


# ---------- matching ----------

SEARCH_Q = 'query($q:String!){search(query:$q,per_page:5,page:1,query_type:"Book"){results}}'
TRANSLIT = dict(zip("абвгдеёжзийклмнопрстуфхцчшщъыьэюя",
                    ["a", "b", "v", "g", "d", "e", "e", "zh", "z", "i", "i", "k", "l", "m", "n", "o", "p", "r", "s",
                     "t", "u", "f", "h", "ts", "ch", "sh", "sch", "", "y", "", "e", "yu", "ya"]))
METHOD_ORDER = ["isbn", "isbn_search", "title", "alias", "author", "isbn_suspect", "weak"]


def latin(text):
    return "".join(TRANSLIT.get(c, c) for c in (text or "").lower())


def author_surname(author):
    first = (author or "").split(",")[0].strip()
    return first.split()[0] if first else ""


def skeleton(word):
    """Consonants of a transliterated name: Флэгг ~ Flagg, Аберкромби ~ Abercrombie, Мьевилль ~ Miéville."""
    word = unicodedata.normalize("NFKD", latin(word)).encode("ascii", "ignore").decode()
    word = word.replace("ph", "f").replace("x", "ks").replace("c", "k").replace("w", "v").replace("kh", "h")
    return re.sub(r"[aeiouy\W_]+", "", word)[:4]


def author_matches(book, names):
    """Any word of the local author list against Hardcover author names, compared by consonant skeleton."""
    def keys(texts):
        return {skeleton(w) for t in texts for w in re.split(r"[\s.,]+", t or "") if len(skeleton(w)) >= 2}
    return bool(keys([book["author"]]) & keys(names))


def title_matches(book, titles):
    mine = norm(clean_title(book["title"]))
    return any(norm(t) == mine or (len(mine) > 6 and mine in norm(t)) for t in titles)


def search(api, text):
    data = api.cached(SEARCH_Q, {"q": text})
    hits = (((data.get("search") or {}).get("results") or {}).get("hits")) or []
    return [h.get("document") or {} for h in hits]


def search_options(api, book, aliases):
    """Hits for the title, title + author surname and the original titles from --aliases, ranked by evidence.
    A hit titled as the only alias, by the same author, is as good as a title match."""
    title = clean_title(book["title"])
    docs = [(d, None) for q in (title, f"{title} {author_surname(book['author'])}") for d in search(api, q)]
    docs += [(d, alias) for alias in aliases.get(book["title"], []) for d in search(api, alias)]
    options = {}
    for d, alias in docs:
        bid = int(d["id"])
        if bid in options and options[bid]["method"] != "weak":
            continue
        isbn = bool(set(book["isbn_keys"]) & set(d.get("isbns") or []))
        names = [d.get("title")] + (d.get("alternative_titles") or [])
        # several originals for one local title mean an omnibus: which of them is "the" book is the user's call
        sole_alias = alias and len(aliases[book["title"]]) == 1
        title_ok = title_matches(book, names) or bool(sole_alias and norm(alias) in map(norm, names))
        author_ok = author_matches(book, d.get("author_names") or [])
        method = ("isbn_search" if isbn else "title" if title_ok and author_ok else
                  "alias" if alias and author_ok else "author" if author_ok else "weak")
        options[bid] = {"book_id": bid, "title": d.get("title"), "slug": d.get("slug"), "year": d.get("release_year"),
                        "authors": d.get("author_names") or [], "book_pages": d.get("pages"), "method": method,
                        "users": d.get("users_count") or 0}
    return list(options.values())


def isbn_lookup(api, isbns):
    if not isbns:
        return {}
    data = api.q("""query($i:[String!]){editions(where:{_or:[{isbn_13:{_in:$i}},{isbn_10:{_in:$i}}]}){
        id isbn_13 isbn_10 pages edition_format language{code2}
        book{id title slug release_year pages cached_contributors}}}""", {"i": isbns})
    out = {}
    for e in data["editions"]:
        for key in (e.get("isbn_13"), e.get("isbn_10")):
            if key:
                out.setdefault(key, e)
    return out


def isbn_option(book, by_isbn):
    e = next((by_isbn[i] for i in book["isbn_keys"] if i in by_isbn), None)
    if not e:
        return None
    b = e["book"]
    authors = [((c or {}).get("author") or {}).get("name") for c in (b.get("cached_contributors") or [])]
    # Hardcover has editions with a wrong ISBN: neither author nor title in common means it needs a look
    trusted = author_matches(book, authors) or title_matches(book, [b["title"]])
    return {"book_id": b["id"], "title": b["title"], "slug": b["slug"], "year": b.get("release_year"),
            "authors": [a for a in authors if a], "book_pages": b.get("pages"),
            "method": "isbn" if trusted else "isbn_suspect", "users": 0,
            "edition_id": e["id"], "edition_pages": e.get("pages"), "edition_format": e.get("edition_format"),
            "edition_lang": (e.get("language") or {}).get("code2")}


def edition_choices(api, book_ids):
    """Per book an edition with a page count: Russian ebook, Russian print, then the most popular one.
    Five books per request: bigger aliased queries were answered with 403."""
    out = {}
    ids = sorted(set(book_ids))
    fields = "{id pages edition_format reading_format_id language{code2}}"
    for i in range(0, len(ids), 5):
        parts = []
        for bid in ids[i:i + 5]:
            where = f"book_id:{{_eq:{bid}}},pages:{{_gt:0}}"
            parts.append(f"""ru{bid}: editions(where:{{{where},language:{{code2:{{_eq:"ru"}}}}}},
                order_by:{{users_count:desc_nulls_last}},limit:10){fields}""")
            parts.append(f"any{bid}: editions(where:{{{where}}},order_by:{{users_count:desc_nulls_last}},limit:1){fields}")
        data = api.q("query{" + "\n".join(parts) + "}")
        for bid in ids[i:i + 5]:
            ru = sorted(data[f"ru{bid}"], key=lambda e: e.get("reading_format_id") != 4)
            ed = (ru or data[f"any{bid}"] or [None])[0]
            if ed:
                out[bid] = {"edition_id": ed["id"], "edition_pages": ed["pages"], "edition_format": ed.get("edition_format"),
                            "edition_lang": (ed.get("language") or {}).get("code2")}
    return out


def rank_options(book, by_isbn, api, aliases):
    options = search_options(api, book, aliases)
    by_isbn_opt = isbn_option(book, by_isbn)
    if by_isbn_opt:
        # a title + author hit on another book outranks an ISBN edition attached to a differently named book
        if any(o["method"] == "title" and o["book_id"] != by_isbn_opt["book_id"] for o in options) \
                and not title_matches(book, [by_isbn_opt["title"]]):
            by_isbn_opt["method"] = "isbn_suspect"
        options = [by_isbn_opt] + [o for o in options if o["book_id"] != by_isbn_opt["book_id"]]
    options.sort(key=lambda o: (METHOD_ORDER.index(o["method"]), -o["users"]))
    strong = [o for o in options if o["method"] != "weak"]
    return (strong or options)[:3]


def shelf_info(ub):
    if not ub:
        return None
    return {"user_book_id": ub["id"], "status_id": ub["status_id"], "rating": ub["rating"],
            "edition_id": ub["edition_id"],
            "reads": [{"id": r["id"], "started_at": r["started_at"], "finished_at": r["finished_at"]}
                      for r in ub["user_book_reads"]]}


def fetch_shelf(api):
    me = api.q("""{me{id account_privacy_setting_id user_books{id book_id status_id rating edition_id
        user_book_reads(order_by:{id:asc}){id started_at finished_at}}}}""")["me"][0]
    return me, {ub["book_id"]: ub for ub in me["user_books"]}


def attach_matches(api, candidates, shelf, aliases):
    all_isbns = sorted({i for b in candidates for i in b["isbn_keys"]})
    by_isbn = isbn_lookup(api, all_isbns)
    for b in candidates:
        b["options"] = rank_options(b, by_isbn, api, aliases)
        b["method"] = b["options"][0]["method"] if b["options"] else None
        print(f"{b['pb_id']:>4} {b['state']:<12} {b['title'][:40]:<40} {b['method']}", file=sys.stderr)
    # the ISBN edition is kept when it has pages, otherwise replaced by an edition with a page count
    editions = edition_choices(api, [o["book_id"] for b in candidates for o in b["options"] if not o.get("edition_pages")])
    for b in candidates:
        for o in b["options"]:
            if not o.get("edition_pages"):
                o.update(editions.get(o["book_id"], {}))
            o["on_shelf"] = shelf_info(shelf.get(o["book_id"]))
    targets = {}
    for b in candidates:
        if b["options"]:
            targets.setdefault(b["options"][0]["book_id"], []).append(b["pb_id"])
    for b in candidates:
        same = [i for i in targets.get(b["options"][0]["book_id"], []) if i != b["pb_id"]] if b["options"] else []
        if same:
            b["same_target"] = same


def merge_volumes(candidates, excluded):
    """«Том 1» and «Том 2» of one Hardcover book become one read: start of the first, finish of the last."""
    for b in list(candidates):
        if b not in candidates or not b.get("same_target") or not re.search(r"[Тт]ом\s*\d", b["title"]):
            continue
        vols = sorted([b] + [c for c in candidates if c["pb_id"] in b["same_target"]], key=lambda c: c["title"])
        if len({re.sub(r"[Тт]ом\s*\d.*", "", c["title"]) for c in vols}) > 1 or len({c["state"] for c in vols}) > 1:
            continue
        first, rest = vols[0], vols[1:]
        first["title"] = re.sub(r"\.?\s*[Тт]ом\s*\d.*", "", first["title"]) + f", тома 1-{len(vols)}"
        first["volumes"] = [c["pb_id"] for c in vols]
        first["finished_at"], first["finished_iso"] = rest[-1]["finished_at"], rest[-1]["finished_iso"]
        first["last_open"], first["last_open_iso"] = rest[-1]["last_open"], rest[-1]["last_open_iso"]
        first["isbns"] = [i for c in vols for i in c["isbns"]]
        del first["same_target"]
        for c in rest:
            candidates.remove(c)
            excluded.append({"pb_id": c["pb_id"], "title": c["title"], "why": f"том объединён с #{first['pb_id']}"})


def local_candidates(db, koreader):
    books, skipped, first_day = load_pocketbook(db)
    ko_titles = koreader_titles(koreader)
    candidates, excluded = [], []
    for b in books:
        ko = tracked_by_koreader(b, ko_titles)
        if ko:
            excluded.append({"pb_id": b["pb_id"], "title": b["title"], "why": f"уже в KOReader: {ko}"})
        else:
            candidates.append(b)
    candidates, dups = dedupe(candidates)
    excluded += [{"pb_id": d["pb_id"], "title": d["title"], "why": "дубликат в библиотеке PocketBook"} for d in dups]
    start_heuristic(candidates)
    return candidates, excluded, skipped, first_day


def main():
    ap = argparse.ArgumentParser()
    for name in ("--helper", "--db", "--koreader", "--out"):
        ap.add_argument(name, required=True)
    ap.add_argument("--aliases", help="JSON {local title: [original titles to search]}, kept outside the repo")
    args = ap.parse_args()
    aliases = json.load(open(args.aliases, encoding="utf-8")) if args.aliases else {}
    os.makedirs(args.out, exist_ok=True)
    candidates, excluded, skipped, first_day = local_candidates(args.db, args.koreader)
    api = Api(args.helper, os.path.join(args.out, "search_cache.json"))
    me, shelf = fetch_shelf(api)
    attach_matches(api, candidates, shelf, aliases)
    merge_volumes(candidates, excluded)
    out = {"generated_at": dt.datetime.now().astimezone().isoformat(timespec="seconds"), "demo_day": first_day,
           "user_id": me["id"], "account_privacy_setting_id": me["account_privacy_setting_id"],
           "shelf_size": len(shelf), "candidates": candidates, "excluded": excluded, "skipped": skipped}
    path = os.path.join(args.out, "candidates.json")
    with open(path, "w", encoding="utf-8") as f:
        json.dump(out, f, ensure_ascii=False, indent=1)
    print(f"{path}: {len(candidates)} candidates, {len(excluded)} excluded, {api.count} requests", file=sys.stderr)


if __name__ == "__main__":
    main()
