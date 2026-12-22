# Portable ownership/failure tests; Start-Process is replaced by a confined fake.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/upgrade_diagnostics.ps1"

$script:process_checks = 0
$script:process_fixture_root = Join-Path ([IO.Path]::GetTempPath()) ('onestep_process_' + [Guid]::NewGuid().ToString('N'))
$null = [IO.Directory]::CreateDirectory($script:process_fixture_root)
$original_atomic_writer = (Get-Item -LiteralPath Function:Write-AtomicJson).ScriptBlock
$script:process_atomic_writer = $original_atomic_writer
$original_start_process = $null
if (Test-Path -LiteralPath Function:Start-Process) { $original_start_process = (Get-Item -LiteralPath Function:Start-Process).ScriptBlock }
$original_console_error = [Console]::Error
$captured_error = New-Object IO.StringWriter

function Assert-ProcessCondition([bool]$Condition, [string]$Message) {
    if (!$Condition) { throw [InvalidOperationException]::new($Message) }
    $script:process_checks++
}

function Get-ProcessFailure([scriptblock]$Action, [string]$Expected) {
    $failure = $null
    try { $null = & $Action } catch { $failure = $_ }
    Assert-ProcessCondition ($null -ne $failure -and $failure.Exception.ToString().Contains($Expected)) "Expected process failure containing '$Expected'."
    return $failure
}

function Initialize-ProcessFixture([string]$Name) {
    $script:atomic_write_count = 0
    $script:atomic_fail_from_call = 0
    $script:process_start_count = 0
    $script:process_action_count = 0
    $script:process_wait_failure = $false
    $script:process_dispose_failure = $false
    $script:process_exit_code = 0
    $script:process_timeout_result = $true
    $script:fake_process = $null
    $directory = Join-Path $script:process_fixture_root $Name
    $null = [IO.Directory]::CreateDirectory($directory)
    Initialize-RunState $directory 'verification'
    $script:atomic_write_count = 0
}

try {
    [Console]::SetError($captured_error)

    function Write-AtomicJson([string]$Path, $Value) {
        # These fixtures inject result-journal failures, independently of progress telemetry.
        if ([IO.Path]::GetFileName($Path) -ne 'result.json') { return & $script:process_atomic_writer $Path $Value }
        $script:atomic_write_count++
        if ($script:atomic_fail_from_call -gt 0 -and $script:atomic_write_count -ge $script:atomic_fail_from_call) {
            throw [IO.IOException]::new('injected_process_diagnostic_disk_failure')
        }
        return & $script:process_atomic_writer $Path $Value
    }

    function Start-Process {
        [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidOverwritingBuiltInCmdlets', '', Justification = 'This isolated process fake refuses every nonfixture executable, never launches a process, and is restored in finally.')]
        [CmdletBinding(SupportsShouldProcess = $true)]
        param([string]$FilePath, [string]$ArgumentList, [string]$WindowStyle, [switch]$PassThru,
            [string]$RedirectStandardOutput, [string]$RedirectStandardError)
        if ($FilePath -ne 'mock_process.exe') { throw [InvalidOperationException]::new('Process verification refused to launch a real executable.') }
        if (!$PSCmdlet.ShouldProcess($FilePath, 'Create an in-memory process fixture')) { return }
        $script:process_start_count++
        $script:fake_process = [pscustomobject]@{
            Id = 4242; Handle = [IntPtr]1; ExitCode = $script:process_exit_code
            wait_calls = @(); kill_calls = 0; dispose_calls = 0
            arguments = $ArgumentList; window_style = $WindowStyle; pass_thru = $PassThru.IsPresent
            stdout = $RedirectStandardOutput; stderr = $RedirectStandardError
        }
        $script:fake_process | Add-Member -MemberType ScriptMethod -Name WaitForExit -Value {
            param($Milliseconds = $null)
            $this.wait_calls += $Milliseconds
            if ($script:process_wait_failure) { throw [IO.IOException]::new('injected_wait_failure') }
            if ($null -ne $Milliseconds) { return $script:process_timeout_result }
        }
        $script:fake_process | Add-Member -MemberType ScriptMethod -Name Kill -Value { $this.kill_calls++ }
        $script:fake_process | Add-Member -MemberType ScriptMethod -Name Dispose -Value {
            $this.dispose_calls++
            if ($script:process_dispose_failure) { throw [IO.IOException]::new('injected_dispose_failure') }
        }
        return $script:fake_process
    }

    Initialize-ProcessFixture 'required_write_before_start'
    $script:atomic_fail_from_call = 1
    $null = Get-ProcessFailure { Invoke-RecordedProcess 'install' 'mock_process.exe' '/fixture' } 'injected_process_diagnostic_disk_failure'
    Assert-ProcessCondition ($script:process_start_count -eq 0) 'A process started without its required pre-start record.'
    Assert-ProcessCondition (!$script:setup_process_active) 'A rejected launch acquired installation ownership.'

    Initialize-ProcessFixture 'diagnostic_failure_after_start'
    $script:atomic_fail_from_call = 2
    $script:process_exit_code = 3010
    $result = Invoke-RecordedProcess 'install' 'mock_process.exe' '/fixture'
    Assert-ProcessCondition ($script:process_start_count -eq 1 -and $script:fake_process.wait_calls.Count -eq 2) 'Post-start logging failure abandoned the process wait.'
    Assert-ProcessCondition ($result.exit_code -eq 3010 -and $result.status -eq 'exited' -and $result.exit_hex -eq '0x00000BC2') 'Post-start logging failure replaced the actual process result.'
    Assert-ProcessCondition (!$script:setup_process_active) 'Known process exit did not release installation ownership.'
    Assert-ProcessCondition ($script:fake_process.kill_calls -eq 0 -and $script:fake_process.dispose_calls -eq 1) 'Logging failure killed the installer or leaked the wrapper.'
    Assert-ProcessCondition ($script:run_state.diagnostic_errors.Count -ge 2) 'Post-start and post-exit persistence errors were not retained.'

    Initialize-ProcessFixture 'unknown_exit_after_wait_failure'
    $script:process_wait_failure = $true
    $failure = Get-ProcessFailure { Invoke-RecordedProcess 'install' 'mock_process.exe' '/fixture' } 'injected_wait_failure'
    Assert-ProcessCondition ($script:setup_process_active) 'Unknown installer exit incorrectly allowed pre-handoff cleanup.'
    Assert-ProcessCondition ($script:run_state.processes[0].status -eq 'failed' -and $null -eq $script:run_state.processes[0].exit_code) 'A failed wait invented a process exit code.'
    Assert-ProcessCondition ($script:fake_process.kill_calls -eq 0 -and $script:fake_process.dispose_calls -eq 1) 'Failed wait killed the installer or leaked the wrapper.'
    Assert-ProcessCondition ($script:run_state.processes[0].error.exception_text.Contains('injected_wait_failure') -and $failure.Exception.ToString().Contains('injected_wait_failure')) 'The wait cause was lost from the propagated or recorded error.'

    Initialize-ProcessFixture 'unknown_exit_without_code'
    $script:process_exit_code = $null
    $null = Get-ProcessFailure { Invoke-RecordedProcess 'install' 'mock_process.exe' '/fixture' } 'did not expose an exit code'
    Assert-ProcessCondition ($script:setup_process_active -and $null -eq $script:run_state.processes[0].exit_code) 'Unavailable exit code was treated as a completed installation process.'

    Initialize-ProcessFixture 'known_scan_exit'
    $script:process_exit_code = -1047526896
    $result = Invoke-RecordedProcess 'native_scan' 'mock_process.exe' '/fixture'
    Assert-ProcessCondition ($result.exit_code -eq 0xC1900210L -and $result.exit_hex -eq '0xC1900210') 'The raw signed scan exit code was not preserved as uint32.'
    Assert-ProcessCondition (!$script:setup_process_active -and $script:fake_process.kill_calls -eq 0) 'Completed compatibility scan retained unsafe ownership or was killed.'

    Initialize-ProcessFixture 'dispose_failure_after_known_exit'
    $script:process_dispose_failure = $true
    $result = Invoke-RecordedProcess 'install' 'mock_process.exe' '/fixture'
    Assert-ProcessCondition ($result.exit_code -eq 0 -and $result.status -eq 'exited') 'Wrapper disposal failure replaced a known process result.'
    Assert-ProcessCondition ($script:run_state.cleanup_errors.Count -eq 1 -and $script:run_state.cleanup_errors[0].exception_text.Contains('injected_dispose_failure')) 'Wrapper disposal failure was not retained as a secondary error.'
    Assert-ProcessCondition (!$script:setup_process_active) 'Wrapper disposal failure changed the known process exit state.'

    Initialize-ProcessFixture 'wait_and_dispose_failure'
    $script:process_wait_failure = $true
    $script:process_dispose_failure = $true
    $null = Get-ProcessFailure { Invoke-RecordedProcess 'install' 'mock_process.exe' '/fixture' } 'injected_wait_failure'
    Assert-ProcessCondition ($script:run_state.cleanup_errors.Count -eq 1 -and $script:run_state.cleanup_errors[0].exception_text.Contains('injected_dispose_failure')) 'Cleanup replaced or lost the primary wait failure.'
    Assert-ProcessCondition ($script:setup_process_active -and $script:fake_process.kill_calls -eq 0) 'An uncertain installer was killed or marked safe after a secondary failure.'

    Initialize-ProcessFixture 'completed_step_with_persistence_failure'
    $script:atomic_fail_from_call = 2
    $result = Invoke-UpgradeStep 'fixture_step' 'Fixture progress' {
        $script:process_action_count++
        return [pscustomobject]@{ status = 'completed'; value = 'operation_result' }
    } 6>$null
    Assert-ProcessCondition ($script:process_action_count -eq 1 -and $result.value -eq 'operation_result') 'Post-step persistence failure replaced the completed operation result.'
    Assert-ProcessCondition ($script:run_state.steps[0].status -eq 'succeeded' -and $null -eq $script:primary_error_record) 'A completed step was falsely recorded as failed.'
    Assert-ProcessCondition ($script:run_state.diagnostic_errors.Count -eq 1) 'Post-step persistence failure was hidden.'

    Initialize-ProcessFixture 'required_write_before_step'
    $script:atomic_fail_from_call = 1
    $null = Get-ProcessFailure {
        Invoke-UpgradeStep 'fixture_step' 'Fixture progress' { $script:process_action_count++ } 6>$null
    } 'injected_process_diagnostic_disk_failure'
    Assert-ProcessCondition ($script:process_action_count -eq 0) 'A mutating step ran before its required start record was durable.'

    Initialize-ProcessFixture 'installer_timeout_rejected'
    $null = Get-ProcessFailure { Invoke-RecordedProcess 'install' 'mock_process.exe' '/fixture' 1 } 'timeout'
    Assert-ProcessCondition ($script:process_start_count -eq 0 -and !$script:setup_process_active) 'A configured installer timeout could launch and later kill Setup.'

    Assert-ProcessCondition ($captured_error.ToString().Contains('injected_process_diagnostic_disk_failure')) 'The diagnostic persistence fallback did not expose its original cause on stderr.'
}
finally {
    Set-Item -LiteralPath Function:Write-AtomicJson -Value $original_atomic_writer
    if ($null -ne $original_start_process) { Set-Item -LiteralPath Function:Start-Process -Value $original_start_process }
    elseif (Test-Path -LiteralPath Function:Start-Process) { Remove-Item -LiteralPath Function:Start-Process }
    [Console]::SetError($original_console_error)
    $captured_error.Dispose()
    if ([IO.Directory]::Exists($script:process_fixture_root)) { Remove-Item -LiteralPath $script:process_fixture_root -Recurse -Force -ErrorAction Stop }
}
Write-Output "PASS: $script:process_checks process ownership/failure checks; only fake processes ran, with no Windows subprocess or installation."
