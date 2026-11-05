# Windows PowerShell 5.1 worker. The launcher owns the process and private run directory.
param([switch]$LibraryOnly, [switch]$CheckOnly, [switch]$ResolveOnly)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false)
$ProgressPreference = 'SilentlyContinue'

function Assert-OfficialUrl([string]$Value) {
    $uri = [uri]$Value
    if ($uri.Scheme -ne 'https' -or $uri.Port -ne 443 -or $uri.UserInfo -or
        $uri.DnsSafeHost -notin @('software.download.prss.microsoft.com', 'software-download.microsoft.com')) {
        throw '下载地址不是受信任的微软官方 ISO 地址。'
    }
    return $uri
}

function Get-SetupArgument([switch]$Scan) {
    $arguments = '/Product Server /Auto Upgrade /Quiet /EULA Accept /DynamicUpdate Disable /MigrateDrivers All /ShowOOBE None'
    if ($Scan) { $arguments += ' /Compat ScanOnly /NoReboot' }
    return $arguments
}

function Assert-Target($Cpu, [string]$Language, [string]$Edition, [long]$FreeBytes, [bool]$Is64Bit, [int]$Build) {
    if (!$Is64Bit -or $Cpu -notmatch 'Xeon.*E5-2680\s+v4') { throw '此专版仅适用于 Xeon E5-2680 v4 的 64 位 Windows。' }
    if ($Language -ne '0804') { throw '当前系统的原始安装语言不是简体中文，无法保证保留应用，已停止。' }
    if ($Edition -notin @('Core', 'CoreSingleLanguage', 'Professional', 'ProfessionalEducation', 'Education')) { throw "当前版本 $Edition 不适用官方零售 ISO 的保留应用升级。" }
    if ($FreeBytes -lt 45GB) { throw '系统盘需要至少 45 GB 可用空间。请释放空间后重试。' }
    if ($Build -lt 19041) { throw '需要 Windows 10 2004 或更新版本。' }
}

function Get-OfficialHash {
    $page = Invoke-WebRequest 'https://www.microsoft.com/en-us/software-download/windows11' -UseBasicParsing -TimeoutSec 60
    $row = [regex]::Match($page.Content, '(?is)<tr[^>]*>\s*<td[^>]*>\s*Chinese Simplified 64-bit\s*</td>\s*<td[^>]*>\s*([A-Fa-f0-9]{64})\s*</td>')
    if (!$row.Success) { throw '微软官网未提供可识别的简体中文 SHA256，已停止以保护系统。' }
    return $row.Groups[1].Value.ToUpperInvariant()
}

function Resolve-OfficialIso {
    $fido = Join-Path $PSScriptRoot 'Fido.ps1'
    if (!(Test-Path $fido)) { $fido = Join-Path $PSScriptRoot 'vendor/Fido.ps1' }
    $powershell = Join-Path $env:SystemRoot 'System32/WindowsPowerShell/v1.0/powershell.exe'
    $out = Join-Path $PSScriptRoot 'resolver_output.txt'
    $err = Join-Path $PSScriptRoot 'resolver_error.txt'
    $process = Start-Process $powershell -ArgumentList "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$fido`" -Win 11 -Rel Latest -Lang `"Chinese (Simplified)`" -Arch x64 -GetUrl" -WindowStyle Hidden -PassThru -RedirectStandardOutput $out -RedirectStandardError $err
    $null = $process.Handle
    if (!$process.WaitForExit(180000)) { $process.Kill(); $process.Dispose(); throw '微软官方 ISO 链接请求超过 3 分钟，已停止。' }
    $process.WaitForExit()
    if ($process.ExitCode -ne 0) {
        $result = [IO.File]::ReadAllText($out)
        $exit_code = $process.ExitCode
        $process.Dispose()
        if ($result -match 'Sentinel|715-123130') { throw "微软暂时拒绝此网络的下载请求（代码 $exit_code）。请稍后重新运行。" }
        throw "微软 ISO 链接请求失败，代码 $exit_code。详见 resolver_output.txt。"
    }
    $process.Dispose()
    $urls = @([regex]::Matches([IO.File]::ReadAllText($out), 'https://[^\s<>"'']+').Value | Where-Object { $_ -match '\.iso(?:\?|$)' })
    if ($urls.Count -ne 1) { throw '未能取得唯一的微软官方 ISO 地址。请稍后重试。' }
    return Assert-OfficialUrl $urls[0]
}

function Copy-IsoStream($InputStream, $OutputStream, [long]$Offset, [long]$ExpectedBytes, $Clock) {
    $buffer = New-Object byte[] (1MB)
    $total = $Offset
    $last_percent = -1
    while (($count = $InputStream.Read($buffer, 0, $buffer.Length)) -gt 0) {
        if ($Clock.Elapsed.TotalHours -gt 6) { throw '下载超过 6 小时，已停止。' }
        if ($total + $count -gt $ExpectedBytes) { throw 'ISO 下载超出声明大小，已停止。' }
        $OutputStream.Write($buffer, 0, $count)
        $total += $count
        $percent = [int]($total * 100 / $ExpectedBytes)
        if ($percent -ne $last_percent) { Write-Output "正在下载微软官方系统：$percent%"; $last_percent = $percent }
    }
    if ($total -ne $ExpectedBytes) { throw 'ISO 下载不完整。' }
}

function Receive-IsoAttempt([uri]$Url, [string]$Destination, $Clock) {
    $offset = 0L
    if (Test-Path -LiteralPath $Destination) { $offset = (Get-Item -LiteralPath $Destination).Length }
    if ($offset -gt 16GB) { throw '现有下载文件大小异常。' }
    $request = [Net.HttpWebRequest]::Create($Url)
    $request.AllowAutoRedirect = $false
    $request.Timeout = 60000
    $request.ReadWriteTimeout = 60000
    if ($offset -gt 0) { $request.AddRange($offset) }
    $response = $request.GetResponse()
    try {
        if ([int]$response.StatusCode -eq 200) {
            if ($offset -gt 0) { Write-Output '服务器未接受断点续传，正在重新下载…' }
            $offset = 0L
            $expected_bytes = $response.ContentLength
        } elseif ([int]$response.StatusCode -eq 206 -and $offset -gt 0) {
            $range = [regex]::Match($response.Headers['Content-Range'], '^bytes (\d+)-(\d+)/(\d+)$')
            if (!$range.Success -or [long]$range.Groups[1].Value -ne $offset -or
                [long]$range.Groups[2].Value + 1 -ne [long]$range.Groups[3].Value -or
                $response.ContentLength -ne ([long]$range.Groups[3].Value - $offset)) { throw '微软 ISO 断点响应范围异常。' }
            $expected_bytes = [long]$range.Groups[3].Value
        } else { throw '微软 ISO 响应状态异常。' }
        if ($expected_bytes -lt 3GB -or $expected_bytes -gt 16GB) { throw '微软 ISO 镜像大小异常。' }
        [pscustomobject]@{ http_status = [int]$response.StatusCode; resumed_bytes = $offset; total_bytes = $expected_bytes; source_host = $Url.DnsSafeHost; observed_utc = [DateTime]::UtcNow.ToString('o') } |
            ConvertTo-Json | Set-Content -LiteralPath (Join-Path $PSScriptRoot 'download_state.json') -Encoding UTF8
        $input_stream = $response.GetResponseStream()
        try {
            $mode = [IO.FileMode]::Create
            if ($offset -gt 0) { $mode = [IO.FileMode]::Append }
            $output_stream = [IO.File]::Open($Destination, $mode, [IO.FileAccess]::Write, [IO.FileShare]::None)
            try { Copy-IsoStream $input_stream $output_stream $offset $expected_bytes $Clock }
            finally { $output_stream.Dispose() }
        } finally { $input_stream.Dispose() }
    } finally { $response.Dispose() }
}

function Invoke-Download([uri]$Url, [string]$Destination) {
    $Url = Assert-OfficialUrl $Url.AbsoluteUri
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $first_cause = $null
    for ($attempt = 1; $attempt -le 3; $attempt++) {
        try {
            if ($clock.Elapsed.TotalHours -gt 6) { throw '下载超过 6 小时，已停止。' }
            Receive-IsoAttempt $Url $Destination $clock
            return
        } catch {
            if ($null -eq $first_cause) { $first_cause = $_ }
            $transport_error = $_.Exception
            while ($null -ne $transport_error.InnerException -and $transport_error -isnot [Net.WebException]) { $transport_error = $transport_error.InnerException }
            $http_status = $null
            if ($transport_error -is [Net.WebException] -and $null -ne $transport_error.Response) { $http_status = [int]$transport_error.Response.StatusCode }
            $entry = "attempt=$attempt; hresult=$($transport_error.HResult); http=$http_status; first=$($first_cause.Exception.Message); current=$($_.Exception.Message)"
            Add-Content -LiteralPath (Join-Path $PSScriptRoot 'download_error.txt') -Value $entry -Encoding UTF8
            $permanent = $null -ne $http_status -and $http_status -in @(400, 401, 403, 404, 416)
            if ($attempt -eq 3 -or $permanent -or $clock.Elapsed.TotalHours -gt 6) {
                throw "微软 ISO 下载失败。首次原因：$($first_cause.Exception.Message)；最后原因：$($_.Exception.Message)"
            }
            Write-Output "下载中断，正在自动续传（$attempt/2）…"
            Start-Sleep -Seconds (3 * $attempt)
        }
    }
}

function Assert-MicrosoftSignature([string]$Path) {
    $signature = Get-AuthenticodeSignature -LiteralPath $Path
    if ($signature.Status -ne 'Valid' -or $signature.SignerCertificate.Subject -notmatch '(?:^|,\s*)O=Microsoft Corporation(?:,|$)') { throw "安装文件微软数字签名验证失败：$Path" }
}

function Invoke-Upgrade {
    param([switch]$Check, [switch]$Resolve)
    $stage = '检查设备'
    $image = $null
    $registry_backup = @()
    $handoff = $false
    $iso = Join-Path $PSScriptRoot 'windows11_zh_cn_x64.iso'
    try {
        Write-Output '正在检查设备及可用空间…'
        $cv = Get-ItemProperty 'HKLM:/SOFTWARE/Microsoft/Windows NT/CurrentVersion'
        $language = (Get-ItemProperty 'HKLM:/SYSTEM/CurrentControlSet/Control/Nls/Language').InstallLanguage
        $cpu = (Get-CimInstance Win32_Processor | Select-Object -First 1).Name
        $drive = New-Object IO.DriveInfo([IO.Path]::GetPathRoot($env:SystemRoot))
        Assert-Target $cpu $language $cv.EditionID $drive.AvailableFreeSpace ([Environment]::Is64BitOperatingSystem) ([int]$cv.CurrentBuildNumber)
        if (Get-Process setup, setupprep, setuphost -ErrorAction SilentlyContinue) { throw 'Windows 安装程序已在运行。' }
        if ((Test-Path 'HKLM:/SOFTWARE/Microsoft/Windows/CurrentVersion/Component Based Servicing/RebootPending') -or (Test-Path 'HKLM:/SOFTWARE/Microsoft/Windows/CurrentVersion/WindowsUpdate/Auto Update/RebootRequired')) { throw '系统有待完成的更新，请先重新启动后再运行。' }
        if ($Check) { Write-Output '设备检查通过；未修改系统。'; return }
        $stage = '获取官方镜像'
        Write-Output '正在获取微软官方最新版简体中文系统…'
        $hash = Get-OfficialHash
        $url = Resolve-OfficialIso
        if ($Resolve) { Write-Output "官方下载源验证通过；SHA256：$hash"; return }
        $stage = '下载官方镜像'
        Invoke-Download $url $iso
        $stage = '验证镜像'
        Write-Output '正在验证系统完整性，请稍候…'
        if ((Get-FileHash $iso -Algorithm SHA256).Hash -ne $hash) { throw 'ISO 与微软官方 SHA256 不匹配，已停止。' }
        $image = Mount-DiskImage -ImagePath $iso -PassThru
        $volume = $image | Get-Volume
        $root = "$($volume.DriveLetter):\"
        $setup = Join-Path $root 'sources/setupprep.exe'
        Assert-MicrosoftSignature $setup
        Assert-MicrosoftSignature (Join-Path $root 'setup.exe')
        $wim = Join-Path $root 'sources/install.wim'
        if (!(Test-Path $wim)) { $wim = Join-Path $root 'sources/install.esd' }
        $indexes = @(Get-WindowsImage -ImagePath $wim)
        $matching = @($indexes | ForEach-Object { Get-WindowsImage -ImagePath $wim -Index $_.ImageIndex } | Where-Object { $_.EditionId -eq $cv.EditionID -and $_.Architecture -eq 9 -and $_.Languages -contains 'zh-CN' })
        if ($matching.Count -ne 1) { throw '官方镜像没有唯一匹配的简体中文系统版本，已停止以保留应用。' }
        if ([version]$matching[0].Version -le [version]"10.0.$($cv.CurrentBuildNumber).$($cv.UBR)") { throw '当前系统已经是相同或更新版本，无需升级。' }
        $stage = '配置兼容性绕过'
        # Snapshot values; restore on every pre-handoff failure. Never disable TPM/Secure Boot themselves.
        $changes = @(
            @('HKLM:/SYSTEM/Setup/MoSetup', 'AllowUpgradesWithUnsupportedTPMOrCPU'),
            @('HKLM:/SYSTEM/Setup/LabConfig', 'BypassTPMCheck'),
            @('HKLM:/SYSTEM/Setup/LabConfig', 'BypassCPUCheck'),
            @('HKLM:/SYSTEM/Setup/LabConfig', 'BypassSecureBootCheck'),
            @('HKLM:/SOFTWARE/Microsoft/Windows/CurrentVersion/OOBE', 'BypassNRO')
        )
        foreach ($change in $changes) {
            $path, $name = $change
            $key = Get-Item $path -ErrorAction SilentlyContinue
            $exists = $null -ne $key -and $key.GetValueNames() -contains $name
            $registry_backup += [pscustomobject]@{ path = $path; name = $name; exists = $exists; value = $(if ($exists) { $key.GetValue($name) } else { $null }); kind = $(if ($exists) { $key.GetValueKind($name).ToString() } else { 'DWord' }) }
            $registry_backup | ConvertTo-Json | Set-Content (Join-Path $PSScriptRoot 'registry_backup.json') -Encoding UTF8
            if (!(Test-Path $path)) { New-Item $path -Force | Out-Null }
            New-ItemProperty $path -Name $name -Value 1 -PropertyType DWord -Force | Out-Null
        }
        $registry_backup | ConvertTo-Json | Set-Content (Join-Path $PSScriptRoot 'registry_backup.json') -Encoding UTF8
        $stage = '相容性检查'
        Write-Output '正在检查应用、驱动及文件保留条件…'
        $scan = Start-Process $setup -ArgumentList (Get-SetupArgument -Scan) -PassThru -Wait -WindowStyle Hidden
        $scan_code = [BitConverter]::ToUInt32([BitConverter]::GetBytes([int]$scan.ExitCode), 0)
        if ($scan_code -ne 0xC1900210L) { throw ('安装兼容性检查未通过：0x{0:X8}。已停止，未改为全新安装。' -f $scan_code) }
        $stage = '启动保留应用升级'
        Write-Output '正在升级，将自动重启。请勿关机…'
        $install = Start-Process $setup -ArgumentList (Get-SetupArgument) -PassThru -Wait -WindowStyle Hidden
        if ($install.ExitCode -notin @(0, 3010, 1641)) { throw ('Windows 安装返回错误：0x{0:X8}' -f ([BitConverter]::ToUInt32([BitConverter]::GetBytes([int]$install.ExitCode), 0))) }
        $handoff = $true
        if ($install.ExitCode -eq 3010) { & "$env:SystemRoot/System32/shutdown.exe" /r /t 60 /c 'Windows 11 升级即将重新启动'; if ($LASTEXITCODE -ne 0) { throw "自动重启失败：$LASTEXITCODE" } }
    } catch {
        $detail = "stage=$stage`r`n$($_ | Out-String)`r`n$($_.ScriptStackTrace)"
        [IO.File]::WriteAllText((Join-Path $PSScriptRoot 'upgrade_error.txt'), $detail, (New-Object Text.UTF8Encoding($false)))
        Write-Output "升级已停止：$($_.Exception.Message)"
        throw
    } finally {
        if (!$handoff) {
            foreach ($entry in $registry_backup) {
                try {
                    if ($entry.exists) { New-ItemProperty $entry.path -Name $entry.name -Value $entry.value -PropertyType $entry.kind -Force | Out-Null }
                    else { Remove-ItemProperty $entry.path -Name $entry.name -ErrorAction Stop }
                } catch { Write-Warning "恢复配置失败：$($entry.path)/$($entry.name)：$_" }
            }
            if ($null -ne $image) { Dismount-DiskImage -ImagePath $iso -ErrorAction Continue | Out-Null }
        }
    }
}

if (!$LibraryOnly) {
    try { Invoke-Upgrade -Check:$CheckOnly -Resolve:$ResolveOnly; exit 0 } catch { Write-Error $_ -ErrorAction Continue; exit 1 }
}
