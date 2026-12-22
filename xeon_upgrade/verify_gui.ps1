param([switch]$ProtocolOnly, [string]$AssemblyPath = '')
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if (!$AssemblyPath) { $AssemblyPath = Join-Path $PSScriptRoot 'bin/Release/net48/onestep_upgrade.exe' }
$assembly = [Reflection.Assembly]::LoadFrom($AssemblyPath)
$result_type = $assembly.GetType('onestep_upgrade.worker_result', $true)
$static_flags = [Reflection.BindingFlags]::Static -bor [Reflection.BindingFlags]::NonPublic
$read_result = $result_type.GetMethod('read', $static_flags, $null, [type[]]@([string], [int]), $null)
$test_directory = Join-Path ([IO.Path]::GetTempPath()) ('onestep_protocol_' + [Guid]::NewGuid().ToString('N'))
$null = New-Item -ItemType Directory -Path $test_directory
$result_path = Join-Path $test_directory 'result.json'
$script:passed = 0
$fallback_test_directory = $null
function Assert-True([bool]$Condition, [string]$Message) {
    if (!$Condition) { throw $Message }
    $script:passed++
}
function Save-Result($Value) {
    # The worker writes no byte order mark; Set-Content of Windows PowerShell 5.1 would add one.
    [IO.File]::WriteAllText($result_path, ($Value | ConvertTo-Json -Depth 8), (New-Object Text.UTF8Encoding($false)))
}
function Assert-ResultFailure([int]$ExitCode, [string]$Expected) {
    $caught = $null
    try { $null = $read_result.Invoke($null, [object[]]@([string]$test_directory, [int]$ExitCode)) }
    catch { $caught = $_.Exception }
    Assert-True ($null -ne $caught -and $caught.ToString().Contains($Expected)) "Expected result failure containing: $Expected"
}
try {
    $result = [ordered]@{
        schema_version = 1
        run_id = [IO.Path]::GetFileName($test_directory)
        operation = 'upgrade'
        status = 'setup_handoff'
        stage = 'setup_install'
        message = 'Setup accepted the upgrade; post-reboot completion is unverified.'
        primary_error = $null
        cleanup_errors = @()
        diagnostic_errors = @()
    }
    Save-Result $result
    $read = $read_result.Invoke($null, [object[]]@([string]$test_directory, [int]0))
    Assert-True ($read.status -eq 'setup_handoff') 'Valid handoff rejected'
    $result.status = 'already_current'
    $result.message = 'Current target verified and settings applied; no installation was started.'
    Save-Result $result
    $read = $read_result.Invoke($null, [object[]]@([string]$test_directory, [int]0))
    Assert-True ($read.status -eq 'already_current' -and $read.message -eq $result.message) 'Already-current result or its message was lost'
    $result.status = 'unknown_terminal_status'
    Save-Result $result
    Assert-ResultFailure 0 '未确认操作结果'
    $result.status = 'restart_required'
    $result.message = 'Setup accepted the upgrade; post-reboot completion is unverified.'
    Save-Result $result
    $read = $read_result.Invoke($null, [object[]]@([string]$test_directory, [int]0))
    Assert-True ($read.status -eq 'restart_required') 'Valid restart-required result rejected'
    Assert-ResultFailure 1 '退出码'
    $result.status = 'running'
    Save-Result $result
    Assert-ResultFailure 0 '未确认操作结果'
    $result.status = 'failed'
    $result.primary_error = @{ message = 'original nested failure'; type = 'System.IO.IOException'; hresult = '0x80070005'; inner = @(@{ message = 'original native cause' }) }
    Save-Result $result
    Assert-ResultFailure 0 'original nested failure'
    $result.primary_error.message = ('bounded API failure context ' * 50000) + 'original_large_api_cause'
    Save-Result $result
    Assert-ResultFailure 0 'original_large_api_cause'
    $result.primary_error.message = 'original nested failure'
    $result.status = 'setup_handoff'
    Save-Result $result
    Assert-ResultFailure 0 '未确认操作结果'
    $result.primary_error = $null
    $result.schema_version = 2
    Save-Result $result
    Assert-ResultFailure 0 '不匹配'
    $result.schema_version = 1
    $result.run_id = 'different_run'
    Save-Result $result
    Assert-ResultFailure 0 '不匹配'
    $result.run_id = [IO.Path]::GetFileName($test_directory)
    $result.operation = 'check'
    Save-Result $result
    Assert-ResultFailure 0 '不匹配'
    $result.operation = 'upgrade'
    $result.cleanup_errors = @(@{ message = 'rollback warning'; context = 'registry'; hresult = '0x80070005' })
    $result.diagnostic_errors = @(@{ message = 'primary log unavailable'; context = 'write' })
    Save-Result $result
    $read = $read_result.Invoke($null, [object[]]@([string]$test_directory, [int]0))
    $attention = $result_type.GetProperty('attention_count', [Reflection.BindingFlags]::Instance -bor [Reflection.BindingFlags]::NonPublic).GetValue($read)
    Assert-True ($attention -eq 2) 'Cleanup/diagnostic attention was lost'
    [IO.File]::WriteAllText($result_path, '{broken json', (New-Object Text.UTF8Encoding($false)))
    Assert-ResultFailure 0 '无法确认升级结果'
    [IO.File]::WriteAllText($result_path, '', (New-Object Text.UTF8Encoding($false)))
    Assert-ResultFailure 0 '为空'
    Remove-Item -LiteralPath $result_path
    Assert-ResultFailure 0 'result.json'
    $diagnostics_type = $assembly.GetType('onestep_upgrade.launcher_diagnostics', $true)
    $capture_method = $diagnostics_type.GetMethod('capture_stream', $static_flags)
    $capture_type = $assembly.GetType('onestep_upgrade.stream_capture', $true)
    $instance_flags = [Reflection.BindingFlags]::Instance -bor [Reflection.BindingFlags]::NonPublic
    $capture_errors_field = $capture_type.GetField('errors', $instance_flags)
    $capture_path_field = $capture_type.GetField('path', $instance_flags)
    $capture_text = ('bounded pipe capture 原始错误' + [Environment]::NewLine) * 1024
    $capture_bytes = [Text.Encoding]::UTF8.GetBytes($capture_text)
    foreach ($force_fallback in @($false, $true)) {
        $capture_path = Join-Path $test_directory $(if ($force_fallback) { 'blocked_log.txt' } else { 'stdout.txt' })
        if ($force_fallback) { $null = New-Item -ItemType Directory -Path $capture_path }
        $reader = [IO.StreamReader]::new([IO.MemoryStream]::new($capture_bytes, $false), [Text.Encoding]::UTF8)
        try {
            $task = $capture_method.Invoke($null, [object[]]@([IO.StreamReader]$reader, [string]$capture_path, [string]$test_directory, $null))
            $captured = $task.GetAwaiter().GetResult()
            $saved_path = [string]$capture_path_field.GetValue($captured)
            $capture_errors = $capture_errors_field.GetValue($captured)
            Assert-True ([IO.File]::ReadAllText($saved_path) -eq $capture_text) 'Pipe capture lost or changed output'
            if ($force_fallback) {
                $fallback_test_directory = [IO.Path]::GetDirectoryName($saved_path)
                Assert-True ($capture_errors.Count -gt 0 -and $saved_path -ne $capture_path) 'Capture failure did not preserve its cause and fallback location'
            } else {
                Assert-True ($capture_errors.Count -eq 0) 'Normal pipe capture reported a failure'
            }
        } finally { $reader.Dispose() }
    }
    $progress_type = $assembly.GetType('onestep_upgrade.worker_progress', $true)
    $read_progress = $progress_type.GetMethod('read', $static_flags)
    $progress_path = Join-Path $test_directory 'progress.json'
    $progress = [ordered]@{
        schema_version = 1; run_id = [IO.Path]::GetFileName($test_directory); operation = 'upgrade'; sequence = 1
        updated_utc = '2026-12-09T00:00:05Z'; stage = 'download_iso'; message = 'Measured transfer'; status = 'running'
        elapsed_seconds = 5.0; activity = 'download'; target = @{ release = '27H2'; edition = 'ProfessionalWorkstation'; version = $null; culture = 'zh-TW' }
        progress = @{ kind = 'bytes'; completed_bytes = 50; total_bytes = 100; percent = 50.0; bytes_per_second = 10.0; eta_seconds = 5.0; attempt = 1; max_attempts = 3 }
        steps = @(@{ operation = 'download_iso'; status = 'running'; started_utc = '2026-12-09T00:00:00Z'; ended_utc = $null })
    }
    function Save-Progress { [IO.File]::WriteAllText($progress_path, ($progress | ConvertTo-Json -Depth 8), (New-Object Text.UTF8Encoding($false))) }
    function Assert-ProgressFailure([long]$Sequence, [string]$Expected) {
        $caught = $null
        try { $null = $read_progress.Invoke($null, [object[]]@([string]$test_directory, [long]$Sequence)) }
        catch { $caught = $_.Exception }
        Assert-True ($null -ne $caught -and $caught.ToString().Contains($Expected)) "Expected progress failure containing: $Expected"
    }
    Save-Progress
    $snapshot = $read_progress.Invoke($null, [object[]]@([string]$test_directory, [long]0))
    Assert-True ($snapshot.sequence -eq 1 -and $snapshot.target.release -eq '27H2' -and $snapshot.steps.Count -eq 1) 'Progress lost target identity or stage history'
    $duplicate = $read_progress.Invoke($null, [object[]]@([string]$test_directory, [long]1))
    Assert-True ($null -eq $duplicate) 'Duplicate progress sequence was replayed'
    Assert-ProgressFailure 2 'backwards'
    foreach ($field in @('schema_version', 'run_id', 'operation')) {
        $saved = $progress[$field]
        $progress[$field] = $(if ($field -eq 'schema_version') { 2 } else { 'wrong_identity' })
        Save-Progress
        Assert-ProgressFailure 0 'identity'
        $progress[$field] = $saved
    }
    $progress.progress.completed_bytes = 101
    Save-Progress
    Assert-ProgressFailure 0 'Byte progress'
    $progress.progress.completed_bytes = 50
    $progress.progress.percent = 90
    Save-Progress
    Assert-ProgressFailure 0 'contradicts'
    $progress.progress.percent = 50
    $progress.progress.bytes_per_second = -1
    Save-Progress
    Assert-ProgressFailure 0 'valid range'
    $progress.progress.bytes_per_second = 10
    $progress.progress.attempt = 4
    Save-Progress
    Assert-ProgressFailure 0 'valid range'
    $progress.progress.attempt = 1
    $progress.progress = @{ kind = 'percent'; percent = 37.5 }
    Save-Progress
    $snapshot = $read_progress.Invoke($null, [object[]]@([string]$test_directory, [long]0))
    Assert-True ($snapshot.progress.percent -eq 37.5 -and $null -eq $snapshot.progress.total_bytes) 'Observed native percentage invented byte totals'
    $progress.progress = @{ kind = 'percent' }
    Save-Progress
    Assert-ProgressFailure 0 'observed percentage'
    $progress.progress = @{ kind = 'indeterminate' }
    Save-Progress
    $snapshot = $read_progress.Invoke($null, [object[]]@([string]$test_directory, [long]0))
    Assert-True ($null -eq $progress_type.GetProperty('measured_percent', $instance_flags).GetValue($snapshot)) 'Indeterminate progress invented a percentage'
    $progress.progress.percent = 0
    Save-Progress
    Assert-ProgressFailure 0 'contradictory'
    $progress.progress = @{ kind = 'unknown_kind' }
    Save-Progress
    Assert-ProgressFailure 0 'Unknown'
    $progress.progress = @{ kind = 'indeterminate' }
    $progress.updated_utc = 'invalid timestamp'
    Save-Progress
    Assert-ProgressFailure 0 'timestamp'
    $progress.updated_utc = '2026-12-09T00:00:05Z'
    $progress.steps[0].ended_utc = '2026-12-08T00:00:00Z'
    Save-Progress
    Assert-ProgressFailure 0 'before'
    [IO.File]::WriteAllText($progress_path, '', (New-Object Text.UTF8Encoding($false)))
    Assert-ProgressFailure 0 'empty'
    Remove-Item -LiteralPath $progress_path
    Assert-ProgressFailure 0 'progress.json'

    $sanitize_type = $assembly.GetType('onestep_upgrade.diagnostic_sanitizer', $true)
    $sanitize = $sanitize_type.GetMethod('sanitize', $static_flags)
    $sensitive = 'root failure -> inner HRESULT 0x80070005' + "`n" + 'https://user:password@software.download.prss.microsoft.com/test.iso?secret_token=hidden&other=hidden ABCDE-FGHIJ-KLMNO-PQRST-UVWXY' + "`n" + 'Authorization: Bearer hidden_authorization' + "`n" + 'Cookie: hidden_cookie' + "`n" + 'cause_end'
    $clean = [string]$sanitize.Invoke($null, [object[]]@([string]$sensitive))
    Assert-True ($clean.Contains('root failure -> inner HRESULT 0x80070005') -and $clean.Contains('cause_end')) 'Sanitization lost unrelated error evidence'
    Assert-True (!$clean.Contains('hidden') -and !$clean.Contains('password') -and !$clean.Contains('ABCDE-FGHIJ')) 'Sanitization leaked URL/header/key credentials'
    $escaped = 'raw API {"url":"https:\/\/software.download.prss.microsoft.com/test.iso?escaped_secret=must_not_share"}'
    $clean = [string]$sanitize.Invoke($null, [object[]]@([string]$escaped))
    Assert-True (!$clean.Contains('escaped_secret') -and !$clean.Contains('must_not_share') -and $clean.Contains('software.download.prss.microsoft.com/test.iso')) 'JSON-escaped signed URL leaked in sanitized diagnostics'
    $json_headers = '{"Authorization":"Bearer quoted_auth_secret","Cookie":"quoted_cookie_secret","inner":"preserve_this_cause"}'
    $clean = [string]$sanitize.Invoke($null, [object[]]@([string]$json_headers))
    Assert-True (!$clean.Contains('quoted_auth_secret') -and !$clean.Contains('quoted_cookie_secret') -and $clean.Contains('preserve_this_cause')) 'Quoted JSON authorization/cookie fields leaked or lost unrelated causes'
    $cross_chunk = (' ' * 4090) + 'https://example.microsoft.com/test.iso?boundary_secret=do_not_share' + "`n" + 'after_boundary'
    $clean = [string]$sanitize.Invoke($null, [object[]]@([string]$cross_chunk))
    Assert-True (!$clean.Contains('boundary_secret') -and $clean.Contains('after_boundary')) 'Chunk-boundary signed URL leaked or swallowed following evidence'
    $oversized = ('x' * 70000) + 'https://example.microsoft.com/oversized.iso?oversized_secret=do_not_share' + "`n" + 'after_oversized'
    $clean = [string]$sanitize.Invoke($null, [object[]]@([string]$oversized))
    Assert-True ($clean.Contains('oversized-token-redacted') -and !$clean.Contains('oversized_secret') -and $clean.Contains('after_oversized')) 'Oversized token was partially exposed or not explicitly redacted'

    $record_failure = $diagnostics_type.GetMethod('record_failure', $static_flags)
    $aggregate = [AggregateException]::new('Multiple original failures', [Exception[]]@([ComponentModel.Win32Exception]::new(5, 'branch_alpha'), [ComponentModel.Win32Exception]::new(123, 'branch_beta')))
    $null = $record_failure.Invoke($null, [object[]]@($aggregate, [string]'aggregate_fixture', [string]$test_directory))
    $aggregate_log = [IO.File]::ReadAllText((Join-Path $test_directory 'launcher_error.txt'))
    Assert-True ($aggregate_log.Contains('native_error_code=5') -and $aggregate_log.Contains('native_error_code=123') -and $aggregate_log.Contains('branch_beta')) 'Aggregate diagnosis lost a non-first branch native error code'
    $input_type = $assembly.GetType('onestep_upgrade.media_input', $true)
    $write_input = $input_type.GetMethod('write', $static_flags)
    $input_path = [string]$write_input.Invoke($null, [object[]]@([string]$test_directory, [string]'official_url', [string]'  https://software.download.prss.microsoft.com/test.iso?input_secret=private_only  '))
    $input_document = [IO.File]::ReadAllText($input_path) | ConvertFrom-Json
    Assert-True ($input_document.schema_version -eq 1 -and $input_document.run_id -eq [IO.Path]::GetFileName($test_directory) -and $input_document.mode -eq 'official_url' -and $input_document.value.StartsWith('https://')) 'Private media input lost its run identity, mode or trimmed URL'
    Remove-Item -LiteralPath $input_path
    foreach ($invalid_url in @('http://example.microsoft.com/test.iso', 'https://user:pass@example.microsoft.com/test.iso', "https://example.microsoft.com/test.iso`nunsafe")) {
        $caught = $null
        try { $null = $write_input.Invoke($null, [object[]]@([string]$test_directory, [string]'official_url', [string]$invalid_url)) }
        catch { $caught = $_.Exception }
        Assert-True ($null -ne $caught -and !(Test-Path -LiteralPath $input_path)) 'Invalid URL was persisted as media input'
    }
    $iso_fixture = Join-Path $test_directory 'fixture.iso'
    [IO.File]::WriteAllBytes($iso_fixture, [byte[]]@(1, 2, 3))
    $null = $write_input.Invoke($null, [object[]]@([string]$test_directory, [string]'local_iso', [string]$iso_fixture))
    $input_document = [IO.File]::ReadAllText($input_path) | ConvertFrom-Json
    Assert-True ($input_document.mode -eq 'local_iso' -and $input_document.value -eq [IO.Path]::GetFullPath($iso_fixture)) 'Local media input did not persist an absolute path'

    $report_type = $assembly.GetType('onestep_upgrade.diagnostic_report', $true)
    $create_report = $report_type.GetMethod('create', $static_flags)
    [IO.File]::WriteAllText($input_path, '{"value":"DO_NOT_EXPORT_INPUT"}', (New-Object Text.UTF8Encoding($false)))
    [IO.File]::WriteAllText((Join-Path $test_directory 'resolver_stdout.txt'), $sensitive, (New-Object Text.UTF8Encoding($false)))
    $result.status = 'failed'; $result.primary_error = @{ message = 'outer resolver failure'; inner = @(@{ message = 'original nested fixture cause'; hresult = '0x80070005' }) }
    Save-Result $result
    foreach ($payload_name in @('image_mount', 'dism_scratch')) {
        $payload_directory = Join-Path $test_directory $payload_name
        $null = New-Item -ItemType Directory -Path $payload_directory
        [IO.File]::WriteAllText((Join-Path $payload_directory 'payload.txt'), 'DO_NOT_EXPORT_MOUNTED_WINDOWS_PAYLOAD', (New-Object Text.UTF8Encoding($false)))
    }
    $report = $create_report.Invoke($null, [object[]]@([string]$test_directory, [string]'Failure fixture', [string]'Retain launcher exception details'))
    $report_path = [string]$report_type.GetField('path', $instance_flags).GetValue($report)
    $clipboard = [string]$report_type.GetField('clipboard_text', $instance_flags).GetValue($report)
    Assert-True ($clipboard.Contains('original nested fixture cause') -and $clipboard.Contains('resolver_stdout.txt') -and $clipboard.Contains('0x80070005')) 'Complete diagnostic report lost structured cause chains or original resolver output'
    Assert-True (!$clipboard.Contains('DO_NOT_EXPORT_INPUT') -and !$clipboard.Contains('secret_token') -and !$clipboard.Contains('hidden_authorization') -and !$clipboard.Contains('DO_NOT_EXPORT_MOUNTED_WINDOWS_PAYLOAD')) 'Diagnostic export exposed private input, credentials or mounted image payload'
    Assert-True ([IO.File]::ReadAllText($report_path) -eq $clipboard) 'Full-copy text differs from the complete sanitized export'
    $large_log = Join-Path $test_directory 'large_stdout.txt'
    [IO.File]::WriteAllText($large_log, (('bounded diagnostic line' + "`n") * 60000) + 'END_OF_LARGE_DIAGNOSIS', (New-Object Text.UTF8Encoding($false)))
    $large_report = $create_report.Invoke($null, [object[]]@([string]$test_directory, [string]'Large fixture', [string]'Full export must remain available'))
    $large_path = [string]$report_type.GetField('path', $instance_flags).GetValue($large_report)
    $large_preview = [string]$report_type.GetField('preview', $instance_flags).GetValue($large_report)
    Assert-True ($null -eq $report_type.GetField('clipboard_text', $instance_flags).GetValue($large_report) -and $report_type.GetField('preview_truncated', $instance_flags).GetValue($large_report) -and $large_preview.Length -lt 132000) 'Large diagnostics exceeded bounded UI/clipboard memory or hid truncation'
    Assert-True ([IO.File]::ReadAllText($large_path).Contains('END_OF_LARGE_DIAGNOSIS')) 'Full sanitized export silently truncated the original log'
    $launcher_source = @(Get-ChildItem -LiteralPath $PSScriptRoot -Filter '*.cs' | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join "`n"
    Assert-True (!$launcher_source.Contains('MessageBox.') -and $launcher_source -notmatch '2[0-9]H2') 'Launcher uses a generic message box or a hardcoded target release'

    # One catalogue: each key has every language, each stop and each change has its sentences, and no key is unused.
    $catalogue = @(Import-Csv -LiteralPath (Join-Path $PSScriptRoot 'ui_text.csv') -Encoding UTF8)
    foreach ($row in $catalogue) {
        $places = @('en', 'zh-TW', 'zh-CN' | ForEach-Object { (@([regex]::Matches($row.$_, '\{\d\}') | ForEach-Object { $_.Value } | Sort-Object) -join '') } | Select-Object -Unique)
        Assert-True ($row.en -and $row.'zh-TW' -and $row.'zh-CN' -and $places.Count -eq 1) "Text $($row.key) is incomplete or its placeholders differ"
    }
    $needed = @(Import-Csv -LiteralPath (Join-Path $PSScriptRoot 'error_codes.csv') -Encoding UTF8 | ForEach-Object { "stop.$($_.code)"; "next.$($_.code)" }) +
        @(Import-Csv -LiteralPath (Join-Path $PSScriptRoot 'optimizations.csv') -Encoding UTF8 | ForEach-Object { "optimization.$($_.id).name"; "optimization.$($_.id).loss" }) +
        @([regex]::Matches($launcher_source, '"((?:app|start|button|link|confirm|work|done|optimize|details|stop|next)\.[a-z_0-9]+)"') | ForEach-Object { $_.Groups[1].Value })
    $difference = @(Compare-Object @($catalogue.key | Sort-Object) @($needed | Select-Object -Unique | Sort-Object))
    Assert-True ($difference.Count -eq 0) "Catalogue and window differ: $(($difference | ForEach-Object { $_.InputObject + $_.SideIndicator }) -join ', ')"
} finally {
    Remove-Item -LiteralPath $test_directory -Recurse -Force
    if ($fallback_test_directory -and [IO.Path]::GetFileName($fallback_test_directory) -eq [IO.Path]::GetFileName($test_directory)) {
        Remove-Item -LiteralPath $fallback_test_directory -Recurse -Force
    }
}
if (!$ProtocolOnly) {
    # The window stands outside the screen and never takes the foreground. No page starts a script.
    Add-Type -AssemblyName System.Windows.Forms, System.Drawing
    [Windows.Forms.Application]::EnableVisualStyles()
    $type = $assembly.GetType('onestep_upgrade.main_window', $true)
    $text_type = $assembly.GetType('onestep_upgrade.ui_text', $true)
    $palette_type = $assembly.GetType('onestep_upgrade.ui_palette', $true)
    $data_type = $assembly.GetType('onestep_upgrade.assistant_data', $true)
    $close_check = $type.GetMethod('should_block_close', $static_flags)
    Assert-True (!$close_check.Invoke($null, @($true, [Windows.Forms.CloseReason]::WindowsShutDown))) 'Windows shutdown must not be blocked'
    Assert-True ($close_check.Invoke($null, @($true, [Windows.Forms.CloseReason]::UserClosing))) 'Unsafe user close was allowed'
    Assert-True (!$close_check.Invoke($null, @($false, [Windows.Forms.CloseReason]::UserClosing))) 'Idle user close was blocked'
    foreach ($pair in @(@('zh-TW', 'zh-TW'), @('zh-HK', 'zh-TW'), @('zh-CN', 'zh-CN'), @('zh-SG', 'zh-CN'), @('ja-JP', 'en'), @('en-GB', 'en'))) {
        Assert-True ($text_type.GetMethod('select', $static_flags).Invoke($null, @([Globalization.CultureInfo]::new($pair[0]))) -eq $pair[1]) "Wrong window language for $($pair[0])"
    }
    $user_sid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    $codes = @(Import-Csv -LiteralPath (Join-Path $PSScriptRoot 'error_codes.csv') -Encoding UTF8 | ForEach-Object { $_.code })
    foreach ($culture in @('en', 'zh-TW', 'zh-CN')) {
        foreach ($dark in @($false, $true)) {
            $text_type.GetField('culture', $static_flags).SetValue($null, $culture)
            $palette_type.GetField('dark', $static_flags).SetValue($null, $dark)
            $form = [Activator]::CreateInstance($type, [object[]]@($user_sid, '', $true))
            try {
                $form.Show()
                $data = [Activator]::CreateInstance($data_type)
                $data.edition = 'Professional'; $data.base_culture = 'zh-TW'; $data.support = 'unmet'; $data.encrypted = $true; $data.activated = $true
                $type.GetField('computer', $instance_flags).SetValue($form, $data)
                $page = $type.GetField('page', $instance_flags).GetValue($form)
                function Show-Page([string]$Name, [object[]]$Values = @()) {
                    $null = $type.GetMethod($Name, $instance_flags).Invoke($form, $Values)
                    [Windows.Forms.Application]::DoEvents()
                    # Nothing overlaps, leaves the page or needs scrolling.
                    $last = 0
                    foreach ($control in $page.Controls) {
                        Assert-True ($control.Top -ge $last -and $control.Right -le $page.ClientSize.Width -and $control.Bottom -le $page.ClientSize.Height) "$culture ${Name}: $($control.Name) does not fit"
                        $last = $control.Bottom
                    }
                    Assert-True (@($page.Controls.Find('show_details', $true)).Count -eq 1) "$Name has no link to the technical details"
                    Assert-True (@($page.Controls.Find('page_title', $true)).Count -eq 1) "$Name has no title"
                }
                $type.GetField('display_culture', $instance_flags).SetValue($form, 'zh-TW')
                Show-Page 'show_start'
                Assert-True (@($page.Controls | Where-Object { $_ -is [Windows.Forms.Button] }).Count -eq 1 -and $page.Controls.Find('language', $true)[0].Items.Count -eq 38) 'The start page needs one button and every language'
                Assert-True ($page.Controls.Find('language', $true)[0].SelectedItem -eq ([string][char]0x7E41 + [char]0x9AD4 + [char]0x4E2D + [char]0x6587)) 'The present language is not preselected'
                Assert-True ($page.Controls.Find('optimize', $true)[0].Checked -and @($page.Controls.Find('keep_edition', $true)).Count -eq 0) 'The switch is off or the second choice is in the way'
                Assert-True (($form.BackColor.GetBrightness() -lt 0.5) -eq $dark) 'The window ignores the theme'
                Assert-True ($type.GetMethod('notices', $instance_flags).Invoke($form, $null).Count -eq 3) 'A notice is missing before the start'
                $type.GetField('more_open', $instance_flags).SetValue($form, $true); Show-Page 'show_start'
                $page.Controls.Find('keep_edition', $true)[0].Checked = $true
                $data.support = 'met'; $data.encrypted = $false
                Assert-True ($type.GetMethod('notices', $instance_flags).Invoke($form, $null).Count -eq 0) 'A computer with nothing to say gets a confirmation page'
                $data.support = 'unknown'; $type.GetField('display_culture', $instance_flags).SetValue($form, 'ja-JP')
                Show-Page 'confirm_or_start'
                Assert-True (@($page.Controls.Find('confirm_start', $true)).Count -eq 1) 'The confirmation page has no single confirmation'
                Show-Page 'show_optimizations' @($false)
                Assert-True (!$page.Controls.Find('optimization_memory_integrity', $true)[0].Checked -and $page.Controls.Find('optimization_suggestions', $true)[0].Checked) 'The default selection is wrong'
                Show-Page 'show_optimizations' @($true)
                Assert-True (@($page.Controls.Find('restore_all', $true)).Count -eq 1) 'Windows 11 has no put-back button'
                Show-Page 'show_working' @('...', $true)
                $null = $type.GetMethod('show_progress', $instance_flags).Invoke($form, @('download', [double]43.2, [double]760))
                Assert-True ($page.Controls.Find('upgrade_status', $true)[0].Text.EndsWith('43%') -and $page.Controls.Find('progress', $true)[0].Value -eq 43) 'The measured progress is not shown'
                foreach ($code in $codes) { Show-Page 'show_stop' @($code, [string[]]@('Sample program')) }
            } finally { $form.Close(); $form.Dispose() }
        }
    }
    $dialog_report = [Activator]::CreateInstance($report_type, $true)
    $report_type.GetField('preview', $instance_flags).SetValue($dialog_report, 'Selectable diagnosis fixture')
    $report_type.GetField('clipboard_text', $instance_flags).SetValue($dialog_report, 'Complete diagnosis fixture')
    $dialog_type = $assembly.GetType('onestep_upgrade.diagnostic_window', $true)
    $dialog = $dialog_type.GetConstructor($instance_flags, $null, [type[]]@($report_type), $null).Invoke([object[]]@($dialog_report))
    try {
        $details = $dialog.Controls.Find('diagnostic_details', $true)[0]
        Assert-True ($details -is [Windows.Forms.RichTextBox] -and $details.ReadOnly -and !$details.WordWrap) 'Diagnostic text must be selectable, read-only and scrollable'
        Assert-True ($dialog.Controls.Find('copy_diagnosis', $true)[0].Enabled) 'Complete diagnosis copy action is unavailable'
    } finally { $dialog.Dispose() }
    foreach ($name in $type.GetField('scripts', $static_flags).GetValue($null)) {
        $resource = $assembly.GetManifestResourceStream($name)
        Assert-True ($null -ne $resource) "Missing embedded script: $name"
        try {
            $bom = New-Object byte[] 3
            $null = $resource.Read($bom, 0, 3)
            Assert-True ($name -notlike '*.ps1' -or $name -eq 'Fido.ps1' -or [BitConverter]::ToString($bom) -eq 'EF-BB-BF') "Embedded script lacks PowerShell 5.1 UTF-8 BOM: $name"
        } finally { $resource.Dispose() }
    }
    $file_version = [Diagnostics.FileVersionInfo]::GetVersionInfo($AssemblyPath)
    Assert-True ($file_version.FileVersion -match '^\d+\.\d+\.\d+\.\d+$' -and $file_version.ProductName -eq 'OneStep Upgrade') 'Version information is incomplete'
    Write-Output "PASS: $script:passed launcher protocol/GUI checks; no upgrade invoked."
} else {
    Write-Output "PASS: $script:passed launcher protocol checks; GUI and Windows execution not tested."
}
