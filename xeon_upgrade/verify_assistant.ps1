# Checks the small jobs around the upgrade. Settings are applied and put back in a registry hive made for this check;
# nothing reads or writes the settings of this computer, and no task is registered. Needs an administrator for the hive.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/assistant.ps1" -LibraryOnly
$script:passed = 0
function Assert-That([bool]$Condition, [string]$Message) { if (!$Condition) { throw $Message }; $script:passed++ }
function Get-Code([scriptblock]$Action) { try { $null = & $Action } catch { return Get-FailureCode $_ 'test' }; throw 'An expected failure did not occur.' }

# Every code in the scripts is registered, and every registered class has an exit code.
$registered = @(Import-Csv -LiteralPath (Join-Path $PSScriptRoot 'error_codes.csv') -Encoding UTF8)
foreach ($entry in $registered) { Assert-That ($null -ne (Get-ClassExitCode $entry.class) -and $entry.kind -in @('fault', 'negative')) "Bad class or kind: $($entry.code)" }
foreach ($file in @('assistant.ps1', 'upgrade_worker.ps1', 'post_upgrade.ps1', 'upgrade_diagnostics.ps1')) {
    $used = @([regex]::Matches([IO.File]::ReadAllText((Join-Path $PSScriptRoot $file)), "'(upgrade\.[a-z_]+\.[a-z_0-9]+)'") | ForEach-Object { $_.Groups[1].Value } | Select-Object -Unique)
    foreach ($code in $used) { Assert-That ($code -cin $registered.code) "$file uses the unregistered code $code" }
}

Assert-That ((Get-SupportState $true $true @() $true).state -eq 'met') 'A supported computer was not recognised.'
Assert-That ((Get-SupportState $true $true @() $false).state -eq 'unknown') 'Missing evidence became a verdict.'
Assert-That ((Get-SupportState $null $null @() $true).state -eq 'unknown') 'Unread values became a verdict.'
Assert-That ((Get-SupportState $true $true @('CpuFms') $false).state -eq 'unmet') 'The block named by Microsoft was ignored.'
Assert-That ((Get-SupportState $false $true @('None') $true).state -eq 'unmet') 'A missing TPM 2.0 was ignored.'

$sid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
$run = 'onestep_upgrade_' + ('a' * 32)
$task = Get-ContinuationTask 'C:\Program Files\OneStep Upgrade\onestep_upgrade.exe' $sid $run
Assert-That ($task.Actions[0].Arguments -ceq "--finish $run --user-sid $sid" -and $task.Actions[0].Execute -ceq '"C:\Program Files\OneStep Upgrade\onestep_upgrade.exe"') 'The continuation starts something else.'
Assert-That ($task.Principal.RunLevel -eq 'Highest' -and $task.Triggers.Count -eq 1 -and !$task.Settings.StopIfGoingOnBatteries) 'The continuation has wrong conditions.'
foreach ($bad in @({ Get-ContinuationTask 'x.exe' $sid }, { Get-ContinuationTask 'C:\a.exe' 'S-1-5-18' }, { Get-ContinuationTask 'C:\a.exe' $sid '..' })) { Assert-That ((Get-Code $bad) -eq 'upgrade.internal.unexpected') 'A bad continuation was accepted.' }

# The task list is a stand-in: only the decision is checked.
$script:removed = 0; $script:fake_arguments = "--user-sid $sid"
function Get-ScheduledTask { [CmdletBinding()] param($TaskName) return [pscustomobject]@{ Actions = @([pscustomobject]@{ Arguments = $script:fake_arguments }) } }
function Unregister-ScheduledTask { [CmdletBinding(SupportsShouldProcess = $true)] param($TaskName) $script:removed++ }
Unregister-Continuation -ResumeOnly; Assert-That ($script:removed -eq 1) 'The program would open at every sign-in.'
$script:fake_arguments = "--finish $run --user-sid $sid"
Unregister-Continuation -ResumeOnly; Assert-That ($script:removed -eq 1) 'A check removed the end of an upgrade.'
Unregister-Continuation; Assert-That ($script:removed -eq 2) 'The finished upgrade kept its task.'

$handlers = @(Get-CleanupHandler | ForEach-Object { ($_ -split '\\')[-1] })
Assert-That ($handlers -contains 'Temporary Files') 'The safe cleaning finds no handler.'
Assert-That (@($handlers | Where-Object { $_ -match 'Recycle|Downloads|Previous Installations' }).Count -eq 0) 'The cleaning would touch files of the user.'

$root = Join-Path ([IO.Path]::GetTempPath()) ('onestep_assistant_' + [Guid]::NewGuid().ToString('N'))
$mount = 'onestep_test_' + [Guid]::NewGuid().ToString('N')
$null = [IO.Directory]::CreateDirectory($root)
$loaded = $false
try {
    # Outcome after the restart
    foreach ($case in @(@('', 19045, 'unfinished'), @('rollback', 19045, 'returned'), @('completed', 26200, 'upgraded'), @('failed', 26200, 'upgraded_settings_open'))) {
        $folder = Join-Path $root ([Guid]::NewGuid().ToString('N')); $null = [IO.Directory]::CreateDirectory($folder)
        if ($case[0] -eq 'rollback') { [IO.File]::WriteAllText("$folder/rollback_result.json", '{}') }
        elseif ($case[0]) { [IO.File]::WriteAllText("$folder/post_upgrade_result.json", '{"status":"' + $case[0] + '"}') }
        Assert-That ((Get-RunOutcome $folder $case[1]) -eq $case[2]) "Wrong outcome for $($case -join '/')."
    }

    # A private hive stands for both HKLM and the user hive.
    $null = & reg.exe load "HKU\$mount" (Join-Path $root 'test_hive.dat') 2>&1
    if ($LASTEXITCODE -ne 0) { throw 'The test hive could not be loaded; run this check as administrator.' }
    $loaded = $true
    $user = 'Registry::HKEY_USERS/TEST-USER'
    $script:user_hive_map['HKLM:'] = "Registry::HKEY_USERS/$mount/machine"
    $script:user_hive_map[$user] = "Registry::HKEY_USERS/$mount/user"
    function Get-UserRegistryRoot([string]$Sid) { return [pscustomobject]@{ path = $user; mount_name = $null; sid = $Sid } }
    $hardware = [pscustomobject]@{ memory_bytes = 4GB; physical_cores = 2; has_battery = $false; modern_standby = $false }
    function Assert-HardwareProfile($Hardware) { return $Hardware }
    function New-TestRun { $name = 'onestep_upgrade_' + [Guid]::NewGuid().ToString('N'); $null = [IO.Directory]::CreateDirectory((Join-Path $root $name)); Initialize-RunState (Join-Path $root $name) 'optimize' 'assistant_result.json'; Open-RegistryJournal (Join-Path $root "$name/registry_backup.json") }
    $all = @(Get-OptimizationCatalog | ForEach-Object { $_.id } | Select-Object -Unique)
    $rows = @(Get-OptimizationPlan $hardware 'Professional' $all)
    foreach ($row in $rows) { $row.path = Resolve-UserSettingPath $row.path $user }
    # One value exists before with another type and value; the rest is absent.
    $kept = @($rows | Where-Object { $_.name -eq 'MinAnimate' })[0]
    Set-RegistryValueState $kept.path $kept.name ([pscustomobject]@{ exists = $true; kind = 'String'; value = '1' })
    $before = @($rows | ForEach-Object { Get-RegistryValueState $_.path $_.name | ConvertTo-Json -Compress })
    foreach ($group in @($rows | Group-Object id)) { Assert-That ((Get-OptimizationState $group.Group) -eq 'off') "$($group.Name) looks applied before it is." }

    New-TestRun; $null = Invoke-DefaultOptimization $hardware $sid 'Professional' @('suggestions', 'animations')
    New-TestRun; $null = Invoke-DefaultOptimization $hardware $sid 'Professional' $all
    foreach ($group in @($rows | Group-Object id)) { Assert-That ((Get-OptimizationState $group.Group) -eq 'on') "$($group.Name) was not applied." }
    Assert-That (@(Get-OptimizationJournal $root).Count -eq 2) 'The two runs did not keep two journals.'

    New-TestRun; $done = Invoke-RestoreAll $sid $root
    $after = @($rows | ForEach-Object { Get-RegistryValueState $_.path $_.name | ConvertTo-Json -Compress })
    Assert-That (($before -join "`n") -ceq ($after -join "`n") -and $done.restored -eq $rows.Count) 'Putting back did not give the exact former values.'
    Assert-That (@(Get-OptimizationJournal $root).Count -eq 0) 'A finished put-back would run again.'

    # A value the user changed later stays, and the result says so.
    New-TestRun; $null = Invoke-DefaultOptimization $hardware $sid 'Professional' @('edge_preload')
    $changed = @($rows | Where-Object { $_.name -eq 'StartupBoostEnabled' })[0]
    Set-RegistryValueState $changed.path $changed.name ([pscustomobject]@{ exists = $true; kind = 'DWord'; value = 1 })
    New-TestRun
    Assert-That ((Get-Code { Invoke-RestoreAll $sid $root }) -eq 'upgrade.settings.restore_conflict') 'A conflict got no code.'
    Assert-That ((Get-RegistryValueState $changed.path $changed.name).value -eq 1 -and $script:run_state.data.restored -eq 1) 'A later change of the user was overwritten.'

    # The rollback hook puts back exactly what this run wrote before Setup.
    New-TestRun
    foreach ($plan in @(@('HKLM:/SYSTEM/Setup/MoSetup', 'AllowUpgradesWithUnsupportedTPMOrCPU'), @('HKLM:/SYSTEM/Setup/LabConfig', 'BypassTPMCheck'))) {
        $null = Set-RecordedRegistryValue ([pscustomobject]@{ id = $plan[1]; path = $plan[0]; name = $plan[1]; kind = 'DWord'; value = 1; reason = 'test'; applicability = 'applicable' }) 'compatibility'
    }
    Assert-That ((Get-RegistryValueState 'HKLM:/SYSTEM/Setup/MoSetup' 'AllowUpgradesWithUnsupportedTPMOrCPU').value -eq 1) 'The compatibility value was not written.'
    $null = Restore-RegistryJournal
    Assert-That (!(Get-RegistryValueState 'HKLM:/SYSTEM/Setup/MoSetup' 'AllowUpgradesWithUnsupportedTPMOrCPU').exists -and !(Get-RegistryValueState 'HKLM:/SYSTEM/Setup/LabConfig' 'BypassTPMCheck').exists) 'The rollback left a compatibility value.'
    "PASS: $script:passed assistant checks; settings were written only to a private test hive."
} finally {
    [GC]::Collect(); [GC]::WaitForPendingFinalizers()
    if ($loaded) { $null = & reg.exe unload "HKU\$mount"; if ($LASTEXITCODE -ne 0) { throw "The test hive HKU\$mount is still loaded." } }
    $item = Get-Item -LiteralPath $root
    if (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { throw 'The test directory became a link.' }
    [IO.Directory]::Delete($root, $true)
}
