# Hardcover Offline Sync for KOReader

A KOReader plugin that keeps your whole reading history on the device and syncs it to [Hardcover](https://hardcover.app) whenever you go online, even if that is once every couple of months.

Built for e-readers that stay offline most of the time, such as PocketBook, where KOReader can't turn Wi-Fi on by itself.

> **Status:** in design. The current code is the original plugin plus offline fixes; the offline-first rewrite described below has not been implemented yet.

## Planned features

- **Local reading journal.** Status changes, start and finish dates, ratings and quotes are stored on the device and never dropped.
- **Daily progress from KOReader statistics.** Pages read each day come from KOReader's own statistics database and are sent to Hardcover with their original dates.
- **Bulk sync.** Turn on Wi-Fi, press sync, and everything recorded since the last sync is sent in one go.
- **First-sync wizard.** One screen per book: confirm the Hardcover match and edition, status, dates and rating for your existing KOReader history.
- **Needs attention page.** Unlinked books, unconfirmed matches, editions without a page count and sync errors, with relink and resend.
- **One-time import from the PocketBook library.** Books finished in the stock PocketBook reader before you moved to KOReader.

## Sign-in

Hardcover → «Войти в Hardcover» shows a short code and a QR code. Open [hardcover.app/link](https://hardcover.app/link) on your phone (or scan the QR), enter the code and approve: the e-reader picks up the sign-in by itself within a few seconds. The code is valid for 15 minutes; if Wi-Fi is off, the plugin asks to turn it on first. Hardcover keeps you signed in for six months between syncs: each sync renews the sign-in, and a longer break means entering a new code. «Выйти» in the settings revokes the sign-in on Hardcover when online.

Fallback for development and edge cases: a personal API token from [hardcover.app/account/api](https://hardcover.app/account/api). Use «Ввести токен вручную» on the sign-in screen, or drop a `hardcover_token.txt` with the token into `koreader/settings`: the plugin picks it up once and deletes the file. A `hardcover_config.lua` from the original plugin is moved over once. Sign-in data is kept in `koreader/settings/hardcoversync_settings.lua`, so plugin updates do not lose it. Without a sign-in the journal keeps filling offline.

The interactive mockup of the wizard is in [design/index.html](design/index.html), the architecture (in Russian) in [design/ARCHITECTURE.md](design/ARCHITECTURE.md).

## Credits

This project is based on [hardcoverapp.koplugin](https://github.com/Billiam/hardcoverapp.koplugin) by Billiam: the Hardcover API client, book linking, page mapping and menus come from it, and its full git history is kept here. Fixes that apply to the original plugin are sent upstream as pull requests.

## License

MIT, see [LICENSE](LICENSE).
