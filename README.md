# DropInstall

A native macOS (SwiftUI, macOS 15+) drag-and-drop installer and project deployment manager:
**Drop → Inspect → Review → Install → Verify → Done.**

Supports DMG, PKG/MPKG, APP, ZIP/TAR/TGZ/GZ, folders, and Xcode / XcodeGen / Swift Package projects, and reviews
install scripts before running them (with approval). Detects (but doesn't build) CMake, Make, Rust, Node, Python and C/C++ projects.

* Build & install: `docs/INSTALLATION.md`
* Design: `docs/ARCHITECTURE.md` · Security: `docs/SECURITY.md`
* Honest status of what was verified: `docs/IMPLEMENTATION_REPORT.md` · Limits: `docs/KNOWN_LIMITATIONS.md`

Layout: `Sources/DropInstallCore` (engine), `Tests/` (XCTest), `App/` (SwiftUI), `project.yml` (XcodeGen), `scripts/`.
