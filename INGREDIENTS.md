# Build ingredients

Everything baked into the shipped `zig` and `zig-cross` `.pkg`s, where it is pinned, and how a
change reaches a release. The *own upstream* is Zig; an ingredient is anything else the artifacts are
built with.

| Ingredient | Pinned in | Renovate | On a bump |
|---|---|---|---|
| Zig source (own upstream) | `UPSTREAM_VERSION` | ✅ `gitea-tags` on `ziglang/zig` at codeberg.org | cuts `<ver>-mavericks.1` |
| Upstream Zig's own x86_64-linux release (builds the x86_64-linux host zig that builds both shipped zigs; never shipped) | `UPSTREAM_VERSION`, verified against ziglang.org's `index.json` | ✅ with the Zig source above | cuts `<ver>-mavericks.1` |
| clang-22 (its `llvm22-dev` LLVM, clang and lld libraries link each Zig: linux-x86_64 the host zig, darwin-x86_64 and darwin-arm64 the shipped ones; clang22 builds the Sparkle updaters) | `components/clang/version` | ✅ `github-releases` on `Mavergreen/clang-22`, `-mavericks.N` versioning | repackage → `-mavericks.(N+1)` |
| Recaulk (prebuilt `librecaulk.a`, the 10.9 back-fills) | `components/recaulk/version` | ✅ shipyard preset manager → `github-releases` on `Mavergreen/recaulk` | repackage |
| MacOSX10.9 SDK (x86_64) | shipyard `fetch_sdk.sh` (pinned by hash) | ✅ moves with shipyard `@v1` | moving tag |
| MacOSX11.3 SDK (arm64; `zig-cross`'s `bin/zig` and updater slice are built against it) | shipyard `fetch_sdk.sh --arch arm64` (pinned by hash) | ✅ moves with shipyard `@v1` | moving tag |
| clang-22's `libc++.a` (x86_64) and libc++ headers, shipped in both pkgs' `lib/mavergreen/` for 10.9 C++ links | `components/clang/version` (the `llvm22-dev` asset of that clang-22 release) | ✅ as clang-22 above | repackage → `-mavericks.(N+1)` |
| Sparkle 1.27.3 framework (inside both pkgs' updaters) | shipyard `fetch_sparkle_framework.sh` (pinned by hash) | ✅ moves with shipyard `@v1` | moving tag |

## Check-only pins

Pinned so the release check is reproducible, but nothing shipped is built with them, so a bump
neither repackages nor appears in the declared state.

| Tool | Pinned in | Renovate | Used by |
|---|---|---|---|
| Longboat (installs the 10.9 SDK that clang22 needs) | `components/longboat/version` | ✅ `github-releases` on `Mavergreen/longboat` | CI only |
| ca-certs (the compiled trust Zig's TLS on macOS enforces; both pkgs `--requires ca-certs`) | `components/ca-certs/version` | ✅ `github-releases` on `Mavergreen/ca-certs`, `-mavericks.N` versioning | CI only: on-mavericks and modern-smoke install it before the zig pkgs and run its consumer table (`tests/trust-consumer-test.sh`) |
| clang-22's native pkg (links a Zig static library in the 10.9 guest) | `components/clang/version`, the pin above | as above | CI only: on-mavericks installs it for smoke-native's uselib_clang22 |

## Versioning

- port

## Declared state

- upstream: UPSTREAM_VERSION
- clang: components/clang/version
- recaulk: components/recaulk/version

## Trust

- trust: mavergreen-trust 1 and 2: tests/trust-consumer-test.sh

Zig also reads `mavergreen-trust 3` for host-scoped certificate vetoes. Stores with only global vetoes remain at format 2.

## Conformance deviations

- floor:zig-cross-*.pkg: the cross toolchain runs on macOS 11 and later (arm64) and only targets 10.9, so its archive's install floor is 11.0, not 10.9.5.
- arm64:usr/local/mavergreen/zig-cross/*: zig-cross is the Zig for Apple Silicon hosts that build Mac OS X 10.9 programs, so its bin/zig is arm64 (minos 11.0, sdk 11.3); its x86_64 10.9 link inputs (lib/mavergreen/x86_64-macos/) are unchanged.
- cxxabi:usr/local/mavergreen/zig-cross/bin/zig: zig-cross's bin/zig is the arm64 compiler that runs on macOS 11 and later and only builds 10.9 programs; it is never loaded into a 10.9 program. Built for aarch64-macos.11.0 exactly as upstream (PORT.md, patch 0003 leaves non-10.9 targets alone), it statically links Zig's own bundled libc++ and libc++abi, all hidden, and loads no libc++abi dylib directly (otool -L names only libSystem and libz). The _Unwind_* and ___cxa_atexit names the check also reports are Zig's linker's arm64 branch thunks to libSystem's own functions, not definitions. Every 10.9 program Zig links still takes the system's libc++abi with clang-22's libc++; exit: link the aarch64-macos host compiler like a 10.9 target, clang-22's libc++ on the system's /usr/lib/libc++abi.dylib instead of Zig's bundled runtime, once clang-22 ships an arm64 libc++ (its llvm22-dev and libcxx22 are x86_64 only today).
- macos-runner:release.yml:modern-smoke: it installs zig-cross and runs its arm64 slice, which runs only on Apple Silicon macOS. Exit: none while zig-cross ships an arm64 slice (check 37 puts this job on a macos-* runner).
