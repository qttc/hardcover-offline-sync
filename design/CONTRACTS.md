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

`HARDCOVER.STATUS.PAUSED = 4` («Paused», ru «Отложена»), offered in the status chooser with the others. Read, DNF and Paused status events are dated with the finish date the user set, else the last reading day; Reading and Want with the first.

## Debug journal

Core module `hardcoveroffline/lib/debug_log.lua`:

- `Log.event(name, fields)` – one line: ISO local time, name, fields as `key=value`. Fields are ids, counts, dates, durations, state names, error codes. Never tokens, quote texts, titles or file paths.
- `Log.now()` / `Log.since(start)` – for callers that log `ms` together with their own fields.
- `Log.enabled()` – plugin settings key `debug_log` (boolean, default true in 0.x builds), read from `Log.settings`, which main.lua sets to the HardcoverSettings object at init (`Log.settings = self.settings`, like `Token.settings`). No SQLite: init calls it on every book opening.
- File `DataStorage:getSettingsDir() .. "/hardcoveroffline.log"`, appended and flushed per event, rotated at 1 MB to `hardcoveroffline.log.1` (one old file kept). No writes on page turns.

Events (who logs what):

| Name | Where | Fields |
|---|---|---|
| `init` | main | `ms`, `version`, `lang` |
| `close_book` | hardcover | `book_id`, `days`, `ms`, `on` (close, suspend) |
| `reminder` | main, when shown | `ms` (the check) |
| `book_page` | ui/book_page | `book_id`, `cover` (true when taken from the cover cache), `ms` (open, data and widgets), `data_ms` (store, statistics and pending view), `stats_ms` (reading days, the statistics flush included), `pending_ms` (the book's pending view), `build_ms` (widgets, the cover included), `cover_ms` (cover lookup and image) |
| `pending_page` | ui/pending | `books`, `records`, `days`, `data_ms` (the pending view), `build_ms` (widgets), `ms` |
| `sync_result` | ui/sync_result | `run_id`, `case` (single, few, huge, interrupted), `books`, `data_ms` (run outcome, run info, attention; the pending view for an interrupted run), `build_ms` (widgets), `ms` |
| `plan_build` | planner | `books`, `actions`, `review`, `attention`, `flat` (days settled flat by this build), `ms`, `err` |
| `match` | matcher | `book_id`, `method`, `candidates` |
| `decide` | planner | `book_id`, `status`, `hc_book_id`, `edition_id`, `volume_of`, `add_dates`, `daily`; edition taken from the shelf: `book_id`, `edition_id`, `pages`, `source=shelf` |
| `wizard` | ui/wizard | `step` (open, start, card, summary, send, close), `book_id`, `index`, `ms` (start, card, summary: until the screen is handed to UIManager) |
| `sync_start` / `sync_done` | engine | `run_id`, `pending`; `sent`, `skipped`, `failed`, `interrupted`, `ms` |
| `send` | engine | `action_id`, `type`, `key`, `book_id`, `remote_id`, `result` (sent, skipped, failed, retry), `code` |
| `recovery` | recovery | `action_id`, `found` |
| `conflict` | planner/compare | `book_id`, `field`, `local`, `remote` |
| `wifi` | auto_wifi, before connecting on PocketBook | `network` (the `QueryNetwork()` bits) |
| `auth` | token/oauth | `step` (device_code, granted, refresh, refresh_failed, signed_out), `code` |
| `error` | anywhere | `where`, `message` (sanitized, ≤ 200 chars) |
| `memory` | ui/wizard on close, engine on done | `kb` (collectgarbage("count")) |

UI: settings → «Debug journal» toggle and «Export debug journal» (copies the log next to the KOReader root as `hardcoveroffline-debug.log` for USB pickup).

## What goes out next (pending view)

One core answer to «what will the next sync send», used by every screen: the menu count, the pending screen, the book page, the card's daily row, the wizard summary, the history. Screens never count actions themselves.

- `store:pendingSummary()` → `{ books = { { book_id, title, records, days, statuses, ratings, quotes, first_day, last_day } }, records, last_sync }`: books with `records > 0` only. `records` = what `pendingCount()` counts (flat days are settled as skipped, so never in it); `days`, `statuses`, `ratings`, `quotes` = the sendable ones of that type; `first_day`/`last_day` = the range of the sendable days; top-level `days` = `pendingDays()`, calendar days with a sendable day action, a date read in two books once; `last_sync` = finish time of the last run with result `ok`, or nil.
- `store:bookPending(book_id)` → `{ records, days, statuses, ratings, quotes, first_day, last_day, last_sent }` for one book (a volume group counts as one book under its lead); `last_sent` = the newest `sent_at` of its actions, or nil. The books of `pendingSummary` carry `last_sent` too.
- `store:pendingSince()` → `{ records, oldest, days, finished }`: the sendable records (no `sending` ones), the oldest `occurred_at` among them, the calendar days among them, whether a Read status is one of them. For the reminder on book close and the offer to send, cheaper than `pendingSummary`.
- **Flat day:** a day action whose progress maps (`PageMapper.mapPct`, edition pages of the link, group share for a volume) to the same or a lower edition page than the day before it (the last sent day or the previous pending day). It is never sent. It is settled locally when days are recorded (`KoreaderSource:deriveDays`) and again before a run, without the network: state `skipped`, `last_error = 'flat'`. A link without edition pages has no flat days (its days wait for pages). A flat day whose payload grows later goes back to `pending` (`upsertAction` already does this).
- Silence (decision 09.12): a flat day is shown only in the book's history, labelled «goes with a new page». No count, footer or row on any other screen mentions it; the engine result has no `flat` field.

## Menu (decision 06.12)

```
Hardcover
  Sync now                 N reading days · N new books   (all sent dd.mm / First sync · N books / Sign in to Hardcover)
                           tap: pending screen when something waits, its Sync now sends it at once (after the
                           first sync no wizard before it); only new books: the wizard; nothing: «Nothing to send» without Wi-Fi
  Needs attention (N)      ›             only if N > 0
  Current book: <title>    ›             full-screen book page, only with a book open
  Wizard
  Settings                 ›             no «More» level
```

## Bookplate screens (0.3.0)

The book page, waiting to send, the wizard start and summary and the sync result share one look (`design/mockups/bookplate.html`, `sync-result.html`), built from `ui/plate.lua`: spaced-capital kicker, Noto Serif headline, diamond rule, numbered rows (roman numerals, bold title, value right, italic line under it, › when tappable), tally of counts (a count of 0 is left out), bar with a tick, italic footer on the bottom of the body. `Plate.page` is a `Page` with the plate margin; `Page` takes `footer` (pinned to the bottom of the body, at the end of a scrolled body when there is no room) and a button with `primary = true` (drawn inverted: white on black). Menus, choosers, the wizard card and the sending screen keep KOReader's own look.

The book page (`ui/book_page.lua`) is a full-screen `Page`: cover from cache when present, series as the kicker, title, author, «Hardcover: <edition>, N pages»; bar of the open document with a tick at the last sent day's share, «page X of Y» in edition pages (document pages for a volume or without edition pages); facts days, time read, started; rows Status, Rating, Hardcover book; footer «N reading days of this book are not sent yet.» (or «Changes to this book are not sent yet.» without days) «Last sent dd.mm.», only the parts that are not zero; buttons History and Sync now (the regular sync of all books, no per-book sync).

The pending screen (`ui/pending.lua`, `Pending.show { store, current_book_id, open_book, sync }`): kicker with the last sync, headline «N books, N reading days» (days only when there are any) or «Nothing waits», «Everything is kept on the reader, nothing gets lost.» when something waits, one numbered row per book (its days right; under it what waits: «rating, status, quotes · dd.mm – dd.mm», only the parts present, the range only with days); the open book's row opens the book page; no footer.

The sync result (`ui/sync_result.lua`, `SyncResult.page { store, result, wifi, stopped, on_close, on_attention }`) reads the engine result (`run_id` added by `finish`), `store:runOutcome(run_id)`, `store:runInfo(run_id)`, `pendingSummary()` and `attention()`, and picks one look (`SyncResult.case`):

| Look | When | Shows |
|---|---|---|
| interrupted | interrupted, a failed action, an error, or a book in conflict | «Sent N of M books» (a book counts as sent when nothing of it waits or failed), reason (stopped by the user, connection lost, an error), fully sent books, then waiting («next time», or «partly sent» for a book cut in the middle, «N days wait» under it), failed with Hardcover's answer, conflicts («on Hardcover: <status>» from `plan_item.remote`, which `attention()` returns); a framed note with the count of books that did not go out in full |
| single | one book sent | «N reading days sent» («Sent to Hardcover» without days), the book with a bar: tick at the page sent before the run, «page X of Y on Hardcover · +N in N days» |
| few | up to 7 books (or none) | «N books sent», «after N days offline», one row per book, finished first, then by the last day sent |
| huge | more than 7 books | tally read / reading / abandoned, the last 3 finished, books in progress on one line with their share, «All books» opens the full list |

- `store:runOutcome(run_id)` → per book with an action of the run in `sent` or `failed`: `{ book_id, title, authors, edition_pages, sent, failed, days, first_day, last_day, pages, pages_before, status_id, status_at, rating, last_at, error }`. `pages` = the highest `progress_pages` in the run's `sent_payload`; `pages_before` = the highest one sent by earlier runs of the link. A volume group is one row under its lead (the last volume), as in `pendingSummary()`. Index `action_run` (schema step 10).
- `store:runInfo(run_id)` → `{ started_at, finished_at, previous }`: `previous` = finish of the last `ok` run before it (nil: the first sync).
- Footer lines only when not zero: new books waiting in the wizard (`store:newBookCount()`), something already on Hardcover (no count), Wi-Fi turned off by the plugin or left on as it was before the sync. «Needs attention (N)» is the primary button when `attention()` is not empty.

## Wi-Fi

`AutoWifi.whenConnected(callback)` connects for a tap on a network action, `AutoWifi.release()` turns off what it turned on. Every screen opened behind `whenConnected` calls `release` when it goes, unless it hands over to the sending, which releases at its end. `SyncProgress:confirmAndRun` goes through `whenConnected` itself: the connection may be lost over the cards. Wi-Fi is the user's, and stays on, when it was connected or when it was on without a connection (lost in sleep): on PocketBook the `NET_WIFI` bit of `QueryNetwork()`, elsewhere `NetworkMgr:isWifiOn()`. A tap that closes a screen uses `releaseAfterRepaint`: disconnecting blocks.

## Reminder and sign-in expiry

- `Reminder.offer(store, connected)` → the question of the offer to send or nil, then `finished`; `HardcoverApp:offerSync` shows it.
- `Reminder.due(store, token, now)` (`hardcoveroffline/lib/reminder.lua`) → text or nil, then `finished` from `pendingSince()`. Checked at most once a day (meta `reminder_checked_on`), only when signed in. Due when `pendingSince().records > 0` and the oldest is at least meta `reminder_days` (default 30, Settings) old, no finished book waits (it gets the offer instead) and not snoozed: «Not now» on the offer to send sets meta `sync_snoozed_until` to the midnight `snooze_days` days ahead (default 7, Settings; `Reminder.snooze`), and until then neither that line nor the offer (`HardcoverApp:offerSync`) shows. A tap outside is «Not now» too (KOReader calls `cancel_callback`), and Send snoozes for 1 day before it starts, so a failed sync does not ask again on every book; a run finished `ok` clears the snooze; one further ahead than the setting (a wrong clock, a setting made shorter) does not hold. The line itself comes once in `snooze_days` (meta `reminder_quiet_until`), without holding back the offer. The texts name what waits: «N reading days» from `pendingSince().days`, or «changes» without days; the sign-in expiry line is added from day 150. main.lua shows it on book close, after the days are derived, and on wake, as an `InfoMessage` on the next tick.
- A finished book: KOReader writes `summary.status = complete` without an event, so `recordDays` on close and sleep passes it to `planner:followSidecar`, ends the snooze (as does Read set on the book page) and sets the setting `finish_waiting`. The baseline is the status of the last plan or, for a book linked from its own card, the one it had then. With it `offerSync` runs without Wi-Fi and from `init` in the file manager, which sends no `onReaderReady`; `offerSync` clears it once no finished book waits.
- OAuth tokens carry `refresh_issued_at` (set by `OAuth` at grant and on every refresh, the rotation restarts the 6 months). `Token:signInExpiry(now)` → `refresh_issued_at + 182 days` from day 150 on, else nil; nil for a personal token and for tokens saved before the field existed (they get it on the next refresh). Settings → account line shows «expires dd.mm».
