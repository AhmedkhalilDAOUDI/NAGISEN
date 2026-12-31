# Kuro archive

`Familiar.isEnabled` in `NAGISEN/Familiar.swift` defaults to false. Both dashboard entry points and the dojo presentation go through `Familiar.whenEnabled`. Its closure is lazy, so the scene, audio and interactions never start. Keep any future entry points behind this switch. There are no separate Kuro widgets, scheduled notifications or Coach commands to disable.

Keep the source, assets and preference keys `familiarName` and `nagisen.dojo.music` in place. Stage and mood derive from ordinary activity history. The archive requires no data migration. On reactivation, the familiar will reflect activity during the archived period.

To reactivate, set the flag to true and update the disabled-state assertion in `FamiliarTests.testArchiveLeavesSavedPreferencesAndProgressUntouched` for the new default. Build and run the Familiar tests. Check the dashboard card and dojo button, the saved name and music preference, and audio shutdown on dismissal. No reset or reimport is needed.

The public page `docs/index.html` still introduces Kuro, which is true of build 32. Update it when a build with this archive ships.
