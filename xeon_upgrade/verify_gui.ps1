param([switch]$ProtocolOnly, [string]$AssemblyPath = '')
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if (!$AssemblyPath) { $AssemblyPath = Join-Path $PSScriptRoot 'bin/Release/net48/flyoobe_upgrade.exe' }
$assembly = [Reflection.Assembly]::LoadFrom($AssemblyPath)
$result_type = $assembly.GetType('flyoobe_upgrade.worker_result', $true)
$static_flags = [Reflection.BindingFlags]::Static -bor [Reflection.BindingFlags]::NonPublic
$read_result = $result_type.GetMethod('read', $static_flags)
$test_directory = Join-Path ([IO.Path]::GetTempPath()) ('flyoobe_protocol_' + [Guid]::NewGuid().ToString('N'))
$null = New-Item -ItemType Directory -Path $test_directory
$result_path = Join-Path $test_directory 'result.json'
$script:passed = 0
$fallback_test_directory = $null
function Assert-True([bool]$Condition, [string]$Message) {
    if (!$Condition) { throw $Message }
    $script:passed++
}
function Save-Result($Value) {
    $Value | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $result_path -Encoding UTF8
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
    $diagnostics_type = $assembly.GetType('flyoobe_upgrade.launcher_diagnostics', $true)
    $capture_method = $diagnostics_type.GetMethod('capture_stream', $static_flags)
    $capture_type = $assembly.GetType('flyoobe_upgrade.stream_capture', $true)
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
} finally {
    Remove-Item -LiteralPath $test_directory -Recurse -Force
    if ($fallback_test_directory -and [IO.Path]::GetFileName($fallback_test_directory) -eq [IO.Path]::GetFileName($test_directory)) {
        Remove-Item -LiteralPath $fallback_test_directory -Recurse -Force
    }
}
if (!$ProtocolOnly) {
    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing
    $type = $assembly.GetType('flyoobe_upgrade.upgrade_form', $true)
    $close_check = $type.GetMethod('should_block_close', $static_flags)
    Assert-True (!$close_check.Invoke($null, @($true, [Windows.Forms.CloseReason]::WindowsShutDown))) 'Windows shutdown must not be blocked'
    Assert-True ($close_check.Invoke($null, @($true, [Windows.Forms.CloseReason]::UserClosing))) 'Unsafe user close was allowed'
    Assert-True (!$close_check.Invoke($null, @($false, [Windows.Forms.CloseReason]::UserClosing))) 'Idle user close was blocked'
    $form = [Activator]::CreateInstance($type, [object[]]@($false))
    try {
        $form.Show()
        [Windows.Forms.Application]::DoEvents()
        $buttons = @($form.Controls | Where-Object { $_ -is [Windows.Forms.Button] })
        Assert-True ($buttons.Count -eq 1 -and $buttons[0].Text -eq '一键升级') 'Expected exactly one upgrade action'
        Assert-True ($form.Text -match '26H2' -and $form.ClientSize.Width -eq 620) 'Unexpected localized window'
        foreach ($name in @('upgrade_worker.ps1', 'upgrade_diagnostics.ps1', 'hardware_policy.ps1', 'system_settings.ps1', 'media_inspection.ps1', 'post_upgrade.ps1')) {
            $resource = $assembly.GetManifestResourceStream($name)
            Assert-True ($null -ne $resource) "Missing embedded script: $name"
            try {
                $bom = New-Object byte[] 3
                $null = $resource.Read($bom, 0, 3)
                Assert-True ([BitConverter]::ToString($bom) -eq 'EF-BB-BF') "Embedded script lacks PowerShell 5.1 UTF-8 BOM: $name"
            } finally { $resource.Dispose() }
        }
        $bitmap = New-Object Drawing.Bitmap($form.Width, $form.Height)
        try {
            $form.DrawToBitmap($bitmap, (New-Object Drawing.Rectangle(0, 0, $form.Width, $form.Height)))
            $bitmap.Save((Join-Path $PSScriptRoot 'preview.png'), [Drawing.Imaging.ImageFormat]::Png)
        } finally { $bitmap.Dispose() }
    } finally { $form.Close(); $form.Dispose() }
    Write-Output "PASS: $script:passed launcher protocol/GUI checks; no upgrade invoked."
} else {
    Write-Output "PASS: $script:passed launcher protocol checks; GUI and Windows execution not tested."
}
