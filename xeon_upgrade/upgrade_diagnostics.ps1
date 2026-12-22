# Shared PowerShell 5.1 run contract. Progress is never a terminal result.
Set-StrictMode -Version Latest

function Protect-DiagnosticText([string]$Text) {
    # API error bodies may embed URLs in escaped JSON strings. Normalize only slash escapes.
    for ($depth = 0; $depth -lt 8 -and $Text.Contains('\/'); $depth++) { $Text = $Text.Replace('\/', '/') }
    $text_value = [regex]::Replace($Text, '(?i)(https://[^\s?<>"'']+)\?[^\s<>"'']+', '$1?[redacted]')
    return [regex]::Replace($text_value, '(?i)\b[A-Z0-9]{5}(?:-[A-Z0-9]{5}){4}\b', '[product-key-redacted]')
}

# The code travels in Exception.Data, so exception types, messages and identities stay as they are.
function Add-FailureCode([Exception]$Exception, [string]$Code) {
    $Exception.Data['failure_code'] = $Code
    return $Exception
}

function Get-FailureCode($Record, [string]$Stage) {
    $cause = $Record.Exception
    while ($null -ne $cause) {
        if ($cause.Data.Contains('failure_code')) { return [string]$cause.Data['failure_code'] }
        if ($cause.Data.Contains('media_source_restriction') -and $cause.Data['media_source_restriction']) { return 'upgrade.media.service_refused' }
        if ($cause -is [Net.WebException]) {
            if ($null -ne $cause.Response -and [int]$cause.Response.StatusCode -in @(403, 429)) { return 'upgrade.media.service_refused' }
            return 'upgrade.media.network'
        }
        switch -Regex ($cause.Message) {
            '^hardware\.architecture' { return 'upgrade.hardware.architecture' }
            '^hardware\.(sse42|popcnt): the CPU' { return 'upgrade.hardware.cpu_instructions' }
            '^hardware\.memory' { return 'upgrade.hardware.memory' }
            '^hardware\.processors' { return 'upgrade.hardware.processors' }
            '^hardware\.' { return 'upgrade.hardware.probe_failed' }
            '^edition\.source' { return 'upgrade.system.edition_unsupported' }
            '^language\.single_language_edition' { return 'upgrade.language.single_language_edition' }
            '^language\.' { return 'upgrade.system.language_unsupported' }
        }
        $cause = $cause.InnerException
    }
    if ($Record.Exception -is [IO.EndOfStreamException] -or $Record.Exception -is [TimeoutException]) { return 'upgrade.media.network' }
    switch ($Stage) {
        'resolve_catalog' { return 'upgrade.media.page_changed' }
        'resolve_media' { return 'upgrade.media.page_changed' }
        'verify_hash' { return 'upgrade.media.hash_mismatch' }
        'inspect_image' { return 'upgrade.media.invalid_image' }
    }
    return 'upgrade.internal.unexpected'
}

function Get-FailureEntry([string]$Code) {
    $entry = @(Import-Csv -LiteralPath (Join-Path $PSScriptRoot 'error_codes.csv') -Encoding UTF8 | Where-Object { $_.code -ceq $Code })
    if ($entry.Count -ne 1) { throw [InvalidOperationException]::new("Failure code $Code is not registered.") }
    return $entry[0]
}

function Get-ClassExitCode([string]$Class) {
    return @{ internal = 1; usage = 2; refused = 3; not_found = 4; confirm = 5; unavailable = 6 }[$Class]
}

function ConvertTo-ExceptionContext([Exception]$Exception) {
    $context = [ordered]@{}
    foreach ($key in $Exception.Data.Keys) {
        $value = $Exception.Data[$key]
        $text = if ($value -is [string] -or $value -is [ValueType] -or $null -eq $value) { [string]$value } else { ConvertTo-Json -InputObject $value -Depth 8 -Compress }
        $context[(Protect-DiagnosticText ([string]$key))] = Protect-DiagnosticText $text
    }
    return [pscustomobject]$context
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
            native_code = $cause_native; stack = Protect-DiagnosticText $cause.StackTrace; context = ConvertTo-ExceptionContext $cause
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
        exception_text = Protect-DiagnosticText $exception.ToString(); context = ConvertTo-ExceptionContext $exception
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
    $script:progress_clock = [Diagnostics.Stopwatch]::StartNew()
    $script:progress_sequence = 0L; $script:progress_last_milliseconds = -1000.0
    $script:progress_write_failed = $false
    $script:run_state = [pscustomobject][ordered]@{
        schema_version = 1; run_id = [IO.Path]::GetFileName($Directory.TrimEnd('\', '/'))
        ok = $null; trace_id = ([IO.Path]::GetFileName($Directory.TrimEnd('\', '/')) -split '_')[-1]; code = $null; kind = $null; cause = @(); detail = $null; data = $null
        operation = $Operation; status = 'running'; stage = 'initialize'; message = '正在准备升级任务。'
        started_utc = [DateTime]::UtcNow.ToString('o'); updated_utc = [DateTime]::UtcNow.ToString('o')
        primary_error = $null; cleanup_errors = @(); diagnostic_errors = @(); steps = @(); processes = @()
        setup_logs = @(); hardware = $null; language = $null; target_edition = ''; media = $null; media_input = $null; progress = $null; settings = @()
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

# Stage-local measurements only. No synthetic whole-upgrade percentage is emitted.
function Write-UpgradeProgress {
    [CmdletBinding()]
    param(
        [ValidateSet('indeterminate', 'bytes', 'percent')][string]$Kind = 'indeterminate',
        [Nullable[long]]$CompletedBytes = $null, [Nullable[long]]$TotalBytes = $null,
        [Nullable[double]]$Percent = $null, [Nullable[double]]$BytesPerSecond = $null,
        [Nullable[double]]$EtaSeconds = $null, [string]$Message = '', [string]$Activity = '',
        [Nullable[int]]$Attempt = $null, [Nullable[int]]$MaxAttempts = $null, [switch]$Force
    )
    if ($Kind -eq 'bytes') {
        if ($null -eq $CompletedBytes -or $null -eq $TotalBytes -or $TotalBytes -le 0 -or $CompletedBytes -lt 0 -or $CompletedBytes -gt $TotalBytes) {
            throw [ArgumentException]::new('Progress byte boundaries are invalid.')
        }
        $Percent = [Math]::Floor(10000.0 * $CompletedBytes / $TotalBytes) / 100.0
    }
    if (($null -ne $Percent -and ([double]::IsNaN($Percent) -or [double]::IsInfinity($Percent) -or $Percent -lt 0 -or $Percent -gt 100)) -or
        ($null -ne $BytesPerSecond -and ([double]::IsNaN($BytesPerSecond) -or [double]::IsInfinity($BytesPerSecond) -or $BytesPerSecond -lt 0)) -or
        ($null -ne $EtaSeconds -and ([double]::IsNaN($EtaSeconds) -or [double]::IsInfinity($EtaSeconds) -or $EtaSeconds -lt 0))) {
        throw [ArgumentException]::new('Progress measurements must be finite and within their documented range.')
    }
    if ($Kind -eq 'percent' -and $null -eq $Percent) { throw [ArgumentException]::new('Percentage progress requires an observed percentage.') }
    if ($Kind -eq 'indeterminate') { $Percent = $null; $CompletedBytes = $null; $TotalBytes = $null; $BytesPerSecond = $null; $EtaSeconds = $null }
    if (!$Force -and ($script:progress_clock.Elapsed.TotalMilliseconds - $script:progress_last_milliseconds) -lt 500) { return }
    $script:progress_last_milliseconds = $script:progress_clock.Elapsed.TotalMilliseconds
    $script:progress_sequence++
    if (!$Message) { $Message = $script:run_state.message }
    $target = $null
    if ($null -ne $script:run_state.media) {
        $version = $null
        if ($null -ne $script:run_state.media.PSObject.Properties['image']) { $version = $script:run_state.media.image.version }
        elseif ($null -ne $script:run_state.media.PSObject.Properties['version']) { $version = $script:run_state.media.version }
        $target = [pscustomobject]@{ release = $script:run_state.media.release; edition = $script:run_state.target_edition; version = $version; culture = $script:run_state.media.culture }
    }
    $snapshot = [pscustomobject][ordered]@{
        schema_version = 1; run_id = $script:run_state.run_id; operation = $script:run_state.operation
        sequence = $script:progress_sequence; updated_utc = [DateTime]::UtcNow.ToString('o')
        stage = $script:run_state.stage; message = Protect-DiagnosticText $Message; status = $script:run_state.status
        elapsed_seconds = [Math]::Round($script:progress_clock.Elapsed.TotalSeconds, 3); activity = $Activity; target = $target
        progress = [pscustomobject]@{ kind = $Kind; completed_bytes = $CompletedBytes; total_bytes = $TotalBytes; percent = $Percent; bytes_per_second = $BytesPerSecond; eta_seconds = $EtaSeconds; attempt = $Attempt; max_attempts = $MaxAttempts }
        steps = @($script:run_state.steps | Select-Object operation, status, started_utc, ended_utc)
    }
    $script:run_state.progress = $snapshot
    if (!$script:progress_write_failed) {
        try { $null = Write-AtomicJson (Join-Path $script:run_directory 'progress.json') $snapshot }
        catch {
            $script:progress_write_failed = $true
            $script:run_state.diagnostic_errors += ConvertTo-ErrorDetail $_ 'persist_progress'
            [Console]::Error.WriteLine('Live progress persistence failed: ' + (Protect-DiagnosticText $_.Exception.ToString()))
            Write-RunState
        }
    }
    # Text is a low-bandwidth fallback for CLI users and a failed progress file.
    $summary = $snapshot.message
    if ($null -ne $Percent) { $summary += (' [{0:0.00}%]' -f $Percent) }
    Write-Information -InformationAction Continue -MessageData $summary
}

function Get-TransferMeasurement([long]$Completed, [long]$Total, [long]$Initial, [double]$ElapsedSeconds) {
    if ($Completed -lt $Initial -or $Initial -lt 0 -or $Completed -gt $Total -or $Total -le 0 -or $ElapsedSeconds -lt 0 -or [double]::IsNaN($ElapsedSeconds) -or [double]::IsInfinity($ElapsedSeconds)) {
        throw [ArgumentException]::new('Transfer measurement boundaries are invalid.')
    }
    $rate = $null; $eta = $null
    if ($ElapsedSeconds -gt 0 -and $Completed -gt $Initial) {
        $rate = ($Completed - $Initial) / $ElapsedSeconds
        $eta = [Math]::Max(0.0, ($Total - $Completed) / $rate)
        if ([double]::IsInfinity($rate) -or [double]::IsNaN($rate) -or [double]::IsInfinity($eta) -or [double]::IsNaN($eta)) {
            throw [ArgumentException]::new('Transfer rate or ETA cannot be represented as a finite measurement.')
        }
    }
    return [pscustomobject]@{ bytes_per_second = $rate; eta_seconds = $eta }
}

function ConvertFrom-NativeProgress([string]$Text) {
    # DISM's bracketed native progress line is distinct from versions or arbitrary numbers.
    $observed = [regex]::Matches($Text.Replace([string][char]0, ''), '\[[=\s]*(?<percent>\d{1,3}(?:\.\d+)?)%[=\s]*\]')
    if ($observed.Count -eq 0) { return $null }
    $percent = [double]::Parse($observed[$observed.Count - 1].Groups['percent'].Value, [Globalization.CultureInfo]::InvariantCulture)
    if ($percent -lt 0 -or $percent -gt 100) { throw [IO.InvalidDataException]::new('Native progress is outside 0..100.') }
    return $percent
}

function Read-NativeProgress([string]$Path) {
    if (![IO.File]::Exists($Path)) { return $null }
    $stream = $null
    try {
        $stream = [IO.File]::Open($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, ([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete))
        $null = $stream.Seek([Math]::Max(0, $stream.Length - 32768), [IO.SeekOrigin]::Begin)
        $buffer = New-Object byte[] 32768
        $count = $stream.Read($buffer, 0, $buffer.Length)
        return ConvertFrom-NativeProgress ([Text.Encoding]::ASCII.GetString($buffer, 0, $count))
    } finally { if ($null -ne $stream) { try { $stream.Dispose() } catch { Add-CleanupError $_ 'native_progress_stream_dispose' } } }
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
    Write-UpgradeProgress -Message $Message -Force
    try {
        $value = & $Action
        $step.status = 'succeeded'
        $step.ended_utc = [DateTime]::UtcNow.ToString('o')
        Write-RunState
        Write-UpgradeProgress -Force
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
    $script:run_state.ok = $false
    $entry = Get-FailureEntry (Get-FailureCode $script:primary_error_record $script:run_state.stage)
    $script:run_state.code = $entry.code; $script:run_state.kind = $entry.kind
    $root = $script:primary_error_record.Exception
    while ($null -ne $root.InnerException) { $root = $root.InnerException }
    $script:run_state.cause = @([pscustomobject]@{ layer = 'worker'; code = $entry.code; op = $script:run_state.stage; detail = [pscustomobject]@{ text = Protect-DiagnosticText $root.Message; hresult = ('0x{0:X8}' -f ($root.HResult -band 0xffffffffL)) } })
    $script:run_state.primary_error = ConvertTo-ErrorDetail $script:primary_error_record $script:run_state.stage
    $script:run_state.message = $script:run_state.primary_error.message
    Write-RunState
    [Console]::Error.WriteLine($script:run_state.primary_error.exception_text)
    Write-UpgradeProgress -Message ('操作已停止：' + $script:run_state.message) -Force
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
        $activity_message = switch ($Operation) {
            'image_export' { '正在导出安装映像…' }
            'image_mount' { '正在挂载安装映像…' }
            'image_unmount' { '正在清理映像挂载…' }
            default { $script:run_state.message }
        }
        $wait_clock = [Diagnostics.Stopwatch]::StartNew()
        $progress_available = $true
        do {
            $finished = $process.WaitForExit(500)
            if (!$finished -and $TimeoutSeconds -gt 0 -and $wait_clock.Elapsed.TotalSeconds -ge $TimeoutSeconds) {
                $record.status = 'timed_out'
                try {
                    $process.Kill()
                    if (!$process.WaitForExit(10000)) { throw [TimeoutException]::new('The timed-out resolver did not terminate within ten seconds.') }
                } catch { Add-CleanupError $_ ($Operation + '_termination') }
                throw [TimeoutException]::new("$Operation exceeded its $TimeoutSeconds second limit; see $($record.stdout) and $($record.stderr).")
            }
            if ($progress_available) {
                try {
                    $percent = $null
                    if ($Operation -in @('image_export', 'image_mount', 'image_unmount')) { $percent = Read-NativeProgress $record.stdout }
                    if ($null -ne $percent) {
                        Write-UpgradeProgress -Kind percent -Percent $percent -Activity $Operation -Message $activity_message
                    } else {
                        Write-UpgradeProgress -Activity $Operation -Message $activity_message
                    }
                } catch {
                    $progress_available = $false
                    $script:run_state.diagnostic_errors += ConvertTo-ErrorDetail $_ ($Operation + '_progress')
                    Write-RunState
                }
            }
        } while (!$finished)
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
