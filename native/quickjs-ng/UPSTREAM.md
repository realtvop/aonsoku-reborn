# Upstream QuickJS-ng Pin

- **Repository:** https://github.com/quickjs-ng/quickjs
- **Pinned Tag:** `v0.18.0`
- **Pinned Commit SHA:** `d7215b0ad3fc2c562e8317fd9bca058fd4863804`
- **License:** MIT (`LICENSE`)
- **Vendored Scope:** Core engine `qjs` library only (no CLI executables, libc module, tests, examples, or docs).

## Vendored Files

- `LICENSE`
- `CMakeLists.txt` (trimmed to static `qjs` library target matching upstream C11 flags)
- Sources: `dtoa.c`, `libregexp.c`, `libunicode.c`, `quickjs.c`
- Headers: `builtin-array-fromasync.h`, `builtin-iterator-zip-keyed.h`, `builtin-iterator-zip.h`, `cutils.h`, `dtoa.h`, `libregexp-opcode.h`, `libregexp.h`, `libunicode-table.h`, `libunicode.h`, `list.h`, `quickjs-atom.h`, `quickjs-c-atomics.h`, `quickjs-opcode.h`, `quickjs.h`
