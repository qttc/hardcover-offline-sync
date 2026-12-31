# Changelog

All notable changes to this project are documented here. The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and the project uses [Semantic Versioning](https://semver.org/).

## [0.4.3] - 2026-12-31

### Changed

- PocketBook: with Wi-Fi off, the plugin turns it on itself. The reader's own question about Wi-Fi no longer comes on top of your tap.

## [0.4.2] - 2026-12-31

### Added

- Settings → Ask again after «Not now», 1 to 365 days, 7 by default.
- The sync result names the new books that wait in the wizard.
- Debug journal: every step of the Wi-Fi connection, the offer to send with its answer, and requests Hardcover did not answer.

### Changed

- «Not now» on the offer to send keeps it quiet for 7 days instead of until tomorrow. A finished book is still offered at once, and a send that failed is offered again the next day. The message about reading that waits too long comes once in the same number of days instead of every day.
- Preparing a sync reads only the books with days still to settle, about twice as fast on a synced library.
- «Preparing to send…» is shown while the sync is prepared. Before, the screen looked frozen.
- After the first sync, Sync now sends what waits at once, without the search and the cards of new books. Before, a new book opened the wizard first, and «Later» there cancelled the whole send. With only new books waiting, Sync now opens the wizard as before; books accepted by ISBN without review go through it too.

### Fixed

- Wi-Fi the plugin turned on stayed on after Needs attention, a book card opened from the current book, signing in, and the wizard with no new books.
- Wi-Fi the user had on was turned off after a sync when its connection had been lost in sleep.
- PocketBook: the radio stayed powered after a failed connection, and the reader kept showing Wi-Fi as on after a sync that had turned it on.
- A tap while an earlier connection attempt still runs says so instead of doing nothing.
- An error page from Hardcover, a Wi-Fi login page or a throttled request counts as no connection: what waits stays queued. Before, it broke the sync or used up one of a record's five attempts, and «Looking for matches…» stayed on the screen.
- Sending from the wizard and from Needs attention connects again when the connection was lost meanwhile.

## [0.4.1] - 2026-12-23

### Added

- A finished book is offered for sending right after it closes: «You finished a book. Send it to Hardcover?». It works without Wi-Fi, Send turns it on. Before, the plugin learned that a book was finished only at the next sync.
- The sync result says when Wi-Fi was on before the sync and stays on.

### Changed

- «Not now» instead of «In a week» on the offer to send: the offer and the reminder stay quiet until tomorrow. A tap outside the box means the same. A week chosen in 0.4.0 no longer holds.
- A finished book no longer brings the reminder message, the offer replaces it.

### Fixed

- Book card: with a match by title the button said «Next» or «To summary» but opened the book chooser, so the card looked stuck. Now it says «Yes, this book», confirms the match and goes on.
- A book not linked yet keeps the match and the edition picked on its card when the wizard closes before the card is done.
- «No» to the question about volumes stays on the card, where another book can be picked.

## [0.4.0] - 2026-12-13

### Changed

- The offer to send on a connected Wi-Fi has «In a week» instead of «Later»: the offer and the reminder on book close stay quiet for 7 days. Before, the offer came with every book opened, since the plugin loads again for each book. A tap outside no longer closes the offer, so a stray tap does not snooze a week; a sync that goes through ends the snooze. The sign-in expiry warning still comes.
- Screens count reading days and books instead of records. The menu says «Sync now · 9 reading days · 1 new book», a day read in two books counts once; a book with only a status or a rating waiting counts as a book. Waiting to send, the wizard summary, the current book, the confirm box, the reminder and the sync result follow.
- One menu item instead of two: «Waiting to send» is gone, «Sync now» opens it when something waits, and its Sync now button starts the sync. With only new books waiting, the wizard opens at once.
- The sending screen takes the bookplate look: «Book 3 of 6» in the serif headline, the bar over all records, the book going now in italic, the note on a dropped connection as the footer.

## [0.3.1] - 2026-12-09

### Changed

- The sync result, the current book, waiting to send and the wizard's start and summary take a bookplate look: spaced capitals over a serif headline with figures, a diamond rule, numbered rows, a quiet italic footer. Menus, choosers, the book card and the sending screen stay as they were.
- The sync result adapts to what went out: one book gets the stage with a bar and a tick where the last sync left off; up to 7 books get a numbered list, finished first; more get counts by status, the last 3 finished and the books in progress, with All books for the full list; an interrupted run or one with errors or a conflict says how much of how much went out, what waits and why, and that nothing is sent twice.
- The main action of a screen (Sync now, Start, Send, Needs attention) is a black button.
- Current book: a bar with a tick at the last sent page, days, time read and the start date as figures; what waits moved to the footer.
- Days without a new page are mentioned only in the book's history («goes with a new page»): the sync result, waiting to send and the current book no longer talk about them.
- New texts across the menu, history, current book, waiting to send, sync result, wizard, reminder and sending screen. The menu shows «N to send» and the bare count for Waiting to send; a read in the history says «Started reading» or «Finished» with its date; waiting to send lists per book what waits (reading days, rating, status, quotes) and the day range; a conflict in the sync result names the status on Hardcover.

- Faster current book: past reading days come from the plugin's journal, statistics are read only from the last recorded day; the cover is decoded and scaled once and kept until the book closes; the open book is no longer written to the database on every open of the current book or waiting to send.
- Faster sync result on a long journal: the run outcome query takes the book's own records (46 books: 11 ms to 4 ms on a Mac).
- Sleep and close write nothing when nothing was read since the last record, and skip the statistics flush when the session is already saved.
- The debug journal times the current book by step (data, statistics, pending, widgets, cover) and logs waiting to send and the sync result with data and widget times.

### Fixed

- Current book: the cover never showed, the cover cache answer was dropped.
- Wizard summary: books the matcher accepted by ISBN were counted twice in the headline and in the Send button.
- Wizard summary: a book already the same on Hardcover says so instead of «undecided».

## [0.2.1] - 2026-12-09

### Fixed

- On PocketBook, Wi-Fi the plugin turned on for a sync stayed powered after the sync: KOReader only disconnects there. The plugin now powers the radio off too.
- The sync result lists only what happened: lines with a count of 0 are left out.

## [0.2.0] - 2026-12-09

### Added

- Plugin version at the bottom of Settings.
- Wi-Fi the plugin turned on for a sync is turned off when the sync is over, cancelled or the wizard is closed; the sync result says so.

- Current book page instead of the "This book" submenu: cover from KOReader's cache, status, rating, linked Hardcover book, progress in edition pages, reading days and time read, what waits to be sent, last sent; History and Sync now buttons.
- Waiting to send screen: what the next sync sends, by book, with the last sync date.
- Days without a new page: a day that grew less than one page of the Hardcover edition is recognised offline, not counted as waiting, labelled in the history and reported in the sync result.
- Reminder on closing a book or waking the reader when records have waited longer than a set number of days (default 30, in Settings) or a finished book is unsent, at most once a day.
- Warning from day 150 that the Hardcover sign-in expires, in the reminder and on the account line in Settings.
- Message when a network action is tapped in airplane mode.
- `tools/pb_import`: one-time import of the stock PocketBook library from a computer.

### Changed

- Menu: Sync now, Waiting to send, Needs attention, Current book, Wizard, Settings. Settings moved up from "More", which is gone.
- Hardcover sits second in Tools, right after Reading insights.
- Sync now, Wizard and Sign in connect Wi-Fi themselves when there is no live connection, without a "Turn on Wi-Fi?" question.
- The wizard summary counts the records of every book, and the card's Daily progress row shows how many days still wait.
- Waiting counts load about 10 times faster on a two-month backlog.

### Fixed

- Days read with the book left open reached the journal only at the next sync, so Waiting to send looked empty and the reminder never came: days are now also recorded when the reader goes to sleep.
- A finished book's last reading day came back as waiting after every close: JSON payloads are now written with sorted keys and old ones are re-encoded once.
- The plugin asked to turn on Wi-Fi that was already on (PocketBook drops the connection in sleep).
- Settings and Waiting to send could show different last sync dates.
- The book page could show a status from a replaced link.

## [0.1.0] - 2026-12-05

First version of Hardcover Offline Sync as its own plugin, built on hardcoverapp.koplugin.

### Added

- Local journal on the device: status changes, dates, ratings, quotes and daily progress are stored until Hardcover confirms them.
- Daily progress from KOReader's statistics database, sent with original dates and mapped to the pages of the chosen edition.
- Batch sync with a client-side rate limit, progress screen, a Stop button and resume without duplicates after an interrupted run.
- Sync prompt when Wi-Fi connects, on opening a book and on wake, only when there is something unsent.
- First-sync wizard: one card per book (Hardcover book, edition, status, dates, rating, daily progress), status suggestions from reading history, optional acceptance of ISBN matches without review, summary screen with a Send button.
- Volumes of one book: several local files linked to one Hardcover book, with pages continuing across volumes and the group status taken from the last volume.
- Needs attention list: unconfirmed matches, editions without a page count, conflicts with Hardcover, send errors.
- Book history in the menu: journal rows for the open book and whether each was sent.
- Sign-in with a device code and QR code approved at hardcover.app/link; personal API token as a fallback; sign-out revokes the session on Hardcover.
- Debug journal with titles, tokens and paths stripped, and an export to the KOReader folder.
- English UI strings with a Russian translation.
- Own module namespace and settings file, so the plugin can be installed next to hardcoverapp.koplugin; links from the original plugin are imported on first run.
- Menu under Tools → Hardcover, ordered by frequency of use.
- Unit tests and an end-to-end suite on real SQLite with a fake Hardcover; read-only dry-run tool for a copy of device data.

### Fixed

- Reading progress made offline is kept and sent when back online instead of being dropped.
- The last page read before closing a book is no longer lost.
- Read status set while offline is kept and sent later.
- A book without a decision in the wizard is no longer sent as Reading; ISBN auto-accept now works.
- The KOReader statistics database in WAL mode now opens read-only.
- Bottom buttons stay on screen when a card is taller than the page.
- Closing a full-screen window repaints the e-ink screen instead of leaving the old image.
- A translation that failed to load is retried instead of falling back to English until restart.
- No WARN lines from the plugin in the KOReader log during normal work.

## Earlier history

Versions before 0.1.0 belong to the original plugin; see the [hardcoverapp.koplugin changelog](https://github.com/Billiam/hardcoverapp.koplugin/blob/main/CHANGELOG.md).

[Unreleased]: https://github.com/qttc/hardcover-offline-sync/compare/v0.4.3...HEAD
[0.4.3]: https://github.com/qttc/hardcover-offline-sync/compare/v0.4.2...v0.4.3
[0.4.2]: https://github.com/qttc/hardcover-offline-sync/compare/v0.4.1...v0.4.2
[0.4.1]: https://github.com/qttc/hardcover-offline-sync/compare/v0.4.0...v0.4.1
[0.4.0]: https://github.com/qttc/hardcover-offline-sync/compare/v0.1.0...v0.4.0
[0.1.0]: https://github.com/qttc/hardcover-offline-sync/releases/tag/v0.1.0
