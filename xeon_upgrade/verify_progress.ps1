# Portable contract checks. Only this test's GUID directory and confined process fakes are used.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/upgrade_worker.ps1" -LibraryOnly
$script:progress_checks = 0
$script:progress_fixture_root = Join-Path ([IO.Path]::GetTempPath()) ('onestep_progress_' + [Guid]::NewGuid().ToString('N'))
$null = [IO.Directory]::CreateDirectory($script:progress_fixture_root)
$original_atomic_writer = (Get-Item -LiteralPath Function:Write-AtomicJson).ScriptBlock
$original_native_reader = (Get-Item -LiteralPath Function:Read-NativeProgress).ScriptBlock
$original_start_process = $null
if (Test-Path -LiteralPath Function:Start-Process) { $original_start_process = (Get-Item -LiteralPath Function:Start-Process).ScriptBlock }
$script:progress_atomic_writer = $original_atomic_writer
$script:progress_native_reader = $original_native_reader
$original_console_error = [Console]::Error
$captured_error = New-Object IO.StringWriter

function Assert-ProgressCondition([bool]$Condition, [string]$Message) {
    if (!$Condition) { throw [InvalidOperationException]::new($Message) }
    $script:progress_checks++
}

function Assert-ProgressFailure([scriptblock]$Action, [string]$Message, [string]$ExpectedCause = '') {
    $failure = $null
    try { $null = & $Action } catch { $failure = $_ }
    Assert-ProgressCondition ($null -ne $failure -and (!$ExpectedCause -or $failure.Exception.ToString().Contains($ExpectedCause))) $Message
}

function Initialize-ProgressFixture([string]$Stage) {
    $script:fail_progress_write = $false; $script:progress_write_attempts = 0
    $script:fail_native_read = $false; $script:native_read_calls = 0
    $script:progress_action_calls = 0; $script:fake_exit_code = 0; $script:progress_fake_process = $null
    $directory = Join-Path $script:progress_fixture_root ('onestep_upgrade_' + [Guid]::NewGuid().ToString('N'))
    $null = [IO.Directory]::CreateDirectory($directory)
    Initialize-RunState $directory 'verification'
    $script:run_state.stage = $Stage
}

function Write-InputFixture($Value) {
    $path = Join-Path $script:run_directory 'media_input.json'
    $null = Write-AtomicJson $path $Value
    return $path
}

try {
    [Console]::SetError($captured_error)
    function Write-AtomicJson([string]$Path, $Value) {
        if ([IO.Path]::GetFileName($Path) -eq 'progress.json') {
            $script:progress_write_attempts++
            if ($script:fail_progress_write) { throw [IO.IOException]::new('injected_progress_disk_failure') }
        }
        return & $script:progress_atomic_writer $Path $Value
    }
    function Read-NativeProgress([string]$Path) {
        $script:native_read_calls++
        if ($script:fail_native_read) { throw [IO.IOException]::new('injected_native_progress_read_failure') }
        return & $script:progress_native_reader $Path
    }
    function Start-Process {
        [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidOverwritingBuiltInCmdlets', '', Justification = 'This isolated fake rejects every nonfixture executable, never starts a process, and is restored in finally.')]
        [CmdletBinding(SupportsShouldProcess = $true)]
        param([string]$FilePath, [string]$ArgumentList, [string]$WindowStyle, [switch]$PassThru,
            [string]$RedirectStandardOutput, [string]$RedirectStandardError)
        if ($FilePath -ne 'mock_progress_process.exe') { throw [InvalidOperationException]::new('Progress verification refused to launch a real executable.') }
        if (!$PSCmdlet.ShouldProcess($FilePath, 'Create an in-memory process fixture')) { return }
        $script:progress_fake_process = [pscustomobject]@{
            Id = 4242; Handle = [IntPtr]1; ExitCode = $script:fake_exit_code
            poll_calls = 0; drain_calls = 0; kill_calls = 0; dispose_calls = 0
            arguments = $ArgumentList; window_style = $WindowStyle; pass_thru = $PassThru.IsPresent
            stdout = $RedirectStandardOutput; stderr = $RedirectStandardError
        }
        $script:progress_fake_process | Add-Member -MemberType ScriptMethod -Name WaitForExit -Value {
            param($Milliseconds = $null)
            if ($null -eq $Milliseconds) { $this.drain_calls++; return }
            $this.poll_calls++
            return $this.poll_calls -ge 3
        }
        $script:progress_fake_process | Add-Member -MemberType ScriptMethod -Name Kill -Value { $this.kill_calls++ }
        $script:progress_fake_process | Add-Member -MemberType ScriptMethod -Name Dispose -Value { $this.dispose_calls++ }
        return $script:progress_fake_process
    }

    Initialize-ProgressFixture 'download'
    $script:run_state.media = [pscustomobject]@{ release = '27H2'; culture = 'zh-TW'; image = [pscustomobject]@{ version = '10.0.27000.10' } }
    $script:run_state.target_edition = 'Core'
    $script:run_state.steps += [pscustomobject]@{ operation = 'resolve_catalog'; status = 'succeeded'; started_utc = '2026-01-01T00:00:00Z'; ended_utc = '2026-01-01T00:00:01Z' }
    $signed_url = 'https://software.download.prss.microsoft.com/fixture/windows11.iso?token=fixture_secret&expires=1'
    Write-UpgradeProgress -Kind bytes -CompletedBytes 25 -TotalBytes 100 -BytesPerSecond 10 -EtaSeconds 7.5 -Attempt 2 -MaxAttempts 3 -Activity 'download' -Message $signed_url -Force 6>$null
    $snapshot = [IO.File]::ReadAllText((Join-Path $script:run_directory 'progress.json')) | ConvertFrom-Json
    Assert-ProgressCondition ($snapshot.schema_version -eq 1 -and $snapshot.run_id -ceq $script:run_state.run_id -and $snapshot.operation -eq 'verification' -and $snapshot.sequence -eq 1) 'Progress schema/run identity/sequence was not preserved'
    Assert-ProgressCondition ($snapshot.stage -eq 'download' -and $snapshot.status -eq 'running' -and $snapshot.elapsed_seconds -ge 0 -and $snapshot.steps[0].status -eq 'succeeded') 'Progress lost its stage, elapsed time or completed step'
    Assert-ProgressCondition ($snapshot.progress.kind -eq 'bytes' -and $snapshot.progress.completed_bytes -eq 25 -and $snapshot.progress.total_bytes -eq 100 -and $snapshot.progress.percent -eq 25) 'Observed byte counters were not mapped to stage progress'
    Assert-ProgressCondition ($snapshot.progress.bytes_per_second -eq 10 -and $snapshot.progress.eta_seconds -eq 7.5 -and $snapshot.progress.attempt -eq 2 -and $snapshot.progress.max_attempts -eq 3) 'Measured transfer/retry context was lost'
    Assert-ProgressCondition ($snapshot.target.release -eq '27H2' -and $snapshot.target.version -eq '10.0.27000.10' -and $snapshot.target.culture -eq 'zh-TW' -and $snapshot.target.edition -eq 'Core') 'Progress invented or lost its captured target'
    Assert-ProgressCondition (!$snapshot.message.Contains('fixture_secret') -and $snapshot.message.Contains('?[redacted]')) 'A signed URL query escaped progress redaction'
    Write-UpgradeProgress -Kind indeterminate -CompletedBytes 50 -TotalBytes 100 -Percent 50 -BytesPerSecond 10 -EtaSeconds 5 -Force 6>$null
    $unknown = $script:run_state.progress
    Assert-ProgressCondition ($unknown.sequence -eq 2 -and $unknown.progress.kind -eq 'indeterminate' -and $null -eq $unknown.progress.percent -and $null -eq $unknown.progress.completed_bytes -and $null -eq $unknown.progress.total_bytes -and $null -eq $unknown.progress.bytes_per_second -and $null -eq $unknown.progress.eta_seconds) 'Unknown progress retained an invented measurement or stale ETA'
    $script:run_state.media = [pscustomobject]@{ release = '27H2'; culture = 'zh-TW'; version = '10.0.27000.11' }
    Write-UpgradeProgress -Force 6>$null
    Assert-ProgressCondition ($script:run_state.progress.sequence -eq 3 -and $script:run_state.progress.target.version -eq '10.0.27000.11') 'Post-upgrade direct version metadata was lost'

    foreach ($parameters in @(
        @{ Kind = 'bytes'; CompletedBytes = -1; TotalBytes = 100 }, @{ Kind = 'bytes'; CompletedBytes = 101; TotalBytes = 100 },
        @{ Kind = 'bytes'; CompletedBytes = 0; TotalBytes = 0 }, @{ Kind = 'bytes'; TotalBytes = 100 },
        @{ Kind = 'percent' }, @{ Kind = 'percent'; Percent = -1 }, @{ Kind = 'percent'; Percent = 101 },
        @{ Kind = 'percent'; Percent = [double]::NaN }, @{ Kind = 'percent'; Percent = [double]::PositiveInfinity },
        @{ Kind = 'percent'; Percent = 10; BytesPerSecond = -1 }, @{ Kind = 'percent'; Percent = 10; BytesPerSecond = [double]::NaN },
        @{ Kind = 'percent'; Percent = 10; EtaSeconds = -1 }, @{ Kind = 'percent'; Percent = 10; EtaSeconds = [double]::PositiveInfinity }
    )) {
        Assert-ProgressFailure { Write-UpgradeProgress @parameters -Force 6>$null } 'Invalid progress measurement was accepted'
    }
    $resumed = Get-TransferMeasurement 300 1000 100 2
    Assert-ProgressCondition ($resumed.bytes_per_second -eq 100 -and $resumed.eta_seconds -eq 7) 'Resumed bytes inflated measured transfer speed or ETA'
    $fractional = Get-TransferMeasurement 50 100 0 0.25
    Assert-ProgressCondition ($fractional.bytes_per_second -eq 200 -and $fractional.eta_seconds -eq 0.25) 'Fractional ETA was truncated by an integer overload'
    $not_started = Get-TransferMeasurement 100 1000 100 0
    Assert-ProgressCondition ($null -eq $not_started.bytes_per_second -and $null -eq $not_started.eta_seconds) 'Zero elapsed time invented a speed or ETA'
    $idle = Get-TransferMeasurement 100 1000 100 2
    Assert-ProgressCondition ($null -eq $idle.bytes_per_second -and $null -eq $idle.eta_seconds) 'No new bytes invented a speed or ETA'
    Assert-ProgressCondition ((Get-TransferMeasurement 1000 1000 100 2).eta_seconds -eq 0) 'A completed measured transfer retained a positive ETA'
    foreach ($arguments in @(
        @(10, 100, 20, 1), @(10, 100, -1, 1), @(101, 100, 0, 1), @(0, 0, 0, 1),
        @(10, 100, 0, -1), @(10, 100, 0, [double]::NaN), @(10, 100, 0, [double]::PositiveInfinity),
        @(10, 100, 0, 1e-320)
    )) {
        Assert-ProgressFailure { Get-TransferMeasurement @arguments } 'Invalid/nonfinite transfer measurement was accepted'
    }
    Assert-ProgressCondition ($null -eq (ConvertFrom-NativeProgress 'Version: 10.0.27000.1; text 50%')) 'Arbitrary native text was reported as measured progress'
    Assert-ProgressCondition ((ConvertFrom-NativeProgress '[=== 12.5% ===] [================ 87.5% ===]') -eq 87.5) 'The latest observed native percentage was not selected'
    $unicode_progress = [Text.Encoding]::ASCII.GetString([Text.Encoding]::Unicode.GetBytes('[==== 42.5% ====]'))
    Assert-ProgressCondition ((ConvertFrom-NativeProgress $unicode_progress) -eq 42.5) 'UTF-16 native progress was not recognized'
    Assert-ProgressFailure { ConvertFrom-NativeProgress '[==== 101.0% ====]' } 'Out-of-range native percentage was accepted'

    Initialize-ProgressFixture 'progress_storage_failure'
    $script:fail_progress_write = $true
    $result = Invoke-UpgradeStep 'fixture_operation' 'Fixture progress' {
        $script:progress_action_calls++
        return [pscustomobject]@{ status = 'completed'; value = 'real_operation_result' }
    } 6>$null
    Write-UpgradeProgress -Force 6>$null
    Assert-ProgressCondition ($script:progress_action_calls -eq 1 -and $result.value -eq 'real_operation_result' -and $script:run_state.steps[0].status -eq 'succeeded' -and $null -eq $script:primary_error_record) 'Progress storage failure replaced the actual operation result'
    Assert-ProgressCondition ($script:progress_write_attempts -eq 1 -and $script:run_state.diagnostic_errors.Count -eq 1 -and $script:run_state.diagnostic_errors[0].operation -eq 'persist_progress') 'Failed progress storage retried without bound or lost its distinct cause'
    $persisted = [IO.File]::ReadAllText($script:result_path) | ConvertFrom-Json
    Assert-ProgressCondition ($persisted.diagnostic_errors.Count -eq 1 -and $persisted.diagnostic_errors[0].exception_text.Contains('injected_progress_disk_failure')) 'The progress error was not retained in durable run diagnostics'

    Initialize-ProgressFixture 'installer_progress_storage_failure'
    $script:fail_progress_write = $true; $script:fake_exit_code = 3010
    $process_result = Invoke-RecordedProcess 'install' 'mock_progress_process.exe' '/fixture' 6>$null
    Assert-ProgressCondition ($process_result.exit_code -eq 3010 -and $process_result.status -eq 'exited' -and !$script:setup_process_active) 'Progress persistence failure changed the real installer result or ownership'
    Assert-ProgressCondition ($script:progress_fake_process.poll_calls -eq 3 -and $script:progress_fake_process.drain_calls -eq 1 -and $script:progress_fake_process.kill_calls -eq 0 -and $script:progress_fake_process.dispose_calls -eq 1) 'Progress persistence failure abandoned, killed or leaked the installer process'
    Assert-ProgressCondition ($script:progress_write_attempts -eq 1 -and $script:run_state.diagnostic_errors.Count -eq 1) 'Installer polling duplicated or lost the progress persistence fault'
    Initialize-ProgressFixture 'native_progress_read_failure'
    $script:fail_native_read = $true
    $process_result = Invoke-RecordedProcess 'image_mount' 'mock_progress_process.exe' '/fixture' 6>$null
    Assert-ProgressCondition ($process_result.exit_code -eq 0 -and $script:progress_fake_process.poll_calls -eq 3 -and $script:progress_fake_process.drain_calls -eq 1 -and $script:progress_fake_process.kill_calls -eq 0) 'Native progress read failure interrupted the image process wait'
    Assert-ProgressCondition ($script:native_read_calls -eq 1 -and $script:run_state.diagnostic_errors.Count -eq 1 -and $script:run_state.diagnostic_errors[0].operation -eq 'image_mount_progress' -and $script:run_state.diagnostic_errors[0].exception_text.Contains('injected_native_progress_read_failure')) 'Native progress read failure was swallowed or retried without bound'

    Initialize-ProgressFixture 'verify_hash'
    $hash_file = Join-Path $script:run_directory 'hash_fixture.bin'
    [IO.File]::WriteAllBytes($hash_file, [Text.Encoding]::ASCII.GetBytes('abc'))
    $hash = Get-RecordedFileHash $hash_file 6>$null
    Assert-ProgressCondition ($hash -ceq 'BA7816BF8F01CFEA414140DE5DAE2223B00361A396177A9CB410FF61F20015AD') 'Streaming SHA256 differs from the published abc test vector'
    Assert-ProgressCondition ($script:run_state.progress.activity -eq 'verify_hash' -and $script:run_state.progress.progress.completed_bytes -eq 3 -and $script:run_state.progress.progress.total_bytes -eq 3 -and $script:run_state.progress.progress.percent -eq 100) 'Hash progress did not use actual bytes read'
    [IO.File]::WriteAllBytes($hash_file, (New-Object byte[] 0))
    Assert-ProgressFailure { Get-RecordedFileHash $hash_file 6>$null } 'An empty file was accepted as a valid ISO hash input'

    Initialize-ProgressFixture 'media_input'
    Assert-ProgressCondition ((Read-MediaInput '').mode -eq 'auto') 'Empty optional media input did not select automatic resolution'
    $input_value = [pscustomobject]@{ schema_version = 1; run_id = $script:run_state.run_id; mode = 'official_url'; value = $signed_url }
    $input_path = Write-InputFixture $input_value
    $resolved = Read-MediaInput $input_path
    Assert-ProgressCondition ($resolved.mode -eq 'official_url' -and $resolved.value.Contains('fixture_secret') -and ![IO.File]::Exists($input_path)) 'Valid signed input was altered or left in the transient input file'
    $redacted = Protect-DiagnosticText $resolved.value
    Assert-ProgressCondition (!$redacted.Contains('fixture_secret') -and $redacted.Contains('?[redacted]')) 'A signed input query escaped diagnostic redaction'
    $foreign_path = Join-Path $script:run_directory 'foreign_input.json'
    $null = Write-AtomicJson $foreign_path $input_value
    Assert-ProgressFailure { Read-MediaInput $foreign_path } 'Media input outside the exact private input path was accepted'
    foreach ($case in @(
        @('run_id', ('onestep_upgrade_' + [Guid]::NewGuid().ToString('N'))), @('schema_version', 2), @('mode', 'unknown'),
        @('value', 'https://example.com/windows11.iso'), @('value', 'http://software.download.prss.microsoft.com/windows11.iso'),
        @('value', 'https://user@software.download.prss.microsoft.com/windows11.iso')
    )) {
        $invalid = $input_value.PSObject.Copy(); $invalid.($case[0]) = $case[1]
        $input_path = Write-InputFixture $invalid
        Assert-ProgressFailure { Read-MediaInput $input_path } ("Invalid private media $($case[0]) was accepted")
    }
    $input_path = Join-Path $script:run_directory 'media_input.json'
    [IO.File]::WriteAllText($input_path, ('x' * 65537), [Text.Encoding]::ASCII)
    Assert-ProgressFailure { Read-MediaInput $input_path } 'Oversized private media input was accepted'
    $local_iso = Join-Path $script:run_directory 'fixture.iso'
    [IO.File]::WriteAllText($local_iso, 'metadata fixture only')
    $local_input = $input_value.PSObject.Copy(); $local_input.mode = 'local_iso'; $local_input.value = $local_iso
    $input_path = Write-InputFixture $local_input
    Assert-ProgressCondition ((Read-MediaInput $input_path).value -eq $local_iso) 'A local ISO input path could not be selected without executing it'
    $local_input.value = $foreign_path
    $input_path = Write-InputFixture $local_input
    Assert-ProgressFailure { Read-MediaInput $input_path } 'A non-ISO local input was accepted'

    $target = [pscustomobject]@{ release = '27H2'; edition = 'ProfessionalWorkstation'; version = '10.0.27000.1000'; culture = 'zh-TW' }
    Assert-ProgressCondition ((Get-TargetDisposition $target '10.0.26200.1000' 'Professional' '25H2') -eq 'upgrade') 'An illustrative newer official target was rejected by a fixed release/build gate'
    Assert-ProgressCondition ((Get-TargetDisposition $target '10.0.27000.1000' 'ProfessionalWorkstation' '27H2') -eq 'already_current') 'An exact inspected target caused a reinstall'
    Assert-ProgressCondition ((Get-TargetDisposition $target '10.0.27000.1001' 'ProfessionalWorkstation' '27H2') -eq 'already_current') 'A newer revision of the captured target caused a downgrade or reinstall'
    Assert-ProgressCondition ((Get-TargetDisposition $target '10.0.27000.999' 'ProfessionalWorkstation' '27H2') -eq 'upgrade') 'An older target revision was marked already current'
    Assert-ProgressFailure { Get-TargetDisposition $target '10.0.28000.1' 'ProfessionalWorkstation' '28H2' } 'A newer installed build was allowed to downgrade'
    Assert-ProgressFailure { Get-TargetDisposition $target '10.0.27000.1001' 'Professional' '27H2' } 'Edition migration was allowed to downgrade the installed revision'
    Assert-ProgressFailure { Get-TargetDisposition $target '10.0.27000.1001' 'ProfessionalWorkstation' '26H2' } 'An inconsistent installed release was treated as an already-current target'
    Assert-ProgressCondition ($captured_error.ToString().Contains('injected_progress_disk_failure')) 'The progress persistence fallback hid its original cause on stderr'
}
finally {
    Set-Item -LiteralPath Function:Write-AtomicJson -Value $original_atomic_writer
    Set-Item -LiteralPath Function:Read-NativeProgress -Value $original_native_reader
    if ($null -ne $original_start_process) { Set-Item -LiteralPath Function:Start-Process -Value $original_start_process }
    elseif (Test-Path -LiteralPath Function:Start-Process) { Remove-Item -LiteralPath Function:Start-Process }
    [Console]::SetError($original_console_error)
    $captured_error.Dispose()
    if ([IO.Directory]::Exists($script:progress_fixture_root)) { Remove-Item -LiteralPath $script:progress_fixture_root -Recurse -Force -ErrorAction Stop }
}
Write-Output "PASS: $script:progress_checks progress/transfer/media-input/target checks; only local fixtures and fake processes ran, with no native Windows process or OS upgrade."
