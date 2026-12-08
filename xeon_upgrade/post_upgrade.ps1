# Invoked by Windows Setup's documented completion/rollback hooks, or an explicit settings restore.
param([string]$RunDirectory, [switch]$Rollback, [switch]$RestoreSettings, [switch]$LibraryOnly)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/upgrade_diagnostics.ps1"
. "$PSScriptRoot/hardware_policy.ps1"
. "$PSScriptRoot/system_settings.ps1"

function Invoke-PostUpgrade($Configuration, [switch]$UndoUpgrade, [switch]$UndoSettings) {
    Open-RegistryJournal (Join-Path $script:run_directory 'registry_backup.json') -RequireExisting
    if ($UndoUpgrade -or $UndoSettings) {
        $user_root = $null
        try {
            if (@($script:registry_journal.entries | Where-Object { $_.group -eq 'optimization' -and $_.status -ne 'restored' }).Count -gt 0) {
                $user_root = Get-UserRegistryRoot $Configuration.target_user_sid
            }
            $group = ''
            if ($UndoSettings) { $group = 'optimization' }
            $restored = @(Restore-RegistryJournal -Group $group)
            $script:run_state.settings = $restored
        } finally {
            if ($null -ne $user_root) { try { Close-UserRegistryRoot $user_root } catch { Add-CleanupError $_ 'restore_close_user_registry' } }
        }
        if ($script:run_state.cleanup_errors.Count -gt 0) { throw [InvalidOperationException]::new('部分设置未能恢复，原始原因已保存在 cleanup_errors；没有覆盖后来变更的值。') }
        $script:run_state.status = 'settings_restored'
        if ($UndoUpgrade) { $script:run_state.status = 'rolled_back'; Copy-SetupDiagnostic 'rollback' }
        $script:run_state.message = '本次任务修改的设置已恢复。'
        return
    }
    $null = Invoke-UpgradeStep 'verify_installed_target' '正在确认重启后的 Windows 版本…' {
        $cv = Get-ItemProperty 'HKLM:/SOFTWARE/Microsoft/Windows NT/CurrentVersion' -ErrorAction Stop
        if ($cv.DisplayVersion -ne '26H2' -or [int]$cv.CurrentBuildNumber -ne 26300 -or $cv.EditionID -ne 'ProfessionalWorkstation') {
            throw [InvalidOperationException]::new("实际安装结果不是要求的目标：$($cv.DisplayVersion) / $($cv.CurrentBuildNumber) / $($cv.EditionID)。")
        }
        $script:run_state.media = [pscustomobject]@{ release = $cv.DisplayVersion; edition = $cv.EditionID; version = "10.0.$($cv.CurrentBuildNumber).$($cv.UBR)"; activation = 'not_modified_or_claimed' }
        return $script:run_state.media
    }
    $null = Restore-RegistryJournal -Group 'compatibility'
    if ($script:run_state.cleanup_errors.Count -gt 0) { throw [InvalidOperationException]::new('升级完成，但兼容设置未完全恢复；已停止后续调整。') }
    $script:run_state.hardware = Invoke-UpgradeStep 'post_upgrade_hardware' '正在依据当前硬件准备系统设置…' { Get-HardwareProfile }
    $null = Invoke-UpgradeStep 'apply_default_settings' '正在套用可还原的一般使用设置…' { Invoke-DefaultOptimization $script:run_state.hardware $Configuration.target_user_sid }
    if ($script:run_state.cleanup_errors.Count -gt 0) { throw [InvalidOperationException]::new('设置已处理，但部分资源未能正常清理，请查看诊断。') }
    $script:run_state.status = 'completed'
    $script:run_state.message = '已确认 Windows 11 26H2 专业工作站版及本次设置；Windows 启用状态由现有授权处理。'
}

if (!$LibraryOnly) {
    $guard = $null; $acquired = $false; $initialized = $false; $exit_code = 1
    try {
        if ($Rollback -and $RestoreSettings) { throw [ArgumentException]::new('Rollback and RestoreSettings are mutually exclusive.') }
        $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
        $principal = New-Object Security.Principal.WindowsPrincipal($identity)
        if (!$principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { throw [UnauthorizedAccessException]::new('需要管理员权限。') }
        $directory = [IO.Path]::GetFullPath($RunDirectory).TrimEnd('\', '/')
        if ([IO.Path]::GetFileName($directory) -notmatch '^flyoobe_upgrade_[a-f0-9]{32}$' -or
            [IO.Path]::GetDirectoryName($directory) -ine [Environment]::GetFolderPath([Environment+SpecialFolder]::CommonApplicationData)) {
            throw [ArgumentException]::new('Invalid Flyoobe run directory.')
        }
        $config = Get-Content -LiteralPath (Join-Path $directory 'upgrade_config.json') -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($config.schema_version -ne 1 -or $config.run_id -cne [IO.Path]::GetFileName($directory) -or
            $config.target_release -ne '26H2' -or $config.target_edition -ne 'ProfessionalWorkstation') { throw [InvalidOperationException]::new('The hook configuration does not match this run and target.') }
        $operation = 'post_upgrade'; $result_name = 'post_upgrade_result.json'
        if ($Rollback) { $operation = 'rollback'; $result_name = 'rollback_result.json' }
        elseif ($RestoreSettings) { $operation = 'restore_settings'; $result_name = 'restore_result.json' }
        $guard = New-Object Threading.Mutex($false, 'Global\flyoobe_upgrade_worker')
        $abandoned = $null
        try { $acquired = $guard.WaitOne(0) } catch [Threading.AbandonedMutexException] { $acquired = $true; $abandoned = $_ }
        if (!$acquired) { throw [InvalidOperationException]::new('另一个升级或恢复任务仍在运行。') }
        $existing = Join-Path $directory $result_name
        if (!$Rollback -and !$RestoreSettings -and (Test-Path -LiteralPath $existing)) {
            $prior = Get-Content -LiteralPath $existing -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($prior.schema_version -eq 1 -and $prior.run_id -ceq $config.run_id -and $prior.status -eq 'completed') { exit 0 }
        }
        Initialize-RunState $directory $operation $result_name
        $initialized = $true
        if ($null -ne $abandoned) { Add-CleanupError $abandoned 'abandoned_worker_mutex' }
        Invoke-PostUpgrade $config -UndoUpgrade:$Rollback -UndoSettings:$RestoreSettings
        Write-RunState -Required
        $exit_code = 0
    } catch {
        if ($initialized) {
            Write-RunFailure $_
            if ($script:journal_ready) {
                try { $null = Restore-RegistryJournal -Group 'compatibility' } catch { Add-CleanupError $_ 'post_failure_restore_compatibility' }
            }
            Copy-SetupDiagnostic 'post_failure'
        }
        else { [Console]::Error.WriteLine((Protect-DiagnosticText $_.Exception.ToString())) }
    } finally {
        if ($null -ne $guard) {
            try { if ($acquired) { $guard.ReleaseMutex() }; $guard.Dispose() }
            catch { if ($initialized) { Add-CleanupError $_ 'release_post_upgrade_mutex' }; [Console]::Error.WriteLine($_.Exception.ToString()); $exit_code = 1 }
        }
        if ($initialized) { Write-RunState }
    }
    exit $exit_code
}
