# Dry run on real data

Runs the plugin's own migration, planner, matcher and engine on a copy of a device's KOReader data against the real Hardcover account and prints what the engine would send. Nothing is written to Hardcover.

## Run

```sh
brew install luajit sqlite   # once
luajit tools/dry_run/dry_run.lua <backup_dir> <helper_dir> > ~/somewhere-private/dry_run_report.txt
```

- `backup_dir` – a copy of the device's `koreader` folder: `settings/statistics.sqlite3`, `settings/hardcoversync_settings.lua` (the old plugin's links and `user_id`), and `*.sdr` sidecars anywhere below it.
- `helper_dir` – a folder outside the repo with `hc.py` exposing `q(query, variables)`, which does the authenticated POST to `https://api.hardcover.app/v1/graphql`. The token stays in that folder.

Run it from the repo root. The report has private titles and ids: keep it out of the repo. Requests to the account need the user's permission for each run (`CLAUDE.md`).

## What it does

1. Copies `statistics.sqlite3` into a temp settings dir of the e2e harness (`spec/e2e/support/env.lua`) and switches the copy to a rollback journal: a WAL database without its `-shm` file cannot be opened read-only. Sidecars are fed to the `DocSettings`/`ReadHistory` stubs by their `doc_path`, the old settings to the `LuaSettings` stub.
2. Opens the store, which migrates the legacy links (`HardcoverSettings:store`).
3. Does what the wizard start does: `planner:build`, then `matcher:matchAll` for books in state `new`.
4. Scenario A – the user taps "Sync" before the wizard: `planner:build` + `engine:run`.
5. Scenario B – from the same starting point, the user presses "Next" on every card that lets it through (an unconfirmed title match does not), then syncs.
6. Prints counts and, per book: local stats, link, Hardcover catalog title and edition, the shelf as `findUserBooks` returned it, the plan item, candidates, and the write calls of A and B with their full payloads.

## Why it cannot write

- `read_only_api.lua`: `ReadOnlyApi` raises on every mutation method (`insertUserBook`, `updateUserBook`, `insertRead`, `updateRead`, `deleteRead`, `deleteJournal`, `updateRating`, `createJournalEntry`, `deleteUserBook`) and on `mutate`.
- `hc_read.py` refuses any request text containing `mutation` before it reaches the helper.
- The engine talks to `Recorder`, which answers mutations itself with synthetic results (ids from 900000001; `insert_user_book` returns a read started today, as v0 showed) and only records them. So the engine runs its real order of steps, and the recorded calls are exactly what it would send.

Read requests: one `findUserBooks` per `planner:build`, the matcher's ISBN and title searches, `me` for the privacy setting, and one catalog lookup for the report – about 15 per run.
