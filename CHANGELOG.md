# Changelog

All notable changes to this project are documented here. The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and the project uses [Semantic Versioning](https://semver.org/).

## [Unreleased]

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

[Unreleased]: https://github.com/qttc/hardcover-offline-sync/compare/v0.1.0...HEAD
[0.1.0]: https://github.com/qttc/hardcover-offline-sync/releases/tag/v0.1.0
