# Invoked by Windows Setup's documented completion/rollback hooks, or an explicit settings restore.
param([string]$RunDirectory, [switch]$Rollback, [switch]$RestoreSettings, [switch]$LibraryOnly)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/upgrade_diagnostics.ps1"
. "$PSScriptRoot/hardware_policy.ps1"
. "$PSScriptRoot/system_settings.ps1"
. "$PSScriptRoot/continuation.ps1"

function Assert-PostUpgradeConfiguration($Configuration, [string]$ExpectedRunId) {
    if ($null -eq $Configuration) { throw [IO.InvalidDataException]::new('The hook configuration is missing.') }
    foreach ($name in @('run_id', 'target_release', 'target_edition', 'target_user_sid')) {
        $property = $Configuration.PSObject.Properties[$name]
        if ($null -eq $property -or $property.Value -isnot [string] -or [string]::IsNullOrWhiteSpace($property.Value)) {
            throw [IO.InvalidDataException]::new("The hook configuration has no valid '$name' field.")
        }
    }
    if ($ExpectedRunId -cnotmatch '^onestep_upgrade_[a-f0-9]{32}\z' -or $Configuration.run_id -cne $ExpectedRunId -or
        $Configuration.target_edition -cnotin @('Core', 'CoreSingleLanguage', 'Professional', 'ProfessionalWorkstation') -or
        $Configuration.target_user_sid -cnotmatch '^S-1-(?:5-21|12-1)-[0-9]+-[0-9]+-[0-9]+-[0-9]+\z') {
        throw [IO.InvalidDataException]::new('The hook configuration does not match this run, edition or originating user.')
    }
    $schema = $Configuration.PSObject.Properties['schema_version']
    if ($null -eq $schema -or ($schema.Value -isnot [int] -and $schema.Value -isnot [long])) {
        throw [IO.InvalidDataException]::new('The hook configuration has no integer schema_version.')
    }
    if ($schema.Value -ne 3) { throw [IO.InvalidDataException]::new("Unsupported hook configuration schema: $($schema.Value).") }
    foreach ($name in @('target_version', 'target_culture', 'display_culture')) {
        $property = $Configuration.PSObject.Properties[$name]
        if ($null -eq $property -or $property.Value -isnot [string] -or [string]::IsNullOrWhiteSpace($property.Value)) {
            throw [IO.InvalidDataException]::new("The hook configuration has no valid '$name' field.")
        }
    }
    if ($null -eq $Configuration.PSObject.Properties['optimizations']) { throw [IO.InvalidDataException]::new("The hook configuration has no 'optimizations' field.") }
    Assert-OptimizationId $Configuration.optimizations
    $version = $null
    if ($Configuration.target_release -cnotmatch '^[0-9]{2}H[12]\z' -or
        $Configuration.target_version -notmatch '^10\.0\.[1-9][0-9]*\.[0-9]+\z' -or
        ![version]::TryParse($Configuration.target_version, [ref]$version) -or $version.Build -lt 22000 -or
        $Configuration.target_culture -notmatch '^[A-Za-z]{2,3}(?:-[A-Za-z0-9]{2,8})+\z') {
        throw [IO.InvalidDataException]::new('The hook configuration does not contain a complete captured Windows 11 target.')
    }
    return $Configuration
}

function Get-InstalledTarget($Configuration, $CurrentVersion) {
    $null = Assert-PostUpgradeConfiguration $Configuration $Configuration.run_id
    foreach ($name in @('DisplayVersion', 'CurrentBuildNumber', 'EditionID', 'CurrentMajorVersionNumber', 'CurrentMinorVersionNumber', 'UBR')) {
        if ($null -eq $CurrentVersion -or $null -eq $CurrentVersion.PSObject.Properties[$name] -or $null -eq $CurrentVersion.$name) {
            throw [IO.InvalidDataException]::new("The installed SOFTWARE hive has no '$name' value.")
        }
    }
    foreach ($name in @('CurrentMajorVersionNumber', 'CurrentMinorVersionNumber', 'UBR')) {
        if ($CurrentVersion.$name -isnot [int] -or $CurrentVersion.$name -lt 0) { throw [IO.InvalidDataException]::new("The installed SOFTWARE hive has an invalid '$name' DWORD value.") }
    }
    $build = 0
    if ($CurrentVersion.CurrentBuildNumber -isnot [string] -or $CurrentVersion.CurrentBuildNumber -notmatch '^[1-9][0-9]*\z' -or
        ![int]::TryParse($CurrentVersion.CurrentBuildNumber, [ref]$build) -or
        $CurrentVersion.CurrentMajorVersionNumber -ne 10 -or $CurrentVersion.CurrentMinorVersionNumber -ne 0) {
        throw [IO.InvalidDataException]::new('The installed Windows version is incomplete or invalid.')
    }
    $expected = [version]$Configuration.target_version
    if ($CurrentVersion.DisplayVersion -isnot [string] -or $CurrentVersion.DisplayVersion -cne $Configuration.target_release -or
        $CurrentVersion.EditionID -isnot [string] -or $CurrentVersion.EditionID -cne $Configuration.target_edition -or
        $build -ne $expected.Build -or $CurrentVersion.UBR -lt $expected.Revision) {
        throw [InvalidOperationException]::new("实际安装结果与本次已验证映像不符：预期 $($Configuration.target_release) / $($Configuration.target_edition) / $($Configuration.target_version) 或同组建更新修订，实际 $($CurrentVersion.DisplayVersion) / $($CurrentVersion.EditionID) / 10.0.$build.$($CurrentVersion.UBR)。")
    }
    return [pscustomobject]@{
        release = $CurrentVersion.DisplayVersion; edition = $CurrentVersion.EditionID
        version = ([version]::new(10, 0, $build, $CurrentVersion.UBR)).ToString()
        target_version = $Configuration.target_version; culture = $Configuration.target_culture
        activation = 'not_modified_or_claimed'
    }
}

function Invoke-PostUpgrade($Configuration, [switch]$UndoUpgrade, [switch]$UndoSettings) {
    if ($UndoUpgrade -and $UndoSettings) { throw [ArgumentException]::new('UndoUpgrade and UndoSettings are mutually exclusive.') }
    $null = Assert-PostUpgradeConfiguration $Configuration $script:run_state.run_id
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
        $script:run_state.media = Get-InstalledTarget $Configuration $cv
        return $script:run_state.media
    }
    $null = Restore-RegistryJournal -Group 'compatibility'
    if ($script:run_state.cleanup_errors.Count -gt 0) { throw [InvalidOperationException]::new('升级完成，但兼容设置未完全恢复；已停止后续调整。') }
    $script:run_state.hardware = Invoke-UpgradeStep 'post_upgrade_hardware' '正在依据当前硬件准备系统设置…' { Get-HardwareProfile }
    $null = Invoke-UpgradeStep 'apply_default_settings' '正在套用可还原的一般使用设置…' { Invoke-DefaultOptimization $script:run_state.hardware $Configuration.target_user_sid $Configuration.target_edition @($Configuration.optimizations) }
    if ($script:run_state.cleanup_errors.Count -gt 0) { throw [InvalidOperationException]::new('设置已处理，但部分资源未能正常清理，请查看诊断。') }
    $script:run_state.status = 'completed'
    $script:run_state.message = "已确认 Windows 11 $($Configuration.target_release) $($Configuration.target_edition) 及本次设置；Windows 启用状态由现有授权处理。"
}

if (!$LibraryOnly) {
    $guard = $null; $acquired = $false; $initialized = $false; $exit_code = 1
    try {
        if ($Rollback -and $RestoreSettings) { throw [ArgumentException]::new('Rollback and RestoreSettings are mutually exclusive.') }
        $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
        $principal = New-Object Security.Principal.WindowsPrincipal($identity)
        if (!$principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { throw [UnauthorizedAccessException]::new('需要管理员权限。') }
        $directory = [IO.Path]::GetFullPath($RunDirectory).TrimEnd('\', '/')
        if ([IO.Path]::GetFileName($directory) -notmatch '^onestep_upgrade_[a-f0-9]{32}$' -or
            [IO.Path]::GetDirectoryName($directory) -ine [Environment]::GetFolderPath([Environment+SpecialFolder]::CommonApplicationData)) {
            throw [ArgumentException]::new('Invalid run directory.')
        }
        $config = Get-Content -LiteralPath (Join-Path $directory 'upgrade_config.json') -Raw -Encoding UTF8 | ConvertFrom-Json
        $null = Assert-PostUpgradeConfiguration $config ([IO.Path]::GetFileName($directory))
        $operation = 'post_upgrade'; $result_name = 'post_upgrade_result.json'
        if ($Rollback) { $operation = 'rollback'; $result_name = 'rollback_result.json' }
        elseif ($RestoreSettings) { $operation = 'restore_settings'; $result_name = 'restore_result.json' }
        $guard = New-Object Threading.Mutex($false, 'Global\onestep_upgrade_worker')
        $abandoned = $null
        try { $acquired = $guard.WaitOne(0) } catch [Threading.AbandonedMutexException] { $acquired = $true; $abandoned = $_ }
        if (!$acquired) { throw (Add-FailureCode ([InvalidOperationException]::new('另一个升级或恢复任务仍在运行。')) 'upgrade.task.already_running') }
        $existing = Join-Path $directory $result_name
        if (!$Rollback -and !$RestoreSettings -and (Test-Path -LiteralPath $existing)) {
            $prior = Get-Content -LiteralPath $existing -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($prior.schema_version -eq 1 -and $prior.run_id -ceq $config.run_id -and $prior.operation -eq 'post_upgrade' -and $prior.status -eq 'completed') {
                # Preserve completed settings, but never trust a stale result over the current OS.
                $null = Get-InstalledTarget $config (Get-ItemProperty 'HKLM:/SOFTWARE/Microsoft/Windows NT/CurrentVersion' -ErrorAction Stop)
                exit 0
            }
        }
        Initialize-RunState $directory $operation $result_name
        $initialized = $true
        if ($null -ne $abandoned) { Add-CleanupError $abandoned 'abandoned_worker_mutex' }
        Invoke-PostUpgrade $config -UndoUpgrade:$Rollback -UndoSettings:$RestoreSettings
        $script:run_state.ok = $true
        Write-RunState -Required
        $exit_code = 0
    } catch {
        if ($initialized) {
            Write-RunFailure $_
            $exit_code = Get-ClassExitCode (Get-FailureEntry $script:run_state.code).class
            if ($script:journal_ready) {
                try { $null = Restore-RegistryJournal -Group 'compatibility' } catch { Add-CleanupError $_ 'post_failure_restore_compatibility' }
            }
            Copy-SetupDiagnostic 'post_failure'
        }
        else { [Console]::Error.WriteLine((Protect-DiagnosticText $_.Exception.ToString())) }
    } finally {
        # The window reports the outcome at the next sign-in. Without it the upgrade itself is still complete.
        if ($initialized -and !$RestoreSettings) {
            try { Register-Continuation $config.target_user_sid $config.run_id }
            catch { $script:run_state.diagnostic_errors += ConvertTo-ErrorDetail $_ 'register_continuation' }
        }
        if ($null -ne $guard) {
            try { if ($acquired) { $guard.ReleaseMutex() }; $guard.Dispose() }
            catch { if ($initialized) { Add-CleanupError $_ 'release_post_upgrade_mutex' }; [Console]::Error.WriteLine($_.Exception.ToString()); $exit_code = 1 }
        }
        if ($initialized) { Write-RunState }
    }
    exit $exit_code
}
