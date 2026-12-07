# Upstream QuickJS-ng Pin

- **Repository:** https://github.com/quickjs-ng/quickjs
- **Pinned Tag:** `v0.18.0`
- **Pinned Commit SHA:** `d7215b0ad3fc2c562e8317fd9bca058fd4863804`
- **Archive SHA256:** `a49defe70cbcae9226d9fac025af116e87ebae2440dcff1ca3c80b79e1cdef0b`
- **License:** MIT (`LICENSE`, fetched on demand)
- **Fetched Scope:** Core engine `qjs` library only (no CLI executables, libc module, tests, examples, or docs).

## Fetched on Demand

Only `CMakeLists.txt` (trimmed to the static `qjs` library target matching upstream C11 flags) and this file are tracked in git. Running `scripts/fetch-quickjs-ng.sh` downloads and SHA256-verifies the pinned upstream tarball into `.build/quickjs-ng/` and populates the 19 upstream files in this directory:

- `LICENSE`
- Sources: `dtoa.c`, `libregexp.c`, `libunicode.c`, `quickjs.c`
- Headers: `builtin-array-fromasync.h`, `builtin-iterator-zip-keyed.h`, `builtin-iterator-zip.h`, `cutils.h`, `dtoa.h`, `libregexp-opcode.h`, `libregexp.h`, `libunicode-table.h`, `libunicode.h`, `list.h`, `quickjs-atom.h`, `quickjs-c-atomics.h`, `quickjs-opcode.h`, `quickjs.h`

The Xcode shared schemes (`Aonsoku`, `AonsokuMac`, `AonsokuCoreDeviceTests` build pre-actions), Apple helper scripts (`scripts/test-ios-native.sh`, `scripts/build-macos-dmg.sh`, `scripts/prepare-ios-device-tests.sh`), Android Gradle (`:sdk-kotlin:fetchQuickJsNg`), and native CI workflows invoke `scripts/fetch-quickjs-ng.sh` automatically.
