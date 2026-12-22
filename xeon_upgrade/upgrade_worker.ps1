# Windows PowerShell 5.1. The worker owns the machine-wide upgrade lock.
param([switch]$LibraryOnly, [switch]$CheckOnly, [switch]$ResolveOnly, [string]$RunDirectory = '', [string]$TargetUserSid = '', [string]$MediaInputFile = '',
    [ValidateSet('workstation', 'keep')][string]$EditionChoice = 'workstation', [string]$DisplayLanguage = '', [string]$OptimizationIds = 'default', [switch]$AcceptUnsupported)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = New-Object Text.UTF8Encoding($false)
$ProgressPreference = 'SilentlyContinue'
. "$PSScriptRoot/upgrade_diagnostics.ps1"
. "$PSScriptRoot/hardware_policy.ps1"
. "$PSScriptRoot/system_settings.ps1"
. "$PSScriptRoot/media_inspection.ps1"
. "$PSScriptRoot/media_source.ps1"

function Assert-OfficialUrl([string]$Value) {
    $uri = [uri]$Value
    if (!$uri.IsAbsoluteUri -or $uri.Scheme -ne 'https' -or $uri.Port -ne 443 -or $uri.UserInfo -or $uri.Fragment -or
        $uri.DnsSafeHost -notin @('software.download.prss.microsoft.com', 'software-download.microsoft.com') -or
        !([IO.Path]::GetExtension($uri.AbsolutePath) -ieq '.iso')) {
        throw [ArgumentException]::new('下载地址不是受信任的微软官方 ISO 地址。')
    }
    return $uri
}

function Assert-Target($Hardware, $Language, [string]$Edition, [long]$FreeBytes, [int]$Build, [string]$EditionChoice = 'workstation') {
    $null = Assert-HardwareProfile -Hardware $Hardware
    $null = Get-LanguageProfile -InstallLanguage $Language
    $target_edition = Get-TargetEdition $Edition $EditionChoice
    if ($FreeBytes -lt 45GB) { throw (Add-FailureCode ([InvalidOperationException]::new('系统盘需要至少 45 GiB 可用空间。请释放空间后重试。')) 'upgrade.system.disk_space') }
    if ($Build -lt 19041) { throw (Add-FailureCode ([InvalidOperationException]::new('需要 Windows 10 2004 或更新版本。')) 'upgrade.system.build_too_old') }
    return [pscustomobject]@{ status = 'eligible_for_scan'; target_policy = 'latest_official_x64'; target_edition = $target_edition }
}

function Get-SystemLanguageProfile {
    # The host DISM may inspect its own OS. Newer offline images use the ISO's DISM instead.
    $dism = Join-Path $env:SystemRoot 'System32/dism.exe'
    $null = Assert-MicrosoftSignature $dism
    $log_path = Join-Path $script:run_directory 'system_language_dism.log'
    $process = Invoke-RecordedProcess 'system_language' $dism ('/English /Online /Get-Intl /LogPath:"' + $log_path + '"')
    if ($process.exit_code -ne 0) { throw [InvalidOperationException]::new("无法读取系统默认 UI 语言：$($process.exit_hex)，详见 $($process.stdout)。") }
    $culture = Get-DismField ([IO.File]::ReadAllText($process.stdout)) 'Default system UI language'
    return Get-LanguageProfile $culture
}

function Read-MediaInput([string]$Path) {
    if (!$Path) { return [pscustomobject]@{ mode = 'auto'; value = '' } }
    $full_path = [IO.Path]::GetFullPath($Path)
    $expected = Join-Path $script:run_directory 'media_input.json'
    if ($full_path -ine [IO.Path]::GetFullPath($expected)) { throw [Security.SecurityException]::new('媒体输入必须保存在本次私有诊断目录。') }
    $file = Get-Item -LiteralPath $full_path -ErrorAction Stop
    if (($file.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0 -or $file.Length -gt 65536) { throw [Security.SecurityException]::new('媒体输入文件类型或大小不符合要求。') }
    $input_value = [IO.File]::ReadAllText($full_path, [Text.Encoding]::UTF8) | ConvertFrom-Json
    if ($input_value.schema_version -ne 1 -or $input_value.run_id -cne $script:run_state.run_id -or
        $input_value.mode -notin @('official_url', 'local_iso') -or [string]::IsNullOrWhiteSpace($input_value.value)) {
        throw [IO.InvalidDataException]::new('媒体输入的版本、运行标识或来源类型无效。')
    }
    if ($input_value.mode -eq 'official_url') { $input_value.value = (Assert-OfficialUrl $input_value.value.Trim()).AbsoluteUri }
    else {
        $input_value.value = [IO.Path]::GetFullPath($input_value.value)
        if (![IO.File]::Exists($input_value.value) -or [IO.Path]::GetExtension($input_value.value) -ine '.iso') {
            throw [IO.FileNotFoundException]::new('选定的本地 ISO 不存在或不是 ISO 文件。', $input_value.value)
        }
    }
    # Signed URLs are transient secrets: never put them in argv or exported diagnostics.
    try { Remove-Item -LiteralPath $full_path -Force -ErrorAction Stop }
    catch { Add-CleanupError $_ 'remove_private_media_input' }
    return $input_value
}

function Copy-IsoStream($InputStream, $OutputStream, [long]$Offset, [long]$ExpectedBytes, $Clock,
    [string]$Activity = 'download', [string]$Message = '正在下载微软官方系统…', [int]$Attempt = 1, [int]$MaxAttempts = 1) {
    if ($Offset -lt 0 -or $ExpectedBytes -le 0 -or $Offset -gt $ExpectedBytes) { throw [ArgumentException]::new('Invalid stream-copy boundaries.') }
    $buffer = New-Object byte[] (1MB)
    $total = $Offset; $measurement_clock = [Diagnostics.Stopwatch]::StartNew()
    Write-UpgradeProgress -Kind bytes -CompletedBytes $total -TotalBytes $ExpectedBytes -Activity $Activity -Message $Message -Attempt $Attempt -MaxAttempts $MaxAttempts -Force
    while (($count = $InputStream.Read($buffer, 0, $buffer.Length)) -gt 0) {
        if ($Clock.Elapsed.TotalHours -gt 6) { throw [TimeoutException]::new('文件传输超过 6 小时，已停止。') }
        if ($total + $count -gt $ExpectedBytes) { throw [IO.InvalidDataException]::new('ISO 传输超出声明大小，已停止。') }
        $OutputStream.Write($buffer, 0, $count)
        $total += $count
        $measurement = Get-TransferMeasurement $total $ExpectedBytes $Offset $measurement_clock.Elapsed.TotalSeconds
        Write-UpgradeProgress -Kind bytes -CompletedBytes $total -TotalBytes $ExpectedBytes -BytesPerSecond $measurement.bytes_per_second -EtaSeconds $measurement.eta_seconds -Activity $Activity -Message $Message -Attempt $Attempt -MaxAttempts $MaxAttempts
    }
    if ($total -ne $ExpectedBytes) { throw [IO.EndOfStreamException]::new('ISO 传输不完整。') }
    $measurement = Get-TransferMeasurement $total $ExpectedBytes $Offset $measurement_clock.Elapsed.TotalSeconds
    Write-UpgradeProgress -Kind bytes -CompletedBytes $total -TotalBytes $ExpectedBytes -BytesPerSecond $measurement.bytes_per_second -EtaSeconds $measurement.eta_seconds -Activity $Activity -Message $Message -Attempt $Attempt -MaxAttempts $MaxAttempts -Force
    return [pscustomobject]@{ status = 'received'; total_bytes = $total; resumed_bytes = $Offset }
}

function Copy-LocalIso([string]$Source, [string]$Destination) {
    if ([IO.Path]::GetFullPath($Source) -ieq [IO.Path]::GetFullPath($Destination)) { throw [ArgumentException]::new('ISO source and private destination must differ.') }
    $input_stream = $null; $output_stream = $null
    try {
        $input_stream = [IO.File]::Open($Source, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read)
        if ($input_stream.Length -lt 3GB -or $input_stream.Length -gt 16GB) { throw [IO.InvalidDataException]::new('选定的 ISO 大小异常。') }
        $output_stream = [IO.File]::Open($Destination, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
        return Copy-IsoStream $input_stream $output_stream 0 $input_stream.Length ([Diagnostics.Stopwatch]::StartNew()) -Activity 'copy_iso' -Message '正在复制所选 ISO 到本次私有工作目录…'
    } finally {
        foreach ($resource in @($output_stream, $input_stream)) {
            if ($null -ne $resource) { try { $resource.Dispose() } catch { Add-CleanupError $_ 'local_iso_stream_dispose' } }
        }
    }
}

function Get-RecordedFileHash([string]$Path) {
    $stream = $null; $algorithm = $null
    try {
        $stream = [IO.File]::Open($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read)
        $total = $stream.Length
        if ($total -le 0) { throw [IO.InvalidDataException]::new('不能验证空的 ISO 文件。') }
        $algorithm = [Security.Cryptography.SHA256]::Create()
        $buffer = New-Object byte[] (1MB); $completed = 0L
        $clock = [Diagnostics.Stopwatch]::StartNew()
        Write-UpgradeProgress -Kind bytes -CompletedBytes 0 -TotalBytes $total -Activity 'verify_hash' -Message '正在读取 ISO 并计算 SHA256…' -Force
        while (($count = $stream.Read($buffer, 0, $buffer.Length)) -gt 0) {
            if ($completed + $count -gt $total) { throw [IO.InvalidDataException]::new('ISO 在验证期间改变大小。') }
            $null = $algorithm.TransformBlock($buffer, 0, $count, $buffer, 0)
            $completed += $count
            $measurement = Get-TransferMeasurement $completed $total 0 $clock.Elapsed.TotalSeconds
            Write-UpgradeProgress -Kind bytes -CompletedBytes $completed -TotalBytes $total -BytesPerSecond $measurement.bytes_per_second -EtaSeconds $measurement.eta_seconds -Activity 'verify_hash' -Message '正在读取 ISO 并计算 SHA256…'
        }
        if ($completed -ne $total -or $stream.Length -ne $total) { throw [IO.EndOfStreamException]::new('ISO 在验证期间改变大小或读取不完整。') }
        $null = $algorithm.TransformFinalBlock((New-Object byte[] 0), 0, 0)
        Write-UpgradeProgress -Kind bytes -CompletedBytes $completed -TotalBytes $total -Activity 'verify_hash' -Message 'SHA256 计算完成，正在比对官方值…' -Force
        return [BitConverter]::ToString($algorithm.Hash).Replace('-', '')
    } finally {
        foreach ($resource in @($algorithm, $stream)) {
            if ($null -ne $resource) { try { $resource.Dispose() } catch { Add-CleanupError $_ 'hash_resource_dispose' } }
        }
    }
}

function Get-TargetDisposition($Image, [string]$CurrentVersion, [string]$CurrentEdition, [string]$CurrentRelease) {
    $current = [version]$CurrentVersion; $target = [version]$Image.version
    if ($target.Major -ne 10 -or $target.Minor -ne 0 -or $target.Build -lt 22000 -or $target.Revision -lt 0 -or
        [string]::IsNullOrWhiteSpace($Image.edition) -or $Image.release -notmatch '^\d{2}H[12]$') {
        throw [IO.InvalidDataException]::new('映像目标没有完整、有效的 Windows 11 版本证据。')
    }
    if ($CurrentEdition -eq $Image.edition -and $CurrentRelease -eq $Image.release -and
        $current.Major -eq $target.Major -and $current.Minor -eq $target.Minor -and $current.Build -eq $target.Build -and $current.Revision -ge $target.Revision) {
        return 'already_current'
    }
    if ($target -lt $current) { throw (Add-FailureCode ([InvalidOperationException]::new("当前系统 $current 比已验证的官方媒体 $target 更新，已停止以避免降级。")) 'upgrade.system.newer_than_target') }
    return 'upgrade'
}

function Receive-IsoAttempt([uri]$Url, [string]$Destination, $Clock) {
    $offset = 0L
    if (Test-Path -LiteralPath $Destination) { $offset = (Get-Item -LiteralPath $Destination).Length }
    if ($offset -gt 16GB) { throw [IO.InvalidDataException]::new('现有下载文件大小异常。') }
    $request = [Net.HttpWebRequest]::Create($Url)
    $request.AllowAutoRedirect = $false; $request.Timeout = 60000; $request.ReadWriteTimeout = 60000
    if ($offset -gt 0) { $request.AddRange($offset) }
    $response = $null; $input_stream = $null; $output_stream = $null
    try {
        $response = $request.GetResponse()
        if ([int]$response.StatusCode -eq 200) {
            if ($offset -gt 0) { Write-Information -InformationAction Continue -MessageData ('服务器未接受断点续传，正在重新下载…') }
            $offset = 0L; $expected_bytes = $response.ContentLength
        } elseif ([int]$response.StatusCode -eq 206 -and $offset -gt 0) {
            $range = [regex]::Match($response.Headers['Content-Range'], '^bytes (\d+)-(\d+)/(\d+)$')
            if (!$range.Success -or [long]$range.Groups[1].Value -ne $offset -or [long]$range.Groups[2].Value + 1 -ne [long]$range.Groups[3].Value -or
                $response.ContentLength -ne ([long]$range.Groups[3].Value - $offset)) { throw [IO.InvalidDataException]::new('微软 ISO 断点响应范围异常。') }
            $expected_bytes = [long]$range.Groups[3].Value
        } else { throw [IO.InvalidDataException]::new("微软 ISO 响应状态异常：$([int]$response.StatusCode)") }
        if ($expected_bytes -lt 3GB -or $expected_bytes -gt 16GB) { throw [IO.InvalidDataException]::new('微软 ISO 镜像大小异常。') }
        $null = Write-AtomicJson (Join-Path $script:run_directory 'download_state.json') ([pscustomobject]@{ http_status = [int]$response.StatusCode; resumed_bytes = $offset; total_bytes = $expected_bytes; source_host = $Url.DnsSafeHost; observed_utc = [DateTime]::UtcNow.ToString('o') })
        $input_stream = $response.GetResponseStream()
        $mode = [IO.FileMode]::Create
        if ($offset -gt 0) { $mode = [IO.FileMode]::Append }
        $output_stream = [IO.File]::Open($Destination, $mode, [IO.FileAccess]::Write, [IO.FileShare]::None)
        return Copy-IsoStream $input_stream $output_stream $offset $expected_bytes $Clock -Attempt $script:download_attempt -MaxAttempts 3
    } finally {
        foreach ($resource in @($output_stream, $input_stream, $response)) {
            if ($null -ne $resource) { try { $resource.Dispose() } catch { Add-CleanupError $_ 'download_stream_dispose' } }
        }
    }
}

function Test-TransientDownloadError($Record) {
    $cause = $Record.Exception
    while ($null -ne $cause.InnerException -and $cause -isnot [Net.WebException] -and $cause -isnot [IO.EndOfStreamException]) { $cause = $cause.InnerException }
    if ($cause -is [IO.EndOfStreamException]) { return $true }
    if ($cause -isnot [Net.WebException]) { return $false }
    if ($null -ne $cause.Response) { return [int]$cause.Response.StatusCode -in @(408, 429, 500, 502, 503, 504) }
    return $cause.Status -in @([Net.WebExceptionStatus]::Timeout, [Net.WebExceptionStatus]::ConnectFailure, [Net.WebExceptionStatus]::ConnectionClosed, [Net.WebExceptionStatus]::ReceiveFailure, [Net.WebExceptionStatus]::SendFailure, [Net.WebExceptionStatus]::KeepAliveFailure)
}

function Invoke-Download {
    [CmdletBinding()]
    param([uri]$Url, [string]$Destination)
    $Url = Assert-OfficialUrl $Url.AbsoluteUri
    $clock = [Diagnostics.Stopwatch]::StartNew(); $failures = @()
    for ($attempt = 1; $attempt -le 3; $attempt++) {
        $script:download_attempt = $attempt
        try {
            if ($clock.Elapsed.TotalHours -gt 6) { throw [TimeoutException]::new('下载超过 6 小时，已停止。') }
            return Receive-IsoAttempt $Url $Destination $clock
        } catch {
            $failure = $_
            $failures += [pscustomobject]@{ attempt = $attempt; error = ConvertTo-ErrorDetail $failure 'download_attempt' }
            try { $null = Write-AtomicJson (Join-Path $script:run_directory 'download_errors.json') @($failures) }
            catch { $script:run_state.diagnostic_errors += ConvertTo-ErrorDetail $_ 'persist_download_error'; Write-RunState }
            $retry = Test-TransientDownloadError $failure
            $web_error = $failure.Exception
            while ($null -ne $web_error.InnerException -and $web_error -isnot [Net.WebException]) { $web_error = $web_error.InnerException }
            if ($web_error -is [Net.WebException] -and $null -ne $web_error.Response) {
                try { $web_error.Response.Dispose() } catch { Add-CleanupError $_ 'download_error_response_dispose' }
            }
            if (!$retry -or $attempt -eq 3 -or $clock.Elapsed.TotalHours -gt 6) { $PSCmdlet.ThrowTerminatingError($failure) }
            Write-Information -InformationAction Continue -MessageData ("下载中断，正在自动续传（$attempt/2）…")
            Start-Sleep -Seconds (3 * $attempt)
        }
    }
}

function Assert-MicrosoftSignature([string]$Path) {
    $signature = Get-AuthenticodeSignature -LiteralPath $Path -ErrorAction Stop
    if ($signature.Status -ne 'Valid' -or $null -eq $signature.SignerCertificate -or $signature.SignerCertificate.Subject -notmatch '(?:^|,\s*)O=Microsoft Corporation(?:,|$)') {
        throw [Security.SecurityException]::new("安装文件微软数字签名验证失败：$Path；状态：$($signature.Status)；$($signature.StatusMessage)")
    }
    return [pscustomobject]@{ path = $Path; status = 'verified'; signer = $signature.SignerCertificate.Subject; thumbprint = $signature.SignerCertificate.Thumbprint }
}

function Get-SetupArgument([switch]$Scan, [switch]$Bypass, [int]$ImageIndex = 0, [string]$ProductKey = '', [string]$DiagnosticPath = '') {
    $arguments = '/Auto Upgrade /Quiet /EULA Accept /DynamicUpdate Disable /MigrateDrivers All /ShowOOBE None'
    if ($Bypass) { $arguments = '/Product Server ' + $arguments }
    if ($ImageIndex -gt 0) { $arguments += ' /ImageIndex ' + $ImageIndex }
    if ($ProductKey) {
        if ($ProductKey -notmatch '^[A-Z0-9]{5}(?:-[A-Z0-9]{5}){4}$') { throw [ArgumentException]::new('Invalid media installation key format.') }
        $arguments += ' /PKey ' + $ProductKey
    }
    if ($DiagnosticPath) {
        if ($DiagnosticPath.IndexOf('"') -ge 0) { throw [ArgumentException]::new('Invalid diagnostic path.') }
        $arguments += ' /CopyLogs "' + (Join-Path $DiagnosticPath 'setup_failure.zip') + '"'
        if (!$Scan) {
            $arguments += ' /PostOOBE "' + (Join-Path $DiagnosticPath 'setupcomplete.cmd') + '"'
            $arguments += ' /PostRollback "' + (Join-Path $DiagnosticPath 'setuprollback.cmd') + '" /PostRollbackContext System'
        }
    }
    if ($Scan) { $arguments += ' /Compat ScanOnly /NoReboot' }
    return $arguments
}

function Get-SetupFailureCode([uint32]$Code) {
    switch ([long]$Code) {
        0xC1900208L { return 'upgrade.setup.program_blocked' }
        0xC1900204L { return 'upgrade.setup.cannot_keep_programs' }
        0xC190020EL { return 'upgrade.system.disk_space' }
        default { return 'upgrade.setup.failed' }
    }
}

# Setup writes the names of blocking programs to CompatData files in its Panther folder.
function Get-BlockingProgram([string]$Directory) {
    $names = @()
    foreach ($file in @(Get-ChildItem -LiteralPath $Directory -Filter 'CompatData*.xml' -File -Recurse -ErrorAction Ignore)) {
        $document = New-Object Xml.XmlDocument
        $document.XmlResolver = $null
        try { $document.Load($file.FullName) } catch { Add-CleanupError $_ 'read_compat_data'; continue }
        foreach ($info in $document.SelectNodes("//*[local-name()='CompatibilityInfo'][@BlockingType='Hard']")) {
            $name = $info.ParentNode.GetAttribute('Name')
            if ($name -and $names -notcontains $name) { $names += $name }
        }
    }
    return $names
}

function Get-SetupFailureMessage([uint32]$Code) {
    switch ([long]$Code) {
        0xC1900208L { return '应用或驱动阻挡升级，请查看相容性诊断。' }
        0xC1900204L { return '不能保留现有应用和设置，已停止。' }
        0xC1900200L { return '设备未通过安装程序的系统要求检查。' }
        0xC190020EL { return '安装程序判定可用磁盘空间不足。' }
        0xC1900215L { return '安装程序无法选定目标版本映像。' }
        default { return 'Windows 安装程序未完成请求，请查看完整安装诊断。' }
    }
}

# Media since 2026-12 has no product.ini any more; the inspected image names the same key.
function Get-MediaInstallationKey([string]$Root, [string]$Edition, $ImageKey = $null) {
    $path = Join-Path $Root 'sources/product.ini'
    if (!(Test-Path -LiteralPath $path -PathType Leaf -ErrorAction Stop)) {
        if ($null -eq $ImageKey -or $ImageKey.edition -cne $Edition) { throw [InvalidOperationException]::new("The official media names no installation key for $Edition.") }
        return $ImageKey.key
    }
    $content = Get-Content -LiteralPath $path -Raw -ErrorAction Stop
    $key_matches = [regex]::Matches($content, '(?im)^\s*' + [regex]::Escape($Edition) + '\s*=\s*([A-Z0-9]{5}(?:-[A-Z0-9]{5}){4})\s*$')
    if ($key_matches.Count -ne 1) { throw [InvalidOperationException]::new("官方媒体未提供唯一的 $Edition 安装选择密钥。") }
    # Microsoft's public media-selection key is not activation or proof of entitlement.
    return $key_matches[0].Groups[1].Value.ToUpperInvariant()
}

function New-PrivateRunDirectory {
    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Low')]
    param([string]$Requested)
    $parent = [Environment]::GetFolderPath([Environment+SpecialFolder]::CommonApplicationData)
    if (!$Requested) { $Requested = Join-Path $parent ('onestep_upgrade_' + [Guid]::NewGuid().ToString('N')) }
    $path = [IO.Path]::GetFullPath($Requested).TrimEnd('\', '/')
    if ([IO.Path]::GetDirectoryName($path) -ine $parent -or [IO.Path]::GetFileName($path) -notmatch '^onestep_upgrade_[a-f0-9]{32}$') {
        throw [ArgumentException]::new('The run directory must be a private run directory directly under ProgramData.')
    }
    if (!$PSCmdlet.ShouldProcess($path, 'Create private run directory')) { throw [OperationCanceledException]::new('Private directory creation was not requested.') }
    if (Test-Path -LiteralPath $path) {
        if (((Get-Item -LiteralPath $path -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { throw [Security.SecurityException]::new('A run directory cannot be a reparse point.') }
        if (Test-Path -LiteralPath (Join-Path $path 'result.json')) { throw [InvalidOperationException]::new('The run directory has already been used. Start a new run.') }
        $acl = Get-Acl -LiteralPath $path -ErrorAction Stop
        $allowed = @('S-1-5-18', 'S-1-5-32-544')
        foreach ($access in $acl.GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier])) {
            if ($access.AccessControlType -eq 'Allow' -and $access.IdentityReference.Value -notin $allowed) {
                throw [Security.SecurityException]::new('The existing run directory grants access outside Administrators and SYSTEM.')
            }
        }
        $owner = $acl.GetOwner([Security.Principal.SecurityIdentifier]).Value
        if ($owner -notin ($allowed + [Security.Principal.WindowsIdentity]::GetCurrent().User.Value)) { throw [Security.SecurityException]::new('The existing run directory has an unexpected owner.') }
    }
    $security = New-Object Security.AccessControl.DirectorySecurity
    $security.SetAccessRuleProtection($true, $false)
    foreach ($sid_type in @([Security.Principal.WellKnownSidType]::BuiltinAdministratorsSid, [Security.Principal.WellKnownSidType]::LocalSystemSid)) {
        $sid = New-Object Security.Principal.SecurityIdentifier($sid_type, $null)
        $rule = New-Object Security.AccessControl.FileSystemAccessRule($sid, 'FullControl', 'ContainerInherit,ObjectInherit', 'None', 'Allow')
        $security.AddAccessRule($rule)
    }
    if (!(Test-Path -LiteralPath $path)) { $null = [IO.Directory]::CreateDirectory($path, $security) }
    else { Set-Acl -LiteralPath $path -AclObject $security -ErrorAction Stop }
    return $path
}

function New-SetupHook {
    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Low')]
    param([string]$UserSid, $Image, [string]$DisplayCulture, [string[]]$Optimizations)
    if (!$PSCmdlet.ShouldProcess($script:run_directory, 'Prepare completion and rollback hooks')) { throw [OperationCanceledException]::new('Setup hook creation was not requested.') }
    $config = [pscustomobject]@{ schema_version = 3; run_id = $script:run_state.run_id; target_release = $Image.release; target_edition = $Image.edition; target_version = $Image.version; target_culture = $Image.culture; display_culture = $DisplayCulture; optimizations = @($Optimizations | Where-Object { $_ }); target_user_sid = $UserSid }
    $null = Write-AtomicJson (Join-Path $script:run_directory 'upgrade_config.json') $config
    foreach ($name in @('post_upgrade.ps1', 'upgrade_diagnostics.ps1', 'hardware_policy.ps1', 'system_settings.ps1', 'continuation.ps1', 'languages.csv', 'optimizations.csv', 'error_codes.csv')) {
        $source = Join-Path $PSScriptRoot $name; $target = Join-Path $script:run_directory $name
        if ([IO.Path]::GetFullPath($source) -ine [IO.Path]::GetFullPath($target)) { Copy-Item -LiteralPath $source -Destination $target -ErrorAction Stop }
    }
    # Encode only the invocation so batch parsing never sees arbitrary path characters.
    $escaped_path = $script:run_directory.Replace("'", "''")
    foreach ($hook in @(@('setupcomplete.cmd', ''), @('setuprollback.cmd', ' -Rollback'))) {
        $command = "& '$escaped_path\post_upgrade.ps1' -RunDirectory '$escaped_path'" + $hook[1]
        $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($command))
        $log_prefix = (Join-Path $script:run_directory ([IO.Path]::GetFileNameWithoutExtension($hook[0]))).Replace('%', '%%')
        $batch = '@echo off' + "`r`nsetlocal DisableDelayedExpansion`r`n" + '"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -EncodedCommand ' + $encoded + ' >"' + $log_prefix + '_stdout.txt" 2>"' + $log_prefix + '_stderr.txt"' + "`r`nexit /b %errorlevel%`r`n"
        [IO.File]::WriteAllText((Join-Path $script:run_directory $hook[0]), $batch, [Text.Encoding]::ASCII)
    }
    return $config
}

function Enable-CompatibilitySetting {
    foreach ($setting in @(
        @('HKLM:/SYSTEM/Setup/MoSetup', 'AllowUpgradesWithUnsupportedTPMOrCPU'),
        @('HKLM:/SYSTEM/Setup/LabConfig', 'BypassTPMCheck'),
        @('HKLM:/SYSTEM/Setup/LabConfig', 'BypassCPUCheck'),
        @('HKLM:/SYSTEM/Setup/LabConfig', 'BypassSecureBootCheck')
    )) {
        $plan = [pscustomobject]@{ id = $setting[1]; path = $setting[0]; name = $setting[1]; kind = 'DWord'; value = 1; reason = 'Native Setup reported a system-requirements block after hard CPU/RAM/architecture checks passed.'; applicability = 'applicable' }
        $null = Set-RecordedRegistryValue $plan 'compatibility'
    }
    return [pscustomobject]@{ status = 'applied'; method = 'upstream_product_server'; official_hardware_support = $false }
}

function Invoke-Upgrade([switch]$Check, [switch]$Resolve, [string]$UserSid, [string]$InputFile, [string]$EditionSelection = 'workstation', [string]$DisplayCulture = '', $Optimizations = $null, [bool]$UnsupportedAccepted = $true) {
    $mounted = $null; $handoff = $false; $keep_settings = $false
    $iso = Join-Path $script:run_directory 'windows11_official_x64.iso'
    Open-RegistryJournal (Join-Path $script:run_directory 'registry_backup.json')
    try {
        $input_media = Invoke-UpgradeStep 'media_input' '正在确认媒体来源选项…' { Read-MediaInput $InputFile }
        $script:run_state.media_input = [pscustomobject]@{ mode = $input_media.mode; source = Protect-DiagnosticText $input_media.value }
        $preflight = Invoke-UpgradeStep 'preflight' '正在检查处理器、系统版本及可用空间…' {
            $cv = Get-ItemProperty 'HKLM:/SOFTWARE/Microsoft/Windows NT/CurrentVersion' -ErrorAction Stop
            $language = Get-SystemLanguageProfile
            $hardware = Get-HardwareProfile
            $script:run_state.hardware = $hardware; $script:run_state.language = $language
            $drive = New-Object IO.DriveInfo([IO.Path]::GetPathRoot($env:SystemRoot))
            $target = Assert-Target $hardware $language.install_language $cv.EditionID $drive.AvailableFreeSpace ([int]$cv.CurrentBuildNumber) $EditionSelection
            $script:run_state.target_edition = $target.target_edition
            $display = Get-DisplayLanguagePlan $language.culture $DisplayCulture $target.target_edition
            $current_release = ''
            if ($null -ne $cv.PSObject.Properties['DisplayVersion']) { $current_release = [string]$cv.DisplayVersion }
            if (@(Get-Process -ErrorAction Stop | Where-Object { $_.ProcessName -in @('setup', 'setupprep', 'setuphost') }).Count -gt 0) { throw (Add-FailureCode ([InvalidOperationException]::new('Windows 安装程序已在运行。')) 'upgrade.system.setup_running') }
            if ((Test-Path 'HKLM:/SOFTWARE/Microsoft/Windows/CurrentVersion/Component Based Servicing/RebootPending' -ErrorAction Stop) -or
                (Test-Path 'HKLM:/SOFTWARE/Microsoft/Windows/CurrentVersion/WindowsUpdate/Auto Update/RebootRequired' -ErrorAction Stop)) { throw (Add-FailureCode ([InvalidOperationException]::new('系统有待完成的更新，请先重新启动后再运行。')) 'upgrade.system.restart_pending') }
            $identity = New-Object Security.Principal.SecurityIdentifier($UserSid)
            if ($identity.Value -notmatch '^S-1-(?:5-21|12-1)-[0-9]+-[0-9]+-[0-9]+-[0-9]+$' -or !(Test-Path -LiteralPath ('HKLM:/SOFTWARE/Microsoft/Windows NT/CurrentVersion/ProfileList/' + $UserSid) -ErrorAction Stop)) { throw [InvalidOperationException]::new('无法确认原始使用者的配置文件。') }
            return [pscustomobject]@{ current_version = "10.0.$($cv.CurrentBuildNumber).$($cv.UBR)"; current_edition = $cv.EditionID; current_release = $current_release; language = $language; target_edition = $target.target_edition; display = $display }
        }
        if ($Check) { $script:run_state.status = 'check_passed'; $script:run_state.message = '设备初步检查通过；安装程序相容性尚未验证。'; return }
        $descriptor = Invoke-UpgradeStep 'resolve_catalog' '正在读取微软官网当前提供的最新 Windows 11 x64 版本…' {
            $media = Get-OfficialMediaDescriptor $preflight.language
            $script:run_state.media = $media
            return $media
        }
        $script:run_state.message = "已确认官网当前提供 Windows 11 $($descriptor.release)，目标版本 $($preflight.target_edition)，语言 $($descriptor.culture)。"
        Write-UpgradeProgress -Force
        $source = Invoke-UpgradeStep 'resolve_media' '正在解析本次系统映像来源…' {
            if ($input_media.mode -eq 'local_iso') { return [pscustomobject]@{ mode = 'local_iso'; value = $input_media.value } }
            $url = if ($input_media.mode -eq 'official_url') { Assert-OfficialUrl $input_media.value } else { Resolve-OfficialIso $preflight.language $descriptor }
            return [pscustomobject]@{ mode = 'official_url'; value = $url }
        }
        if ($Resolve) { $script:run_state.status = 'source_resolved'; $script:run_state.message = '官方目标及来源已解析；尚未验证 ISO 内容。'; return }
        if ($source.mode -eq 'local_iso') {
            $null = Invoke-UpgradeStep 'copy_iso' '正在准备所选的本地官方 ISO…' { Copy-LocalIso $source.value $iso }
        } else {
            $null = Invoke-UpgradeStep 'download' ("正在下载官方 Windows 11 $($descriptor.release) 镜像…") { Invoke-Download $source.value $iso }
        }
        $null = Invoke-UpgradeStep 'verify_hash' '正在核对微软官方 SHA256…' {
            $actual = Get-RecordedFileHash $iso
            if ($actual -cne $descriptor.sha256) { throw (Add-FailureCode ([Security.SecurityException]::new("ISO SHA256 不匹配：预期 $($descriptor.sha256)，实际 $actual。")) 'upgrade.media.hash_mismatch') }
            return [pscustomobject]@{ status = 'verified'; sha256 = $actual }
        }
        $mounted = Invoke-UpgradeStep 'mount_iso' '正在挂载并检查官方安装文件…' { Mount-DiskImage -ImagePath $iso -PassThru -ErrorAction Stop }
        $media_info = Invoke-UpgradeStep 'inspect_image' '正在确认映像实际版本、语言与签名…' {
            $volumes = @($mounted | Get-Volume -ErrorAction Stop | Where-Object { $_.DriveLetter })
            if ($volumes.Count -ne 1) { throw [InvalidOperationException]::new('无法确定唯一的 ISO 挂载卷。') }
            $root = "$($volumes[0].DriveLetter):\"
            $null = Assert-MicrosoftSignature (Join-Path $root 'setup.exe')
            $null = Assert-MicrosoftSignature (Join-Path $root 'sources/setupprep.exe')
            $cleanup_before = $script:run_state.cleanup_errors.Count
            $image = Get-EditionImage $root $preflight.language $descriptor $preflight.target_edition
            if ($script:run_state.cleanup_errors.Count -gt $cleanup_before) { throw [InvalidOperationException]::new('映像检查的清理未完整完成，已停止安装。') }
            $script:run_state.media | Add-Member -NotePropertyName image -NotePropertyValue $image
            return [pscustomobject]@{ root = $root; image = $image; key = Get-MediaInstallationKey $root $preflight.target_edition $script:image_default_key }
        }
        $disposition = Get-TargetDisposition $media_info.image $preflight.current_version $preflight.current_edition $preflight.current_release
        $null = New-SetupHook $UserSid $media_info.image $preflight.display.display_culture $Optimizations
        if ($disposition -eq 'already_current') {
            $null = Invoke-UpgradeStep 'apply_current_settings' '已确认系统符合本次官方目标，正在套用可还原设置…' { Invoke-DefaultOptimization $script:run_state.hardware $UserSid $preflight.target_edition $Optimizations }
            $keep_settings = $true
            $script:run_state.status = 'already_current'; $script:run_state.message = "当前已符合 Windows 11 $($descriptor.release)；设置已处理，无需重新安装。"
            return
        }
        $setup = Join-Path $media_info.root 'setup.exe'; $bypass = $false
        $scan = Invoke-UpgradeStep 'compatibility_scan' '正在检查应用、驱动和版本迁移条件…' {
            Invoke-RecordedProcess 'native_scan' $setup (Get-SetupArgument -Scan -ImageIndex $media_info.image.image_index -ProductKey $media_info.key -DiagnosticPath $script:run_directory)
        }
        Copy-SetupDiagnostic 'native_scan'
        if ($scan.exit_code -eq 0xC1900200L) {
            if (!$UnsupportedAccepted) { throw (Add-FailureCode ([InvalidOperationException]::new('Setup reports unmet Microsoft requirements; start again with -AcceptUnsupported after the user confirmed.')) 'upgrade.setup.confirm_requirements') }
            $null = Invoke-UpgradeStep 'compatibility_settings' '标准检查遇到系统需求限制，正在尝试可还原的兼容路径…' { Enable-CompatibilitySetting }
            $bypass = $true; $setup = Join-Path $media_info.root 'sources/setupprep.exe'
            $scan = Invoke-UpgradeStep 'compatibility_rescan' '正在重新检查兼容条件；应用、驱动及迁移阻挡仍会停止升级…' {
                Invoke-RecordedProcess 'compatibility_scan' $setup (Get-SetupArgument -Scan -Bypass -ImageIndex $media_info.image.image_index -ProductKey $media_info.key -DiagnosticPath $script:run_directory)
            }
            Copy-SetupDiagnostic 'compatibility_scan'
        }
        if ($scan.exit_code -ne 0xC1900210L) {
            if ($scan.exit_code -eq 0xC1900208L) { $script:run_state.detail = [pscustomobject]@{ programs = @(Get-BlockingProgram (Join-Path $script:run_directory 'setup_logs')) } }
            throw (Add-FailureCode ([InvalidOperationException]::new((Get-SetupFailureMessage $scan.exit_code) + ' ' + $scan.exit_hex)) (Get-SetupFailureCode $scan.exit_code))
        }
        $install = Invoke-UpgradeStep 'install' '正在保留文件、应用及账户升级；Windows 将自动重新启动…' {
            Invoke-RecordedProcess 'install' $setup (Get-SetupArgument -Bypass:$bypass -ImageIndex $media_info.image.image_index -ProductKey $media_info.key -DiagnosticPath $script:run_directory)
        }
        if ($install.exit_code -notin @(0, 3010, 1641)) { throw (Add-FailureCode ([InvalidOperationException]::new((Get-SetupFailureMessage $install.exit_code) + ' ' + $install.exit_hex)) (Get-SetupFailureCode $install.exit_code)) }
        $handoff = $true
        $script:run_state.status = 'setup_handoff'; $script:run_state.message = '安装程序已接手；重启后的实际版本和设置结果记录在 post_upgrade_result.json。'
        if ($install.exit_code -eq 3010) {
            $script:run_state.status = 'restart_required'
            Write-RunState -Required
            $restart = Invoke-RecordedProcess 'restart' (Join-Path $env:SystemRoot 'System32/shutdown.exe') '/r /t 60 /c "Windows 11 upgrade restart"'
            if ($restart.exit_code -ne 0) { throw [InvalidOperationException]::new("安装阶段完成但自动重启失败：$($restart.exit_hex)。请保存工作后手动重启。") }
        }
    } catch {
        Write-RunFailure $_
        Copy-SetupDiagnostic 'failure'
        throw
    } finally {
        if (!$handoff -and !$script:setup_process_active) {
            if (!$keep_settings) { try { $null = Restore-RegistryJournal } catch { Add-CleanupError $_ 'restore_registry_journal' } }
            if ($null -ne $mounted) { try { $null = Dismount-DiskImage -ImagePath $iso -ErrorAction Stop } catch { Add-CleanupError $_ 'unmount_iso' } }
        }
        elseif ($script:setup_process_active) {
            $script:run_state.message += ' 安装进程仍可能运行；已保留挂载和兼容设置，避免中断正在执行的安装。'
        }
        Write-RunState
        Write-UpgradeProgress -Force
    }
}

if (!$LibraryOnly) {
    $guard = $null; $acquired = $false; $initialized = $false; $exit_code = 1
    try {
        if ($CheckOnly -and $ResolveOnly) { throw [ArgumentException]::new('CheckOnly and ResolveOnly are mutually exclusive.') }
        $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
        $principal = New-Object Security.Principal.WindowsPrincipal($identity)
        if (!$principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { throw [UnauthorizedAccessException]::new('需要管理员权限。') }
        if (!$TargetUserSid) { $TargetUserSid = $identity.User.Value }
        $directory = New-PrivateRunDirectory $RunDirectory
        $operation = 'upgrade'
        if ($CheckOnly) { $operation = 'check' } elseif ($ResolveOnly) { $operation = 'resolve' }
        Initialize-RunState $directory $operation
        $initialized = $true
        $guard = New-Object Threading.Mutex($false, 'Global\onestep_upgrade_worker')
        try { $acquired = $guard.WaitOne(0) }
        catch [Threading.AbandonedMutexException] { $acquired = $true; Add-CleanupError $_ 'abandoned_worker_mutex' }
        if (!$acquired) { throw (Add-FailureCode ([InvalidOperationException]::new('已有另一个升级或恢复任务正在运行。')) 'upgrade.task.already_running') }
        # An empty selection stays an empty array: $null would mean the default list.
        [string[]]$selected = @(if ($OptimizationIds -eq 'default') { Get-DefaultOptimizationId } else { $OptimizationIds -split ',' | Where-Object { $_ } })
        Assert-OptimizationId $selected
        Invoke-Upgrade -Check:$CheckOnly -Resolve:$ResolveOnly -UserSid $TargetUserSid -InputFile $MediaInputFile -EditionSelection $EditionChoice -DisplayCulture $DisplayLanguage -Optimizations $selected -UnsupportedAccepted $AcceptUnsupported.IsPresent
        $script:run_state.ok = $true
        $exit_code = 0
    } catch {
        if ($initialized -and $script:run_state.status -ne 'failed') { Write-RunFailure $_ }
        else { [Console]::Error.WriteLine((Protect-DiagnosticText $_.Exception.ToString())) }
        if ($initialized -and $script:run_state.code) { $exit_code = Get-ClassExitCode (Get-FailureEntry $script:run_state.code).class }
    } finally {
        if ($null -ne $guard) {
            try { if ($acquired) { $guard.ReleaseMutex() }; $guard.Dispose() }
            catch { if ($initialized) { Add-CleanupError $_ 'release_worker_mutex' }; [Console]::Error.WriteLine($_.Exception.ToString()); $exit_code = 1 }
        }
        if ($initialized) { Write-RunState }
    }
    exit $exit_code
}
