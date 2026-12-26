# SyncStatusKit

How every CloudKit app shows iCloud sync and reacts to store changes. Spec: the vault's *iCloud sync standard* note.

| Piece | What it does |
| --- | --- |
| `SyncMonitor` | Listens to `NSPersistentCloudKitContainer.eventChangedNotification`. `status` drives the banner; `activity`, `lastSynced`, `lastError`, `offReason` drive the label and Settings row. Failed events go to the DiagnosticsKit error log. `markOff(reason:)` when the store opened without sync. |
| `.syncIndicator(monitor) { save() }` | Small iCloud icon in the nav bar: imports over 1 s, failures (orange), sync off. Tap for status, error, last synced, Sync Now. On a root screen, inside its NavigationStack. `SyncIndicator` is the same for a custom header. |
| `.syncBanner(monitor)` | Deprecated full-width banner. |
| `SyncStatusLabel` / `SyncStatusRow` | One-line status (sidebar footer); Settings row with "Last synced", the error, and Sync Now. |
| `RestoreGate` + `RestoreGateView` | After a reinstall, waits for the first import instead of showing empty lists or onboarding. |
| `StoreChangeWatcher` | Reads store history and fires only when a transaction touches watched models (`origin: .imports` for import-only). iOS 18 / macOS 15. |
| `BackgroundSync` (iOS) | `BGProcessingTask` while charging + ~30 s grace when leaving mid-sync. App lists the task id under `BGTaskSchedulerPermittedIdentifiers` and `processing` under `UIBackgroundModes`. |
| `SyncPacer` | Fewer uploads: call `changed()` instead of saving for changes the app makes over and over (play counts), and it saves once per 5 min on power, 30 min on battery or in Low Power Mode. `flush()` when the activity ends; `saved()` after any other save. An app that needs fresher data on other devices passes its own `onPower`/`onBattery`. First adopter: MindHeist. |
| `SyncProgress` + `.syncIndicator(monitor, progress:)` | Download progress: "27,102 of 36,154" with a bar and per-model rows. Devices share a count manifest (`SyncManifest` record in the container's private default zone, written after an upload settles, never lowered by another device); the downloading device compares its own counts. No manifest → indeterminate bar + running count. `counter` returns `(model name, fetchCount)` pairs. |

Sources: exoCortex (`SyncMonitor`, `SyncBanner`, `BackgroundSync+iOS`), wealth (`StoreChangeWatcher`), bioMechanic (`SyncStatusRow`, `SyncStatusLabel`), bioAlchemist (`ICloudRestoreMonitor`).

First adopter: bioMechanic.
