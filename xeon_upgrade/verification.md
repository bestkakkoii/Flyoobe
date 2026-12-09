# Verification records

## 2026-12-10 — source version 0.3.0 (Asia/Taipei)

This checkpoint covers dynamic official release selection, the single-x64 resolver, measured progress and the custom diagnostics UI. Starting commit: `8710eaad59bc990c43bce7d557d740d7a64d94fc`. It does not publish an executable; the existing GitHub Release remains `xeon-v0.1.1`.

### Captured sources and environment

| Input | Current observation |
| --- | --- |
| Upstream main | `builtbybel/Flyoobe` `3ea0acf3d2c9cb08acf3690eaa4e643b384b8fef`, still already included; no new merge |
| Preserved Fido master | `266084e3765ab8bf96767bd55c51b0ee70934551`, source SHA256 `89A26B4A8BE2721E610BA3F563EC44024E6CF7975938EE5B61D624D2BFBF4643`; no vendor edits |
| Official x64 page | [Microsoft Windows 11 download](https://www.microsoft.com/en-us/software-download/windows11); live capture reported `26H2`, x64 product `3813`, four supported language hashes |
| Source of the API contract | The same Microsoft page’s `product-edition` selector and `endpoint-svc`, plus its linked Microsoft `sdsbase` client script; a future run captures its own release/product/hash evidence |
| Live resolver | One corrected zh-CN run completed the five ordinary official session/SKU/link requests and returned `software.download.prss.microsoft.com/dbazure/Windows11_Client_x64_zh-cn_26300_9457.iso`; signed query omitted, ISO not downloaded |
| Successful resolver page SHA256 | `2F452CE48A35840E7C8921E0335712700939B4CAAE4EB8ACCF8F096F61B01DBF` |
| Successful resolver language SHA256 | `B795B52D598BF8FDEA5975844731F4A50C5713876CEFC513884354272B023AF0` |
| Existing validation runtime | Linux PowerShell `7.7.0`, Roslyn `5.9.0.0`, PSScriptAnalyzer `1.25.0`; no SDK/runtime installation |
| Official compiler references | `Microsoft.NETFramework.ReferenceAssemblies.net48` `1.0.3`, 235 managed references including facades; package SHA256 `8a7e348538e7eb91351696911689f49e3d4f63f8bab517432bbe159b8b1104a2`, SHA512 checked against the official NuGet catalog |

The initial bounded live attempt reached Microsoft’s session script but our first parser rejected repeated references to an identical server-issued token. That concrete parser defect was corrected: repeated identical values are accepted, conflicting values still fail. Regression fixtures cover both outcomes. No proxy rotation, synthetic fingerprint, JavaScript evaluation or retries after a service refusal were introduced.

The user’s screenshot proves the older resolver returned exit 3 at `resolve_media`. It does not contain the resolver’s original output, so it cannot establish a specific HTTP or Sentinel cause. Source inspection confirmed that the old Fido path used exit 3 for several failures and requested ARM information before final x64 filtering. The new path preserves all official API errors and queries only the captured x64 product.

### Executed checks

The final integration run passed **520 offline assertions**, plus **four live language checks** in the source verifier. Fixture checks use actual project functions with confined process/registry/network boundaries; they do not install Windows.

| Check | Current result |
| --- | --- |
| `verify_hardware_policy.ps1` | 58 passed; synthetic hardware/language/preferences and generated-probe compilation |
| `verify_worker.ps1` | 61 passed; target-policy, Setup arguments, stream bounds/retries and original failures |
| `verify_state.ps1` | 58 passed; journal/read-back/rollback fault injection |
| `verify_process.ps1` | 31 passed; pre-action durability, actual exit ownership, polling, disposal and forbidden installer timeout |
| `verify_media.ps1` | 41 passed; dynamic captured descriptor and actual offline version parsing |
| `verify_post_upgrade.ps1` | 33 passed; schema2 target/revision validation and schema1 recovery-only behavior |
| `verify_media_source.ps1` | 105 passed; same-page metadata, illustrative future release, session/SKU/x64 selection, refusals, transport/cleanup and redaction |
| `verify_media_source.ps1 -Network` | 109 passed; the same 105 fixtures plus one live official page response validating four language mappings |
| `verify_progress.ps1` | 70 passed; resumed-speed/fractional-ETA math, unknown/native progress, persistence failures, known SHA256, source inputs and downgrade decisions |
| `verify_gui.ps1 -ProtocolOnly -AssemblyPath <validation PE>` | 63 passed; dynamic result/progress/source contracts, bounded capture, aggregate native errors, sanitized complete exports and explicit preview limits |
| Authored PowerShell static analysis | Zero Warning/Error findings with default PSScriptAnalyzer rules plus `PSUseCompatibleSyntax` targeting 5.1 |
| C# semantic compilation | Roslyn 5.9, 235 official net48 references, nullable enabled, warning level 9999, warnings as errors, x64 Release optimization and deterministic emission: zero diagnostics |
| Validation PE/resource check | 10 resources match current source bytes; 7 authored runtime PS resources retain BOM; Amd64/WindowsGui, exact native manifest, no CodeView/embedded portable PDB |
| Source integrity | `git diff --check` passed; preserved Fido bytes match the recorded source hash |

The compiler API check used the restored local `check_net48.ps1` and `verify_embedded_resources.ps1` helpers. The project’s supported native build remains `dotnet build xeon_upgrade/xeon_upgrade.csproj -c Release --nologo`; this session did not substitute compiler emission for a completed MSBuild run. Tests ran with the existing PowerShell 7.7 executable, not an assumed Windows PowerShell 5.1 runtime.

Progress measurements are throttled to 500 ms; transitions publish immediately. Progress snapshots are limited to 1 MiB, terminal results to 16 MiB / 262144 graph items, the diagnostic preview to 128 Ki characters and full clipboard copy to 1 Mi characters. Larger diagnostics remain streamed exports with explicit preview/copy limits; unbroken tokens above 64 Ki characters are wholly redacted with an explicit marker. Original private logs remain available. The theme toggle shares one palette across the main and diagnostics windows; it is not a persisted preference.

### Target-execution limits

Windows GUI rendering, actual clipboard/UAC/shell launching, Windows PowerShell 5.1 native execution, complete MSBuild/SDK-generated metadata, native CPU/power probing, a full ISO download/hash/signature match, DISM mounting, Windows Setup, reboot and account preservation are **unexecuted in this session**. Native percent parsing uses fixtures of the emitted text format; it is not a measured Windows DISM run. No VM or OS-installation test was performed. The validation PE is compiler/resource evidence, not a release binary.

Source choices are immutable per run after discovery. A future Microsoft website or API change can still require a parser update; a failure must remain attributable and cannot silently select stale media. Manual official URLs/local ISOs still require the current official hash page. Existing Windows/release results below are historical and are not evidence for this update.

## Historical checkpoint — 2026-12-09, source version 0.2.0 (Asia/Taipei)

This historical section records the 0.2.0 source update. The published fork executable remains `xeon-v0.1.1` with its original Xeon-only restriction; no 0.2.0 GitHub Release was published by this work. The source target is Windows 11 26H2 Pro for Workstations, and the emitted verification PE is compiler evidence rather than a published installer.

### Source and environment identity

| Input | Observed identity |
| --- | --- |
| Fork starting commit | `df920bc5c73b9553c6f90df5d6354fb9d96bf1a8` |
| Live upstream main lookup | `builtbybel/Flyoobe` main `3ea0acf3d2c9cb08acf3690eaa4e643b384b8fef`, already an ancestor; no newer upstream commit required merging |
| Live Fido master lookup | `266084e3765ab8bf96767bd55c51b0ee70934551` / v1.72, unchanged vendor source |
| Fido source SHA256 | `89A26B4A8BE2721E610BA3F563EC44024E6CF7975938EE5B61D624D2BFBF4643` |
| Existing executor runtime | Linux PowerShell 7.7.0 and its Roslyn 5.9.0.0 assemblies |
| Static analyzer | Existing PSScriptAnalyzer 1.25.0; authored scripts target Windows PowerShell 5.1 syntax/runtime contracts |
| Compiler references | Official `Microsoft.NETFramework.ReferenceAssemblies.net48` 1.0.3 package, 131 managed assembly references |
| Reference package SHA256 | `8a7e348538e7eb91351696911689f49e3d4f63f8bab517432bbe159b8b1104a2`; downloaded package SHA512 matched the official NuGet catalog |
| Toolchain change | No SDK/runtime or VM installed; official reference metadata was used for compiler checking |

Primary sources: [Microsoft reference package](https://www.nuget.org/packages/Microsoft.NETFramework.ReferenceAssemblies.net48/1.0.3), [Windows 11 release information](https://learn.microsoft.com/en-us/windows/release-health/windows11-release-information), [Microsoft download/hash page](https://www.microsoft.com/en-us/software-download/windows11). Per-run media source, hash, culture and timestamps are captured by the worker rather than copied from this historical checkpoint.

### Checks actually executed

| Check | Actual current outcome and limits |
| --- | --- |
| C# semantic compilation | **Passed, zero warning/error diagnostics** using real official net48 references, nullable enabled, warning level 9999, warnings treated as errors, x64 Release optimization and deterministic compilation |
| PE/resource/manifest emission | **Passed** through Roslyn's compiler API using declared project sources/resources and application manifest; not a full MSBuild evaluation or native launch |
| `verify_gui.ps1 -ProtocolOnly` | **19 checks passed**: result identity/schema/status and exit-code validation, `already_current`, unknown-status rejection, original failure messages, cleanup/diagnostic counts, complete Unicode pipe capture and injected file-write failure with fallback capture |
| `verify_hardware_policy.ps1` | **58 checks passed** using synthetic hardware profiles and generated probe compilation; accepts capable i5/Xeon/AMD profiles and rejects missing instructions, wrong architecture, incomplete probes and invalid resource values; native hardware API calls were not executed |
| `verify_worker.ps1` | **75 offline checks passed**: target/language/media/hash/argument contracts, exit codes, stream bounds, retry classification, original exception identity and diagnostic-failure handling with injected boundaries |
| `verify_worker.ps1 -Network` | **79 checks passed**, including four live Microsoft 26H2 language/hash lookups; no Fido resolution, ISO download or Windows installation |
| `verify_media.ps1` | **19 checks passed** for media-DISM arguments, English metadata parsing, default-language/index validation and failure propagation; no real WIM/ESD was mounted |
| `verify_state.ps1` | **58 checks passed** for journal, read-back, original value types, rollback ordering, ownership conflicts, missing evidence and injected failures; registry access is mocked on Linux |
| `verify_process.ps1` | **31 checks passed** for durable pre-start/pre-step records, post-start persistence faults, known versus unknown process exits, installer ownership, timeout rejection and secondary disposal failures; only in-memory fake processes were used |
| PowerShell parser/static checks | Authored scripts parsed and PSScriptAnalyzer reported **zero Warning/Error findings**; Windows PowerShell 5.1 syntax compatibility is a static target, not a native 5.1 execution result |
| Git whitespace checks | `git diff --check` passed for the source changes at the verification checkpoint |

The fixture commands were executed with the existing PowerShell 7.7 binary. The names above are repository-relative script invocations; the GUI protocol run additionally supplied the temporary compiler-emitted assembly through `-AssemblyPath`. Their counts are successful assertions in the stated checks, not a claim of complete hardware or OS coverage. Production Windows actions were replaced only at the explicit test boundaries; these checks do not manufacture a completed Windows upgrade.

The runtime language source is the installed OS's signed DISM `/English /Online /Get-Intl` output field `Default system UI language`. The host tool inspects its own OS; the newer verified media's DISM inspects the newer installation image. Actual source behavior and tests are authoritative if a future update changes a recorded count.

### Implemented gates requiring target execution

| Gate or behavior | Current session status |
| --- | --- |
| Windows PowerShell 5.1 execution and native CPU/power probes | **Unexecuted** |
| Full `dotnet build` / MSBuild / SDK-generated assembly metadata | **Unexecuted**; `global.json` selects the newest qualifying installed SDK from floor 10.0.100, including qualifying previews. Record actual `dotnet --version` and build logs when building on the target toolchain. |
| Windows GUI rendering, UAC and shutdown integration | **Unexecuted**; protocol and source checks do not establish native UI behavior |
| Current Fido signed-link resolution and complete ISO download | **Unexecuted** |
| Real ISO SHA256/signature match, media DISM execution and offline SOFTWARE-hive inspection | **Unexecuted**; implemented as mandatory runtime gates |
| Native Setup scan, conditional `0xC1900200` rescan, keep-apps Workstations migration and actual activation | **Unexecuted**; a media selection key is not a Windows license |
| Reboot, Setup completion/rollback hooks, user-hive handling, effective shell preferences and application/account preservation | **Unexecuted** |
| Performance/throughput/latency comparison | **Not measured**; no improvement claim |
| VM or OS-installation test | **Not performed**, per the owner's task constraint |

The owner authorized source implementation and commit with these execution limitations. Do not convert compiler/fixture success into a statement that a target machine has upgraded. A launcher's `setup_handoff`/`restart_required` result is distinct from post-reboot `completed`; a missing or interrupted terminal result remains unconfirmed. Review private raw process/Setup logs before sharing them.

## Historical record — 2026-11-05, Xeon 0.1.x

**The following record is preserved from the earlier Xeon-specific implementation. Its Windows builds, native tests, network attempts and historical owner decisions are not evidence for 0.2.0.** In particular, the old non-Xeon rejection test described below tested the restriction that this update removes.

This record distinguishes the published implementation and light checks from a completed target-hardware Windows upgrade, which is **not verified**. The owner explicitly waived additional installation testing and prohibited VM use; neither is a release prerequisite.

| Check | Actual outcome |
| --- | --- |
| `gh repo fork builtbybel/Flyoobe --clone=false` and repo metadata | Created `bestkakkoii/Flyoobe`; GitHub reports `isFork=true`, parent `builtbybel/Flyoobe`, main branch |
| Upstream identity | Local revision `3ea0acf3d2c9cb08acf3690eaa4e643b384b8fef`; source includes `Flyoobe3.csproj` and `/Product Server` upgrade implementation despite stale upstream README status |
| Release build, SDK 10.0.401 | `dotnet build xeon_upgrade/xeon_upgrade.csproj -c Release --nologo`: zero errors, zero warnings; no NuGet packages in the custom project's assets graph |
| Worker runtime tests, Windows PowerShell 5.1 | `verify_worker.ps1`: 17 checks passed: hardware/language/edition/free-space/architecture/build rejection, HTTPS host/userinfo/port validation, scan/upgrade/OOBE argument contracts, signed Setup code decoding, parser |
| Static quality | PSScriptAnalyzer 1.25.0 on owned worker: zero Warning/Error findings. Initial three findings were fixed through explicit function parameters and singular command naming. Vendor script was preserved byte for byte. |
| GUI runtime | `verify_gui.ps1`: form instantiated and rendered, exactly one Simplified Chinese upgrade button, embedded worker UTF-8 BOM verified, no upgrade invoked; `preview.png` inspected for readable unclipped layout |
| Development-machine read-only preflight | `upgrade_worker.ps1 -CheckOnly`: actual exit 1, rejected the non-target CPU, retained stage `检查设备` and the original Chinese error/stack. No installation was launched. |
| Official ISO resolver, initial direct Fido invocation | Success, exit 0, official `software.download.prss.microsoft.com/dbazure/Windows11_Client_x64_zh-cn_26300_9457.iso` signed URL obtained. Expiring query is deliberately omitted from this record. |
| Official hash parser | Live Microsoft page parsed successfully during network tests; network tests reached Fido resolution after hash validation. |
| Repeated integrated network verification | **Failed**: Microsoft returned `Error: Sentinel marked this request as rejected.`, Fido exit 3. The worker stops without installing and retains resolver diagnostics. A Process handle caching issue initially yielded an empty exit code; fixed by acquiring Handle before waiting. Later executions report the actual code 3. |
| Full ISO download, SHA256 match, Authenticode and DISM metadata | **Not executed to completion**: subsequent official-link resolution is rejected by Microsoft in this network. These validations are implemented as mandatory runtime gates; they are not claimed as passed. |
| Target E5-2680 v4 upgrade, reboot, rollback and post-upgrade account behavior | **Not tested**: no authorized disposable target clone/VM available in this session. No OS upgrade was run on the development computer. |

No throughput, install-duration, full compatibility or unconditional one-click-success claim is made. Fido's initial resolution success does not prove continued Microsoft endpoint availability. Local logs are retained outside Git and should not be uploaded without review. The artifact is unsigned; Windows may display administrator authorization or reputation prompts.

### Historical follow-up verification and owner-directed stop

- The original expiring Microsoft URL was revalidated with HEAD: HTTP 200, Content-Length 9,112,440,832. Removing its authorization query returned HTTP 403; unsigned static URLs are not a supported replacement.
- A full ISO download was deliberately interrupted after 2,725,391,360 bytes. The updated Windows PowerShell 5.1 worker received HTTP 206 and a matching Content-Range and resumed from that byte. `download_state.json` records the observed offset/total/source host without the signed query. The owner subsequently requested no additional testing; the running full-download check was stopped at approximately 77%. No final full-download/hash/signature/DISM pass is claimed. Mandatory production verification gates remain implemented.
- `verify_worker.ps1` now passes 27 checks, including exact byte preservation, incomplete/overlong response rejection, resume offsets, the six-hour bound, bounded retry/backoff, preservation of first/last causes and rejection of unofficial transport inputs. The retry tests inject only the transport boundary and explicitly use simulated errors.
- Installed Hyper-V and running vmms/vmcompute services were observed. Existing VM `RCMS-WIN10EVAL-20261006` was left untouched. A fixture draft was prepared but never executed. On the owner's no-VM instruction, the dedicated baseline-preparation process was stopped; no new VM or VHD was created. The unexecuted draft was archived outside Git and is not shipped.
- A Windows 10 22H2 Simplified Chinese Pro baseline was resolved from Microsoft's live `https://go.microsoft.com/fwlink/?LinkId=841361` product catalog. The catalog specifies a 4,185,785,021-byte ESD with SHA1 `b4c440e96bd81efc6245d5fcc4682440d738e51a`. The catalog-specified HTTP download reached its stated length before the owner canceled VM preparation; its final checksum was not observed and the image was not applied. HTTPS on that exact delivery host failed with `RemoteCertificateNameMismatch`; certificate validation was not disabled. This was a canceled test input, not a release download or a production fallback. Test downloads were retained after automatic review rejected the combined cleanup command; the individual background test processes were stopped separately.
