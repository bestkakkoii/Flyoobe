# Windows 11 26H2 專業工作站版升級工具

**原始碼版本：0.2.0。** 本次修正移除 `Xeon E5-2680 v4` 型號限定，依處理器實際能力、Windows 安裝相容性與映像驗證結果決定是否升級。介面仍為簡體中文；安裝媒體依目前系統預設 UI 語言選擇。

目前已發布的 fork 版本仍是 **`xeon-v0.1.1`**，其中 `flyoobe_xeon_upgrade.exe` 仍會拒絕其他 CPU。**尚未發布 0.2.0 執行檔**；這裡描述的是目前原始碼及其建置產物 `flyoobe_upgrade.exe`。本分支並非 builtbybel 官方發行。

建置後開啟 `flyoobe_upgrade.exe`，按「一键升级」並允許 Windows 管理員授權。流程保留應用程式、檔案與既有帳號，不要求切換 Microsoft 帳號。Windows 安裝可能自動重新啟動，執行前請儲存工作、備份重要資料並保持供電。程式不建立完整系統備份。

目標固定為 **Windows 11 26H2 Pro for Workstations**，內部版本代號為 `ProfessionalWorkstation`、組建系列為 `26300`。已確認符合目標的電腦只套用本次設定，不重新安裝。版本選擇使用已驗證官方 ISO 內的公開安裝選擇金鑰；**有效的工作站版授權與 Windows 啟用由使用者負責**。

## Scope and requirements

| Area | Implemented contract |
| --- | --- |
| Host | Native amd64 Windows 10 2004 / build 19041 or newer; newer-than-26300 branches are rejected to avoid a downgrade |
| CPU | Measured SSE4.2 and POPCNT, at least two physical cores and two logical processors; no CPU-name allowlist |
| Memory | At least 4 GiB installed physical RAM; no RAM-check bypass |
| Architecture | Native x64 process and media; x86 and ARM64/emulated x64 are rejected explicitly |
| Source edition | `Core`, `CoreSingleLanguage`, `Professional` or `ProfessionalWorkstation`; the actual keep-apps edition migration must pass Setup scanning |
| Storage | At least 45 GiB free on the system drive when media is needed; an already-current settings-only run does not impose the ISO-space gate |
| State | No existing Setup process and no detected pending update reboot; failed or incomplete hardware probes stop with their original cause |
| Preservation | In-place `/Auto Upgrade`; no formatting, clean-install or data-only alternative |
| Runtime | Existing .NET Framework 4.8 and Windows PowerShell 5.1; no added application runtime bootstrap |

The i5-9400F from the reported failure is no longer rejected by model name. Real capability probes and the target machine's Setup scan remain required; fixture acceptance does not establish that every driver or firmware combination can upgrade. A CPU/TPM policy workaround does not add missing CPU instructions or confer official Microsoft hardware support.

### System Default UI Language mapping

The signed host DISM command `/English /Online /Get-Intl` measures the installed OS's **Default system UI language**. That culture selects the Microsoft download profile; image inspection must find exactly one Workstations image whose **default** language agrees. This host-DISM query inspects its own running OS. Per-user display preferences alone do not establish the migration language.

| Language profile LCID | System/image culture | Fido language |
| --- | --- | --- |
| `0804` | `zh-CN` | Chinese (Simplified) |
| `0404` | `zh-TW` | Chinese (Traditional) |
| `0409` | `en-US` | English |
| `0809` | `en-GB` | English International |

Other languages fail with the unmapped language identified; they are not silently converted to English or Chinese.

## Upgrade and media validation

1. Measure native architecture, instructions, CPU/core counts, installed/usable memory, battery and Modern Standby capability. Preserve both measurement failures and their API/native codes.
2. Resolve **26H2** through the bundled Fido source and obtain the matching SHA256 from Microsoft's current download page. Record the language, hash, source and observation time for this run. A missing 26H2 marker or ambiguous hash stops the operation.
3. Download only over HTTPS from the two explicit Microsoft ISO CDN hosts. Redirects, unexpected lengths and invalid resume ranges fail. The resolver has a 180-second limit; download attempts have connection/read limits and a six-hour overall bound. Only recognized transient network/truncated-stream failures retry, at most three attempts with bounded backoff. Filesystem, permission and validation failures retain their cause and stop. Resumed downloads still require the full official SHA256 match.
4. Check Microsoft signatures and use the **verified media's DISM executable**, rather than Windows 10's older in-box image engine. Inspect image metadata, export an ESD image for inspection when necessary, mount read-only, and read a copied offline SOFTWARE hive. Require actual `26H2`, `26300`, `ProfessionalWorkstation`, x64 and the matching default language. Setup executable version numbers alone are not a release identifier. Missing matching media tools or image metadata are blockers.
5. Run normal `setup.exe /Compat ScanOnly` first with the selected image index and media's public `ProfessionalWorkstation` installation-selection key. Read the key from the verified ISO's `sources/product.ini`; do not embed a private license key or claim activation.

| Scan result | Action |
| --- | --- |
| `0xC1900210` | Compatibility scan passed; proceed with the preserving upgrade |
| `0xC1900200` | Journal temporary CPU/TPM/Secure Boot policy-check values, then rescan through upstream's `/Product Server` path |
| `0xC1900208` | Application/driver block; stop and retain Setup evidence |
| `0xC1900204` | Keep-apps migration is unavailable; stop |
| `0xC190020E` | Setup reports insufficient space; stop |
| Any other code, missing exit code or failed rescan | Stop with raw code and diagnostic context |

Only `0xC1900210` permits installation after either scan. `/Compat IgnoreWarning` is not used. The compatibility path changes checks, not firmware TPM or Secure Boot state. Dynamic Setup updates are disabled for a consistent media/scan/install path; the normal Windows Update configuration is retained.

Setup receives completion and rollback hooks through `/PostOOBE`, `/PostRollback` and `/PostRollbackContext System`. The completion hook verifies the installed target, restores temporary compatibility values, then applies the default preferences. The rollback hook restores journaled values. The hooks are finite local operations; no persistent service or scheduled task is installed. Setup owns the OS transition and restarts; a 3010 result requests restart in 60 seconds.

## Default preferences and hardware adaptation

The plan contains exactly eight items. A read-back establishes the stored setting, not a measured performance benefit or a guarantee about every future Windows shell. The individual results distinguish applied, already satisfied and not applicable.

| Preference | Scope / stored value | Applicability |
| --- | --- | --- |
| Advertising ID | Machine `DisabledByGroupPolicy=1` | Supported Pro policy |
| Optional diagnostic data | Machine `AllowTelemetry=1` | Retain required diagnostic data; no unsupported zero-telemetry claim |
| Tailored offers/tips using diagnostic data | User `DisableTailoredExperiencesWithDiagnosticData=1` | Supported per-user policy |
| Windows tips subscription | User `SubscribedContent-338389Enabled=0` | Per-user ContentDeliveryManager preference |
| Settings suggestions subscription | User `SubscribedContent-338393Enabled=0` | Per-user preference |
| Additional Settings suggestions | User `SubscribedContent-353694Enabled=0` | Per-user preference |
| Remaining documented Settings suggestions | User `SubscribedContent-353696Enabled=0` | Per-user preference |
| Minimize/maximize animations | User `MinAnimate="0"` | Only below 8 GiB RAM or at most two physical cores; effective after the next sign-in |

The preference plan leaves existing OEM/user power schemes, pagefile policy, Defender, firewall, UAC, Windows Update, encryption, VBS/HVCI, virtualization, services and installed/cloud applications unchanged. Battery and Modern Standby measurements are recorded; they do not trigger an unmeasured maximum-power override. No throughput, latency, install-duration or CPU-performance gain is claimed.

## Error propagation, recovery and ownership

`upgrade_diagnostics.ps1` defines the shared run contract. Each significant operation records its identity and state before work, then records success or failure. Errors preserve the original PowerShell error record, exception/inner causes, source position, script stack, HRESULT/native code and process outputs. Secondary cleanup and diagnostic failures remain separate from the primary cause. Structured error text redacts signed URL queries and product keys; raw child/Setup logs remain private and require review before sharing.

The launcher creates a fresh `ProgramData\flyoobe_upgrade_<guid>` directory restricted to Administrators/SYSTEM and streams stdout/stderr to disk with bounded memory. If that location fails, it attempts a LocalAppData diagnostic fallback and reports the actual storage outcome. It never treats the last progress line as the root error. Separate launcher and worker mutexes prevent overlapping work, including direct worker invocation; the UI allows Windows-initiated shutdown.

| Evidence | Meaning |
| --- | --- |
| `result.json` | Versioned worker result with matching run ID (the full directory basename)/operation, stages, primary error, cleanup/diagnostic errors and process evidence |
| `launcher_state.txt`, `launcher_error.txt`, `worker_stdout.txt`, `worker_stderr.txt` | Launcher lifecycle, complete exceptions, process exits and streamed child output |
| `registry_backup.json` | Before-state journal, desired values, ownership groups and restoration state |
| `post_upgrade_result.json` | Installed-target verification and post-upgrade preference outcome |
| `rollback_result.json`, `restore_result.json` | Upgrade rollback and explicit preference-restoration outcomes |
| `setup_logs/`, process stdout/stderr, DISM logs | Setup compatibility/failure and media-inspection evidence; oversized/unavailable source logs remain explicitly identified |

The GUI accepts only exit zero plus a matching terminal result. `setup_handoff` and `restart_required` describe an installer phase; `already_current` describes verified target/settings processing without installation. Only the post-upgrade result's `completed` state establishes the implemented post-reboot checks. Missing, malformed, mismatched and unknown results cannot become a success message. A process interrupted before a terminal record remains unconfirmed.

`system_settings.ps1` writes an atomic before-state journal before each registry mutation, preserves value type, reads back the result and restores in reverse order on applicable failure paths. Restoration compares current values with both the original and this run's desired value. A subsequent unrelated change is preserved and reported as a conflict. Missing restoration evidence or unsupported original types stop instead of inventing an empty successful restore. Empty created registry keys may remain; the tool does not delete a key that may now contain another writer's data.

Per-user changes target the original initiating SID carried across UAC. SYSTEM/alternate-administrator hooks resolve that SID's existing profile; when its hive is unloaded, they mount it under a unique temporary HKU name and close only the mount they own. The journal records the stable SID path. Hive load/unload and registry-handle failures remain diagnostic failures.

For an explicit preference restore, replace `<guid>` with the suffix of the exact retained run directory shown in diagnostics and run this **single command from an elevated Windows PowerShell session**:

```powershell
& "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "$env:ProgramData\flyoobe_upgrade_<guid>\post_upgrade.ps1" -RunDirectory "$env:ProgramData\flyoobe_upgrade_<guid>" -RestoreSettings
```

This restores this run's optimization group, respecting later changes. It does not roll back Windows itself. Retain the run directory until its diagnostics and any desired restoration are complete.

## Build and verification

The custom project uses existing net48/WinForms and Windows PowerShell 5.1. This is the narrow upstream-stack exception: adding a webview and modern runtime bootstrap would add an installation prerequisite to an OS-upgrade utility. The source directory remains `xeon_upgrade`; the output assembly is `flyoobe_upgrade.exe`.

`global.json` uses SDK floor `10.0.100`, `rollForward: latestMajor` and `allowPrerelease: true` to select the newest qualifying installed SDK. It does not download a SDK. Resolve the environment once, record the actual SDK/compiler versions and complete build output, and hold that environment fixed for the build. Missing SDK/reference assemblies are a reported blocker, not an instruction to install a large toolchain automatically.

```powershell
dotnet --version
dotnet build xeon_upgrade/xeon_upgrade.csproj -c Release --nologo
powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File xeon_upgrade/verify_hardware_policy.ps1
powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File xeon_upgrade/verify_worker.ps1
powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File xeon_upgrade/verify_media.ps1
powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File xeon_upgrade/verify_state.ps1
powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File xeon_upgrade/verify_process.ps1
powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File xeon_upgrade/verify_gui.ps1
```

`verify_gui.ps1 -ProtocolOnly -AssemblyPath <verification_assembly>` exercises the result/pipe contract without rendering WinForms. `verify_worker.ps1 -Network` reads Microsoft's public release/hash page for the four language profiles; it does not download an ISO, run Fido or install Windows. `-LibraryOnly` loads the worker functions without starting an upgrade; `-CheckOnly` and `-ResolveOnly` are bounded diagnostic entry points that create their own run evidence. Normal worker invocation performs the authorized upgrade/settings operation and must not be used merely as a test.

The current session's actual evidence is in [verification.md](verification.md). Linux PowerShell fixtures, PSScriptAnalyzer and Roslyn compilation against official net48 reference assemblies are distinct from native Windows execution and full MSBuild. No VM, real ISO inspection or OS upgrade was run for 0.2.0; historical Windows results are labeled separately.

## Sources and pinned inputs

Lookup date: **2026-12-09, Asia/Taipei**. Resolve live sources at the start of a future update and record the resulting identities before implementation; a running operation uses its captured inputs.

| Input | Identity / source |
| --- | --- |
| Fork starting commit | `df920bc5c73b9553c6f90df5d6354fb9d96bf1a8` |
| Upstream Flyoobe main | [`3ea0acf3d2c9cb08acf3690eaa4e643b384b8fef`](https://github.com/builtbybel/Flyoobe/commit/3ea0acf3d2c9cb08acf3690eaa4e643b384b8fef), already included in the fork |
| Fido master / v1.72 | [`266084e3765ab8bf96767bd55c51b0ee70934551`](https://github.com/pbatard/Fido/commit/266084e3765ab8bf96767bd55c51b0ee70934551), unmodified |
| Fido.ps1 SHA256 | `89A26B4A8BE2721E610BA3F563EC44024E6CF7975938EE5B61D624D2BFBF4643` |
| Target/media source | [Microsoft Windows 11 download and SHA256 table](https://www.microsoft.com/en-us/software-download/windows11) |
| Release/build and availability | [Release information](https://learn.microsoft.com/en-us/windows/release-health/windows11-release-information), [26H2 status](https://learn.microsoft.com/en-us/windows/release-health/status-windows-11-26h2) |
| Edition migration | [Windows edition upgrades](https://learn.microsoft.com/en-us/windows/deployment/upgrade/windows-edition-upgrades), [Windows upgrade paths](https://learn.microsoft.com/en-us/windows/deployment/upgrade/windows-upgrade-paths) |
| Setup and media inspection | [Setup command-line options](https://learn.microsoft.com/en-us/windows-hardware/manufacture/desktop/windows-setup-command-line-options), [DISM supported platforms](https://learn.microsoft.com/en-us/windows-hardware/manufacture/desktop/dism-supported-platforms) |
| Policy mappings | [Privacy CSP](https://learn.microsoft.com/en-us/windows/client-management/mdm/policy-csp-privacy), [System CSP](https://learn.microsoft.com/en-us/windows/client-management/mdm/policy-csp-system), [Experience CSP](https://learn.microsoft.com/en-us/windows/client-management/mdm/policy-csp-experience) |
| Per-user preference mappings | [Microsoft Windows configuration guidance](https://learn.microsoft.com/en-us/windows-server/remote/remote-desktop-services/remote-desktop-services-vdi-optimize-configuration) |

Flyoobe retains MIT licensing. Fido retains GPL-3.0-or-later and its upstream notices, including the attribution attached to `ConvertTo-ImageSource`; complete vendor source/license remain included. No Windows ISO, private product key or Windows license is redistributed.
