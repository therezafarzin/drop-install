# Known limitations

* Not compiled or run: the code was written without access to a Swift toolchain. Expect to fix some compile errors on first build.
* Build orchestration exists for Xcode projects/workspaces, XcodeGen and SwiftPM only. CMake, Make, Rust, Node, Python and
  C/C++ are **detected and explained** but not built; DropInstall won't invent build steps. Use a reviewed project script.
* SwiftPM executables produce a binary, not an `.app`; the result is "built, not installed".
* CocoaPods projects are detected but `pod install` is not run automatically.
* `.7z` is unsupported (no safe bundled extractor). DMGs with licence agreements must be opened in Finder.
* Persistence uses atomic JSON files rather than SwiftData/SQLite.
* Directory imports are built in place (derived data goes to a temp workspace); XcodeGen writes a `.xcodeproj` into the folder.
* PKG results are inferred from receipts; if the package installs nothing new (re-install), verification reports "not confirmed".
* Script-based installs are verified only by finding apps modified during the run in the Applications folders.
* No Developer ID signing/notarization, no DMG/release build was produced.
* Distribution `AppIcon` is a generated placeholder-quality icon.
