# Zig for Mavericks: carried changes

Every change this repo carries to upstream Zig is a file in `patches/`, applied in name order by
shipyard's `apply_patches.sh` (from `build/build-host-zig.sh`), and explained here: what it does, why,
the invariant it keeps, and when to reconsider it.

## Baseline: unpatched Zig 0.17.0

Built 2026-11-04 with `sh build/build-host-zig.sh` and an empty `patches/`, on Mac OS X 10.9.5 x86_64
(Xeon E5-1650 v2, 12 threads), clang22 22.1.8-mavericks.12, against clang-22 22.1.8-mavericks.13's
x86_64 `llvm22-dev` (`targets=X86`).

It stops at configure, 16 s in, before compiling anything:

```
CMake Error at cmake/Findllvm.cmake:30 (message):
  LLVM (according to .../llvm22-dev-x86_64/llvm22-dev/bin/llvm-config)
  is missing target AArch64.  Zig requires LLVM to be built with all default
  targets enabled.
```

Upstream Zig requires an LLVM with every default target (`ZIG_LLVM_REQUIRED_TARGETS` in
`cmake/Findllvm.cmake`), and its LLVM backend calls each target's `LLVMInitialize*` functions, so it
cannot be built against clang-22's LLVM (X86 on x86_64, X86 and AArch64 on arm64) at all. The arm64
host fails the same check (no AMDGPU, ARM, ...).

Past that check (a scratch copy with the required list narrowed to X86), zig1 builds and generates
`zig2.c` (11 minutes in all), and the zig2 link fails on 96 undefined symbols: 92 `LLVMInitialize*`
functions of the 19 backends this LLVM lacks, and four libc functions Mac OS X 10.9 does not have and
Recaulk 20261025.5 does not back-fill: `preadv`, `pwritev`, `posix_spawn_file_actions_addchdir_np`,
`posix_spawn_file_actions_addfchdir_np`. Zig's std calls all four unconditionally on macOS.

With those 96 resolved by a scratch stub (an emulation of `preadv`/`pwritev`, the rest failing), the
unpatched zig2 runs on 10.9: `-target x86_64-macos` gets `LC_BUILD_VERSION` minos 15.0 (and sdk
27.0); an explicit `x86_64-macos.10.9` is accepted and gets `LC_VERSION_MIN_MACOSX` 10.9; an
explicit `x86_64-macos.13.0` gets minos 13.0.

With 0001 and 0004 applied, `build-host-zig.sh` on the same box gets through configure, zig1 and
zig2.c and stops at the zig2 link after 12 minutes, on exactly those four libc functions. They are
Recaulk's to back-fill; nothing here works around them. Recaulk 20261104.1, the pin since, back-fills
all four.

## Build equivalence: Linux-built against macOS-built (2026-12-08)

When the build moved from macOS runners to Linux (`release.yml`'s build-host, build-native, build-cross,
collect), the Linux pkgs of run 47956340784 were compared file by file (path, mode, symlink target,
SHA-256 of every payload file, both components' scripts and PackageInfo, the Distribution) with the
released 0.17.1-mavericks.23 pkgs, built on macos-26 from clang-22 .33. Every difference, and its cause:

- **`SDKs` link, the preinstall's requirement, `mavergreen.plist`'s requires, and std's
  `mavericks_sdk_path`** (`lib/zig/std/zig/system/darwin.zig`): `sdk109` became `sdk10-9`, the 10.9
  SDK's family name, which clang-22 .38's toolchains require. That rename is deliberate and in the
  release notes, not an effect of the move.
- **`lib/mavergreen/BUILD-INFO`**: `inputs=` digests the patches and pins, which changed (0009, the
  regenerated patches, the clang-22 and Longboat pins).
- **`mavergreen-base.pkg` and `generator-version`**: shipyard v1.0.1030 and stevedore 20261207.1 instead
  of v1.0.971 and 20261027.1; both move with shipyard `@v1`, not with the build host.
- **Native `bin/zig`** (x86_64, Mac OS X 10.9): the same minos and sdk (10.9/10.9), the same three dylibs
  (libSystem, libc++abi, CoreFoundation), the same 384 imported symbols, and `__text` within 16 bytes.
  It differs in the build paths Zig embeds (`/Users/runner/...` became `/home/runner/...`, and the cache
  hashes) and in clang-22 .38's LLVM libraries instead of .33's.
- **Arm64 `bin/zig`** (`aarch64-macos.11.0`): the same minos and sdk (11.0/11.3) and the same dylibs
  (libSystem, libz). `__text` grows 2.5 MB (2.9%). Among imports, `___chkstk_darwin` is gone, and
  `_dyld_get_image_header_containing_address` and `_dyld_image_path_containing_address`, both in macOS 11,
  are new. The cause is that Zig's CMake bootstrap compiled this zig's C++ (Zig's LLVM glue, and clang's
  and lld's drivers) with Apple clang, and now the host zig's clang compiles it, with Zig's bundled
  libc++ and libunwind as before.
- **The updaters**: byte for byte the same.

Run 47947231685, an earlier one, also shipped a stray `lib/zig/std/Target.zig.~1~`: GNU patch keeps a
numbered backup when a hunk applies at an offset. The patches were regenerated to apply exactly, and
shipyard's `apply_patches.sh` (v1.0.1031 on) passes GNU patch `--no-backup-if-mismatch` itself.

## 0001-macos-x86_64-floor-10.9.patch

**What.** Two hunks, both for x86_64 macOS only.
- In `std.Target.Os.VersionRange.default`, an x86_64 macOS target with no version gets minimum 10.9
  instead of upstream's 15.0. The maximum (27.0), every other arch (aarch64 keeps 15.0), and every
  explicit version are untouched.
- In `std.zig.system.resolveTargetQuery`, when an x86_64 host below macOS 11 resolves an x86_64
  `native` target, the detected minimum (this Mac's release, such as 10.9.5) becomes 10.9.0. The
  detected maximum stays this Mac's release. Detection on macOS 11 and later, and on an arm64 host,
  is upstream's. CPU detection is upstream's: `native` still tunes for this Mac's CPU.

**Why.** The product's whole point is that `zig build-exe -target x86_64-macos` (and `zig cc` for the
same target) produces a program that runs on Mac OS X 10.9: minos 10.9, written as
`LC_VERSION_MIN_MACOSX` by Zig's linker, as Apple's ld64 does below 10.14. Upstream already accepts
an explicit `x86_64-macos.10.9` (above), so the default is the only change needed for the floor.
On 10.9 the `native` target is x86_64-macos.10.9 as well. Upstream would record this Mac's point
release (10.9.5), which the family's compat guard (`assert_binary_compatible.sh`) refuses, since
the family's pinned minimum is 10.9. A Mac from 10.10 to 10.15 gets the same 10.9 floor, because
0002 treats every x86_64 floor below 11.0 as a Mac OS X 10.9 target.

**Invariant.** `-target x86_64-macos` means 10.9. `-target x86_64-macos.N` with N >= 11 is exactly
upstream: minos N, never a clamp to 10.9. `native` on Apple Silicon and `aarch64-macos` are exactly
upstream. `tests/target-floor-test.sh` holds all three. On 10.9, `native` records minos 10.9 and
passes the compat guard: `tests/sdk-test.sh`'s `native_on_109` and `tests/smoke-native.sh`'s
`hello_zig` hold that.

**Reconsider** when the family stops targeting 10.9, or if upstream grows a configurable default
deployment target (then set it at build time instead of patching).

## 0002-macos-x86_64-pinned-sdk.patch

**What.** A Mac OS X 10.9 target (x86_64 macOS with a floor below 11.0, `src/mavergreen.zig`'s
`isMavericksTarget`) compiles and links against one SDK: `--sysroot` when given, else `SDKROOT` when
set, else the installed `<prefix>/SDKs/MacOSX10.9.sdk` (`<zig lib dir>/../../SDKs`, which the pkg
links to `../sdk10-9/SDKs`).
- `Compilation.create` makes that SDK the libc installation: its `usr/include` for headers, its
  `System/Library/Frameworks` for `-iframework`, its `usr/lib` for libSystem, its `SDKSettings.json`
  (or, when it has none, its `SDKSettings.plist`) for the SDK version the linker records, and the SDK
  itself as the linker's syslibroot.
- `main.zig`'s `createModule` searches the SDK's `usr/lib` and `System/Library/Frameworks` after the
  user's `-L` and `-F`, as ld64 searches `-syslibroot`'s, so `-framework CoreFoundation` and `-lz`
  resolve there, and skips the native-path detection that asks xcrun.
- Apple's 10.9 SDK as shipped has `SDKSettings.plist` and no `SDKSettings.json`, and so did the one
  Longboat installed before 20261129.1. Longboat's `sdk10-9` (20261129.1 on) adds an `SDKSettings.json`.
  A 10.9 target's SDK with no `SDKSettings.json` (the installed one, `--sysroot`'s or `SDKROOT`'s)
  gives the linker the `Version` of its `SDKSettings.plist`, read by `src/mavergreen.zig`'s
  `plistSdkVersion`. That is a strict text scan, not a plist parser: it takes the `<string>` after the
  one `<key>Version</key>` of the top-level dictionary when it is numbers such as `10.9` or `10.9.5`,
  and refuses anything else (a binary plist, an unclosed comment, CDATA, unbalanced dictionaries, no
  top-level `Version` or two, another value type, any other value). An `SDKSettings.json`, when the SDK
  has one, wins, as upstream.
- When the installed SDK is missing, or names no version that way (no `SDKSettings.json`, and no
  `SDKSettings.plist` that `plistSdkVersion` accepts), every compile or link for a 10.9 target fails
  with exactly `error: the Mac OS X 10.9 SDK is not installed; run: sudo longboat sdk install 10.9`.
  A `--sysroot` or `SDKROOT` SDK that names no version fails the link instead, naming its plist.
- Zig's Mach-O linker reads the SDK as Apple shipped it, stub libraries (`MH_DYLIB_STUB`, not
  `.tbd`), as ld64 does. Upstream had never linked against binary umbrella libraries, and three
  of its bugs surfaced: it refused the stub file type; a re-exported library with a different
  name in its source (`_memchr`, which 10.9's libsystem_c re-exports from libsystem_platform's
  `_platform_memchr`) was recorded under the source's name, so `_memchr` was undefined; and an
  umbrella's exports grew after its symbols were made (CoreServices re-exports CarbonCore and the
  rest), which crashed the linker. For a 10.9 target, a library with `LC_SUB_FRAMEWORK`
  (libSystem's `/usr/lib/system/*`) is reached through its umbrella, so a program records
  `/usr/lib/libSystem.B.dylib` and not its parts; a missing re-exported library is an error
  rather than a crash.
- For a 10.9 target, an SDK whose stubs are `.tbd` (a user's `--sysroot`, `SDKROOT`, or an `sdk10-9`
  laid out that way) links the same: a `.tbd` whose `parent-umbrella` names the umbrella that
  re-exports it (ld64's name for it, the install name's leaf without `lib` and its suffix: `System`
  for `/usr/lib/libSystem.B.dylib`) is reached through that umbrella, as `LC_SUB_FRAMEWORK` is.
  Upstream read `parent-umbrella` and never used it, so libdyld and libsystem_c were each recorded
  beside libSystem, unlike clang22's output. Both rules are gated by `isMavericksTarget` in
  `parseDependentDylibs`: every other target (`aarch64-macos`, Apple Silicon's `native`, an
  explicit `x86_64-macos.11.0` or later) records sub-libraries exactly as upstream does.
- `std.zig.system.darwin.getSdk` treats an empty `xcrun --show-sdk-path` as no SDK.

**Why.** The compat guard reads the SDK a binary records, and the family pins 10.9's: a 10.9 program
built against Zig's bundled headers (or the runner's SDK) records sdk 27.0 and can compile against a
post-10.9 declaration that fails only on the target. Upstream uses an SDK only when xcrun names one
for a native target; on 10.9 with the Command Line Tools, xcrun exits 0 with an empty path, and Zig
then used `""` as the SDK ("failed to find library 'System'", `/SDKSettings.json`), and with Xcode
it names the 10.10 SDK. The plist, because the SDK users had was Longboat's before 20261129.1, which like Apple's has no
`SDKSettings.json`: an earlier 0002 required one, and the shipped Zig refused every 10.9 compile ("not
installed") for everyone, while the tests passed on shipyard's JSON-carrying sibling. Reading the
plist's own `Version`, rather than hard-coding 10.9, keeps the SDK as Apple shipped it and records the
version of whatever plist-only SDK a user's `--sysroot` names; failing closed on anything unexpected
keeps a version the linker could misrecord out of every binary. The SDK is never copied into the
Zig tree: like clang-22's, it is the `sdk10-9` product's, so one `sudo longboat sdk install 10.9`
serves every toolchain. Stubs because the family keeps the SDK as Apple shipped it; `.tbd` too,
because the SDK a user names with `--sysroot` or `SDKROOT` can have either.

**Invariant.** A 10.9 target records sdk 10.9, compiles against 10.9's headers and links 10.9's
libSystem and frameworks, whether or not the Command Line Tools or Xcode are installed. A
user's `--sysroot` or `SDKROOT` wins over the installed SDK. A missing SDK is one line naming the
fix, never a cascade of missing headers. An explicit `x86_64-macos.11.0` or later, `aarch64-macos`
and Apple Silicon's `native` are upstream's: no 10.9 SDK, and no error without one.
A 10.9 SDK as Apple shipped it (plist, no JSON) serves a 10.9 target and records sdk 10.9, and one
with `SDKSettings.json` still does. `tests/sdk-test.sh` holds these: the tests' staged `sdk10-9` is
the plain pinned SDK (`plist_only_sdk`), `sdk_with_json` keeps the JSON case, and
`bad_plist` the refusals. A trivial 10.9 program records only `/usr/lib/libSystem.B.dylib`, against
the pinned SDK's binary stubs and against a `.tbd` SDK made from them by clang22's `llvm-readtapi
-stubify`: `tests/link-test.sh`'s `trivial_load_commands` and `tbd_sdk_load_commands`.

**Reconsider** when Zig grows a configurable default SDK or deployment target per toolchain build,
or when the family stops pinning 10.9's SDK. Offer the three stub-library fixes upstream.
Exit for the plist reading: every `sdk10-9` Longboat installs has an `SDKSettings.json`, and both pkgs
require `sdk10-9`, so only a plist-only SDK a user names with `--sysroot` or `SDKROOT` still needs
it. Drop `plistSdkVersion` and require the JSON again once that case is not worth keeping.

## 0003-macos-x86_64-recaulk-libcxx.patch

**What.** A Mac OS X 10.9 executable or dylib links like clang22's do.
- Zig's Mach-O linker loads, after every other input (and after compiler_rt): for C++, clang-22's
  `<zig lib dir>/../mavergreen/x86_64-macos/libc++.a`; then Recaulk's `librecaulk.a` beside it; then
  the SDK's `libc++abi` (named by the link for C++), and CoreFoundation, Security, CoreServices,
  IOKit and libobjc, which Recaulk's back-fills call into and which a program records only when
  something it links references them. Both archives load hidden (`-load_hidden`), so a dylib
  exports neither libc++ nor Recaulk's back-fills. Their members load only to resolve a symbol:
  Zig's linker otherwise behaves as with `-ObjC` and force-loads every archive member that has
  Objective-C, which put Recaulk's Objective-C back-fills, and libobjc, into every 10.9 program.
  And the linker's own reference to `_objc_msgSend` (for the `_objc_msgSend$` stubs it makes) is
  an import only when it made such stubs, so a libobjc nothing uses is not recorded. clang22
  links without `-ObjC`, so an empty `main` from either loads only libSystem.
- Every C-family compile for a 10.9 target searches `<zig lib dir>/../mavergreen/include/recaulk`
  first, as clang22's config does: Recaulk's headers declare its back-fills and repair the 10.9
  SDK's (libc++'s `<__mbstate_t.h>` needs Recaulk's `sys/_types/_mbstate_t.h`).
- C++ for a 10.9 target compiles against `<zig lib dir>/../mavergreen/include/c++/v1` (clang-22's
  libc++ headers, configured by their own `__config_site`) with `--mavergreen-own-libcxx` (clang-22's
  patch 0007: aligned allocation and sized deallocation are available, since that libc++ defines
  them), and Zig builds none of its own libc++, libc++abi or libunwind.
- Zig's compiler_rt defines `__isPlatformVersionAtLeast` (what `__builtin_available` and
  `@available` call) for x86_64 macOS below 10.15 too: upstream defines it only from 10.15, where
  libSystem has `_availability_version_check`, and Recaulk back-fills that for 10.9. LLVM's own
  `sys::fs::copy_file` calls it, so stage3 does not link without it.
- `--verbose-link` prints those inputs.
- Static libraries and objects get none of it: their consumer links Recaulk, as clang22 does.

**Why.** Zig's std calls libSystem functions 10.9 lacks (`openat` and the other `*at` calls,
`clock_gettime`, `__ulock_wait`, `preadv`, `posix_spawn_file_actions_addchdir_np`, ...) whatever
the floor; Recaulk back-fills them for every family product, and the family rule is that back-fills
live in Recaulk, not inside Zig. On 10.9 the build runner and stage3 are themselves 10.9 programs
linked by Zig's linker: without Recaulk the runner died at launch on 21 imports 10.9 lacks. Archive
order matters: Recaulk's forwarding members define compiler-rt's half-float conversions
(`__extendhfsf2`, `__truncsfhf2`), so the archive must come after compiler_rt, which then wins. The
C++ runtime is clang-22's, for one C++ ABI across the family: libc++ statically, on the system's
`/usr/lib/libc++abi.dylib` with Recaulk's libc++abi back-fills, so a Zig-built C++ program or
static library and a clang22 link agree, and a Cocoa process never holds two libc++abi copies.
Recaulk precedes `libc++abi`, so its catch-rule vtables win over 10.9's, as in clang22's links.

**Invariant.** A trivial 10.9 C or Zig program loads only `/usr/lib/libSystem.B.dylib`, the same
libraries clang22 gives it. Every 10.9 executable or dylib Zig links passes the compat guard with no Recaulk
symbol exported, defines no `___cxa_*` of its own, and imports `/usr/lib/libc++abi.dylib` for C++.
An explicit 11.0 or later, other arches and Apple Silicon's `native` link exactly as upstream:
no Recaulk, Zig's own libc++. `tests/link-test.sh` holds these, including a `zig build` whose
runner and generator are host programs (arm64 on Apple Silicon, 10.9 programs on 10.9).

**Reconsider** when the family stops targeting 10.9, when Recaulk's dependency list changes (it
mirrors Recaulk's README), or if Zig gains a linker-script-style hook for toolchain-provided inputs.

## 0004-llvm-targets-x86-aarch64.patch

**What.** Zig builds against LLVM with a full or restricted set of backends and uses the available targets.
- `cmake/Findllvm.cmake` requires X86 instead of all 20 default targets.
- `CMakeLists.txt` passes the targets `llvm-config --targets-built` reports to `zig build` as the new
  `-Dllvm-targets` option, and `stage1/config.zig.in` hands the same list to zig2.
- `initializeLLVMTarget` (`src/codegen/llvm.zig`) references a backend's `LLVMInitialize*`
  functions only when that target was built (a comptime check, so absent backends are never linked).
- When the LLVM backend would be used for an arch whose LLVM target was not built,
  `Compilation.Config.resolve` refuses with `error: this Zig for Mavericks was built with LLVM
  targets <list>; <arch> is not one of them`.
- `build.zig`'s `-Dstatic-llvm` path (no CMake: `build/build-native.sh`, as zig-bootstrap's last
  step) links a target's `LLVM<Target>*` libraries only when `-Dllvm-targets` names that target,
  and links `z` and `zstd` only with `-Dllvm-has-zlib` and `-Dllvm-has-zstd` (both default true, as
  upstream): clang-22's LLVM is built without either, and `build-native.sh` reads all three from
  `llvm22-dev`'s `LLVMConfig.cmake`.
- With `-Dllvm-targets` unset (an upstream-style build) the list is empty and every target counts
  as built, which is upstream's behaviour.
- Not a hunk: `build/build-host-zig.sh` and `build/build-native.sh` pass `-Dno-langref`. Generating
  the language reference builds its examples, some for wasm32 (`doc/langref/wasi_args.zig` is
  `wasm32-wasi`), a target this LLVM lacks, so the packages ship no `doc/langref.html`.

**Why.** The family has one LLVM 22 build, clang-22's, and its `llvm22-dev` ingredient is built with
`LLVM_TARGETS_TO_BUILD` X86 (x86_64 libraries) and X86;AArch64 (arm64 libraries). A Zig-only LLVM
build with every target would be a second, divergent LLVM. Upstream refuses this LLVM at configure,
and past that check its zig2 link fails on 92 `LLVMInitialize*` symbols for the 19 missing backends.

**Invariant.** Zig links only the LLVM backends its LLVM has. Asking for any other target through
LLVM fails with the message above, naming the built list, and never with a missing symbol or a crash;
the self-hosted backends (which need no LLVM target) are unaffected. `tests/llvm-targets-test.sh`
reads `lib/mavergreen/LLVM-TARGETS`, recorded from the build's LLVMConfig.cmake.
It forces the LLVM backend for X86 and RISCV. An advertised target must produce an
object. For LLVM builds without RISCV, the original diagnostic remains mandatory.
Older packages without the list are tested as restricted builds.

In a private Linux build with the llvm22 .5 development libraries,
`sh build/build-host-zig.sh` reached XCore in the list of 20 targets and stopped with
`evaluation exceeded 1000 backwards branches` at `src/target.zig:289`. The patch
raises the compile-time quota for this scan. The trial compiler's
`zig build-obj -target riscv64-linux -femit-bin=riscv.o hello.zig` produced an
ELF RISC-V object according to `file riscv.o`.

**Reconsider** when clang-22 (or its successor) widens the family's LLVM target set: the list follows
`llvm-config` automatically, so only the X86 requirement in `Findllvm.cmake` would need a look. Drop
the patch if upstream Zig learns to build against a partial LLVM.

## 0005-macos-trust-ca-certs-compiled.patch

**What.** On macOS, `std.crypto.Certificate.Bundle.rescanMac` (what `rescan` calls, and so what
`std.http.Client` and `zig fetch` trust) trusts exactly what ca-certs compiles, not the keychains. A new
OS-agnostic loader, `Bundle/mavergreen_trust.zig`, reads a build directory under
`/usr/local/mavergreen/ca-certs/var/trust` (`mavergreen_trust_root`) into a `Bundle`, which gains a deny
set (SHA-256 and SHA-1 of whole certificates, and SHA-256 of tbsCertificates) and a `trust` state.
- **Which build.** `uid/<getuid>/current` when it exists (lstat succeeds), else `system/current` when
  lstat on the uid one fails with FileNotFound or NotDir. Any other lstat error is store-broken. The
  chosen `current` is opened once as a directory and every file is read relative to that handle.
- **Files**, in order: `format`, `deny`, `keychain-anchors.pem`, `bundle-anchors.pem`.
- **Formats.** Zig accepts `mavergreen-trust 1`, `mavergreen-trust 2` and `mavergreen-trust 3` (0011). The first line must be
  exactly that, alone or followed by `\n` and anything. Format 2 adds `tbs-sha256 <hex>` deny lines, and
  a `tbs-sha256` line in a format-1 store is broken. A whole-certificate fingerprint can be changed
  without the key (re-encode the signature, say), and the hash of the signed part (the tbsCertificate)
  cannot.
- **Deny.** Every line is empty, starts with `#`, or is exactly `sha256 ` plus 64 lowercase hex digits,
  `sha1 ` plus 40, or (formats 2 and 3) `tbs-sha256 ` plus 64. Format 3 also accepts the host rules below.
  Any other line makes the store broken.
- **Anchor parse rule.** Malformed PEM (bad base64, a BEGIN without END) or DER that is not a well-formed
  certificate (an outer SEQUENCE of exactly SEQUENCE, SEQUENCE, BIT STRING, with nothing after it in the
  block) breaks the store. A well-formed certificate Zig cannot use (an Ed448 key, an unknown OID, an
  unsupported field) or an expired one is skipped, and the rest of the store works. Text between blocks
  and empty files are skipped.
- **Deny filter.** An anchor whose digest is globally denied is dropped before subject dedupe, so it cannot shadow
  a good anchor. It is kept in a side list, `denied_anchors`, so a chain that reaches it is still reported
  denied (the shared table's row 043 sends only the leaf). The side list never establishes trust.
- **States.** `.compiled` (loaded), `.broken` (no anchors, no deny, `error.TrustStoreBroken`, one stderr
  line `zig: <path>: <reason>; trusting nothing`, written with one write to `Io.File.stderr()`, never
  `std.log`), `.upstream` (no `var/trust`: one stderr line, at most once per process, `zig: ca-certs is not installed (no
  <trust_root>); trusting as upstream Zig does`, then upstream's keychain scan with 0006).
  An unreadable `var/trust`, parent, `uid/<uid>` or build directory is broken, never absent, and never
  falls back to the keychains.
- **Test seam.** `loadCompiledTrust(dir)` and `loadSystemTrust(root, uid)` take an explicit path and are
  called by the test programs. They are plain std functions, not a relocation: nothing finds a store
  beside the zig tree, so no ownership or writability check is needed. No environment variable is a trust
  seam, and `SSL_CERT_FILE` and `SSL_CERT_DIR` stay unread on macOS, as upstream. `rescanMacAt(root)`
  is the path-taking form of the macOS rescan that the tests drive; `loadProcessTrust` is the
  per-handshake loader the TLS client uses.
- **Denied root not sent.** A chain whose issuer is a denied root that the server did not send is denied
  even when the leaf is otherwise invalid (expired, say): only the signature is checked against the root.
- **API, on every OS.** `Bundle.RescanError` gains `TrustStoreBroken`, `Bundle.VerifyError` gains
  `CertificateDenied` and `TrustStoreBroken`, and `Bundle` gains public fields (`deny_sha256`, `deny_sha1`,
  `deny_tbs_sha256`, `trust`, `denied_anchors`), on Linux too: user code with an exhaustive `switch` on
  those errors must handle the new ones.
- It applies on every macOS host and target, not only 10.9: it is a runtime trust policy, not a 10.9
  target behaviour, so `src/mavergreen.zig`'s `isMavericksTarget` does not gate it.

**Why.** 10.9's keychain roots stopped at Apple's last update for 10.9, so newer roots (ISRG Root X1
among them) are missing and HTTPS from `zig fetch` can fail. ca-certs compiles one trust decision from
the keychains and its Mozilla bundle, with a deny list, and every family consumer is meant to enforce it
identically (golang, openssl and zig pass the same table, `tests/trust-consumer-test.sh`). Upstream Zig
read the keychain files' certificates and ignored their trust settings, so it also trusted what an
administrator had distrusted; this closes that gap by trusting only what ca-certs compiled. Both pkgs
`--require` ca-certs.

**Invariant.** With ca-certs, the trust store is exactly the compiled anchors minus denied ones, and a
broken store trusts nothing. Without ca-certs, it is upstream's keychain roots. An explicit
`trust_store` replaces the process's trust, so one with no compiled trust vetoes nothing. Strict DER is
enforced on server certificates only when compiled trust is in use. Held by `tests/trust-std-test.sh`
(host-agnostic loader and veto cases, driving the real `tls.Client.init` through an in-memory flight),
`tests/trust-test.sh` (macOS rescan cases) and `tests/trust-consumer-test.sh` (ca-certs' shared table).

**Reconsider** when the family stops targeting 10.9, when ca-certs changes its store format, or if
upstream Zig grows its own trust-policy hook.

## 0006-macos-keychain-sparse-records.patch

**What.** `std.crypto.Certificate.Bundle`'s macOS keychain reader (`scanReader` in
`Bundle/macos.zig`) reads a certificate table's offset list for `record_numbers_count` slots, where
upstream reads `record_count` of them. Its existing checks already skip empty slots (offset 0) and
deleted ones (unaligned). The new `pub fn addKeychain(cb, gpa, bytes, now_sec) !void`, also reachable as
`Bundle.addKeychain`, scans one keychain file's bytes as `rescanMac` does for each keychain, so a test
can hand it a crafted keychain.
- Like 0005, it applies on every macOS host and target: it fixes the runtime trust store, not a
  10.9 target behaviour.
- The keychain scan runs only without ca-certs (`.upstream` trust); with it, the compiled anchors replace
  the keychains.

**Why.** `record_count` counts the records present, but the offset list has a slot for every record
number, deleted ones included. Upstream therefore sees only the records among the first
`record_count` slots.
- On the maintainer's 10.9 box, `/Library/Keychains/System.keychain`'s certificate table has
  `record_count` 23 and `record_numbers_count` 143, with its 23 records at slots 0, 1, 98–116, 141 and 142.
- Upstream Zig saw 2 of the 23, and none of the roots AquaTransport adds there (ISRG Root X1 and X2,
  USERTrust ECC and RSA).
- So `std.http.Client` and `zig fetch` failed with `TlsInitializationFailed` for ziglang.org,
  github.com and letsencrypt.org. With 0006 the bundle grew from 132 to 145 certificates, and all
  three succeed.
- Any Mac whose keychain has had a certificate deleted is affected, not only 10.9.

**Invariant.** Every live record in a keychain's certificate table joins the bundle, wherever its
slot. `tests/trust-test.sh`'s `keychain_sparse_records` holds it: a crafted keychain lists three slots
(empty, deleted, the fixture certificate) with `record_count` 1, and `addKeychain` must add exactly
that certificate.

**Reconsider** when upstream Zig's keychain reader changes; drop the patch once it reads every slot.

## 0007-translate-c-include-next-search-dir.patch

**What.** In aro, the C front end of `zig translate-c` and the build system's translate-c step,
`#include_next` (and `__has_include_next`) continues the search after the search directory the
including file lies under, the deepest one when several contain it. Upstream continues after the
directory equal to the includer's own directory. When no search directory contains the includer, the
patch keeps upstream's behaviour.
- Like 0005 and 0006, it applies to every target: it fixes the preprocessor, not a 10.9 target
  behaviour. `zig cc` uses clang and is unaffected.

**Why.** Upstream's rule works only for a file that sits directly in a search directory; aro's own
comment called it "not the correct interpretation of `#include_next`". Recaulk ships MacPorts'
headers in subdirectories of its include directory (`sys/cdefs.h`, `sys/types.h`, `sys/socket.h`,
`secure/_common.h`), and each does `#include_next` from there. Upstream aro skips every search
directory for those and fails with `'X.h' not found`.
- Before Recaulk 20261107.2, `stdlib.h`, `dirent.h` and `netdb.h` also went through a wrapper in
  `recaulk/_recaulk_macports/`. So for a 10.9 target, any translate-c that reached one of them
  failed; the Ghostty probe hit it (`.superpowers/specs/2026-11-06-ghostty-probe-findings.md`).
  Recaulk 20261107.2 moved those three wrappers to `_recaulk_macports_X.h`, directly on the search
  path; the subdirectory headers above still need this patch.
- clang continues after the directory a file was found through. aro does not record that, and for
  headers like Recaulk's the deepest containing search directory is the same one.

**Invariant.** A header in a subdirectory of a search directory continues an `#include_next` after
that search directory, and a 10.9 target translates `<stdlib.h>`, `<dirent.h>` and `<netdb.h>`.
`tests/translate-c-test.sh` holds both (`include_next_from_subdir`, which needs no Recaulk, and
`mavericks_libc_headers`), and `tests/smoke-cross.sh` runs it in CI.

**Reconsider** when upstream aro tracks the directory each file was found through. Recaulk's flat
wrappers do not retire it: its subdirectory headers, and anyone else's, still need it.

## 0008-std-mavericks-sdk.patch

**What.** std gives a Mac OS X 10.9 target the SDK the compiler uses (0002), not xcrun's.
- `std.zig.system.darwin.isMavericksTarget` is 0002's rule: x86_64 macOS with a floor below 11.0.
- `std.zig.system.darwin.mavericksSdk(gpa, io, sdkroot)` returns `sdkroot` when non-empty, otherwise
  Longboat's `/usr/local/mavergreen/sdk10-9/SDKs/MacOSX10.9.sdk` when it exists, and null otherwise.
- `getSdk` uses it for such a target, with the process's `SDKROOT`.
- `LibCInstallation.findNative` uses it too, with the `SDKROOT` of its `environ_map`, and for such a
  target skips the `xcode-select` precondition, which only guards xcrun.
- Every other target is upstream's.

**Why.** 0002 makes the compiler pick the pinned SDK, but a build.zig that asks std for "the SDK"
still ran `xcrun --sdk macosx --show-sdk-path`.
- On a modern Mac that is the Command Line Tools' or Xcode's current SDK. Ghostty's `pkg/apple-sdk`
  and `pkg/translate-c` pass it as `--libc`, `-isystem`, `-F` and `-L`, overriding the pin. The modern
  `sys/qos.h` then collided with Recaulk's `pthread/qos.h`. `SDKROOT` did not change xcrun's answer.
- On 10.9, xcrun prints nothing, so std found no SDK at all.

**Invariant.** For x86_64-macos.10.9, `getSdk` and `findNative` give `SDKROOT` when set and Longboat's
10.9 SDK otherwise; an x86_64-macos.13.0 target never gets either. `tests/std-sdk-test.sh` holds it,
on 10.9 and (through `tests/smoke-cross.sh`, in CI) on Apple Silicon, where xcrun's answer is modern.

**Reconsider** with 0002. std cannot see where the running Zig is installed, so it names Longboat's
path where the compiler finds the SDK beside its own prefix. Both resolve to the same SDK in every
installed Zig for Mavericks, whose pkg requires sdk10-9. The rule is written twice, in std and in
`src/mavergreen.zig`, so that this patch changes only `lib/` and needs no compiler rebuild to verify.
Fold the compiler's copy into std's when 0002 is next touched.

## 0009-compiler-libc-option.patch

**What.** `build.zig` takes `-Dcompiler-libc=FILE`, a libc paths file for the compiler executable
alone (`setLibCFile`). Unset, the build is upstream's.

**Why.** `build/build-arm64.sh` builds the arm64 macOS zig on Linux with the pinned 11.3 SDK as its
libc, as the macOS CMake bootstrap did through `zig build --libc`. On Linux that flag fails: `zig build`
also hands `--libc` to the build configurer it compiles for the host, and a macOS libc file does not
parse for a Linux target (`cc_dir may not be empty for linux`). Without any libc file, the cross
build takes Zig's bundled darwin headers and records Zig's own sdk, not 11.3.

**Invariant.** With the option, only the compiler's compilation gets the file. The configurer and
every other step get the host's libc. Without it, nothing changes.

**Reconsider** when `zig build --libc` stops reaching the configurer upstream, or the arm64 zig no
longer needs the 11.3 SDK as its libc.

## 0010-tls-client-mavergreen-veto.patch

**What.** `std.crypto.tls.Client` vetoes the server's certificates against the trust store's deny list.
`Options.trust_store: ?*const Certificate.Bundle` names the store explicitly; `error.CertificateDenied`
(denied) and `error.TrustStoreBroken` (store-broken) are new, both distinct from
`TlsCertificateNotVerified` (untrusted). Denied beats untrusted.
- **Store order.** `.no_verification` vetoes nothing. Else `options.trust_store`; else a `.bundle` that was
  loaded from a trust store; else, on macOS, the process's trust, loaded per handshake. Off macOS nothing
  changes unless the caller loads compiled trust or passes `trust_store`.
- **The built chain.** The veto covers the chain std's walk builds, and the anchor it reaches (CONSUMER.md
  rule 5): from the leaf, each certificate verified against the next, up to the one an anchor verifies (for
  `.self_signed`, the leaf itself). Each is hashed and checked before it is parsed. Certificates after
  the point where trust is established, and every certificate in a later Certificate message, are
  extras: they pass no trust, and a denied or malformed one is ignored, as upstream ignores it.
- **Denied beats untrusted.** A host mismatch is deferred until the chain is walked, so a denied
  intermediate still makes a chain to the wrong host denied. When the walk fails, the certificates it got
  through and the one it failed on have been checked, and so has the anchor it would have reached (an
  expired leaf under a denied root is denied).
- **Anchor check.** The anchor the chain reaches is hashed too (`Bundle.verifyAnchor`), so a chain that
  reaches a denied root is denied even though `chain.pem` never carries the root. The anchor is also
  hashed in the canonical form openssl's `X509_digest` sees (minimal length headers on its outer
  SEQUENCE, signatureAlgorithm and signature, its tbsCertificate verbatim), so a denied root re-encoded in
  a caller's bundle is still denied.
- **Strict DER.** With a `.compiled` store, a chain certificate that is not strictly encoded is refused
  (`TlsCertificateNotVerified`), since a denied certificate re-encoded would hash differently yet verify
  the same. The reached anchor gets the canonical hash instead, so a caller's BER root still works. An
  `.upstream` store behaves exactly as upstream.
- **`.self_signed`.** That union field carries no allocator or `Io`, so the per-handshake process-trust
  load uses `std.heap.page_allocator` and `std.Io.Threaded.global_single_threaded`. Putting a payload on
  the field would break every caller that names it. That `Io` may be used from any thread at once: the
  load only makes blocking file reads through it, which need neither concurrency nor cancelation.
- **API, on every OS.** `tls.Client.InitError` gains `CertificateDenied` and `TrustStoreBroken`, and
  `Options` gains `trust_store`, on Linux too: user code with an exhaustive `switch` on `InitError` must
  handle the new errors.

**Why.** The trust table's verdict is denied, untrusted or broken, and denied must win even when the chain
fails for another reason. Extras are not vetoed: they pass no trust, 10.9's own trust evaluation ignores
them, and servers still send stale cross-certificates.

**Invariant.** Denied and store-broken are reported as their own errors; a caller-built bundle on macOS
still gets the veto, and a broken store still refuses it. Held by `tests/trust-std-test.sh` (including
`caller_bundle_anchor_vetoed`, `denied_intermediate_in_chain_denied`,
`denied_extra_after_anchor_point_accepted`, `malformed_extra_accepted`, `denied_beats_host_mismatch`) and
`tests/trust-consumer-test.sh`.

**Reconsider** if the family rule changes again, or when upstream Zig's TLS client takes a trust policy.

## 0011-host-scoped-trust.patch

**What.** Format 3 adds `host <name> <algorithm> <digest>` with single spaces and the same
three digest forms as format 2. A stored name contains 1 to 253 ASCII bytes from `[a-z0-9._-]`
and cannot end in a dot. A malformed rule or a host rule in an older format breaks the store.

**Why.** A root may be denied for one service and trusted for another. The loader retains
scoped anchors and same-subject alternatives until the TLS client supplies its requested name.
Matching folds ASCII case and removes one terminal dot. It never consults a certificate SAN.
A matching digest with no peer name is denied, including in standalone `Bundle.verify`.
Global rules still apply to every host.

**Invariant.** The TLS walk checks the leaf, intermediates and reached anchor, including
caller-supplied roots and self-signed pins. The same reader handles explicit directories
and installed stores. Run `tests/trust-std-test.sh` and `tests/trust-consumer-test.sh` with
the ca-certs consumer table, including cases 068 through 074.

**Reconsider** when Zig adds a verification callback or resumes TLS sessions. On the extracted
0.17.1-mavericks.37 library, `grep -nE 'callback|new_session_ticket|ignores new session tickets' lib/zig/std/crypto/tls/Client.zig`
found only the ticket branch at 1310 and its comment at 1311. Any future resumption must
recheck the chain against the current policy and requested name or require a full handshake.

## 0012-compiler-use-patched-stdlib.patch

**What.** Set the Linux helper's Zig library directory to the source tree's
`lib`. This applies the standard library patches while compiling Zig itself.
Mac builds keep their existing lookup. Patch 0003 resolves Recaulk and libc++
beside the Zig library directory, and build-native.sh supplies those in the builder prefix.

**Why.** The first private Linux host build against llvm22 .5 used the upstream Zig
0.17.1 bootstrap. The failed compile command in the build log included
`--zig-lib-dir .../zig-bootstrap/lib/`. After the quota fix, the staged compiler's
`zig build-exe -target x86_64-macos -OReleaseSmall -femit-bin=hello hello.zig`
produced `minos 15.0` according to `llvm-otool -l hello`. An explicit
`x86_64-macos.10.9` produced version 10.9 and ran on Mavericks.
The same host build reported peak memory of 9,368,506,368 bytes for an
8,000,000,000 byte limit. The Linux build helper uses ReleaseSmall to reduce
memory use. The Mac product builds retain ReleaseFast.

**Invariant.** The default x86_64 Mac target must produce a Mavericks executable
with the staged compiler. An explicit newer target must still be honored.

**Reconsider** when upstream uses the source tree's standard library for this step
or the standard library patches are retired.

**Trial evidence.** With fresh Linux source and caches, the split .52 trial
development archives and a Recaulk override, `/usr/bin/time -v sh build/build-host-zig.sh`
returned 0 and reported 2,911,724 KiB peak RSS. `sh tests/lib/check-llvm-targets.sh`
with the staged compiler and hello.zig printed `OK llvm-targets-test`.
`llvm-otool -l` showed version 10.9 for the default Zig and C programs and
for the clang22 executable linked with a Zig static library. On 10.9.5,
`./hello` and `./hello-cc` printed `hello`, and `./uselib` printed `5 1`.
With `-target x86_64-macos.13.0`, the Zig program recorded minos 13.0.
