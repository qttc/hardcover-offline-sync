# Interface contracts (core ↔ UI)

Single source of truth for names shared between core modules (store, sync, sources) and UI modules (ui/*, main.lua). Change a name here first, then in code. Briefs link to this file instead of retelling it.

## Volumes: several local files, one Hardcover book

Core (store, planner, book_steps, sources):

- `store:booksLinkedTo(hc_book_id)` → list of `{ book_id, title, md5 }` with an active link to that Hardcover book.
- `planner:decide(book_id, decision)`: `decision.link.volume_of = <book_id of another local book>` joins this book to that book's volume group (same Hardcover book and edition; a book on another Hardcover book is ignored). `volume_of = false` («No») leaves the group (`store:leaveVolumeGroup`); a member left alone is a book alone again. Without `volume_of`, picking a Hardcover book that another local book already uses keeps today's behaviour (both become needs_confirm).
- `store:volumeGroup(book_id)` → ordered list of `{ book_id, title, pages, first_day, last_day, first_at, last_at }` (order = first reading day, a volume without days last; `pages` = KOReader page count from statistics, `*_at` = timestamps of the first/last day action), or nil when the book is alone.
- Core-only helpers: `store:joinVolumeGroup(book_id, volume_of)` (called by `decide`), `store:readingSpan(book_id)` → `{ first_at, last_at }`; `sync/volumes.lua` maps a volume's day/read actions onto the group. The joining book takes the other book's edition.
- Schema 6 adds `link.volume_group` (book_id of the group key) and `book.pages`; schema 7 groups existing pairs of decided active links on one Hardcover book; schema 8 adds `plan_item.volume_of` (the card's dialog answer until decided, 0 = «No», `draft.volume_of = false`).
- A volume group's status and rating are its lead's (the last volume by reading order); the other members' status and rating actions are skipped, so an earlier volume marked Read (by hand or by its sidecar) never finishes the book. A volume Recovery holds holds the volumes after it in the run.
- A volume group is sent as one read: start = first day of the first volume, finish = the last volume's finish date (its last day unless the user set one; only when the last volume is finished), day progress = cumulative share over all volumes weighted by KOReader page count, one record per calendar day (a day shared by two volumes keeps its later value).

UI:

- On «Hardcover book» pick: if `store:booksLinkedTo(hc_book_id)` is not empty, ask «These are volumes of one book?» (Да / Нет). Да → `decision.link.volume_of = that book_id`.
- The card shows «Volume 2 of 2 · The Wise Man's Fear» in the header line when `store:volumeGroup(book_id)` has more than one entry.

## Statuses

`HARDCOVER.STATUS.PAUSED = 4` («Paused», ru «Отложена»: the msgid is added together with the UI that shows it, the l10n test rejects unused keys). Read, DNF and Paused status events are dated with the finish date the user set, else the last reading day; Reading and Want with the first.

## Debug journal

Core module `hardcoveroffline/lib/debug_log.lua`:

- `Log.event(name, fields)` – one line: ISO local time, name, fields as `key=value`. Fields are ids, counts, dates, durations, state names, error codes. Never tokens, quote texts, titles or file paths.
- `Log.timed(name, fn, ...)` – runs fn, logs `ms=` and returns fn's results.
- `Log.enabled()` – plugin settings key `debug_log` (boolean, default true in 0.x builds), read from `Log.settings`, which main.lua sets to the HardcoverSettings object at init (`Log.settings = self.settings`, like `Token.settings`). No SQLite: init calls it on every book opening.
- File `DataStorage:getSettingsDir() .. "/hardcoveroffline.log"`, appended and flushed per event, rotated at 1 MB to `hardcoveroffline.log.1` (one old file kept). No writes on page turns.

Events (who logs what):

| Name | Where | Fields |
|---|---|---|
| `init` | main | `ms`, `version`, `lang` |
| `close_book` | main | `book_id`, `days`, `ms` |
| `plan_build` | planner | `books`, `actions`, `review`, `attention`, `ms`, `err` |
| `match` | matcher | `book_id`, `method`, `candidates` |
| `decide` | planner | `book_id`, `status`, `hc_book_id`, `edition_id`, `volume_of`, `add_dates`, `daily`; edition taken from the shelf: `book_id`, `edition_id`, `pages`, `source=shelf` |
| `wizard` | ui/wizard | `step` (open, card, summary, send, close), `book_id`, `index` |
| `sync_start` / `sync_done` | engine | `run_id`, `pending`; `sent`, `skipped`, `failed`, `interrupted`, `ms` |
| `send` | engine | `action_id`, `type`, `key`, `book_id`, `remote_id`, `result` (sent, skipped, failed, retry), `code` |
| `recovery` | recovery | `action_id`, `found` |
| `conflict` | planner/compare | `book_id`, `field`, `local`, `remote` |
| `auth` | token/oauth/sign_in | `step` (device_code, granted, refresh, refresh_failed, signed_out), `code` |
| `error` | anywhere | `where`, `message` (sanitized, ≤ 200 chars) |
| `memory` | ui/wizard on close, engine on done | `kb` (collectgarbage("count")) |

UI: settings → «Debug journal» toggle and «Export debug journal» (copies the log next to the KOReader root as `hardcoveroffline-debug.log` for USB pickup).
