# Flyoobe upgrade: authority entry

This fork's custom source version is **0.3.0**. Its supported workflow upgrades native amd64 Windows to **the current Windows 11 x64 release offered by Microsoft’s public download page, Pro for Workstations edition** (`ProfessionalWorkstation`) while preserving applications, files and existing accounts. It measures CPU capabilities instead of requiring a Xeon model name. The measured current System Default UI Language selects one of four verified media mappings. Capture the official release, product ID and language hash together once per run. After verified image inspection, an already-current target takes the reversible settings path without reinstalling Windows.

Read [xeon_upgrade/README.md](xeon_upgrade/README.md) for the runtime contract, defaults, recovery and build commands. Read [xeon_upgrade/verification.md](xeon_upgrade/verification.md) for actual evidence and unexecuted checks. These documents describe the custom entry point, `xeon_upgrade/xeon_upgrade.csproj`; they do not change the preserved upstream toolbox's workflow. The historical source directory name remains to avoid unnecessary moves. The new assembly is `flyoobe_upgrade.exe`.

## Scope and source identity

- On **2026-12-10, Asia/Taipei**, upstream `builtbybel/Flyoobe` main was `3ea0acf3d2c9cb08acf3690eaa4e643b384b8fef`, already an ancestor of the fork's starting commit `8710eaad59bc990c43bce7d557d740d7a64d94fc`. There were no newer upstream commits to merge at that lookup.
- Fido master remained `266084e3765ab8bf96767bd55c51b0ee70934551` (v1.72); retain its unmodified source, notices and GPL license.
- The published fork release remains `xeon-v0.1.1`, whose executable rejects CPUs other than the original Xeon target. This source update does not publish a 0.3.0 release. Do not present `/releases/latest` as the repaired executable.
- Preserve upstream source and MIT notices. Do not install Windows on the development computer as a build or test action. The owner prohibits VM use and additional OS-installation testing for this task; report those checks as unexecuted.

## Required engineering contracts

Do not restore a fixed release/build gate or use a vendored “Latest” catalog entry as evidence of Microsoft’s current offering. Resolve only the page-discovered x64 product, preserve every official API error and stop on service refusal. A supplied official URL or local ISO replaces link resolution only; the captured official hash, signatures and image metadata remain mandatory. Post-upgrade hooks compare the captured inspected target rather than re-resolving the website.

Every fallible operation must return its documented result or propagate an attributable failure. Preserve original exception/error records, inner causes, source positions, stacks, HRESULT/native/Setup exit codes, operation identity and cleanup outcomes. Progress text is not a terminal result. A failed log write must retain the primary cause, surface its own failure and use the available stderr/launcher fallback path. A successful installer handoff is not a completed OS upgrade.

Publish stage-local byte measurements for downloads, private ISO copies and SHA256 reads; exclude resumed bytes from measured transfer rate. Show native DISM percentages only when actually observed, settings completion from the real item count, and elapsed time for indeterminate work. Do not fabricate a whole-upgrade percentage or reset process ownership when progress persistence fails. The GUI uses selectable, copyable diagnostics with a complete sanitized report/export, no MessageBox, and shared light/dark palettes. Never export private media_input.json or signed URL query values.

Hardware eligibility requires measured native amd64, SSE4.2, POPCNT, minimum cores/RAM and complete probe results. Probe failure is not an unsupported-model guess. Run native Windows Setup compatibility scanning first. Only system-requirements result `0xC1900200` permits the journaled compatibility path and rescan; only `0xC1900210` permits installation. Keep application, driver, language, migration, space and image-integrity failures effective. Do not add clean-install or data-only fallbacks.

Use the verified media's signed DISM engine to inspect its image on older Windows hosts. Verify the actual offline SOFTWARE hive's release/build/edition, matching default language, official ISO hash and Microsoft signatures. The public key read from the verified ISO's `product.ini` selects the edition; it does not activate Windows or establish a license.

Keep the eight documented preference items, exact before-state journal, read-back verification and conflict-preserving restoration. Resolve user preferences against the initiating user's SID even after alternate-administrator elevation or SYSTEM Setup hooks. Keep worker concurrency protection and separate post-upgrade/rollback results. Do not broaden service/security changes or claim performance improvements without measurements.

## Toolchain and verification

The deployed runtime remains Windows PowerShell 5.1 plus the existing .NET Framework 4.8. Native WinForms is the narrow existing-stack exception for this upstream specialization; it avoids adding a webview and runtime installer to the upgrade path. Preserve UTF-8 BOMs in authored PowerShell scripts for Windows PowerShell 5.1 decoding.

`global.json` requests the newest qualifying **installed** SDK from the `10.0.100` floor with `latestMajor` roll-forward and prereleases allowed. Record `dotnet --version`, compiler/build output and dependency/source identities when resolving the environment, and keep them fixed throughout that build. Do not force an SDK/runtime installation or substitute a historical SDK result for current evidence.

The current session uses existing Linux PowerShell 7.7, PSScriptAnalyzer 1.25 and Roslyn 5.9 against official net48 reference assemblies. The current dated verification record distinguishes this update from prior checkpoints. Compiler checks and portable fixtures do not establish Windows GUI, UAC, Windows PowerShell 5.1, native DISM/Setup, full MSBuild or reboot behavior. Maintain that distinction in every handoff and release description.
