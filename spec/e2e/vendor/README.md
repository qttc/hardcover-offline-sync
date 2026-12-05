# Vendored for the e2e suite

Unmodified copies, used only by `spec/e2e` on the developer machine.

| File | Source | License |
|---|---|---|
| `lua-ljsqlite3/init.lua` | koreader/koreader-base, `thirdparty/lua-ljsqlite3/init.lua` (master, fetched 2026-12-05) | MIT, Stefano Peluchetti (header of the file) |
| `ffi/sqlite3_h.lua` | koreader/koreader-base, `ffi/sqlite3_h.lua` (master, fetched 2026-12-05) | AGPL-3.0, koreader-base |
| `dkjson.lua` | dkjson 2.x from LuaRocks | MIT, David Heiko Kolf (header of the file) |

KOReader-only pieces the vendored code expects are stubbed in `spec/e2e/support`: `ffi.loadlib` (env.lua, loads the system `libsqlite3`), `ffi/posix_h` and `json` (`support/shims/`).
