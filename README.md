# Hardcover Offline Sync for KOReader

A KOReader plugin that keeps your reading history on the device and sends it to [Hardcover](https://hardcover.app) in one batch whenever you go online, even if that happens once every couple of months.

It is built for e-readers that stay offline most of the time. On PocketBook, for example, KOReader cannot turn Wi-Fi on by itself, so plugins that send progress on every page turn quietly lose it. This plugin reads KOReader's own statistics instead and sends each reading day with its real date.

Status: 0.1.0, the first public version. It is in use on a PocketBook 634; other devices have not been tested yet. Reports from Kobo, Kindle and Android users are welcome.

## Who it is for

- You read in KOReader and track books on Hardcover.
- Your reader is offline most of the time, or you don't want it to touch the network while you read.
- You want Hardcover to show when you actually read, not the day you happened to sync.

If your reader is always online and you want live progress on every page turn, the original [hardcoverapp.koplugin](https://github.com/Billiam/hardcoverapp.koplugin) is a better fit.

## Features

- **Local journal.** Status changes, start and finish dates, ratings, quotes and daily progress are written to a journal on the device and stay there until Hardcover confirms them. Nothing is dropped when the network is off.
- **Backdated daily progress.** Pages read per day come from KOReader's statistics database and go to Hardcover with their original dates, mapped to the page count of the edition you picked.
- **First-sync wizard.** One screen per book with reading history: confirm the Hardcover book and edition, status, dates and rating, then send everything from a summary screen. Matches by ISBN can be accepted without review.
- **Volumes of one book.** A book split into several files (vol. 1, vol. 2) can be linked to one Hardcover book: pages continue across volumes, the read starts with the first volume and finishes with the last.
- **Sign in with a code.** The reader shows a short code and a QR code; you approve it on your phone at hardcover.app/link. A personal API token works as a fallback.
- **Needs attention.** A list of books that could not be sent: unconfirmed matches, editions without a page count, conflicts with Hardcover, send errors.
- **Sync prompt.** When Wi-Fi connects and there is something unsent, the plugin asks whether to send it. Nothing goes out without your confirmation, and you can stop a sync at any time.
- **Debug journal.** An optional log of plugin events you can export and attach to a bug report. It contains no titles, tokens or file paths (see Privacy).
- **Languages.** English and Russian, following the KOReader language setting.

## Screenshots

Screens from the design mockups at PocketBook 634 resolution. They use the same strings as the plugin; photos from a device will replace them.

| First sync | Book card | Summary |
|---|---|---|
| ![First sync start](docs/screenshots/wizard-start.png) | ![Book card](docs/screenshots/wizard-card.png) | ![Summary](docs/screenshots/wizard-summary.png) |

| Menu | Sending | Needs attention |
|---|---|---|
| ![Hardcover menu](docs/screenshots/menu.png) | ![Sync progress](docs/screenshots/sync-progress.png) | ![Needs attention](docs/screenshots/needs-attention.png) |

## Install

1. Download `hardcoveroffline.koplugin.zip` from the [latest release](../../releases/latest).
2. Unzip it and copy the `hardcoveroffline.koplugin` folder into `koreader/plugins` on the reader (`applications/koreader/plugins` on PocketBook, `.adds/koreader/plugins` on Kobo).
3. Restart KOReader.
4. Open Tools → Hardcover → Sign in to Hardcover, turn on Wi-Fi when asked, and enter the code at [hardcover.app/link](https://hardcover.app/link) on your phone.
5. Tools → Hardcover → First sync walks you through the books KOReader already has history for.

The plugin can live next to the original hardcoverapp.koplugin: it has its own module names and settings file. Book links made in the original plugin are picked up on the first run and shown in the wizard for review. Running both at once means two plugins sending to the same account, so disable the original one once you have switched.

## How sync works

1. While you read, KOReader records page turns in its statistics database; the plugin writes nothing on page turns.
2. When you close a book, the plugin turns those statistics into reading days and adds them to its local journal, next to your status, date and rating changes.
3. When Wi-Fi connects, when you open a book or wake the reader with Wi-Fi on, or when you tap Sync now, it asks whether to send the unsent records.
4. Records go out book by book in order, about one request per second, each with its original date. Hardcover already having the same or newer data means the record is skipped, not duplicated.
5. Anything that fails stays in the journal and goes with the next sync; books that need a decision from you appear in Needs attention.

## Privacy

What goes to Hardcover: the book and edition you linked, status, start and finish dates, ratings, quotes and notes you add through the plugin, and progress per reading day (page number in the Hardcover edition and the date). Reads are created with the visibility you choose in Settings → Visibility on Hardcover. To find matches, the plugin also sends ISBNs and titles of your books to Hardcover search.

What stays on the device: KOReader statistics, file names and paths, the journal (`koreader/settings/hardcoveroffline.sqlite3`) and the sign-in (`koreader/settings/hardcoveroffline_settings.lua`). The plugin talks only to Hardcover; there is no analytics or other server.

The debug journal (`koreader/settings/hardcoveroffline.log`, at most 1 MB) records event names, internal ids, counts, dates, durations, states and error codes. Titles, authors, quotes, tokens and file paths are stripped before writing. It does include Hardcover book and edition ids, which identify books in the public catalog, so look through it before posting it publicly. It is on by default in 0.x builds; turn it off in Settings → Debug journal. Settings → Export debug journal copies it to `koreader/hardcoveroffline-debug.log`, where a USB connection finds it.

## Known issues

- When a day's progress is smaller than one page of the Hardcover edition (a long KOReader rendering mapped to a short edition), the book history shows that day as waiting while sync reports nothing to send. Sync does not yet say how many days were skipped this way.
- The wizard summary counts records only for cards opened in the current session.
- The Daily progress row on the book card shows all records since the book was started, not only the unsent ones.
- There is no screen that shows what is waiting to be sent between syncs: how many days, for which books, and when the last sync was.

## Roadmap

Next, in this order:

1. Reading time: send the time spent per day, which KOReader already records, as Hardcover's `progress_seconds`.
2. Next book in the series: offer to add it to Want to Read when you finish a book.
3. Rating at the end of a book, on KOReader's "book finished" screen, queued for the next sync.
4. Covers on the book card from KOReader's cache, without network requests.

Later: a one-time import of books finished in the stock PocketBook reader, update checks against GitHub releases, and listing in [appstore.koplugin](https://github.com/omer-faruq/appstore.koplugin).

## Contributing

Bug reports: please use the bug report template and attach the exported debug journal.

Code: the project canon (module size, logging, performance budgets for e-ink devices, localization rules) is in [CLAUDE.md](CLAUDE.md); it is in Russian, the rules are short. Architecture notes are in [design/ARCHITECTURE.md](design/ARCHITECTURE.md), interactive mockups of every screen in [design/index.html](design/index.html).

Tests:

```sh
busted                 # unit tests in spec/lib (Lua 5.1)
brew install luajit    # once, for the end-to-end suite
spec/e2e/run.sh        # end-to-end: real SQLite, fake Hardcover, fake KOReader runtime
```

Every UI string goes through `_()` in English and needs a Russian entry in `hardcoveroffline/l10n/ru.lua`; a test fails otherwise. `tools/release.sh` builds the release zip.

## Credits

Based on [hardcoverapp.koplugin](https://github.com/Billiam/hardcoverapp.koplugin) by Billiam, MIT. The Hardcover API client, book linking, page mapping and parts of the menus come from it, and its git history is kept in this repository. Fixes that apply to the original plugin are sent upstream as pull requests.

## License

MIT, see [LICENSE](LICENSE).
