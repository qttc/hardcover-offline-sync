# E2E sync tests

The real store (SQLite through KOReader's `lua-ljsqlite3`), sources, planner, matcher and engine against a fake Hardcover and a fake KOReader runtime. Synthetic data only: every test gets a fresh temp settings dir with a generated `statistics.sqlite3`; the user's databases are never opened.

## Run

```sh
brew install luajit        # once
spec/e2e/run.sh            # all *_e2e.lua
spec/e2e/run.sh spec/e2e/legacy_e2e.lua
```

Exit code is non-zero while any test fails, including `it_bug` tests.

## Why a own runner

ljsqlite3 needs the LuaJIT FFI, and busted on this machine is installed for Lua 5.5. `runner.lua` is a ~150-line `describe`/`it`/`before_each` runner with `expect.eq/same/ok/le` and `note()` for measurements. Files are named `*_e2e.lua` so the CI busted run over `spec/` (Lua 5.1, no FFI) does not pick them up.

`it_bug` marks a test that documents a real bug in product code: it is expected to fail and prints `BUG`. When the bug is fixed it prints `FIXED?`; turn it into `it`.

## Layout

| File | What |
|---|---|
| `support/env.lua` | Stubs: DataStorage (temp dir per test), logger, UIManager with a manual clock (`Env.drain()`), Trapper (coroutine wrap, in-process subprocess), NetworkMgr (`Env.connected`), Device, gettext, ReadHistory/DocSettings (in-memory sidecars), LuaSettings (old plugin settings). `os.time()` follows the manual clock, so the limiter paces in virtual seconds |
| `support/fake_hardcover.lua` | In-memory Hardcover with the `hardcover_api.lua` surface; records calls; v0 facts; failure injection per request: `offline`, `lost_request`, `lost_response`, `token`, `api`, `kill_before`, `kill_after` (a kill suspends the engine coroutine forever, like a crash) |
| `support/stats_gen.lua` | `statistics.sqlite3` generator: days with gaps, two sessions a day, fb2 page count change, reading back and forth, dense rows for perf; expected days computed from the rows |
| `support/app.lua` | The plugin flows without widgets: wizard (build → matchAll → card decisions), sync (build → engine), legacy start (`HardcoverSettings:store()` migration) |
| `support/ui.lua` | The real `main.lua`, `wizard.lua`, `sync_progress.lua`, menu, book page, pending screen, `plate.lua` and `sync_result.lua` over inert KOReader widgets (`getSize` answers 0 × 0); `UIManager:show` records the screens in `Ui.shown` |
| `third_round_e2e.lua` | Sync now from `startSync` with legacy links and ISBN auto-accept, a book off the shelf before any status went out, a choice recorded during an interrupted send, a stuck quote of a replaced link |
| `sync_e2e.lua` | 1: 60 days on 4 books |
| `resilience_e2e.lua` | 2, 3, 8: every failure kind injected at every request position of a sync, then a rerun must converge |
| `rules_e2e.lua` | 4-7: unconfirmed match, shelf ahead and conflicts, re-derived days, edition change |
| `legacy_e2e.lua` | 10-13: user of the old plugin |
| `flat_days_e2e.lua` | Days without a new page (1746 KOReader pages, 497 in the edition): settled offline, out of every count and every screen but the history, back in the queue once grown; daily = 0; no edition pages |
| `screens_e2e.lua` | The menu order, the wizard summary count, the book page data and the reminder on book close over the pending view; the book page figures from the journal against a full read of statistics; the cover kept and freed once; the open book's id without a write; times of the book page data and of the reminder check |
| `bookplate_e2e.lua` | The run outcome query (one book, a few, 46 books with its time against pendingSummary, an interrupted run), the look the sync result picks, footer lines only when not zero, waiting to send and the wizard start and summary built over the inert widgets |
| `perf_e2e.lua` | 9: deriveDays on 20 000 rows, the book page days on them against every row, a sleep with nothing new (no flush, no writes), scanBooks of 200 books, heap growth over 46 books |

Measurements print at the end of the run. Times are wall clock on this Mac; the device is about 10x slower. Sidecar reads are in memory here, so `scanBooks` excludes their disk cost.
