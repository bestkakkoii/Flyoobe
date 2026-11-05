# Verification record — 2026-11-05

This is a prerelease; completion of a target-hardware Windows upgrade is **not verified**.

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
