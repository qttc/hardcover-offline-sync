# Hardcover Offline Sync for KOReader

A KOReader plugin that keeps your reading history on the device and sends it to [Hardcover](https://hardcover.app) in one batch whenever you go online, even if that happens once every couple of months.

It is built for e-readers that stay offline most of the time. On PocketBook, for example, KOReader cannot turn Wi-Fi on by itself, so plugins that send progress on every page turn quietly lose it. This plugin reads KOReader's own statistics instead and sends each reading day with its real date.

Status: 0.4.1. It is in use on a PocketBook 634; other devices have not been tested yet. Reports from Kobo, Kindle and Android users are welcome.

## Who it is for

- You read in KOReader and track books on Hardcover.
- Your reader is offline most of the time, or you don't want it to touch the network while you read.
- You want Hardcover to show when you actually read, not the day you happened to sync.

If your reader is always online and you want live progress on every page turn, the original [hardcoverapp.koplugin](https://github.com/Billiam/hardcoverapp.koplugin) is a better fit.

## Features

- **Local journal.** Status changes, start and finish dates, ratings, quotes and daily progress are written to a journal on the device and stay there until Hardcover confirms them. Nothing is dropped when the network is off.
- **Backdated daily progress.** Pages read per day come from KOReader's statistics database and go to Hardcover with their original dates, mapped to the page count of the edition you picked.
- **First-sync wizard.** One screen per book with reading history: confirm the Hardcover book and edition, status, dates and rating, then send everything from a summary screen. A match by title takes one tap on «Yes, this book». Matches by ISBN can be accepted without review.
- **Volumes of one book.** A book split into several files (vol. 1, vol. 2) can be linked to one Hardcover book: pages continue across volumes, the read starts with the first volume and finishes with the last.
- **Sign in with a code.** The reader shows a short code and a QR code; you approve it on your phone at hardcover.app/link. A personal API token works as a fallback.
- **Current book page.** One screen for the open book: cover from KOReader's cache, status, rating, linked Hardcover book, progress in pages of the Hardcover edition, reading days and time read, what waits to be sent and when it was last sent.
- **Waiting to send.** What the next sync will send, by book, without the network, and when the last sync was. Sync now opens it when something waits. The menu, the book page and the wizard summary count the same reading days.
- **Days without a new page.** A day whose progress is smaller than one page of the Hardcover edition (a long KOReader rendering mapped to a short edition) is recognised offline, not counted as waiting and mentioned only in the book's history; it would not change anything on Hardcover.
- **Needs attention.** A list of books that could not be sent: unconfirmed matches, editions without a page count, conflicts with Hardcover, send errors.
- **Sync prompt.** When Wi-Fi connects and there is something unsent, the plugin asks whether to send it. After you finish and close a book it asks without Wi-Fi too, and Send turns Wi-Fi on. Nothing goes out without your confirmation, and you can stop a sync at any time.
- **Connects on tap.** Sync now, Wizard and Sign in check for a live connection and connect Wi-Fi themselves, with no second "Turn on Wi-Fi?" question. PocketBook drops the connection in sleep while its Wi-Fi icon stays on; the plugin no longer mistakes that for Wi-Fi being off. Wi-Fi the plugin turned on is turned off again when the sync is over, and the result says so; Wi-Fi you turned on yourself stays on.
- **Reminders.** On closing a book or waking the reader, a short message when reading has waited longer than a set number of days (30 by default), at most once a day. From day 150 after the last sign-in refresh it also says when the Hardcover sign-in expires (it lasts six months without a sync).
- **Debug journal.** An optional log of plugin events you can export and attach to a bug report. It contains no titles, tokens or file paths (see Privacy).
- **Languages.** English and Russian, following the KOReader language setting.

## Screenshots

Screens from the design mockups at PocketBook 634 resolution, with the plugin's English strings as of 0.4.1. Fonts and spacing on the device may differ slightly; photos from a device will replace them.

| First sync | Book card | Summary |
|---|---|---|
| ![First sync start](docs/screenshots/wizard-start.png) | ![Book card](docs/screenshots/wizard-card.png) | ![Summary](docs/screenshots/wizard-summary.png) |

| Menu | Current book | Waiting to send |
|---|---|---|
| ![Hardcover menu](docs/screenshots/menu.png) | ![Current book](docs/screenshots/book-page.png) | ![Waiting to send](docs/screenshots/waiting-to-send.png) |

| Sending | Sync result | After months offline |
|---|---|---|
| ![Sync progress](docs/screenshots/sync-progress.png) | ![Sync result](docs/screenshots/sync-result.png) | ![Sync result for a large journal](docs/screenshots/sync-result-large.png) |

| Needs attention |
|---|
| ![Needs attention](docs/screenshots/needs-attention.png) |

## Install

1. Download `hardcoveroffline.koplugin.zip` from the [latest release](../../releases/latest).
2. Unzip it and copy the `hardcoveroffline.koplugin` folder into `koreader/plugins` on the reader (`applications/koreader/plugins` on PocketBook, `.adds/koreader/plugins` on Kobo).
3. Restart KOReader.
4. Open Tools → Hardcover (second in Tools, right after Reading insights if you have it) → Sign in to Hardcover, and enter the code at [hardcover.app/link](https://hardcover.app/link) on your phone. The plugin connects Wi-Fi itself.
5. Tools → Hardcover → First sync walks you through the books KOReader already has history for.

The plugin can live next to the original hardcoverapp.koplugin: it has its own module names and settings file. Book links made in the original plugin are picked up on the first run and shown in the wizard for review. Running both at once means two plugins sending to the same account, so disable the original one once you have switched.

## How sync works

1. While you read, KOReader records page turns in its statistics database; the plugin writes nothing on page turns.
2. When you close a book or the reader goes to sleep, the plugin turns those statistics into reading days and adds them to its local journal, next to your status, date and rating changes. A day that does not reach a new page of the Hardcover edition is marked as such right away. Tools → Hardcover → Sync now shows what the next sync will send before it starts.
3. When Wi-Fi connects, when you open a book or wake the reader with Wi-Fi on, or when you tap Sync now, it asks whether to send the unsent reading. It also asks when a finished book closes. «Not now» keeps it and the reminder quiet for a week (Settings → Ask again after «Not now»). After the first sync only books you have already been through are sent; new ones wait in the wizard.
4. Records go out book by book in order, about one request per second, each with its original date. Hardcover already having the same or newer data means the record is skipped, not duplicated.
5. Anything that fails stays in the journal and goes with the next sync; books that need a decision from you appear in Needs attention.

## Privacy

What goes to Hardcover: the book and edition you linked, status, start and finish dates, ratings, quotes and notes you add through the plugin, and progress per reading day (page number in the Hardcover edition and the date). Reads are created with the visibility you choose in Settings → Visibility on Hardcover. To find matches, the plugin also sends ISBNs and titles of your books to Hardcover search.

What stays on the device: KOReader statistics, file names and paths, the journal (`koreader/settings/hardcoveroffline.sqlite3`) and the sign-in (`koreader/settings/hardcoveroffline_settings.lua`). The plugin talks only to Hardcover; there is no analytics or other server.

KOReader v2026.07.1, the version the plugin is made for, does not check the server's certificate on HTTPS requests. Someone who controls the Wi-Fi network could pose as Hardcover and read the sign-in and what is sent, so sign in and sync on a network you trust. KOReader's development version has the check; the plugin will get it with the update.

The debug journal (`koreader/settings/hardcoveroffline.log`, at most 1 MB) records event names, internal ids, counts, dates, durations, states and error codes. Titles, authors, quotes, tokens and file paths are stripped before writing. It does include Hardcover book and edition ids, which identify books in the public catalog, so look through it before posting it publicly. It is on by default in 0.x builds; turn it off in Settings → Debug journal. Settings → Export debug journal copies it to `koreader/hardcoveroffline-debug.log`, where a USB connection finds it.

## Known issues

- A day read in one volume after the next volume of the same book was started counts as waiting until the sync, which then skips it.
- A day whose send failed five times holds the page for the next day: a later day at the same page is treated as having no new page.
- If Wi-Fi takes long to connect (up to 45 seconds) and the book is closed meanwhile, the wizard can open on the closed book's plugin instance.
- Reading time stays on the device. Hardcover accepts `progress_seconds` only for audiobook editions and drops it for ebooks (checked on 06.12.2026).

## Roadmap

Next, in this order:

1. Next book in the series: offer to add it to Want to Read when you finish a book.
2. Rating at the end of a book, on KOReader's "book finished" screen, queued for the next sync.

Later: update checks against GitHub releases and listing in [appstore.koplugin](https://github.com/omer-faruq/appstore.koplugin). Books finished in the stock PocketBook reader can be imported once from a computer with `tools/pb_import`.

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
