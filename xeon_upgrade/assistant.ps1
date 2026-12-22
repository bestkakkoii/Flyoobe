# The small jobs around the upgrade: check, clean, restart, optimize, restore and finish. One job per call.
param([ValidateSet('check', 'clean', 'restart', 'optimize', 'restore', 'finish')][string]$Action = 'check',
    [string]$RunDirectory = '', [string]$TargetUserSid = '', [string]$SourceRun = '', [string]$OptimizationIds = 'default', [switch]$LibraryOnly)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = New-Object Text.UTF8Encoding($false)
$ProgressPreference = 'SilentlyContinue'
. "$PSScriptRoot/upgrade_diagnostics.ps1"
. "$PSScriptRoot/hardware_policy.ps1"
. "$PSScriptRoot/system_settings.ps1"
. "$PSScriptRoot/continuation.ps1"

function Assert-RunIdentifier([string]$Value) {
    if ($Value -cnotmatch '^onestep_upgrade_[a-f0-9]{32}\z') { throw [ArgumentException]::new('Invalid run identifier.') }
    return $Value
}

# Microsoft's own verdict from the registry wins; TPM and firmware only add a certain "unmet".
function Get-SupportState($Tpm20, $Uefi, [string[]]$RedReasons, [bool]$VerdictGreen) {
    $unmet = @($RedReasons | Where-Object { $_ -and $_ -ne 'None' })
    if ($Tpm20 -eq $false) { $unmet += 'Tpm' }
    if ($Uefi -eq $false) { $unmet += 'UefiSecureBoot' }
    $state = 'unknown'
    if ($unmet.Count -gt 0) { $state = 'unmet' } elseif ($VerdictGreen -and $Tpm20 -and $Uefi) { $state = 'met' }
    return [pscustomobject]@{ state = $state; reasons = @($unmet | Select-Object -Unique) }
}

# An unreadable value is unknown, never a verdict; the reason stays in the diagnostics.
function Read-Optional([string]$Name, [scriptblock]$Read) {
    try { return & $Read }
    catch { $script:run_state.diagnostic_errors += ConvertTo-ErrorDetail $_ ('probe_' + $Name); return $null }
}

function Get-MicrosoftSupport {
    $tpm = Read-Optional 'tpm' { $item = Get-CimInstance -Namespace 'root/cimv2/Security/MicrosoftTpm' -ClassName Win32_Tpm -ErrorAction Stop; $null -ne $item -and [string]$item.SpecVersion -match '^2\.' }
    $uefi = Read-Optional 'firmware' { (Get-ItemProperty -LiteralPath 'HKLM:/SYSTEM/CurrentControlSet/Control' -Name PEFirmwareType -ErrorAction Stop).PEFirmwareType -eq 2 }
    $red = @(); $green = $false
    $root = 'HKLM:/SOFTWARE/Microsoft/Windows NT/CurrentVersion/AppCompatFlags/TargetVersionUpgradeExperienceIndicators'
    foreach ($key in @(Get-ChildItem -LiteralPath $root -ErrorAction Ignore)) {
        $value = $key.GetValue('RedReason')
        if ($value) { $red += @($value) }
        if ($key.GetValue('UpgEx') -eq 'Green') { $green = $true }
    }
    return Get-SupportState $tpm $uefi $red $green
}

function Get-FailedCheck([scriptblock]$Check) {
    try { $null = & $Check; return $null } catch { return Get-FailureCode $_ 'preflight' }
}

function Get-OptimizationState($Plan) {
    if (@($Plan | Where-Object { $_.applicability -eq 'applicable' }).Count -eq 0) { return 'not_applicable' }
    foreach ($row in $Plan) {
        if ($row.applicability -ne 'applicable') { continue }
        $current = Get-RegistryValueState $row.path $row.name
        if (!(Test-RegistryValueEqual $current ([pscustomobject]@{ exists = $true; value = $row.value; kind = $row.kind }))) { return 'off' }
    }
    return 'on'
}

# Journals of all runs, newest first. A run that another program renamed or linked is not ours.
function Get-OptimizationJournal([string]$Root) {
    $found = @()
    foreach ($folder in @(Get-ChildItem -LiteralPath $Root -Directory -Filter 'onestep_upgrade_*' -ErrorAction Stop | Sort-Object LastWriteTimeUtc -Descending)) {
        if ($folder.Name -cnotmatch '^onestep_upgrade_[a-f0-9]{32}\z' -or ($folder.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { continue }
        $path = Join-Path $folder.FullName 'registry_backup.json'
        if (![IO.File]::Exists($path)) { continue }
        $journal = Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json
        $open = @($journal.entries | Where-Object { $_.group -eq 'optimization' -and $_.status -ne 'restored' })
        if ($open.Count -gt 0) { $found += [pscustomobject]@{ run_id = $folder.Name; path = $path; written = [IO.File]::GetLastWriteTimeUtc($path) } }
    }
    return @($found | Sort-Object written -Descending)
}

function Invoke-Check([string]$UserSid) {
    # The restart that opened this program again is over.
    Unregister-Continuation -ResumeOnly
    $cv = Get-ItemProperty 'HKLM:/SOFTWARE/Microsoft/Windows NT/CurrentVersion' -ErrorAction Stop
    $build = [int]$cv.CurrentBuildNumber
    $base = (Get-ItemProperty -LiteralPath 'HKLM:/SYSTEM/CurrentControlSet/Control/Nls/Language' -Name InstallLanguage -ErrorAction Stop).InstallLanguage
    $free = (New-Object IO.DriveInfo([IO.Path]::GetPathRoot($env:SystemRoot))).AvailableFreeSpace
    Add-Type -AssemblyName System.Windows.Forms
    $power = [Windows.Forms.SystemInformation]::PowerStatus
    $culture = ''
    $blockers = @()
    if ($build -lt 22000) {
        $hardware = $null
        $codes = @(
            (Get-FailedCheck { if ($build -lt 19041) { throw (Add-FailureCode ([InvalidOperationException]::new('Windows 10 build 19041 is the lowest start.')) 'upgrade.system.build_too_old') } }),
            (Get-FailedCheck { Get-TargetEdition $cv.EditionID 'keep' }),
            (Get-FailedCheck { Get-LanguageProfile $base }),
            (Get-FailedCheck { Assert-HardwareProfile -Hardware (Get-HardwareProfile) })
        )
        if (@(Get-Process -ErrorAction Stop | Where-Object { $_.ProcessName -in @('setup', 'setupprep', 'setuphost') }).Count -gt 0) { $codes += 'upgrade.system.setup_running' }
        if ((Test-Path 'HKLM:/SOFTWARE/Microsoft/Windows/CurrentVersion/Component Based Servicing/RebootPending') -or
            (Test-Path 'HKLM:/SOFTWARE/Microsoft/Windows/CurrentVersion/WindowsUpdate/Auto Update/RebootRequired')) { $codes += 'upgrade.system.restart_pending' }
        if ($free -lt 45GB) { $codes += 'upgrade.system.disk_space' }
        if ($power.PowerLineStatus -eq 'Offline') { $codes += 'upgrade.system.on_battery' }
        # Order matters: what the user cannot change comes before what a click can solve.
        $blockers = @($codes | Where-Object { $_ })
    }
    if ('upgrade.system.language_unsupported' -notin $blockers) { $culture = (Get-LanguageProfile $base).culture }
    $activated = Read-Optional 'activation' {
        $products = @(Get-CimInstance -ClassName SoftwareLicensingProduct -Filter "ApplicationID='55c92734-d682-4d71-983e-d6ec3f16059f' AND PartialProductKey IS NOT NULL" -Property LicenseStatus -ErrorAction Stop)
        @($products | Where-Object { $_.LicenseStatus -eq 1 }).Count -gt 0
    }
    $encrypted = Read-Optional 'bitlocker' {
        $drive = [IO.Path]::GetPathRoot($env:SystemRoot).TrimEnd('\')
        @(Get-CimInstance -Namespace 'root/cimv2/Security/MicrosoftVolumeEncryption' -ClassName Win32_EncryptableVolume -Filter "DriveLetter='$drive'" -ErrorAction Stop | Where-Object { $_.ProtectionStatus -eq 1 }).Count -gt 0
    }
    $items = @(); $can_restore = $false
    if ($build -ge 22000) {
        $user_root = Get-UserRegistryRoot $UserSid
        try {
            $plan = @(Get-OptimizationPlan -Hardware (Get-HardwareProfile) -Edition $cv.EditionID -Ids @(Get-OptimizationCatalog | ForEach-Object { $_.id } | Select-Object -Unique))
            foreach ($row in $plan) { $row.path = Resolve-UserSettingPath $row.path $user_root.path }
            foreach ($group in @($plan | Group-Object id)) { $items += [pscustomobject]@{ id = $group.Name; state = Get-OptimizationState $group.Group } }
        } finally { Close-UserRegistryRoot $user_root }
        $can_restore = @(Get-OptimizationJournal ([Environment]::GetFolderPath([Environment+SpecialFolder]::CommonApplicationData))).Count -gt 0
    }
    $support = [pscustomobject]@{ state = 'met'; reasons = @() }
    if ($build -lt 22000) { $support = Get-MicrosoftSupport }
    return [pscustomobject]@{
        windows_11 = ($build -ge 22000); build = $build; edition = $cv.EditionID; base_culture = $culture
        activated = $activated; encrypted = $encrypted; support = $support.state; support_reasons = @($support.reasons)
        free_bytes = $free; needed_bytes = 45GB; blockers = @($blockers); optimizations = @($items); can_restore = $can_restore
    }
}

# Windows' own temporary data only. Never the recycle bin, the downloads folder or a previous Windows.
function Get-CleanupHandler([string]$Root = 'HKLM:/SOFTWARE/Microsoft/Windows/CurrentVersion/Explorer/VolumeCaches') {
    $allowed = @('Temporary Files', 'Temporary Setup Files', 'Update Cleanup', 'Delivery Optimization Files', 'Windows Error Reporting Files', 'Downloaded Program Files', 'Upgrade Discarded Files')
    return @(Get-ChildItem -LiteralPath $Root -ErrorAction Stop | Where-Object { $_.PSChildName -in $allowed } | ForEach-Object { $_.PSPath })
}

function Invoke-SafeCleanup {
    $drive = New-Object IO.DriveInfo([IO.Path]::GetPathRoot($env:SystemRoot))
    $before = $drive.AvailableFreeSpace
    $marked = @()
    try {
        foreach ($handler in @(Get-CleanupHandler)) {
            $marked += $handler
            $null = New-ItemProperty -LiteralPath $handler -Name 'StateFlags0562' -Value 2 -PropertyType DWord -Force -ErrorAction Stop
        }
        $process = Invoke-RecordedProcess 'disk_cleanup' (Join-Path $env:SystemRoot 'System32/cleanmgr.exe') '/sagerun:562' 1800
        if ($process.exit_code -ne 0) { throw [InvalidOperationException]::new("Disk cleanup ended with $($process.exit_hex).") }
    } finally {
        foreach ($handler in $marked) { try { Remove-ItemProperty -LiteralPath $handler -Name 'StateFlags0562' -ErrorAction Stop } catch { Add-CleanupError $_ 'cleanup_flag' } }
    }
    return [pscustomobject]@{ freed_bytes = [Math]::Max(0L, $drive.AvailableFreeSpace - $before); free_bytes = $drive.AvailableFreeSpace }
}

function Invoke-Restart([string]$UserSid) {
    Register-Continuation $UserSid
    $process = Invoke-RecordedProcess 'restart' (Join-Path $env:SystemRoot 'System32/shutdown.exe') '/r /t 5'
    if ($process.exit_code -ne 0) { throw [InvalidOperationException]::new("The restart was refused: $($process.exit_hex).") }
    return [pscustomobject]@{ status = 'restarting' }
}

function Invoke-Optimize([string]$UserSid, $Ids) {
    $cv = Get-ItemProperty 'HKLM:/SOFTWARE/Microsoft/Windows NT/CurrentVersion' -ErrorAction Stop
    if ([int]$cv.CurrentBuildNumber -lt 22000) { throw (Add-FailureCode ([InvalidOperationException]::new('The settings need Windows 11.')) 'upgrade.system.not_windows_11') }
    Open-RegistryJournal (Join-Path $script:run_directory 'registry_backup.json')
    $null = Invoke-DefaultOptimization (Get-HardwareProfile) $UserSid $cv.EditionID $Ids
    return [pscustomobject]@{ settings = @($script:run_state.settings | Select-Object id, status) }
}

function Invoke-RestoreAll([string]$UserSid, [string]$Root) {
    $user_root = Get-UserRegistryRoot $UserSid
    $results = @()
    try {
        foreach ($journal in @(Get-OptimizationJournal $Root)) {
            Open-RegistryJournal $journal.path -RequireExisting -ExpectedRunId $journal.run_id
            $results += @(Restore-RegistryJournal -Group 'optimization')
        }
    } finally { Close-UserRegistryRoot $user_root }
    $kept = @($results | Where-Object { $_.status -ne 'restored' })
    $script:run_state.data = [pscustomobject]@{ restored = @($results).Count - $kept.Count; kept = @($kept | ForEach-Object { $_.id }) }
    if ($kept.Count -gt 0) { throw (Add-FailureCode ([InvalidOperationException]::new('Some values changed after this tool wrote them and stay as they are: ' + ($kept.id -join ', '))) 'upgrade.settings.restore_conflict') }
    return $script:run_state.data
}

function Get-RunOutcome([string]$Directory, [int]$Build) {
    if ([IO.File]::Exists((Join-Path $Directory 'rollback_result.json')) -and $Build -lt 22000) { return 'returned' }
    if ($Build -lt 22000) { return 'unfinished' }
    $path = Join-Path $Directory 'post_upgrade_result.json'
    if ([IO.File]::Exists($path) -and (Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json).status -eq 'completed') { return 'upgraded' }
    return 'upgraded_settings_open'
}

function Get-WayBackDay {
    $days = Read-Optional 'way_back' {
        $process = Invoke-RecordedProcess 'way_back' (Join-Path $env:SystemRoot 'System32/dism.exe') '/English /Online /Get-OSUninstallWindow'
        $match = [regex]::Match([IO.File]::ReadAllText($process.stdout), '(?i)Uninstall Window\s*:\s*(\d+)')
        if ($process.exit_code -ne 0 -or !$match.Success) { throw [InvalidOperationException]::new("No rollback time is known: $($process.exit_hex).") }
        [int]$match.Groups[1].Value
    }
    return $days
}

function Add-DisplayLanguage([string]$Culture, [string]$UserSid) {
    try {
        Import-Module LanguagePackManagement -ErrorAction Stop
        if (@(Get-InstalledLanguage -ErrorAction Stop | Where-Object { $_.LanguageId -ieq $Culture -and $_.LanguagePacks -ne 'None' }).Count -eq 0) {
            $null = Install-Language -Language $Culture -ErrorAction Stop
        }
        Set-SystemPreferredUILanguage -Language $Culture -ErrorAction Stop
        $user_root = Get-UserRegistryRoot $UserSid
        try {
            $plan = [pscustomobject]@{ id = 'display_language'; path = $user_root.path + '/Control Panel/Desktop'; name = 'PreferredUILanguages'; kind = 'MultiString'; value = @($Culture); reason = 'The user chose this language before the upgrade.'; applicability = 'applicable' }
            $null = Set-RecordedRegistryValue $plan 'language'
        } finally { Close-UserRegistryRoot $user_root }
    } catch { throw (Add-FailureCode ([InvalidOperationException]::new("Windows did not add $Culture.", $_.Exception)) 'upgrade.language.install_failed') }
}

function Invoke-Finish([string]$Directory, [string]$UserSid) {
    $config = Get-Content -LiteralPath (Join-Path $Directory 'upgrade_config.json') -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($config.run_id -cne [IO.Path]::GetFileName($Directory) -or $config.target_user_sid -cne $UserSid) { throw [IO.InvalidDataException]::new('The upgrade belongs to another run or user.') }
    $build = [int](Get-ItemProperty 'HKLM:/SOFTWARE/Microsoft/Windows NT/CurrentVersion' -ErrorAction Stop).CurrentBuildNumber
    $outcome = Get-RunOutcome $Directory $build
    $language = Get-DisplayLanguagePlan $config.target_culture $config.display_culture $config.target_edition
    $data = [pscustomobject]@{ outcome = $outcome; release = $config.target_release; display_culture = $language.display_culture; language_added = $false; way_back_days = $null }
    $script:run_state.data = $data
    if ($outcome -like 'upgraded*') {
        $data.way_back_days = Get-WayBackDay
        if ($language.add_language) {
            Open-RegistryJournal (Join-Path $script:run_directory 'registry_backup.json')
            $null = Invoke-UpgradeStep 'add_language' "Adding the display language $($language.display_culture)." { Add-DisplayLanguage $language.display_culture $UserSid }
            $data.language_added = $true
        }
    }
    # The image is 7 GB and has no more use; logs and journal stay for a later put-back.
    $iso = Join-Path $Directory 'windows11_official_x64.iso'
    if ($outcome -ne 'unfinished' -and [IO.File]::Exists($iso)) { try { [IO.File]::Delete($iso) } catch { Add-CleanupError $_ 'delete_iso' } }
    Unregister-Continuation
    return $data
}

if (!$LibraryOnly) {
    $guard = $null; $acquired = $false; $initialized = $false; $exit_code = 1
    try {
        $program_data = [Environment]::GetFolderPath([Environment+SpecialFolder]::CommonApplicationData)
        $directory = Join-Path $program_data (Assert-RunIdentifier ([IO.Path]::GetFileName($RunDirectory.TrimEnd('\', '/'))))
        if ([IO.Path]::GetFullPath($RunDirectory).TrimEnd('\', '/') -ine $directory) { throw [ArgumentException]::new('The run directory must lie directly under ProgramData.') }
        Initialize-RunState $directory $Action 'assistant_result.json'
        $initialized = $true
        $guard = New-Object Threading.Mutex($false, 'Global\onestep_upgrade_worker')
        try { $acquired = $guard.WaitOne(0) } catch [Threading.AbandonedMutexException] { $acquired = $true; Add-CleanupError $_ 'abandoned_worker_mutex' }
        if (!$acquired) { throw (Add-FailureCode ([InvalidOperationException]::new('Another task is running.')) 'upgrade.task.already_running') }
        # Invoke-UpgradeStep has its own $Action, which the script block would see instead.
        $job = $Action
        $value = Invoke-UpgradeStep $job "Running: $job" {
            switch ($job) {
                'check' { Invoke-Check $TargetUserSid }
                'clean' { Invoke-SafeCleanup }
                'restart' { Invoke-Restart $TargetUserSid }
                'optimize' {
                    [string[]]$ids = @(if ($OptimizationIds -eq 'default') { Get-DefaultOptimizationId } else { $OptimizationIds -split ',' | Where-Object { $_ } })
                    Invoke-Optimize $TargetUserSid $ids
                }
                'restore' { Invoke-RestoreAll $TargetUserSid $program_data }
                'finish' { Invoke-Finish (Join-Path $program_data (Assert-RunIdentifier $SourceRun)) $TargetUserSid }
            }
        }
        $script:run_state.data = $value
        $script:run_state.ok = $true; $script:run_state.status = 'completed'
        $exit_code = 0
    } catch {
        if ($initialized) { Write-RunFailure $_; $exit_code = Get-ClassExitCode (Get-FailureEntry $script:run_state.code).class }
        else { [Console]::Error.WriteLine((Protect-DiagnosticText $_.Exception.ToString())) }
    } finally {
        if ($null -ne $guard) { if ($acquired) { $guard.ReleaseMutex() }; $guard.Dispose() }
        if ($initialized) { Write-RunState }
    }
    exit $exit_code
}
