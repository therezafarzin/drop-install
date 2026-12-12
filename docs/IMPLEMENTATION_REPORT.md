# Implementation report

Status legend: **Implemented** = code written · **Compiled** = built by a Swift compiler · **Tested** = automated tests executed · **Verified on macOS** = run on a real Mac.

This was produced in a Linux sandbox with no Swift toolchain (swift.org unreachable, no package in Ubuntu 24.04). Therefore **nothing was compiled, no test was executed, and nothing was run on macOS.** The only checks performed were: icon rendering (visually inspected) and a heuristic bracket-balance scan of the Swift sources (two false positives, caused by `//` and quotes inside string literals, were reviewed by hand).

| Area | Implemented | Compiled | Tested | Verified on macOS |
|---|---|---|---|---|
| File type detection (magic + extension) | ✅ | ❌ | ❌ (tests written) | ❌ |
| Archive inspection, traversal & symlink protection | ✅ | ❌ | ❌ (tests written) | ❌ |
| Project detection (Xcode, workspace, SwiftPM, XcodeGen, Pods, CMake, Make, Rust, Node, Python, C/C++, scripts) | ✅ | ❌ | ❌ (tests written) | ❌ |
| Script security analysis + hash-bound approval | ✅ | ❌ | ❌ (tests written) | ❌ |
| Mach-O architecture detection / compatibility | ✅ | ❌ | ❌ (tests written) | ❌ |
| codesign/spctl/pkgutil parsing | ✅ | ❌ | ❌ (parsers tested in written tests) | ❌ (live tool calls never run) |
| DMG attach/verify/detach, PKG via Installer | ✅ | ❌ | ❌ (plist parser test written) | ❌ |
| App installer with staging, backup, rollback, verification | ✅ | ❌ | ❌ (tests written, stubbed signature checker) | ❌ |
| Xcode / XcodeGen / SwiftPM build + test orchestration | ✅ | ❌ | ❌ (command construction tests written) | ❌ |
| Process runner (timeout, cancel, scrubbed env) | ✅ | ❌ | ❌ (tests written) | ❌ |
| Reports with redaction; history; library; settings | ✅ | ❌ | ❌ (tests written) | ❌ |
| SwiftUI app (sidebar, dashboard, review, progress, completion, library, activity, projects, diagnostics, settings) | ✅ | ❌ | ❌ (no UI tests) | ❌ |
| XcodeGen config, scripts, icon assets, docs | ✅ | n/a | n/a | ❌ |
| Release build (`.app`) | ❌ not produced | | | |
| DMG installer | ❌ not produced (script provided) | | | |

Tests written (35 test methods in `Tests/DropInstallCoreTests`) cover: path traversal, malicious entry lists, symlink escape, destination validation, script analysis, approval binding, redaction, project detection, file types, architecture parsing, build command construction, signature/DMG parsing, install/conflict/replace/rollback/running-app/invalid-signature, history persistence, library removal safety, report round-trip, process env/timeout/cancellation, and (macOS only) real ZIP traversal rejection and extraction.

## Deviations from the brief
* Persistence uses atomic JSON files, not SwiftData/SQLite.
* Build orchestration is limited to Xcode/XcodeGen/SwiftPM; other ecosystems are detection-only by design ("never invent a build procedure").
* No release build, DMG or signed/notarized artifact.

## First steps on a Mac
1. `./scripts/test.sh` — expect to fix some compile or test errors; none have been seen by a compiler.
2. `./scripts/build.sh`, launch, drop a small `.app` zip into it.
3. Exercise DMG, PKG and Xcode project flows manually; these paths use live system tools and are the least certain.
