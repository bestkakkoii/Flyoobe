# Windows 11 官方最新版專業工作站版升級工具

**原始碼版本：0.3.0。** 版本由微軟官方 Windows 11 x64 下載頁即時解析，並在介面顯示本次目標；不再限定 `Xeon E5-2680 v4` 型號，依處理器實際能力、Windows 安裝相容性與映像驗證結果決定是否升級。介面仍為簡體中文；安裝媒體依目前系統預設 UI 語言選擇。

目前已發布的 fork 版本仍是 **`xeon-v0.1.1`**，其中 `flyoobe_xeon_upgrade.exe` 仍會拒絕其他 CPU。**尚未發布 0.3.0 執行檔**；這裡描述的是目前原始碼及其建置產物 `flyoobe_upgrade.exe`。本分支並非 builtbybel 官方發行。

建置後開啟 `flyoobe_upgrade.exe` 並允許 Windows 管理員授權，再選擇來源並按「一键升级」。流程保留應用程式、檔案與既有帳號，不要求切換 Microsoft 帳號。Windows 安裝可能自動重新啟動，執行前請儲存工作、備份重要資料並保持供電。程式不建立完整系統備份。

目標為**微軟公開下載頁當下提供的 Windows 11 x64 版本，專業工作站版**，內部版本代號為 `ProfessionalWorkstation`。同一份官方頁面提供的版本、x64 產品 ID、語系 SHA256 與觀測時間會鎖定於本次工作；後續步驟及重啟後的 hook 不會重新選擇其他版本。映像實際版本驗證後，若目前系統已是同一版本／組建的工作站版且修訂不較舊，則只套用本次設定，不重新安裝。版本選擇使用已驗證官方 ISO 內的公開安裝選擇金鑰；**有效的工作站版授權與 Windows 啟用由使用者負責**。

## Scope and requirements

| Area | Implemented contract |
| --- | --- |
| Host | Native amd64 Windows 10 2004 / build 19041 or newer; compare the actual inspected target against the host before Setup, with no fixed upper build limit |
| CPU | Measured SSE4.2 and POPCNT, at least two physical cores and two logical processors; no CPU-name allowlist |
| Memory | At least 4 GiB installed physical RAM; no RAM-check bypass |
| Architecture | Native x64 process and media; x86 and ARM64/emulated x64 are rejected explicitly |
| Source edition | `Core`, `CoreSingleLanguage`, `Professional` or `ProfessionalWorkstation`; the actual keep-apps edition migration must pass Setup scanning |
| Storage | At least 45 GiB free on the system drive; this run prepares and verifies the current official media before determining whether installation is needed |
| State | No existing Setup process and no detected pending update reboot; failed or incomplete hardware probes stop with their original cause |
| Preservation | In-place `/Auto Upgrade`; no formatting, clean-install or data-only alternative |
| Runtime | Existing .NET Framework 4.8 and Windows PowerShell 5.1; no added application runtime bootstrap |

The i5-9400F from the reported failure is no longer rejected by model name. Real capability probes and the target machine's Setup scan remain required; fixture acceptance does not establish that every driver or firmware combination can upgrade. A CPU/TPM policy workaround does not add missing CPU instructions or confer official Microsoft hardware support.

### System Default UI Language mapping

The signed host DISM command `/English /Online /Get-Intl` measures the installed OS's **Default system UI language**. That culture selects the Microsoft download profile; image inspection must find exactly one Workstations image whose **default** language agrees. This host-DISM query inspects its own running OS. Per-user display preferences alone do not establish the migration language.

| Language profile LCID | System/image culture | Official API language |
| --- | --- | --- |
| `0804` | `zh-CN` | Chinese (Simplified) |
| `0404` | `zh-TW` | Chinese (Traditional) |
| `0409` | `en-US` | English |
| `0809` | `en-GB` | English International |

Other languages fail with the unmapped language identified; they are not silently converted to English or Chinese.

## Upgrade and media validation

1. Measure native architecture, instructions, CPU/core counts, installed/usable memory, battery and Modern Standby capability. Preserve both measurement failures and their API/native codes.
2. Read Microsoft’s public Windows 11 x64 download page once. Capture its unique Current release label, x64 multi-edition product ID, selected-language SHA256, official connector endpoint, page hash and observation time. Resolve only that product and exact language through the official session/SKU/download API flow. A missing or ambiguous field stops with evidence; no compiled release catalog supplies a fallback target.
3. Download only over HTTPS from the two explicit Microsoft ISO CDN hosts. Redirects, unexpected lengths and invalid resume ranges fail. The link resolver has a 180-second total budget, individual requests capped at 30 seconds, and no retries after a service refusal; download attempts have connection/read limits and a six-hour overall bound. Only recognized transient network/truncated-stream failures retry, at most three attempts with bounded backoff. Filesystem, permission and validation failures retain their cause and stop. Resumed downloads still require the full official SHA256 match.
4. Check Microsoft signatures and use the **verified media's DISM executable**, rather than Windows 10's older in-box image engine. Inspect image metadata, export an ESD image for inspection when necessary, mount read-only, and read a copied offline SOFTWARE hive. Require the captured release label, `ProfessionalWorkstation`, x64 and the matching default language. Record the actual offline SOFTWARE hive’s complete Windows 11 version; after reboot require its build family and a revision at least as new. Setup executable version numbers alone are not a release identifier. Missing matching media tools or image metadata are blockers.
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

## Media source selection

| Mode | Behavior |
| --- | --- |
| Automatic, default | Discover the current official x64 product, obtain the matching language URL and download it. It does not request ARM media. |
| Official download URL | Paste a fresh HTTPS ISO link obtained from Microsoft’s Windows 11 download page. Only the two existing official CDN hosts are accepted; the link remains transient and is never passed in a command-line argument or included in copied diagnostics. |
| Local ISO | Select a downloaded official ISO. Copy it into this run’s private directory with byte progress, then apply the same official SHA256, signature, language, architecture, edition and release checks. |

Use the official-page button when automatic link resolution is refused. A browser-issued URL can expire; HTTP status and the original server error are retained. Specifying a URL or ISO skips only automatic link issuance. It cannot bypass official catalog/hash retrieval or media validation, and an older ISO will fail the current captured hash. The supplied URL is not written into the repository or reused as a permanent source.

## Measured progress and diagnostics panel

| Stage | Displayed evidence |
| --- | --- |
| Download / resume | Received and total bytes, stage percentage, current-attempt average throughput, remaining-time estimate, attempt number; pre-existing bytes are excluded from speed. |
| Local ISO copy | Copied and total bytes, stage percentage, measured speed and remaining-time estimate. |
| SHA256 verification | Actual bytes hashed versus file size, stage percentage and measured read rate. Completion still requires the official hash comparison. |
| DISM image export / mount / unmount | The percentage actually emitted by DISM, labeled with that child operation. |
| Default preferences | The number of plan items actually processed out of the known plan size. |
| Network discovery, native Setup and other unquantified work | Current operation, elapsed time and completed/current stages. No estimated whole-upgrade percentage. |

`progress.json` is a versioned, atomic per-run snapshot. Byte updates are throttled to at most twice per second; stage transitions are immediate. The GUI validates run identity, monotonic sequence and measurement ranges. Progress-file failure is retained as a diagnostic issue without abandoning a running installer. A displayed 100% applies only to the identified stage.

Errors, warnings and informational outcomes use the same resizable diagnostics panel with selectable text, a complete sanitized report, clipboard copy, report export and log-folder access. Large reports explicitly distinguish a bounded on-screen preview from the complete exported report; clipboard limits are reported instead of silently dropping content. Both main and diagnostic windows support light/dark palettes. The underlying terminal result remains authoritative.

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
| `progress.json` | Atomic stage/measurement snapshot with sequence, elapsed time and captured target; never a terminal result |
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
powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File xeon_upgrade/verify_media_source.ps1
powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File xeon_upgrade/verify_post_upgrade.ps1
powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File xeon_upgrade/verify_progress.ps1
powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File xeon_upgrade/verify_state.ps1
powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File xeon_upgrade/verify_process.ps1
powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File xeon_upgrade/verify_gui.ps1
```

`verify_gui.ps1 -ProtocolOnly -AssemblyPath <verification_assembly>` exercises the result/pipe contract without rendering WinForms. `verify_worker.ps1 -Network` reads Microsoft's public release/hash page for the four language profiles; it does not download an ISO, run Fido or install Windows. `-LibraryOnly` loads the worker functions without starting an upgrade; `-CheckOnly` and `-ResolveOnly` are bounded diagnostic entry points that create their own run evidence. Normal worker invocation performs the authorized upgrade/settings operation and must not be used merely as a test.

The current session's actual evidence is in [verification.md](verification.md). Linux PowerShell fixtures, PSScriptAnalyzer and Roslyn compilation against official net48 reference assemblies are distinct from native Windows execution and full MSBuild. No VM, real ISO inspection or OS upgrade was run for 0.3.0; historical Windows results are labeled separately.

## Sources and pinned inputs

Lookup date: **2026-12-10, Asia/Taipei**. Resolve live sources at the start of a future update and record the resulting identities before implementation; a running operation uses its captured inputs.

| Input | Identity / source |
| --- | --- |
| Fork starting commit | `8710eaad59bc990c43bce7d557d740d7a64d94fc` |
| Upstream Flyoobe main | [`3ea0acf3d2c9cb08acf3690eaa4e643b384b8fef`](https://github.com/builtbybel/Flyoobe/commit/3ea0acf3d2c9cb08acf3690eaa4e643b384b8fef), already included in the fork |
| Fido master / v1.72 | [`266084e3765ab8bf96767bd55c51b0ee70934551`](https://github.com/pbatard/Fido/commit/266084e3765ab8bf96767bd55c51b0ee70934551), unmodified |
| Fido.ps1 SHA256 | `89A26B4A8BE2721E610BA3F563EC44024E6CF7975938EE5B61D624D2BFBF4643` |
| Target/media source | [Microsoft Windows 11 download and SHA256 table](https://www.microsoft.com/en-us/software-download/windows11) |
| Release/build and availability | [Release information](https://learn.microsoft.com/en-us/windows/release-health/windows11-release-information) |
| Edition migration | [Windows edition upgrades](https://learn.microsoft.com/en-us/windows/deployment/upgrade/windows-edition-upgrades), [Windows upgrade paths](https://learn.microsoft.com/en-us/windows/deployment/upgrade/windows-upgrade-paths) |
| Setup and media inspection | [Setup command-line options](https://learn.microsoft.com/en-us/windows-hardware/manufacture/desktop/windows-setup-command-line-options), [DISM supported platforms](https://learn.microsoft.com/en-us/windows-hardware/manufacture/desktop/dism-supported-platforms) |
| Policy mappings | [Privacy CSP](https://learn.microsoft.com/en-us/windows/client-management/mdm/policy-csp-privacy), [System CSP](https://learn.microsoft.com/en-us/windows/client-management/mdm/policy-csp-system), [Experience CSP](https://learn.microsoft.com/en-us/windows/client-management/mdm/policy-csp-experience) |
| Per-user preference mappings | [Microsoft Windows configuration guidance](https://learn.microsoft.com/en-us/windows-server/remote/remote-desktop-services/remote-desktop-services-vdi-optimize-configuration) |

Flyoobe retains MIT licensing. Fido retains GPL-3.0-or-later and its upstream notices, including the attribution attached to `ConvertTo-ImageSource`; complete vendor source/license remain included. No Windows ISO, private product key or Windows license is redistributed.
