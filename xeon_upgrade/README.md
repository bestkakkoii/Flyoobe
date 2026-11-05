# Windows 11 一键升级 · Xeon 专版

**适用于 Intel Xeon E5-2680 v4、32 GB 内存、64 位简体中文 Windows。**

打开 `flyoobe_xeon_upgrade.exe`，点击 **一键升级**，允许 Windows 管理员授权。程序自动下载微软官方最新简体中文 x64 ISO、核对微软官网 SHA256 和安装文件数字签名、配置 CPU/TPM 绕过、检查应用兼容性，然后启动保留文件、应用和现有账户的升级。安装期间会自动重启，请保持通电。

不要求注册或切换 Microsoft 账户；保留原有账户的密码/PIN。只执行就地升级，不提供格式化、全新安装或丢弃应用的降级路径。CPU/TPM 绕过不代表微软正式支持该设备。

本分支沿用 Flyoobe 的硬件绕过方法，加入简体中文单按钮自动流程。Windows 管理员授权窗口由系统显示，不能省略。运行前保存工作并备份重要文件；程序不会创建完整备份。现有企业管理策略、第三方驱动问题或微软下载限制可能阻止自动升级。未执行真实 Windows 升级测试，不能承诺所有 Windows 构建的绕过行为都相同。

## Requirements and architecture

- Original installation language `0804` (Simplified Chinese), x64 Windows build >=19041, supported retail edition, at least 45 GiB free on the system drive. Original language is checked instead of merely the current display language: Microsoft requires matching System Default UI Language to preserve apps.
- Native WinForms matches the explicitly requested upstream application and works with the .NET Framework 4.8 already included in Windows 10 2004+. This is a narrow existing-stack exception: adding a webview/frontend and a modern .NET runtime bootstrap would introduce another installation prerequisite in this upgrade utility. Roslyn/.NET SDK 10.0.401 is used to compile; there are no NuGet or npm runtime dependencies in this edition.
- A single Windows form owns the worker lifetime. A global mutex excludes concurrent copies; the worker also refuses an existing Setup process. Closing is blocked while working. No background service or scheduled task remains.
- The worker runs Windows PowerShell 5.1 from the system directory. Embedded scripts are extracted into a fresh ProgramData run directory whose inherited ACL is replaced with Administrators/SYSTEM access only. The directory is retained for recovery/diagnostics. Windows Setup owns the installation/reboots after handoff.
- Fido runs as a separate process with a 180-second timeout. It resolves the current Windows 11 release and Simplified Chinese x64 ISO directly from Microsoft. Downloads accept only two explicit Microsoft CDN hosts over HTTPS, disallow redirects, have per-read timeouts and a six-hour overall bound, and validate length. Interrupted downloads resume using HTTP Range when the server provides a valid matching Content-Range; there are at most three attempts with bounded backoff. Permanent HTTP rejections stop immediately. The first and last errors are retained. A server that ignores Range explicitly reports a restart. The final official SHA256 check remains mandatory after any resume. No mirror or modified ISO is used. Hash-table parsing fails closed if Microsoft changes its page.
- DISM must identify one matching edition, x64 architecture, zh-CN and a version newer than the installed OS. The Microsoft-signed `sources/setupprep.exe` is invoked with upstream's `/Product Server` workaround. No binary patches, RAM bypass, firmware changes or blanket security disabling are applied.
- `AllowUpgradesWithUnsupportedTPMOrCPU`, LabConfig CPU/TPM/SecureBoot checks and OOBE `BypassNRO` are snapshotted before modification; prior values/types are restored on pre-handoff failure. Empty newly created registry keys may remain. On success the compatibility values remain; `registry_backup.json` records their original state. OOBE suppression uses `/ShowOOBE None`, and `/Auto Upgrade` migrates existing accounts. `BypassNRO` alone is not claimed to defeat every modern clean-install OOBE; clean installs are outside this edition.
- Compatibility scan accepts **only** `0xC1900210`. Any application, driver, space, migration-choice or other hard block stops the upgrade. No `/Compat IgnoreWarning` is used to erase actual blockers. Dynamic Setup updates are disabled to preserve the media's workaround behavior; normal Windows updates are not disabled.
- Setup uses `/Quiet /EULA Accept` after the user clicks the button next to the consent/restart notice. Normal Setup owns restarts; exit 3010 schedules a restart in 60 seconds. Success text describes the current installer phase, never proof of the completed OS upgrade.
- Diagnostics preserve stage, original PowerShell error/stack and Setup exit codes in the private run directory. Download URLs expire and may appear in resolver logs; they are not sent to telemetry. Failure dialogs reveal the diagnostic path. Files/ISO are retained rather than deleting recovery evidence automatically.

## Sources and pinned inputs

Observed 2026-11-05:

| Input | Source and revision |
| --- | --- |
| Flyoobe main | https://github.com/builtbybel/Flyoobe commit `3ea0acf3d2c9cb08acf3690eaa4e643b384b8fef` (MIT) |
| Fido master, v1.72 | https://github.com/pbatard/Fido commit `266084e3765ab8bf96767bd55c51b0ee70934551` (GPL-3.0-or-later) |
| Fido.ps1 SHA256 | `89A26B4A8BE2721E610BA3F563EC44024E6CF7975938EE5B61D624D2BFBF4643` |
| Build SDK | .NET SDK `10.0.401`, .NET Framework 4.8 reference assemblies installed locally |
| Windows media | Resolved at run time; current Microsoft page lists 26H2. Each downloaded ISO must match the live official hash; no cached historical hash is trusted. |

Fido is distributed unmodified, with its complete source and GPL license; its `ConvertTo-ImageSource` helper carries the upstream CC-BY-SA-4.0 attribution to Chris Carter. The wrapper is distributed under the repository MIT license. No Windows ISO or Microsoft license is redistributed in this release.

Primary references: [Microsoft ISO download/hash page](https://www.microsoft.com/en-us/software-download/windows11), [Setup command-line options](https://learn.microsoft.com/en-us/windows-hardware/manufacture/desktop/windows-setup-command-line-options), [upstream ISO upgrade service](../Flyoobe/Features/Upgrade/IsoUpgradeService.cs).

## Build and verify

```powershell
dotnet build xeon_upgrade/xeon_upgrade.csproj -c Release --nologo
powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File xeon_upgrade/verify_worker.ps1
# Live network verification; no installation or registry modification:
powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File xeon_upgrade/verify_worker.ps1 -Network
# Optional full ISO download/hash/signature/DISM check (requires mount permissions):
powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File xeon_upgrade/verify_worker.ps1 -Download
```

Programmatic operation: dot-source `upgrade_worker.ps1 -LibraryOnly` to access preflight, ISO resolver, official-hash lookup and command generation without installation. `-CheckOnly` performs local preflight without registry writes or installation. Normal worker invocation performs the same upgrade as the GUI and therefore requires the same consent and administrator privileges. Do not invoke it on the development machine just to test.

Completed checks and limitations are recorded in `verification.md`. The owner explicitly requested no VMs or additional installation testing. Target-device installation, rollback after reboot, preservation of all installed applications and post-upgrade Microsoft-account behavior are not claimed as empirically tested; they are not additional release gates. No VM fixture code is shipped with this edition.
