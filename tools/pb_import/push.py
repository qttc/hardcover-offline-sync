"""PocketBook -> Hardcover import, phase 2: send the reviewed decisions.

Usage:
  python3 -I push.py --helper <dir with hc.py> --decisions <decisions.json> --out <dir>          # dry run
  python3 -I push.py --helper <dir with hc.py> --decisions <decisions.json> --out <dir> --send   # real send

Dry run only reads the shelf and prints every planned mutation with its variables. --send executes them.
Per book with "send": true:
  read / dnf / paused / want  ->  insert_user_book (status, edition, account privacy, imported, date_added, action_at).
      v0: the server creates a read with started_at = today; it is fixed by update_user_book_read with the real
      started_at, finished_at (read) or progress_pages = pct * edition pages dated by the last open (dnf, paused).
  add_dates (book already on the shelf, no dated read)  ->  update_user_book_read of the empty read,
      or insert_user_book_read when the user book has no read at all.
  rating  ->  update_user_book.
Idempotent: a book already on the shelf at send time is skipped (except add_dates), a book with a dated read is
skipped by add_dates, a pb_id already logged in <out>/sent.json is skipped. 1.1 s between requests.
sent.json logs every created id and the previous state of every updated read, so the import can be undone:
delete_user_book(id) for "user_book_created", update_user_book_read back to "read_before" for "read_updated".
"""
import argparse
import datetime as dt
import json
import os
import re
import sys
import time

STATUS = {"want": 1, "read": 3, "paused": 4, "dnf": 5}
REQUEST_GAP = 1.1

USER_BOOK_PARTS = "id book_id status_id edition_id edition{pages} rating user_book_reads(order_by:{id:asc}){id started_at finished_at progress_pages}"
INSERT_USER_BOOK = "mutation($o:UserBookCreateInput!){insert_user_book(object:$o){error user_book{" + USER_BOOK_PARTS + "}}}"
UPDATE_USER_BOOK = "mutation($id:Int!,$o:UserBookUpdateInput!){update_user_book(id:$id,object:$o){error user_book{id rating}}}"
INSERT_READ = "mutation($id:Int!,$d:DatesReadInput!){insert_user_book_read(user_book_id:$id,user_book_read:$d){error id}}"
UPDATE_READ = "mutation($id:Int!,$d:DatesReadInput!){update_user_book_read(id:$id,object:$d){error id}}"


class Api:
    def __init__(self, helper_dir, send):
        sys.path.insert(0, helper_dir)
        import hc  # noqa: E402
        self.hc, self.send, self.last = hc, send, 0.0

    def call(self, query, variables):
        wait = REQUEST_GAP - (time.time() - self.last)
        if wait > 0:
            time.sleep(wait)
        self.last = time.time()
        result = self.hc.q(query, variables)
        if result.get("errors"):
            raise SystemExit("Hardcover error: " + json.dumps(result["errors"], ensure_ascii=False)[:500])
        return result["data"]

    def mutate(self, name, query, variables):
        """Dry run prints and returns None; a real send returns the mutation's payload or stops on its error."""
        print(f"  {name} {json.dumps(variables, ensure_ascii=False)}")
        if not self.send:
            return None
        data = self.call(query, variables)[name]
        if data.get("error"):
            raise SystemExit(f"{name}: {data['error']}")
        return data


def fetch_shelf(api):
    me = api.call("{me{id account_privacy_setting_id user_books{" + USER_BOOK_PARTS + "}}}", {})["me"][0]
    return me, {ub["book_id"]: ub for ub in me["user_books"]}


def resolve_manual(api, link):
    """A pasted hardcover.app/books/<slug> link or a bare book id -> book id and its Russian or default edition."""
    slug = re.sub(r"^.*/books/", "", link.strip()).split("/")[0].split("?")[0]
    where = {"id": {"_eq": int(slug)}} if slug.isdigit() else {"slug": {"_eq": slug}}
    books = api.call("""query($w:books_bool_exp!){books(where:$w,limit:1){id slug
        editions(where:{language:{code2:{_eq:"ru"}}},order_by:{users_count:desc_nulls_last},limit:1){id pages}
        default_ebook_edition{id pages} default_physical_edition{id pages}}}""", {"w": where})["books"]
    if not books:
        raise SystemExit(f"not found on Hardcover: {link}")
    b = books[0]
    ed = (b["editions"] or [None])[0] or b.get("default_ebook_edition") or b.get("default_physical_edition") or {}
    return b["id"], ed.get("id"), ed.get("pages")


def progress_pages(d):
    return int(d["pct"] * d["edition_pages"]) if d.get("edition_pages") and d.get("pct") else None


def read_dates(d):
    """DatesReadInput for the book's one read: finished books get both dates, the rest progress at the last open."""
    dates = {"started_at": d.get("started_at"), "edition_id": d.get("edition_id")}
    if d["status"] == "read" or (d["status"] == "add_dates" and d["pb_state"] == "finished"):
        dates["finished_at"] = d["finished_at"]
        dates["action_at"] = d.get("finished_iso") or d["finished_at"]
    elif progress_pages(d):
        dates["progress_pages"] = progress_pages(d)
        dates["action_at"] = d.get("last_open_iso") or d["started_at"]
    return {k: v for k, v in dates.items() if v is not None}


def add_new(api, d, privacy, log):
    obj = {"book_id": d["book_id"], "edition_id": d.get("edition_id"), "status_id": STATUS[d["status"]],
           "privacy_setting_id": privacy, "imported": True, "date_added": d["date_added"],
           # The status event is dated when it happened: finish for read, last open for abandoned, start otherwise.
           "action_at": d.get("finished_iso") or (d["status"] == "dnf" and d.get("last_open_iso"))
           or d.get("started_at") or d["date_added"]}
    obj = {k: v for k, v in obj.items() if v is not None}
    data = api.mutate("insert_user_book", INSERT_USER_BOOK, {"o": obj})
    ub = data and data["user_book"]
    if ub:
        log({"action": "user_book_created", "user_book_id": ub["id"]})
    if d["status"] == "want":
        return ub and ub["id"]
    reads = ub["user_book_reads"] if ub else [{"id": "<read created by insert_user_book>"}]
    if reads:
        api.mutate("update_user_book_read", UPDATE_READ, {"id": reads[0]["id"], "d": read_dates(d)})
    else:
        made = api.mutate("insert_user_book_read", INSERT_READ, {"id": ub["id"], "d": read_dates(d)})
        log({"action": "read_created", "read_id": made["id"]})
    return ub and ub["id"]


def add_dates(api, d, ub, log):
    if ub["edition_id"]:  # keep the edition already on the shelf
        d = dict(d, edition_id=ub["edition_id"], edition_pages=(ub.get("edition") or {}).get("pages"))
    reads = ub["user_book_reads"]
    if any(r["started_at"] or r["finished_at"] for r in reads):
        print("  skip: the shelf already has a dated read")
        return None
    if reads:
        before = {k: reads[0][k] for k in ("started_at", "finished_at", "progress_pages")}
        if api.mutate("update_user_book_read", UPDATE_READ, {"id": reads[0]["id"], "d": read_dates(d)}):
            log({"action": "read_updated", "read_id": reads[0]["id"], "read_before": before})
    else:
        made = api.mutate("insert_user_book_read", INSERT_READ, {"id": ub["id"], "d": read_dates(d)})
        if made:
            log({"action": "read_created", "read_id": made["id"]})
    return ub["id"]


def push_book(api, d, shelf, privacy, log):
    if d.get("manual"):
        d["book_id"], d["edition_id"], d["edition_pages"] = resolve_manual(api, d["manual"])
    ub = shelf.get(d["book_id"])
    if d["status"] == "add_dates":
        if not ub:
            print("  skip: add_dates, but the book is not on the shelf")
            return
        user_book_id = add_dates(api, d, ub, log)
        rating_ok = ub["rating"] is None
    elif ub:
        print(f"  skip: already on the shelf (user_book {ub['id']}, status {ub['status_id']})")
        return
    else:
        user_book_id, rating_ok = add_new(api, d, privacy, log), True
    if d.get("rating") and rating_ok and (user_book_id or not api.send):
        if api.mutate("update_user_book", UPDATE_USER_BOOK, {"id": user_book_id or "<user_book>", "o": {"rating": d["rating"]}}):
            log({"action": "rating_set", "user_book_id": user_book_id, "rating_before": ub and ub["rating"]})


def main():
    ap = argparse.ArgumentParser()
    for name in ("--helper", "--decisions", "--out"):
        ap.add_argument(name, required=True)
    ap.add_argument("--send", action="store_true")
    args = ap.parse_args()
    with open(args.decisions, encoding="utf-8") as f:
        books = [d for d in json.load(f)["books"] if d["send"] and d["status"] != "skip"]
    sent_path = os.path.join(args.out, "sent.json")
    sent = json.load(open(sent_path, encoding="utf-8")) if os.path.exists(sent_path) else []
    done = {e["pb_id"] for e in sent}
    api = Api(args.helper, args.send)
    me, shelf = fetch_shelf(api)
    print(f"{'SEND' if args.send else 'DRY RUN'}: {len(books)} books, shelf {len(shelf)}")
    for d in books:
        print(f"#{d['pb_id']} {d['title']} -> {d.get('slug') or d.get('manual')} [{d['status']}]")
        if d["pb_id"] in done:
            print("  skip: already in sent.json")
            continue

        def log(entry, d=d):
            sent.append(dict(entry, pb_id=d["pb_id"], title=d["title"], at=dt.datetime.now().isoformat(timespec="seconds")))
            with open(sent_path, "w", encoding="utf-8") as f:
                json.dump(sent, f, ensure_ascii=False, indent=1)
        push_book(api, d, shelf, me["account_privacy_setting_id"], log)


if __name__ == "__main__":
    main()
