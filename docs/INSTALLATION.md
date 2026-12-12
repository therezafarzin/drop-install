# Building and installing DropInstall

Requirements: macOS 15+, Xcode 16+ (Swift 6 toolchain), [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).

```bash
./scripts/test.sh          # unit tests for DropInstallCore (swift test)
./scripts/build.sh         # xcodegen + universal Release build -> dist/DropInstall.app
./scripts/package-dmg.sh   # dist/DropInstall.dmg (verified with hdiutil)
```

Or open in Xcode: `xcodegen generate && open DropInstall.xcodeproj`.

The build is **not** signed with a Developer ID or notarized (that needs your Apple Developer account). Set your team in
`project.yml` (`DEVELOPMENT_TEAM`) and notarize with `xcrun notarytool` before distributing. A locally built, unsigned copy
may need right-click → Open the first time.

DropInstall is intentionally **not sandboxed**: an installer must run `ditto`, `hdiutil`, `codesign` and write to
`/Applications`. It uses the hardened runtime.
