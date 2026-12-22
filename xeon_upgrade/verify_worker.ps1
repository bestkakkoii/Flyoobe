# Portable worker regression checks. -Network only reads Microsoft's public hash page.
param([switch]$Network)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/upgrade_worker.ps1" -LibraryOnly

$script:worker_checks = 0
$script:worker_fixture_root = Join-Path ([IO.Path]::GetTempPath()) ('onestep_worker_' + [Guid]::NewGuid().ToString('N'))
$null = [IO.Directory]::CreateDirectory($script:worker_fixture_root)
$saved_console_error = [Console]::Error
$captured_error = New-Object IO.StringWriter
$saved_functions = @{}
foreach ($function_name in @('Receive-IsoAttempt', 'Start-Sleep')) {
    $function_item = Get-Item -LiteralPath ('Function:' + $function_name) -ErrorAction SilentlyContinue
    $saved_functions[$function_name] = $(if ($null -eq $function_item) { $null } else { $function_item.ScriptBlock })
}
$network_results = @()

function Assert-WorkerCondition([bool]$Condition, [string]$Message) {
    if (!$Condition) { throw [InvalidOperationException]::new($Message) }
    $script:worker_checks++
}

function Get-WorkerFailure([scriptblock]$Action, [string]$Context = '') {
    $caught = $null
    try { $null = & $Action } catch { $caught = $_ }
    Assert-WorkerCondition ($null -ne $caught -and (!$Context -or $caught.Exception.Message -like "*$Context*")) "Expected a worker failure containing '$Context'."
    return $caught
}

function Test-ExceptionIdentity($Record, [Exception]$Expected) {
    $cause = $Record.Exception
    while ($null -ne $cause) {
        if ([object]::ReferenceEquals($cause, $Expected)) { return $true }
        $cause = $cause.InnerException
    }
    return $false
}

function Initialize-DownloadFixture([string]$Name) {
    $directory = Join-Path $script:worker_fixture_root $Name
    $null = [IO.Directory]::CreateDirectory($directory)
    Initialize-RunState $directory 'verification'
    $script:attempt_count = 0
    $script:retry_delays = @()
    $script:attempt_exceptions = @()
    $script:download_destination = Join-Path $directory 'fixture.iso'
}

if ($null -eq ('onestep_verification.failing_write_stream' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.IO;
using System.Net;
namespace onestep_verification
{
    public sealed class failing_write_stream : MemoryStream
    {
        public readonly IOException failure = new IOException("injected_stream_disk_failure");
        public override void Write(byte[] buffer, int offset, int count) { throw failure; }
    }
    public sealed class download_fixture_response : WebResponse
    {
        public HttpStatusCode StatusCode { get; private set; }
        public int close_count { get; private set; }
        private readonly bool fail_close;
        public download_fixture_response(int status, bool throw_on_close)
        {
            StatusCode = (HttpStatusCode)status;
            fail_close = throw_on_close;
        }
        public override void Close()
        {
            close_count++;
            if (fail_close) { throw new IOException("injected_response_dispose_failure"); }
        }
        // The base fake response owns no resources; make Dispose exercise its close failure.
        protected override void Dispose(bool disposing)
        {
            if (disposing) { Close(); }
        }
    }
}
'@ -Language CSharp -ErrorAction Stop
}

try {
    [Console]::SetError($captured_error)
    function Receive-IsoAttempt([uri]$Url, [string]$Destination, $Clock) {
        $script:attempt_count++
        return & $script:receive_behavior $Url $Destination $Clock
    }
    function Start-Sleep {
        [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidOverwritingBuiltInCmdlets', '', Justification = 'Test records bounded retry delays without sleeping; the mock is restored in finally.')]
        [CmdletBinding(SupportsShouldProcess = $true)]
        param([int]$Seconds)
        if ($PSCmdlet.ShouldProcess('retry delay', 'Record the requested delay without sleeping')) { $script:retry_delays += $Seconds }
    }
    $hardware = [pscustomobject]@{
        native_architecture = 'amd64'; cpu_names = @('Intel(R) Core(TM) i5-9400F')
        logical_processors = 6; physical_cores = 6; memory_bytes = 16GB
        has_battery = $false; modern_standby = $false; sse42 = $true; popcnt = $true
    }
    $target = Assert-Target $hardware '0804' Professional 45GB 19045
    Assert-WorkerCondition ($target.status -eq 'eligible_for_scan' -and $target.target_policy -eq 'latest_official_x64' -and $target.target_edition -eq 'ProfessionalWorkstation') 'Windows 10 Pro preflight did not preserve the explicit target.'
    $hardware.native_architecture = 'arm64'
    $null = Get-WorkerFailure { Assert-Target $hardware '0804' Professional 50GB 19045 } 'hardware.architecture'
    $hardware.native_architecture = 'amd64'; $hardware.popcnt = $false
    $null = Get-WorkerFailure { Assert-Target $hardware '0804' Professional 50GB 19045 } 'hardware.popcnt'
    $hardware.popcnt = $true
    $null = Get-WorkerFailure { Assert-Target $hardware '0804' Professional 44GB 19045 } '45 GiB'
    $null = Get-WorkerFailure { Assert-Target $hardware '0804' Professional 50GB 18363 } 'Windows 10 2004'
    Assert-WorkerCondition ((Assert-Target $hardware '0804' Professional 50GB 28000).status -eq 'eligible_for_scan') 'A fixed build cap blocked dynamic target inspection.'
    $null = Get-WorkerFailure { Assert-Target $hardware '0804' Enterprise 50GB 19045 } 'edition.source'
    foreach ($edition in @('Core', 'CoreSingleLanguage', 'Professional', 'ProfessionalWorkstation')) {
        Assert-WorkerCondition ((Assert-Target $hardware '0411' $edition 50GB 19045 keep).target_edition -ceq $edition) "Keeping the edition changed $edition."
        Assert-WorkerCondition ((Assert-Target $hardware '0411' $edition 50GB 19045).target_edition -ceq 'ProfessionalWorkstation') "The default target changed for $edition."
    }

    $official_url = [uri]'https://software.download.prss.microsoft.com/fixture.iso'
    Assert-WorkerCondition ((Assert-OfficialUrl $official_url.AbsoluteUri).Host -eq $official_url.Host) 'Official CDN URL was rejected.'
    foreach ($bad_url in @('http://software.download.prss.microsoft.com/a.iso', 'https://software.download.prss.microsoft.com.evil.example/a.iso', 'https://evil.example/a.iso', 'https://user@software.download.prss.microsoft.com/a.iso', 'https://software.download.prss.microsoft.com:444/a.iso', 'https://software.download.prss.microsoft.com/a.iso#fragment', '/relative.iso')) {
        $null = Get-WorkerFailure { Assert-OfficialUrl $bad_url }
    }

    $diagnostic_directory = Join-Path $script:worker_fixture_root 'diagnostics with spaces'
    $selection_key = 'AAAAA-BBBBB-CCCCC-DDDDD-EEEEE'
    $scan_arguments = Get-SetupArgument -Scan -ImageIndex 6 -ProductKey $selection_key -DiagnosticPath $diagnostic_directory
    $install_arguments = Get-SetupArgument -ImageIndex 6 -ProductKey $selection_key -DiagnosticPath $diagnostic_directory
    # The exact command lines of 7f25e38, the version a real user's upgrade proved. Changing them needs a new real upgrade.
    $proven = '/Auto Upgrade /Quiet /EULA Accept /DynamicUpdate Disable /MigrateDrivers All /ShowOOBE None /ImageIndex 6 /PKey ' + $selection_key + ' /CopyLogs "' + $diagnostic_directory + '\setup_failure.zip"'
    $proven_hooks = ' /PostOOBE "' + $diagnostic_directory + '\setupcomplete.cmd" /PostRollback "' + $diagnostic_directory + '\setuprollback.cmd" /PostRollbackContext System'
    Assert-WorkerCondition ($scan_arguments -ceq ($proven + ' /Compat ScanOnly /NoReboot')) 'The proven scan arguments changed.'
    Assert-WorkerCondition ($install_arguments -ceq ($proven + $proven_hooks)) 'The proven install arguments changed.'
    Assert-WorkerCondition ((Get-SetupArgument -Bypass -ImageIndex 6 -ProductKey $selection_key -DiagnosticPath $diagnostic_directory) -ceq ('/Product Server ' + $proven + $proven_hooks)) 'The proven compatibility arguments changed.'
    $bypass_arguments = Get-SetupArgument -Scan -Bypass
    Assert-WorkerCondition ($scan_arguments -match '/Compat ScanOnly' -and $scan_arguments -match '/NoReboot' -and $scan_arguments -notmatch '/Product Server|/PostOOBE|/PostRollback') 'Native scan unexpectedly bypasses policy, installs, or registers completion hooks.'
    Assert-WorkerCondition ($install_arguments -match '/Auto Upgrade' -and $install_arguments -notmatch '/Auto (Clean|DataOnly)|/NoReboot|/Product Server|/Compat IgnoreWarning') 'Native installation lost its preservation or compatibility contract.'
    Assert-WorkerCondition ($bypass_arguments -match '^/Product Server ' -and $bypass_arguments -match '/Compat ScanOnly') 'Explicit compatibility rescan did not select the requested bypass.'
    Assert-WorkerCondition ($install_arguments.Contains(' /ImageIndex 6') -and $install_arguments.Contains(' /PKey ' + $selection_key)) 'Setup lost the chosen image or edition-selection key.'
    Assert-WorkerCondition ($install_arguments.Contains('/PostOOBE "' + (Join-Path $diagnostic_directory 'setupcomplete.cmd') + '"') -and $install_arguments.Contains('/PostRollback "' + (Join-Path $diagnostic_directory 'setuprollback.cmd') + '" /PostRollbackContext System')) 'Completion/rollback hooks were not quoted and scoped correctly.'
    Assert-WorkerCondition ($scan_arguments.Contains('/CopyLogs "' + (Join-Path $diagnostic_directory 'setup_failure.zip') + '"')) 'Scan lost the quoted diagnostic destination.'
    $null = Get-WorkerFailure { Get-SetupArgument -ProductKey 'not-a-key' } 'key format'
    $null = Get-WorkerFailure { Get-SetupArgument -DiagnosticPath 'bad"path' } 'diagnostic path'
    $scan_success = ConvertTo-ExitCode -1047526896
    Assert-WorkerCondition ($scan_success -eq 0xC1900210L -and $scan_success -ne 0) 'Successful Setup scan was treated as a conventional zero exit code.'
    $null = Get-WorkerFailure { ConvertTo-ExitCode $null } 'exit code'

    $media_root = Join-Path $script:worker_fixture_root 'media'
    $null = [IO.Directory]::CreateDirectory((Join-Path $media_root 'sources'))
    $product_file = Join-Path $media_root 'sources/product.ini'
    [IO.File]::WriteAllText($product_file, "[cmi]`r`nProfessional=FFFFF-GGGGG-HHHHH-IIIII-JJJJJ`r`nProfessionalWorkstation=$selection_key`r`nProfessionalWorkstationN=KKKKK-LLLLL-MMMMM-NNNNN-OOOOO`r`n")
    Assert-WorkerCondition ((Get-MediaInstallationKey $media_root ProfessionalWorkstation) -ceq $selection_key -and (Get-MediaInstallationKey $media_root Professional) -ceq 'FFFFF-GGGGG-HHHHH-IIIII-JJJJJ') 'Media key resolver selected an adjacent Pro or N edition.'
    [IO.File]::AppendAllText($product_file, "ProfessionalWorkstation=$selection_key`r`n")
    $null = Get-WorkerFailure { Get-MediaInstallationKey $media_root ProfessionalWorkstation }
    [IO.File]::WriteAllText($product_file, "Professional=FFFFF-GGGGG-HHHHH-IIIII-JJJJJ`r`n")
    $null = Get-WorkerFailure { Get-MediaInstallationKey $media_root ProfessionalWorkstation }
    # Without product.ini only the key of the same edition from the inspected image counts.
    [IO.File]::Delete($product_file)
    $image_key = [pscustomobject]@{ edition = 'ProfessionalWorkstation'; key = $selection_key }
    Assert-WorkerCondition ((Get-MediaInstallationKey $media_root ProfessionalWorkstation $image_key) -ceq $selection_key) 'The key of the inspected image was not used.'
    $null = Get-WorkerFailure { Get-MediaInstallationKey $media_root Professional $image_key }
    $null = Get-WorkerFailure { Get-MediaInstallationKey $media_root ProfessionalWorkstation }

    Initialize-DownloadFixture 'stream_measurement'
    $input_stream = New-Object IO.MemoryStream(,[byte[]](1, 2, 3, 4, 5))
    $output_stream = New-Object IO.MemoryStream
    $clock = [Diagnostics.Stopwatch]::StartNew()
    try {
        $copied = @(Copy-IsoStream $input_stream $output_stream 0 5 $clock 6>$null)
        Assert-WorkerCondition ($copied.Count -eq 1 -and $copied[0].status -eq 'received' -and $copied[0].total_bytes -eq 5 -and [BitConverter]::ToString($output_stream.ToArray()) -eq '01-02-03-04-05') 'Stream copy changed bytes or polluted its result with progress output.'
        $input_stream.Position = 0; $output_stream.SetLength(0)
        $truncated = Get-WorkerFailure { Copy-IsoStream $input_stream $output_stream 0 6 $clock 6>$null }
        Assert-WorkerCondition ($truncated.Exception -is [IO.EndOfStreamException] -and $output_stream.Length -eq 5) 'Truncated transfer did not preserve retryable partial bytes.'
        $input_stream.Position = 0; $output_stream.SetLength(0)
        $overlong = Get-WorkerFailure { Copy-IsoStream $input_stream $output_stream 0 4 $clock 6>$null }
        Assert-WorkerCondition ($overlong.Exception -is [IO.InvalidDataException] -and $output_stream.Length -eq 0) 'Overlong response wrote beyond its declared boundary.'
        $input_stream.Position = 2; $output_stream.SetLength(0)
        $resumed = Copy-IsoStream $input_stream $output_stream 2 5 $clock 6>$null
        Assert-WorkerCondition ($resumed.total_bytes -eq 5 -and $resumed.resumed_bytes -eq 2 -and [BitConverter]::ToString($output_stream.ToArray()) -eq '03-04-05') 'Resume offset or resumed bytes changed.'
        $input_stream.Position = 0; $output_stream.SetLength(0)
        $expired = [pscustomobject]@{ Elapsed = [pscustomobject]@{ TotalHours = 7 } }
        $timeout = Get-WorkerFailure { Copy-IsoStream $input_stream $output_stream 0 5 $expired 6>$null }
        Assert-WorkerCondition ($timeout.Exception -is [TimeoutException] -and $output_stream.Length -eq 0) 'Expired transfer continued writing.'
        $input_stream.Position = 0
        $broken_output = New-Object onestep_verification.failing_write_stream
        try {
            $disk_error = Get-WorkerFailure { Copy-IsoStream $input_stream $broken_output 0 5 $clock 6>$null } 'injected_stream_disk_failure'
            Assert-WorkerCondition (Test-ExceptionIdentity $disk_error $broken_output.failure) 'Stream write lost the original disk exception.'
        } finally { $broken_output.Dispose() }
    } finally { $input_stream.Dispose(); $output_stream.Dispose() }

    Initialize-DownloadFixture 'recoverable_transfer'
    $script:success_result = [pscustomobject]@{ status = 'received'; total_bytes = 5; resumed_bytes = 2 }
    $script:receive_behavior = {
        if ($script:attempt_count -eq 1) { throw [IO.EndOfStreamException]::new('partial_transfer_first') }
        if ($script:attempt_count -eq 2) { throw [Net.WebException]::new('timeout_second', [Net.WebExceptionStatus]::Timeout) }
        return $script:success_result
    }
    $received = @(Invoke-Download $official_url $script:download_destination 6>$null)
    Assert-WorkerCondition ($script:attempt_count -eq 3 -and ($script:retry_delays -join ',') -ceq '3,6') 'Transient download retry count/backoff changed.'
    Assert-WorkerCondition ($received.Count -eq 1 -and [object]::ReferenceEquals($received[0], $script:success_result)) 'Download did not propagate its actual successful result.'
    # Windows PowerShell 5.1 emits a JSON array as one object in a pipeline; assign it first.
    $recorded_json = [IO.File]::ReadAllText((Join-Path $script:run_directory 'download_errors.json')) | ConvertFrom-Json
    $recorded_errors = @($recorded_json)
    Assert-WorkerCondition ($recorded_errors.Count -eq 2 -and $recorded_errors[0].error.message -eq 'partial_transfer_first' -and $recorded_errors[1].error.message -eq 'timeout_second') 'Successful retry erased earlier transfer failures.'

    Initialize-DownloadFixture 'exhausted_transfer'
    $script:receive_behavior = {
        $cause = [IO.IOException]::new('underlying_socket_cause_' + $script:attempt_count)
        $failure = [Net.WebException]::new(('transport_attempt_' + $script:attempt_count), $cause, [Net.WebExceptionStatus]::Timeout, $null)
        $script:attempt_exceptions += $failure
        throw $failure
    }
    $exhausted = Get-WorkerFailure { Invoke-Download $official_url $script:download_destination 6>$null } 'transport_attempt_3'
    Assert-WorkerCondition ($script:attempt_count -eq 3 -and ($script:retry_delays -join ',') -ceq '3,6') 'Exhausted transfer exceeded its retry budget.'
    Assert-WorkerCondition (Test-ExceptionIdentity $exhausted $script:attempt_exceptions[2]) 'Retry exhaustion replaced the final exception object with a synthesized message.'
    $recorded_json = [IO.File]::ReadAllText((Join-Path $script:run_directory 'download_errors.json')) | ConvertFrom-Json
    $recorded_errors = @($recorded_json)
    Assert-WorkerCondition ($recorded_errors.Count -eq 3) 'One or more failed transfer attempts were not persisted.'
    foreach ($attempt_error in $recorded_errors) {
        Assert-WorkerCondition ($attempt_error.error.exception_text -like ('*underlying_socket_cause_' + $attempt_error.attempt + '*') -and $attempt_error.error.hresult -match '^0x[0-9A-F]{8}$' -and ![string]::IsNullOrWhiteSpace($attempt_error.error.position)) 'An attempt lost its nested cause, HRESULT or source location.'
    }

    foreach ($permanent_kind in @('disk', 'invalid_data', 'tls')) {
        Initialize-DownloadFixture ('permanent_' + $permanent_kind)
        switch ($permanent_kind) {
            'disk' { $script:permanent_exception = [IO.IOException]::new('disk_write_failed') }
            'invalid_data' { $script:permanent_exception = [IO.InvalidDataException]::new('invalid_download_range') }
            'tls' { $script:permanent_exception = [Net.WebException]::new('tls_trust_failed', [Net.WebExceptionStatus]::TrustFailure) }
        }
        $script:receive_behavior = { throw $script:permanent_exception }
        $permanent = Get-WorkerFailure { Invoke-Download $official_url $script:download_destination 6>$null }
        Assert-WorkerCondition ($script:attempt_count -eq 1 -and $script:retry_delays.Count -eq 0 -and (Test-ExceptionIdentity $permanent $script:permanent_exception)) 'Permanent disk/data/TLS failure was retried or lost its original exception.'
    }

    Initialize-DownloadFixture 'http_forbidden_with_cleanup_failure'
    $script:http_response = [onestep_verification.download_fixture_response]::new(403, $true)
    $script:permanent_exception = [Net.WebException]::new('http_forbidden', $null, [Net.WebExceptionStatus]::ProtocolError, $script:http_response)
    $script:receive_behavior = { throw $script:permanent_exception }
    $forbidden = Get-WorkerFailure { Invoke-Download $official_url $script:download_destination 6>$null } 'http_forbidden'
    Assert-WorkerCondition ($script:attempt_count -eq 1 -and $script:retry_delays.Count -eq 0 -and (Test-ExceptionIdentity $forbidden $script:permanent_exception)) 'HTTP 403 was retried or response cleanup replaced its cause.'
    Assert-WorkerCondition ($script:http_response.close_count -eq 1 -and @($script:run_state.cleanup_errors).Count -eq 1) 'Response disposal failure was not separately retained.'

    Initialize-DownloadFixture 'error_journal_unavailable'
    $null = [IO.Directory]::CreateDirectory((Join-Path $script:run_directory 'download_errors.json'))
    $script:permanent_exception = [IO.IOException]::new('original_disk_full')
    $script:receive_behavior = { throw $script:permanent_exception }
    $journal_failure = Get-WorkerFailure { Invoke-Download $official_url $script:download_destination 6>$null } 'original_disk_full'
    Assert-WorkerCondition ((Test-ExceptionIdentity $journal_failure $script:permanent_exception) -and @($script:run_state.diagnostic_errors).Count -eq 1 -and $script:run_state.diagnostic_errors[0].operation -eq 'persist_download_error') 'Failure to persist the attempt journal replaced or hid the actual download failure.'

    Initialize-DownloadFixture 'untrusted_transport'
    $script:receive_behavior = { throw 'Untrusted URL reached the transport.' }
    $null = Get-WorkerFailure { Invoke-Download 'https://evil.example/fixture.iso' $script:download_destination 6>$null }
    Assert-WorkerCondition ($script:attempt_count -eq 0) 'Untrusted download origin reached the transport.'

    if ($Network) {
        foreach ($language_code in @('0804', '0404', '0409', '0809')) {
            $descriptor = Get-OfficialMediaDescriptor (Get-LanguageProfile $language_code)
            Assert-WorkerCondition ($descriptor.sha256 -cmatch '^[A-F0-9]{64}$' -and $descriptor.release -match '^\d{2}H[12]$') 'Live Microsoft hash/release verification failed.'
            $network_results += $descriptor
        }
    }
} finally {
    [Console]::SetError($saved_console_error)
    foreach ($function_name in $saved_functions.Keys) {
        if ($null -eq $saved_functions[$function_name]) { Remove-Item -LiteralPath ('Function:' + $function_name) -ErrorAction Stop }
        else { Set-Item -LiteralPath ('Function:' + $function_name) -Value $saved_functions[$function_name] -ErrorAction Stop }
    }
    $captured_error.Dispose()
    [IO.Directory]::Delete($script:worker_fixture_root, $true)
}
Write-Output "PASS: $script:worker_checks worker/Setup/download checks; no Windows registry or installation changes."
foreach ($descriptor in $network_results) { Write-Output "Verified Microsoft $($descriptor.release) $($descriptor.culture) SHA256: $($descriptor.sha256)" }
