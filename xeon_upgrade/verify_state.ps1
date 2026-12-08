# Portable fault-injection checks. Registry mutations are confined to an in-memory fake provider.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/upgrade_diagnostics.ps1"
. "$PSScriptRoot/system_settings.ps1"

$script:state_checks = 0
$script:state_fixture_root = Join-Path ([IO.Path]::GetTempPath()) ('flyoobe_state_' + [Guid]::NewGuid().ToString('N'))
$null = [IO.Directory]::CreateDirectory($script:state_fixture_root)
$saved_console_error = [Console]::Error
$captured_error = New-Object IO.StringWriter
$saved_functions = @{}
foreach ($function_name in @('Write-AtomicJson', 'Test-Path', 'Get-Item', 'New-Item', 'New-ItemProperty', 'Remove-ItemProperty')) {
    $function_item = Microsoft.PowerShell.Management\Get-Item -LiteralPath ('Function:' + $function_name) -ErrorAction SilentlyContinue
    $saved_functions[$function_name] = $(if ($null -eq $function_item) { $null } else { $function_item.ScriptBlock })
}
$script:original_atomic_writer = $saved_functions['Write-AtomicJson']

function Assert-StateCondition([bool]$Condition, [string]$Message) {
    if (!$Condition) { throw [InvalidOperationException]::new($Message) }
    $script:state_checks++
}

function Get-StateFailure([scriptblock]$Action, [string]$Context) {
    $caught = $null
    try { $null = & $Action } catch { $caught = $_ }
    Assert-StateCondition ($null -ne $caught -and $caught.Exception.Message -like "*$Context*") "Expected a failure containing '$Context'."
    return $caught
}

function Initialize-StateFixture([string]$Name) {
    $script:fixture_directory = Join-Path $script:state_fixture_root $Name
    $null = [IO.Directory]::CreateDirectory($script:fixture_directory)
    $script:atomic_failure_path = ''
    $script:fake_registry = @{}
    $script:fake_writes = @()
    $script:fake_write_failure = $false
    $script:fake_drop_writes = $false
    $script:fake_read_failure = $false
    $script:fake_dispose_failure = $false
    $script:require_prepared_journal = $false
    $script:registry_read_options = @()
    Initialize-RunState $script:fixture_directory 'verification'
    Open-RegistryJournal (Join-Path $script:fixture_directory 'registry_journal.json')
}

function Get-TestPlan([string]$Id = 'fixture_setting', [string]$Kind = 'String', $Value = 'desired_value') {
    return [pscustomobject]@{
        id = $Id; path = 'mock_registry:/settings'; name = $Id; scope = 'user'
        kind = $Kind; value = $Value; applicability = 'applicable'; reason = 'Fault-injection fixture.'
    }
}

try {
    [Console]::SetError($captured_error)

    # Delegate normal JSON I/O to the real implementation; injected failures are inspected below.
    function Write-AtomicJson([string]$Path, $Value) {
        if ($script:atomic_failure_path -and $Path -ceq $script:atomic_failure_path) {
            throw [IO.IOException]::new('injected_diagnostic_disk_failure')
        }
        return & $script:original_atomic_writer $Path $Value
    }

    function Test-Path {
        [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidOverwritingBuiltInCmdlets', '', Justification = 'Isolated provider mock; nonfixture reads delegate to the real cmdlet and the function is restored in finally.')]
        [CmdletBinding()]
        param([string]$LiteralPath, [string]$Path, [string]$PathType)
        $target = $(if ($LiteralPath) { $LiteralPath } else { $Path })
        if ($target.StartsWith('mock_registry:/')) { return $script:fake_registry.ContainsKey($target) }
        return Microsoft.PowerShell.Management\Test-Path @PSBoundParameters
    }

    function Get-Item {
        [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidOverwritingBuiltInCmdlets', '', Justification = 'Isolated provider mock; nonfixture reads delegate to the real cmdlet and the function is restored in finally.')]
        [CmdletBinding()]
        param([string]$LiteralPath)
        if (!$LiteralPath.StartsWith('mock_registry:/')) {
            return Microsoft.PowerShell.Management\Get-Item @PSBoundParameters
        }
        if (!$script:fake_registry.ContainsKey($LiteralPath)) { throw [IO.IOException]::new('fake registry key is absent') }
        $key = [pscustomobject]@{ values = $script:fake_registry[$LiteralPath]; disposed = $false }
        $key | Add-Member -MemberType ScriptMethod -Name GetValueNames -Value {
            return [string[]]@($this.values.Keys)
        }
        $key | Add-Member -MemberType ScriptMethod -Name GetValue -Value {
            param($Name, $DefaultValue, $Options)
            $script:registry_read_options += $Options
            if ($script:fake_read_failure) { throw [IO.IOException]::new('injected_registry_read_failure') }
            if ($Options -ne [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames) {
                throw [InvalidOperationException]::new('Registry snapshot attempted environment expansion.')
            }
            if (!$this.values.ContainsKey($Name)) { return $DefaultValue }
            return $this.values[$Name].value
        }
        $key | Add-Member -MemberType ScriptMethod -Name GetValueKind -Value {
            param($Name)
            return [Enum]::Parse([Microsoft.Win32.RegistryValueKind], $this.values[$Name].kind)
        }
        $key | Add-Member -MemberType ScriptMethod -Name Dispose -Value {
            $this.disposed = $true
            if ($script:fake_dispose_failure) { throw [IO.IOException]::new('injected_registry_dispose_failure') }
        }
        return $key
    }

    function New-Item {
        [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidOverwritingBuiltInCmdlets', '', Justification = 'In-memory provider mock refuses all nonfixture mutations and is restored in finally.')]
        [CmdletBinding(SupportsShouldProcess = $true)]
        param([string]$Path, [switch]$Force)
        if (!$Path.StartsWith('mock_registry:/')) { throw 'Test refused a real registry/filesystem mutation.' }
        if ($PSCmdlet.ShouldProcess($Path, 'Create an in-memory registry fixture')) {
            $script:fake_registry[$Path] = @{}
        }
        return [pscustomobject]@{ path = $Path; force = $Force.IsPresent }
    }

    function New-ItemProperty {
        [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidOverwritingBuiltInCmdlets', '', Justification = 'In-memory provider mock refuses all nonfixture mutations and is restored in finally.')]
        [CmdletBinding(SupportsShouldProcess = $true)]
        param([string]$LiteralPath, [string]$Name, $Value, [string]$PropertyType, [switch]$Force)
        if (!$LiteralPath.StartsWith('mock_registry:/')) { throw 'Test refused a real registry mutation.' }
        if ($PSCmdlet.ShouldProcess($LiteralPath + '/' + $Name, 'Write an in-memory registry fixture')) {
            $persisted = [IO.File]::ReadAllText($script:journal_path) | ConvertFrom-Json
            if ($script:require_prepared_journal) {
                $prepared = @($persisted.entries | Where-Object { $_.path -eq $LiteralPath -and $_.name -eq $Name -and $_.status -eq 'prepared' })
                Assert-StateCondition ($prepared.Count -eq 1) 'Registry mutation occurred before its prepared journal entry was durable.'
            }
            $script:fake_writes += [pscustomobject]@{ path = $LiteralPath; name = $Name; value = $Value; kind = $PropertyType; journal = $persisted; force = $Force.IsPresent }
            if ($script:fake_write_failure) { throw [IO.IOException]::new('injected_registry_write_failure') }
            if (!$script:fake_drop_writes) {
                $script:fake_registry[$LiteralPath][$Name] = [pscustomobject]@{ exists = $true; value = $Value; kind = $PropertyType }
            }
        }
    }

    function Remove-ItemProperty {
        [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidOverwritingBuiltInCmdlets', '', Justification = 'In-memory provider mock refuses all nonfixture mutations and is restored in finally.')]
        [CmdletBinding(SupportsShouldProcess = $true)]
        param([string]$LiteralPath, [string]$Name)
        if (!$LiteralPath.StartsWith('mock_registry:/')) { throw 'Test refused a real registry mutation.' }
        if ($PSCmdlet.ShouldProcess($LiteralPath + '/' + $Name, 'Remove an in-memory registry fixture')) {
            $script:fake_writes += [pscustomobject]@{ path = $LiteralPath; name = $Name; value = $null; kind = $null }
            if ($script:fake_write_failure) { throw [IO.IOException]::new('injected_registry_write_failure') }
            $script:fake_registry[$LiteralPath].Remove($Name)
        }
    }

    Initialize-StateFixture 'atomic_state'
    $initial = [IO.File]::ReadAllText($script:result_path) | ConvertFrom-Json
    Assert-StateCondition ($initial.schema_version -eq 1 -and $initial.run_id -ceq 'atomic_state' -and $initial.status -eq 'running') 'Run state schema, identity or starting status was lost.'
    foreach ($collection in @('cleanup_errors', 'diagnostic_errors', 'steps', 'processes', 'settings')) {
        Assert-StateCondition ($null -ne $initial.$collection -and @($initial.$collection).Count -eq 0) "Initial result collection '$collection' was not an empty array."
    }
    $script:run_state.status = 'checked'
    Write-RunState -Required
    $replaced = [IO.File]::ReadAllText($script:result_path) | ConvertFrom-Json
    Assert-StateCondition ($replaced.status -eq 'checked' -and $replaced.run_id -ceq $initial.run_id) 'Atomic replacement lost the prior run identity.'
    Assert-StateCondition (@([IO.Directory]::GetFiles($script:fixture_directory, '*.tmp')).Count -eq 0) 'Successful atomic persistence left temporary files.'

    $native = [ComponentModel.Win32Exception]::new(5, 'native_access_denied')
    $storage_error = [IO.IOException]::new('storage_read_failed', $native)
    $outer_error = [InvalidOperationException]::new('upgrade_stage_failed', $storage_error)
    $nested_record = Get-StateFailure { throw $outer_error } 'upgrade_stage_failed'
    $detail = ConvertTo-ErrorDetail $nested_record 'image_validation'
    Assert-StateCondition ($detail.operation -eq 'image_validation' -and $detail.hresult -match '^0x[0-9A-F]{8}$') 'Error operation or raw HRESULT was lost.'
    Assert-StateCondition (@($detail.inner | Where-Object { $_.message -eq 'native_access_denied' }).Count -eq 1) 'The innermost native error was lost.'
    Assert-StateCondition ($detail.position -like '*verify_state.ps1*' -and ![string]::IsNullOrWhiteSpace($detail.script_stack)) 'Error source position or PowerShell stack was lost.'
    $synthetic_record = [Management.Automation.ErrorRecord]::new($outer_error, 'synthetic_error', [Management.Automation.ErrorCategory]::InvalidOperation, $null)
    $synthetic_detail = ConvertTo-ErrorDetail $synthetic_record 'synthetic'
    Assert-StateCondition ($synthetic_detail.message -eq 'upgrade_stage_failed') 'A record without InvocationInfo lost its original exception.'
    $aggregate_error = [AggregateException]::new('probe_and_cleanup_failed', [Exception[]]@($storage_error, [IO.IOException]::new('secondary_native_cleanup_failure')))
    $aggregate_record = Get-StateFailure { throw $aggregate_error } 'probe_and_cleanup_failed'
    $aggregate_detail = ConvertTo-ErrorDetail $aggregate_record 'native_probe'
    Assert-StateCondition (@($aggregate_detail.inner | Where-Object { $_.message -eq 'storage_read_failed' }).Count -eq 1 -and @($aggregate_detail.inner | Where-Object { $_.message -eq 'secondary_native_cleanup_failure' }).Count -eq 1) 'AggregateException lost a distinct primary/secondary cause.'
    $redacted = Protect-DiagnosticText 'https://software.download.prss.microsoft.com/file.iso?token=private_token AAAAA-BBBBB-CCCCC-DDDDD-EEEEE'
    Assert-StateCondition ($redacted -notmatch 'private_token|AAAAA-BBBBB' -and $redacted -like '*software.download.prss.microsoft.com/file.iso*') 'Diagnostic redaction lost useful URL context or exposed a secret.'

    Initialize-StateFixture 'primary_with_disk_failure'
    $primary_record = Get-StateFailure {
        Invoke-UpgradeStep 'download' 'Fault injection: failing download.' {
            $script:atomic_failure_path = $script:result_path
            throw [IO.IOException]::new('original_transport_failure')
        } 6>$null
    } 'original_transport_failure'
    Write-RunFailure $primary_record 6>$null
    $cleanup_record = Get-StateFailure { throw [IO.IOException]::new('secondary_cleanup_failure') } 'secondary_cleanup_failure'
    Add-CleanupError $cleanup_record 'restore_fixture'
    Assert-StateCondition ($script:run_state.primary_error.message -eq 'original_transport_failure') 'Diagnostic or cleanup failure replaced the primary failure.'
    Assert-StateCondition (@($script:run_state.diagnostic_errors).Count -ge 2 -and @($script:run_state.cleanup_errors).Count -eq 1) 'Secondary persistence/cleanup failures were not retained separately.'
    Assert-StateCondition ($captured_error.ToString() -like '*original_transport_failure*' -and $captured_error.ToString() -like '*injected_diagnostic_disk_failure*') 'Stderr did not retain both root cause and diagnostic-storage failure.'
    $script:atomic_failure_path = ''
    Write-RunState -Required
    $recovered = [IO.File]::ReadAllText($script:result_path) | ConvertFrom-Json
    Assert-StateCondition ($recovered.status -eq 'failed' -and $recovered.primary_error.message -eq 'original_transport_failure' -and @($recovered.cleanup_errors).Count -eq 1) 'Recovered JSON lost failure status or error arrays.'

    Initialize-StateFixture 'journal_identity'
    $foreign_journal = Join-Path $script:fixture_directory 'foreign_journal.json'
    $null = Write-AtomicJson $foreign_journal ([pscustomobject]@{ schema_version = 1; run_id = 'someone_else'; entries = @() })
    $null = Get-StateFailure { Open-RegistryJournal $foreign_journal } 'different run or schema'
    Assert-StateCondition ($script:fake_writes.Count -eq 0) 'A foreign journal caused a registry mutation.'

    Initialize-StateFixture 'required_journal_missing'
    $missing_journal = Join-Path $script:fixture_directory 'missing_original_journal.json'
    $null = Get-StateFailure { Open-RegistryJournal $missing_journal -RequireExisting } 'original registry journal is missing'
    Assert-StateCondition (!$script:journal_ready -and ![IO.File]::Exists($missing_journal) -and $script:fake_writes.Count -eq 0) 'Missing restoration evidence was replaced by an empty journal or permitted a mutation.'

    Initialize-StateFixture 'unsupported_original_kind'
    $plan = Get-TestPlan
    $script:fake_registry[$plan.path] = @{
        fixture_setting = [pscustomobject]@{ exists = $true; kind = 'None'; value = [byte[]](5, 10, 15) }
    }
    $null = Get-StateFailure { Set-RecordedRegistryValue $plan 'preferences' } 'original registry kind cannot be restored exactly'
    Assert-StateCondition ($script:fake_writes.Count -eq 0 -and @($script:registry_journal.entries).Count -eq 0 -and $script:run_state.settings[0].status -eq 'failed') 'An unsupported original value kind was overwritten or reported as applied.'
    $preserved_raw = Get-RegistryValueState $plan.path $plan.name
    Assert-StateCondition ($preserved_raw.kind -eq 'None' -and ([byte[]]$preserved_raw.value -join ',') -ceq '5,10,15') 'Refusing an unsupported registry kind changed its original bytes.'

    Initialize-StateFixture 'whatif_no_mutation'
    $plan = Get-TestPlan
    $journal_before_whatif = [IO.File]::ReadAllText($script:journal_path)
    $whatif_result = Set-RecordedRegistryValue $plan 'preferences' -WhatIf 6>$null
    Assert-StateCondition ($whatif_result.status -eq 'skipped_by_request' -and $script:fake_writes.Count -eq 0 -and $script:fake_registry.Count -eq 0) 'WhatIf performed a journaled registry mutation.'
    Assert-StateCondition ([IO.File]::ReadAllText($script:journal_path) -ceq $journal_before_whatif) 'WhatIf changed the durable original-value journal.'
    Set-RegistryValueState $plan.path $plan.name ([pscustomobject]@{ exists = $true; kind = 'String'; value = 'not_applied' }) -WhatIf 6>$null
    Assert-StateCondition ($script:fake_writes.Count -eq 0 -and $script:fake_registry.Count -eq 0) 'Direct state restoration ignored WhatIf.'

    Initialize-StateFixture 'expand_string_roundtrip'
    $plan = Get-TestPlan
    $original_literal = '%SystemRoot%\original\%TEMP%'
    $script:fake_registry[$plan.path] = @{
        fixture_setting = [pscustomobject]@{ exists = $true; kind = 'ExpandString'; value = $original_literal }
    }
    $script:require_prepared_journal = $true
    $applied = Set-RecordedRegistryValue $plan 'preferences'
    Assert-StateCondition ($applied.status -eq 'applied' -and $script:fake_writes.Count -eq 1) 'Recorded registry application did not report an actual write.'
    $snapshot_before_write = $script:fake_writes[0].journal.entries[0].original
    Assert-StateCondition ($snapshot_before_write.kind -eq 'ExpandString' -and $snapshot_before_write.value -ceq $original_literal) 'Write-ahead snapshot changed the original type or expanded environment references.'
    Assert-StateCondition (@($script:registry_read_options | Where-Object { $_ -ne [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames }).Count -eq 0) 'A registry read expanded an original value.'
    $script:require_prepared_journal = $false
    Open-RegistryJournal $script:journal_path
    $restored = @(Restore-RegistryJournal 'preferences')
    $roundtrip = Get-RegistryValueState $plan.path $plan.name
    Assert-StateCondition ($restored.Count -eq 1 -and $restored[0].status -eq 'restored' -and $roundtrip.kind -eq 'ExpandString' -and $roundtrip.value -ceq $original_literal) 'ExpandString did not survive application and rollback exactly.'
    $restore_write_count = $script:fake_writes.Count
    $null = Restore-RegistryJournal 'preferences'
    Assert-StateCondition ($script:fake_writes.Count -eq $restore_write_count) 'Repeated restore unnecessarily overwrote an already restored value.'

    Initialize-StateFixture 'read_and_dispose_failure'
    $plan = Get-TestPlan
    $script:fake_registry[$plan.path] = @{
        fixture_setting = [pscustomobject]@{ exists = $true; kind = 'String'; value = 'existing_value' }
    }
    $script:fake_read_failure = $true
    $script:fake_dispose_failure = $true
    $read_record = Get-StateFailure { Get-RegistryValueState $plan.path $plan.name } 'injected_registry_read_failure'
    $read_detail = ConvertTo-ErrorDetail $read_record 'read_registry_fixture'
    $read_evidence = $read_detail.exception_text + ($script:run_state | ConvertTo-Json -Depth 32 -Compress)
    Assert-StateCondition ($read_evidence -like '*injected_registry_read_failure*' -and $read_evidence -like '*injected_registry_dispose_failure*') 'Registry disposal masked or erased the original read failure.'

    Initialize-StateFixture 'no_journal_no_write'
    $plan = Get-TestPlan
    $script:atomic_failure_path = $script:journal_path
    $null = Get-StateFailure { Set-RecordedRegistryValue $plan 'preferences' } 'injected_diagnostic_disk_failure'
    Assert-StateCondition ($script:fake_writes.Count -eq 0 -and $script:fake_registry.Count -eq 0) 'A registry mutation occurred after write-ahead persistence failed.'
    Assert-StateCondition ($script:run_state.settings[0].status -eq 'failed') 'Failed journal persistence was mislabeled as not applicable.'

    Initialize-StateFixture 'readback_failure'
    $plan = Get-TestPlan
    $script:fake_drop_writes = $true
    $null = Get-StateFailure { Set-RecordedRegistryValue $plan 'preferences' } 'Registry read-back mismatch'
    Assert-StateCondition ($script:run_state.settings[0].status -eq 'failed' -and $script:registry_journal.entries[0].status -eq 'prepared') 'A failed write verification was reported as applied.'
    $script:fake_drop_writes = $false
    $missing_value = Get-RegistryValueState $plan.path $plan.name
    Assert-StateCondition (!$missing_value.exists) 'Readback failure fixture unexpectedly changed the value.'

    Initialize-StateFixture 'external_change_preserved'
    $plan = Get-TestPlan
    $null = Set-RecordedRegistryValue $plan 'preferences'
    $primary_record = Get-StateFailure { throw [IO.IOException]::new('original_upgrade_failure') } 'original_upgrade_failure'
    Write-RunFailure $primary_record 6>$null
    $script:fake_registry[$plan.path][$plan.name] = [pscustomobject]@{ exists = $true; kind = 'String'; value = 'external_change' }
    $write_count_before_conflict = $script:fake_writes.Count
    $conflict = @(Restore-RegistryJournal 'preferences')
    $preserved_value = Get-RegistryValueState $plan.path $plan.name
    Assert-StateCondition ($preserved_value.value -eq 'external_change' -and $script:fake_writes.Count -eq $write_count_before_conflict) 'Rollback overwrote a later external change.'
    Assert-StateCondition ($conflict[0].status -eq 'restore_failed' -and $script:registry_journal.entries[0].status -eq 'conflict') 'External-change conflict was not reported.'
    Assert-StateCondition ($script:run_state.primary_error.message -eq 'original_upgrade_failure' -and @($script:run_state.cleanup_errors).Count -eq 1) 'A rollback conflict replaced the upgrade root cause.'

    Initialize-StateFixture 'restore_retry'
    $plan = Get-TestPlan
    $null = Set-RecordedRegistryValue $plan 'preferences'
    $primary_record = Get-StateFailure { throw [IO.IOException]::new('original_install_failure') } 'original_install_failure'
    Write-RunFailure $primary_record 6>$null
    $script:fake_write_failure = $true
    $failed_restore = @(Restore-RegistryJournal 'preferences')
    Assert-StateCondition ($failed_restore[0].status -eq 'restore_failed' -and $script:run_state.primary_error.message -eq 'original_install_failure') 'Restore write failure replaced the original installation failure.'
    $script:fake_write_failure = $false
    $successful_retry = @(Restore-RegistryJournal 'preferences')
    Assert-StateCondition ($successful_retry[0].status -eq 'restored' -and !(Get-RegistryValueState $plan.path $plan.name).exists) 'A recoverable restore could not retry to its original absent state.'
    Assert-StateCondition (@($script:run_state.cleanup_errors).Count -eq 1) 'Successful retry erased the earlier restore failure evidence.'

    Initialize-StateFixture 'already_satisfied'
    $plan = Get-TestPlan 'already_set' 'DWord' 1
    $script:fake_registry[$plan.path] = @{
        already_set = [pscustomobject]@{ exists = $true; kind = 'DWord'; value = 1 }
    }
    $unchanged = Set-RecordedRegistryValue $plan 'preferences'
    Assert-StateCondition ($unchanged.status -eq 'already_satisfied' -and $script:fake_writes.Count -eq 0 -and @($script:registry_journal.entries).Count -eq 0) 'An already satisfied preference was rewritten or journaled as a mutation.'
    $plan = Get-TestPlan 'hardware_skip'
    $plan.applicability = 'not_applicable'
    $skipped = Set-RecordedRegistryValue $plan 'preferences'
    Assert-StateCondition ($skipped.status -eq 'not_applicable' -and $script:fake_writes.Count -eq 0) 'A nonapplicable hardware preference was mutated.'

    $user_root = 'Registry::HKEY_USERS/S-1-5-21-100-200-300-1001'
    Assert-StateCondition ((Resolve-UserSettingPath 'HKCU:/Software/Example' $user_root) -ceq ($user_root + '/Software/Example')) 'User settings did not target the originating account hive.'
    Assert-StateCondition ((Resolve-UserSettingPath 'HKLM:/Software/Example' $user_root) -ceq 'HKLM:/Software/Example') 'Machine setting path was redirected into a user hive.'
} finally {
    [Console]::SetError($saved_console_error)
    foreach ($function_name in $saved_functions.Keys) {
        if ($null -eq $saved_functions[$function_name]) {
            Microsoft.PowerShell.Management\Remove-Item -LiteralPath ('Function:' + $function_name) -ErrorAction Stop
        } else {
            Microsoft.PowerShell.Management\Set-Item -LiteralPath ('Function:' + $function_name) -Value $saved_functions[$function_name] -ErrorAction Stop
        }
    }
    $captured_error.Dispose()
    [IO.Directory]::Delete($script:state_fixture_root, $true)
}
Write-Output "PASS: $script:state_checks diagnostics/registry fault-injection checks; no Windows registry or installation changes."
