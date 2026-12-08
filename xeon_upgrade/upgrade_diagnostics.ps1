# Shared PowerShell 5.1 run contract. Progress is never a terminal result.
Set-StrictMode -Version Latest

function Protect-DiagnosticText([string]$Text) {
    $text_value = [regex]::Replace($Text, '(?i)(https://[^\s?<>"'']+)\?[^\s<>"'']+', '$1?[redacted]')
    return [regex]::Replace($text_value, '(?i)\b[A-Z0-9]{5}(?:-[A-Z0-9]{5}){4}\b', '[product-key-redacted]')
}

function ConvertTo-ErrorDetail($Record, [string]$Operation) {
    $exception = $Record.Exception
    $inner = @()
    $pending = New-Object 'Collections.Generic.Queue[Exception]'
    if ($exception -is [AggregateException]) { foreach ($item in $exception.InnerExceptions) { $pending.Enqueue($item) } }
    elseif ($null -ne $exception.InnerException) { $pending.Enqueue($exception.InnerException) }
    while ($pending.Count -gt 0 -and $inner.Count -lt 32) {
        $cause = $pending.Dequeue()
        $cause_native = $null
        if ($cause -is [ComponentModel.Win32Exception]) { $cause_native = $cause.NativeErrorCode }
        $inner += [pscustomobject]@{
            type = $cause.GetType().FullName; message = Protect-DiagnosticText $cause.Message
            hresult = ('0x{0:X8}' -f ($cause.HResult -band 0xffffffffL))
            native_code = $cause_native; stack = Protect-DiagnosticText $cause.StackTrace
        }
        if ($cause -is [AggregateException]) { foreach ($item in $cause.InnerExceptions) { $pending.Enqueue($item) } }
        elseif ($null -ne $cause.InnerException) { $pending.Enqueue($cause.InnerException) }
    }
    $native_code = $null
    if ($exception -is [ComponentModel.Win32Exception]) { $native_code = $exception.NativeErrorCode }
    $position = ''
    if ($null -ne $Record.InvocationInfo) { $position = Protect-DiagnosticText $Record.InvocationInfo.PositionMessage }
    return [pscustomobject]@{
        operation = $Operation; type = $exception.GetType().FullName
        message = Protect-DiagnosticText $exception.Message
        hresult = ('0x{0:X8}' -f ($exception.HResult -band 0xffffffffL)); native_code = $native_code
        inner = @($inner); inner_truncated = ($pending.Count -gt 0)
        error_id = $Record.FullyQualifiedErrorId; category = [string]$Record.CategoryInfo
        position = $position
        script_stack = Protect-DiagnosticText $Record.ScriptStackTrace
        detail = Protect-DiagnosticText ($Record | Out-String)
        exception_text = Protect-DiagnosticText $exception.ToString()
    }
}

function Write-AtomicJson([string]$Path, $Value) {
    $temporary = $Path + '.' + [Guid]::NewGuid().ToString('N') + '.tmp'
    $json = ConvertTo-Json -InputObject $Value -Depth 32
    [IO.File]::WriteAllText($temporary, $json, (New-Object Text.UTF8Encoding($false)))
    if ([IO.File]::Exists($Path)) { [IO.File]::Replace($temporary, $Path, [Management.Automation.Language.NullString]::Value) }
    else { [IO.File]::Move($temporary, $Path) }
    return $Path
}

function Initialize-RunState([string]$Directory, [string]$Operation, [string]$ResultName = 'result.json') {
    $script:run_directory = $Directory
    $script:result_path = Join-Path $Directory $ResultName
    $script:primary_error_record = $null
    $script:setup_process_active = $false
    $script:run_state = [pscustomobject][ordered]@{
        schema_version = 1; run_id = [IO.Path]::GetFileName($Directory.TrimEnd('\', '/'))
        operation = $Operation; status = 'running'; stage = 'initialize'; message = '正在准备升级任务。'
        started_utc = [DateTime]::UtcNow.ToString('o'); updated_utc = [DateTime]::UtcNow.ToString('o')
        primary_error = $null; cleanup_errors = @(); diagnostic_errors = @(); steps = @(); processes = @()
        setup_logs = @(); hardware = $null; language = $null; media = $null; settings = @()
    }
    Write-RunState -Required
}

function Write-RunState([switch]$Required) {
    $script:run_state.updated_utc = [DateTime]::UtcNow.ToString('o')
    try { $null = Write-AtomicJson $script:result_path $script:run_state }
    catch {
        $failure = $_
        $script:run_state.diagnostic_errors += ConvertTo-ErrorDetail $failure 'persist_run_state'
        [Console]::Error.WriteLine('Diagnostic persistence failed: ' + (Protect-DiagnosticText $failure.Exception.ToString()))
        if ($Required) { throw }
        # The launcher preserves stderr even when the diagnostic disk is unavailable.
        [Console]::Error.WriteLine((ConvertTo-Json -InputObject $script:run_state -Depth 32 -Compress))
    }
}

function Add-CleanupError($Record, [string]$Operation) {
    $script:run_state.cleanup_errors += ConvertTo-ErrorDetail $Record $Operation
    Write-RunState
}

function Invoke-UpgradeStep([string]$Name, [string]$Message, [scriptblock]$Action) {
    $script:run_state.stage = $Name
    $script:run_state.message = $Message
    $step = [pscustomobject]@{ operation = $Name; status = 'running'; started_utc = [DateTime]::UtcNow.ToString('o'); ended_utc = $null; error = $null }
    $script:run_state.steps += $step
    Write-RunState -Required
    Write-Information -InformationAction Continue -MessageData ($Message)
    try {
        $value = & $Action
        $step.status = 'succeeded'
        $step.ended_utc = [DateTime]::UtcNow.ToString('o')
        Write-RunState
        return $value
    } catch {
        if ($null -eq $script:primary_error_record) { $script:primary_error_record = $_ }
        $step.status = 'failed'
        $step.error = ConvertTo-ErrorDetail $_ $Name
        $step.ended_utc = [DateTime]::UtcNow.ToString('o')
        Write-RunState
        throw
    }
}

function Write-RunFailure($Record) {
    if ($null -eq $script:primary_error_record) { $script:primary_error_record = $Record }
    $script:run_state.status = 'failed'
    $script:run_state.primary_error = ConvertTo-ErrorDetail $script:primary_error_record $script:run_state.stage
    $script:run_state.message = $script:run_state.primary_error.message
    Write-RunState
    [Console]::Error.WriteLine($script:run_state.primary_error.exception_text)
    Write-Information -InformationAction Continue -MessageData ('操作已停止：' + $script:run_state.message)
}

function ConvertTo-ExitCode($Value) {
    if ($null -eq $Value) { throw [InvalidOperationException]::new('The child process did not expose an exit code.') }
    return [BitConverter]::ToUInt32([BitConverter]::GetBytes([int]$Value), 0)
}

function Invoke-RecordedProcess([string]$Operation, [string]$FilePath, [string]$Arguments, [int]$TimeoutSeconds = 0) {
    if ($Operation -notmatch '^[a-z][a-z0-9_]*$') { throw [ArgumentException]::new('Invalid process operation name.') }
    if ($TimeoutSeconds -lt 0 -or ($TimeoutSeconds -gt 0 -and $Operation -in @('install', 'native_scan', 'compatibility_scan'))) {
        throw [ArgumentException]::new('Windows Setup operations cannot use a force-termination timeout.')
    }
    $prefix = Join-Path $script:run_directory $Operation
    $record = [pscustomobject]@{
        operation = $Operation; executable = $FilePath; arguments = Protect-DiagnosticText $Arguments
        status = 'starting'; pid = $null; exit_code = $null; exit_hex = $null
        stdout = $prefix + '_stdout.txt'; stderr = $prefix + '_stderr.txt'
        started_utc = [DateTime]::UtcNow.ToString('o'); ended_utc = $null; error = $null
    }
    $script:run_state.processes += $record
    Write-RunState -Required
    $process = $null
    try {
        $process = Start-Process -FilePath $FilePath -ArgumentList $Arguments -WindowStyle Hidden -PassThru -RedirectStandardOutput $record.stdout -RedirectStandardError $record.stderr
        if ($Operation -in @('install', 'native_scan', 'compatibility_scan')) { $script:setup_process_active = $true }
        $null = $process.Handle
        $record.pid = $process.Id
        $record.status = 'running'
        Write-RunState
        if ($TimeoutSeconds -gt 0 -and !$process.WaitForExit($TimeoutSeconds * 1000)) {
            $record.status = 'timed_out'
            try {
                $process.Kill()
                if (!$process.WaitForExit(10000)) { throw [TimeoutException]::new('The timed-out resolver did not terminate within ten seconds.') }
            } catch { Add-CleanupError $_ ($Operation + '_termination') }
            throw [TimeoutException]::new("$Operation exceeded its $TimeoutSeconds second limit; see $($record.stdout) and $($record.stderr).")
        }
        $process.WaitForExit()
        $record.exit_code = ConvertTo-ExitCode $process.ExitCode
        if ($Operation -in @('install', 'native_scan', 'compatibility_scan')) { $script:setup_process_active = $false }
        $record.exit_hex = '0x{0:X8}' -f $record.exit_code
        $record.status = 'exited'
        $record.ended_utc = [DateTime]::UtcNow.ToString('o')
        Write-RunState
        return $record
    } catch {
        $record.error = ConvertTo-ErrorDetail $_ $Operation
        if ($record.status -ne 'timed_out') { $record.status = 'failed' }
        $record.ended_utc = [DateTime]::UtcNow.ToString('o')
        Write-RunState
        throw
    } finally {
        if ($null -ne $process) {
            try { $process.Dispose() } catch { Add-CleanupError $_ ($Operation + '_dispose') }
        }
    }
}

function Copy-SetupDiagnostic([string]$Phase) {
    $system_drive = [IO.Path]::GetPathRoot($env:SystemRoot)
    $sources = @(
        (Join-Path $system_drive '$WINDOWS.~BT/Sources/Panther'),
        (Join-Path $system_drive '$WINDOWS.~BT/Sources/Rollback'),
        (Join-Path $env:SystemRoot 'Panther')
    )
    $total_bytes = 0L
    foreach ($source in $sources) {
        try {
            if (!(Test-Path -LiteralPath $source -ErrorAction Stop)) { continue }
            $source_id = [IO.Path]::GetFileName([IO.Path]::GetDirectoryName($source)) + '_' + [IO.Path]::GetFileName($source)
            $destination = Join-Path $script:run_directory ('setup_logs/' + $Phase + '/' + $source_id)
            foreach ($file in @(Get-ChildItem -LiteralPath $source -File -Recurse -ErrorAction Stop | Where-Object { $_.Extension -in @('.log', '.xml') })) {
                $item = [pscustomobject]@{ source = $file.FullName; copy = $null; bytes = $file.Length; status = 'source_only'; error = $null }
                $script:run_state.setup_logs += $item
                if ($file.Length -gt 32MB -or $total_bytes + $file.Length -gt 128MB) { $item.status = 'source_only_size_limit'; continue }
                try {
                    $relative = $file.FullName.Substring($source.Length).TrimStart('\', '/')
                    $copy_path = Join-Path $destination $relative
                    $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($copy_path))
                    Copy-Item -LiteralPath $file.FullName -Destination $copy_path -ErrorAction Stop
                    $item.copy = $copy_path; $item.status = 'copied'; $total_bytes += $file.Length
                } catch { $item.status = 'copy_failed'; $item.error = ConvertTo-ErrorDetail $_ 'copy_setup_log'; Add-CleanupError $_ 'copy_setup_log' }
            }
        } catch { Add-CleanupError $_ 'enumerate_setup_logs' }
    }
    Write-RunState
}
