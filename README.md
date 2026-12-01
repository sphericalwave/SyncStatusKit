# SyncStatusKit

How every CloudKit app shows iCloud sync and reacts to store changes. Spec: the vault's *iCloud sync standard* note.

| Piece | What it does |
| --- | --- |
| `SyncMonitor` | Listens to `NSPersistentCloudKitContainer.eventChangedNotification`. `status` drives the banner; `activity`, `lastSynced`, `lastError`, `offReason` drive the label and Settings row. Failed events go to the DiagnosticsKit error log. `markOff(reason:)` when the store opened without sync. |
| `.syncBanner(monitor)` | Banner above a list: imports over 1 s, "Up to date" for 2 s, failures until the next try, sync off. |
| `SyncStatusLabel` / `SyncStatusRow` | One-line status (sidebar footer); Settings row with "Last synced", the error, and Sync Now. |
| `RestoreGate` + `RestoreGateView` | After a reinstall, waits for the first import instead of showing empty lists or onboarding. |
| `StoreChangeWatcher` | Reads store history and fires only when a transaction touches watched models (`origin: .imports` for import-only). iOS 18 / macOS 15. |
| `BackgroundSync` (iOS) | `BGProcessingTask` while charging + ~30 s grace when leaving mid-sync. App lists the task id under `BGTaskSchedulerPermittedIdentifiers` and `processing` under `UIBackgroundModes`. |

Sources: exoCortex (`SyncMonitor`, `SyncBanner`, `BackgroundSync+iOS`), wealth (`StoreChangeWatcher`), bioMechanic (`SyncStatusRow`, `SyncStatusLabel`), bioAlchemist (`ICloudRestoreMonitor`).

First adopter: bioMechanic.
