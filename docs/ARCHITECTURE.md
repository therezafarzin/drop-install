# Architecture

Two targets:

* **DropInstallCore** (Swift package, Foundation only): every service that touches files, processes or security decisions.
  Testable with `swift test`, no UI dependency.
* **DropInstall** (SwiftUI app, `App/`): presentation only. `AppState` (`@Observable`) drives a phase machine
  `idle → analyzing → review → running → finished | failed`.

| Module | File | Responsibility |
|---|---|---|
| ImportCoordinator | ImportCoordinator.swift | Detect type, extract/mount, scan, review → `Analysis` |
| ArchiveInspector | ArchiveInspector.swift | List, validate, space-check, extract, re-validate |
| ProjectDetector | ProjectDetector.swift | Multi-indicator project/app/script/readme discovery |
| SecurityAnalyzer | SecurityAnalyzer.swift | Static review of shell scripts (never executes) |
| SignatureVerifier | SignatureVerifier.swift | `codesign`, `spctl`, `pkgutil` parsing |
| DependencyInspector | DependencyInspector.swift | Tool discovery, developer-shim awareness |
| BuildCoordinator | BuildCoordinator.swift, BuildCommands.swift | Scheme discovery, build, test (Xcode, XcodeGen, SwiftPM) |
| InstallationCoordinator | InstallationCoordinator.swift | Stage → backup → swap → verify → rollback |
| RollbackManager | RollbackManager.swift | Same-volume atomic backup/restore |
| WorkflowEngine | WorkflowEngine.swift | Runs one chosen candidate, always produces a report |
| ProcessRunner | ProcessRunner.swift | Argument-array execution, timeout, cancellation, scrubbed env |
| ReportGenerator | ReportGenerator.swift | Structured JSON/text reports with secret redaction |
| History / Library / Settings | Stores.swift | JSON persistence (atomic writes) |

Install flow for an app: validate bundle → architecture check → destination validation → conflict/running check →
disk space → signature check → `ditto` into a hidden staging dir beside the destination → move existing aside →
move new into place → independent verification → discard backup, or restore on failure.
