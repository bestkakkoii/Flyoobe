# Verification record

## 0.4.0.0, 2026-12-22

Development computer: Windows 11 build 26300 with a processor Microsoft does not list for 26H2. Setup was never started, no setting of the computer was changed and no task was registered.

### Run

| Check | Result |
| --- | --- |
| Build from a clean clone | 0 warnings, 0 errors; same SHA-256 as the build from the working tree |
| `verify_hardware_policy.ps1` | 116 passed |
| `verify_worker.ps1` | 75 passed; Setup arguments equal to `7f25e38` as literals |
| `verify_media.ps1` | 50 passed |
| `verify_media_source.ps1` | 105 passed |
| `verify_post_upgrade.ps1` | 36 passed |
| `verify_progress.ps1` | 70 passed |
| `verify_state.ps1` | 58 passed |
| `verify_process.ps1` | 31 passed |
| `verify_assistant.ps1` | 101 passed; each change applied and put back in a private registry hive, later changes kept, compatibility values rolled back |
| `verify_gui.ps1` | 2154 passed; every page and every stop in three languages, light and dark, nothing cut off |
| Setup arguments | `Get-SetupArgument` and its three calls compared with `7f25e38`: same code, same output |
| Window with the embedded scripts | The real check ran in 4 s and showed the page for Windows 11; the run directory was removed on closing |
| Official page | 26H2, x64, 38 languages; hashes read |
| Official image, zh-TW, 9,009,092,608 bytes | Process killed at 1,505,498,981 bytes; resumed there with HTTP 206; SHA-256 equal to the page |
| Microsoft signature of `setup.exe`, `setupprep.exe` and the DISM of the media | valid |
| Offline images `ProfessionalWorkstation`, `Professional`, `Core` | each found once and confirmed: 26H2, zh-TW, x64; mounting takes about 10 minutes here |
| Installation key without `product.ini` | read from all three images; each equals Microsoft's public installation key for its edition |
| Default edition with the final code | image, key and scan arguments complete; Setup was not started |
| Refusal by Microsoft | After several link requests the service answered `SentinelReject`; the worker ended with `upgrade.media.service_refused`, exit 6. It was not asked again |

### Not run

- An upgrade with this version, and so also Setup with a key read from the image. A real computer completed the upgrade with source version 0.3.0 (`7f25e38`).
- New and **not yet run on a real computer**: a display language other than the present one, keeping the edition, the changes to Windows 11 in a real upgrade, and the continuation after a restart.
- `cleanmgr` with the chosen handlers, the restart button, and the UAC prompt.
- Speed gain of the changes: not measured.

### Found here

- The official 26H2 media of this day has no `sources/product.ini`. Version 0.3.0 and older stop there after the download. The key now comes from the inspected image; the Setup arguments stay the same.
- A restart of the computer during the image check leaves a partly mounted folder in the run directory. A new run uses a new directory and is not affected.
- The registry provider finds nothing behind `Registry::HKEY_USERS/...` on build 26300. Changes for the user after an upgrade could not apply before; paths now use backslashes.
- Windows refuses the policy value for Widgets when PowerShell writes it, so that item is not offered.
- Started from PowerShell 7, Windows PowerShell 5.1 inherited a module path it cannot load; the window now removes it.

Records of earlier versions are in the history of this file.
