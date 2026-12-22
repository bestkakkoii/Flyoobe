# OneStep Upgrade: how it works

Technical part. The page for users is the [root readme](../README.md); executed and open checks are in [verification.md](verification.md).

One net48 WinForms file (`onestep_upgrade.exe`) carries Windows PowerShell 5.1 scripts and tables. Both runtimes are part of Windows 10 2004 and newer, so nothing else is installed.

| File | Role |
| --- | --- |
| `main_window.cs` | The window: one page at a time, starts one script per job |
| `ui_text.cs`, `ui_text.csv` | Colours, tables, and every sentence in en, zh-TW, zh-CN |
| `launcher.cs` | Entry point, result and progress readers, sanitised diagnostics |
| `upgrade_worker.ps1` | The upgrade from discovery to Setup |
| `media_source.ps1`, `media_inspection.ps1` | Microsoft's download page and API; image inspection with the DISM of the verified media |
| `hardware_policy.ps1` | Hardware probes, languages, editions, the plan of changes |
| `system_settings.ps1` | Registry journal: record, write, read back, restore |
| `assistant.ps1` | Small jobs: `check`, `clean`, `restart`, `optimize`, `restore`, `finish` |
| `post_upgrade.ps1`, `continuation.ps1` | Completion and rollback hooks; the task at the next sign-in |
| `languages.csv`, `optimizations.csv`, `error_codes.csv` | The one list of each kind, read by scripts, window and checks |

## Route

1. **Check** (`assistant.ps1 -Action check`): build 19041 or newer, edition, base language, x64, SSE4.2, POPCNT, two cores, 4 GiB memory, 45 GiB free, no pending restart, no running Setup, mains power. Microsoft's requirements come from TPM, firmware and `TargetVersionUpgradeExperienceIndicators`; an unreadable value is `unknown`, never a verdict.
2. **One confirmation page**, only when there is something to say: activation, unmet requirements, encryption, added language.
3. **Media**: read the current x64 release and hashes from the Microsoft page once, resolve the link through the page's API, download with byte ranges and at most three attempts, compare SHA-256, check Microsoft signatures, inspect the offline image (release, build, edition, language).
4. **Setup scan** (`/Compat ScanOnly`). Only `0xC1900210` permits installation. `0xC1900200` (requirements) continues only with `-AcceptUnsupported`: four journaled values and `/Product Server`, then a second scan. `/Compat IgnoreWarning` is never used.
5. **Setup** keeps programs, files and accounts. The arguments are those of commit `7f25e38`, which a real upgrade proved; `verify_worker.ps1` pins them as literals.
6. **Hooks**: `/PostOOBE` confirms the installed target, restores the four values, applies the chosen changes and registers the task. `/PostRollback` restores every value of this run.
7. **Finish** at the first sign-in: adds the display language, deletes the 9 GB image, removes the task and shows the result with the days left to go back.

## Edition and language

Default target is `ProfessionalWorkstation`; `-EditionChoice keep` keeps `Core`, `CoreSingleLanguage`, `Professional` or `ProfessionalWorkstation`. The key that selects the image comes from the verified media: from `sources/product.ini`, or from `DefaultProductKey2` in the registry of the inspected image where that file is missing, as in the 26H2 media of December 2026. It is Microsoft's public installation key and activates nothing.

Setup keeps programs only when the media has the base language of the installed Windows. The media therefore always has that language, and `-DisplayLanguage` adds another one after the upgrade with `Install-Language`. A Single Language edition cannot add one.

## Changes to Windows 11

`optimizations.csv` lists each value with its Microsoft source. The sources describe the mechanism; no speed gain was measured here.

| Item | Default | Condition |
| --- | --- | --- |
| `background_apps`: Store apps do not run in the background | on | not on Home, where the policy has no effect |
| `edge_preload`: no Startup Boost, no Edge background mode | on | |
| `suggestions`: no suggested apps, tips and advertising | on | |
| `animations`: no window and taskbar animation | on | under 8 GiB memory or at most two cores |
| `memory_integrity`: memory integrity and VBS off | **off** | costs protection; the window says so |

Defender, firewall, UAC, Windows Update, restore points, services, power plan and page file are never touched. Putting back walks the journals of all runs, newest first, and leaves values that changed later.

## Results

Each run has its own directory `ProgramData\onestep_upgrade_<guid>`, readable for administrators and SYSTEM. `result.json`, `assistant_result.json`, `post_upgrade_result.json` and `rollback_result.json` carry `ok`, `trace_id`, `code`, `kind`, `cause`, `detail` and `data`. Codes are registered in `error_codes.csv`; each has the texts `stop.<code>` and `next.<code>`.

Exit codes: 0 ok, 1 internal, 2 usage, 3 refused, 4 not found, 5 confirmation needed, 6 unavailable.

| Other evidence | Meaning |
| --- | --- |
| `progress.json` | Measured progress of the present stage; never a final result |
| `registry_backup.json` | Former and written values of this run |
| `setup_logs/`, `*_stdout.txt`, `*_stderr.txt`, `*_dism.log` | Setup, DISM and process records |
| `launcher_error.txt` | Failures of the window itself |

The report behind “Technical details” removes URL queries, keys and authorisation headers.

## Command line

```powershell
# elevated Windows PowerShell 5.1; resolves the source and starts no Setup
powershell.exe -NoProfile -ExecutionPolicy Bypass -File xeon_upgrade/upgrade_worker.ps1 -ResolveOnly -EditionChoice keep -DisplayLanguage ja-JP
```

`-OptimizationIds default` takes the default list, `id,id` a choice, and `,` nothing.

## Build and check

Needs a .NET SDK 10 or newer (`global.json`). The version is `<Version>` in `xeon_upgrade.csproj`, `MAJOR.MINOR.PATCH.BUILD`.

```powershell
dotnet build xeon_upgrade/xeon_upgrade.csproj -c Release
Get-ChildItem xeon_upgrade/verify_*.ps1 | ForEach-Object { powershell.exe -NoProfile -ExecutionPolicy Bypass -File $_.FullName }
```

The checks start no Setup and change no setting of the computer. `verify_assistant.ps1` needs an administrator, because it loads a registry hive of its own for applying and putting back.

The file is unsigned. A signing service that needs an open licence and a build from the public repository can use the commands above unchanged.

## Sources

- [Windows 11 download and hashes](https://www.microsoft.com/software-download/windows11)
- [Setup command-line options](https://learn.microsoft.com/windows-hardware/manufacture/desktop/windows-setup-command-line-options)
- [Upgrade paths](https://learn.microsoft.com/windows/deployment/upgrade/windows-upgrade-paths) and [edition upgrades](https://learn.microsoft.com/windows/deployment/upgrade/windows-edition-upgrades)
- [Install-Language](https://learn.microsoft.com/powershell/module/languagepackmanagement/install-language)
- Flyoobe (MIT) at `3ea0acf3d2c9cb08acf3690eaa4e643b384b8fef`; Fido v1.72 (GPL-3.0-or-later) at `266084e3765ab8bf96767bd55c51b0ee70934551`, unmodified, with its licence in `vendor/`.
