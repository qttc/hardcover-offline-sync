---
name: Bug report
about: Something in Hardcover Offline Sync does not work as expected
title: ''
labels: bug
assignees: ''

---

**Versions and device**

- Plugin version (the release you installed, or `version` in `hardcoveroffline.koplugin/_meta.lua`):
- KOReader version (Help → About):
- Device and model (for example PocketBook 634, Kobo Clara BW, Kindle Paperwhite 5, Android):

**What happened**

What you did, what you expected, and what you saw instead. Steps to reproduce if you have them.

**Debug journal**

Settings → Export debug journal writes `hardcoveroffline-debug.log` to the KOReader folder (`applications/koreader/` on PocketBook, `.adds/koreader/` on Kobo, `koreader/` on Kindle). Drag the file into this issue.

The journal has no titles, quotes, tokens or file paths, but it does contain Hardcover book and edition ids. Skim it first if that matters to you.

**`crash.log` (if KOReader crashed)**

`crash.log` is in the same KOReader folder. On Android use Menu → Help → Bug report to save the logs. Attach the relevant part or the whole file (zipped if needed).
