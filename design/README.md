# Design

Interactive mockups of the plugin screens and the architecture. Open `index.html` in a browser: a gallery with links to every flow. No build or server needed.

| File | What it shows | Stage |
|---|---|---|
| `ARCHITECTURE.md` | Architecture: data model, sync, wizard, stages | – |
| `mockups/wizard.html` | First sync wizard over KOReader books: start, book card, book and edition pickers, rating, summary, sending | v1 |
| `mockups/sync.html` | Hardcover menu and settings, the prompt when Wi-Fi connects, sending, result, Needs attention, book history | v1 |
| `mockups/pocketbook-import.html` | One-time import of the PocketBook library: what gets imported, cards, summary, result | v1.5 |

Shared files: `mockups/kit.css` – KOReader tokens and components (title bar, buttons, segments, fields, list, menu, dialogs, device frame, side panel), `mockups/kit.js` – screen navigation and notes, `mockups/card.js` – the book card shared by the wizard and the import.

On-device text uses the plugin's English msgids (`_("...")` in `hardcoveroffline/**/*.lua`, Russian in `hardcoveroffline/l10n/ru.lua`), so mockups and plugin read the same. Dates follow the code: `dd.mm`, with the year when it is not the current one. Text with no string in the code yet is called out in the side notes.

Each mockup has the screen list and notes for the current screen on the right, the ← → arrows flip screens. KOReader and PocketBook library data is real, Hardcover data (editions, pages) is illustrative.
