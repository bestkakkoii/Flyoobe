param([switch]$Network, [switch]$Download)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/upgrade_worker.ps1" -LibraryOnly
$script:passed = 0
function Assert-True($Condition, [string]$Message) {
    if (!$Condition) { throw $Message }
    $script:passed++
}
function Assert-Throws([scriptblock]$Action, [string]$Message) {
    $threw = $false
    try { & $Action | Out-Null } catch { $threw = $true }
    Assert-True $threw $Message
}
Assert-Target 'Intel(R) Xeon(R) CPU E5-2680 v4 @ 2.40GHz' '0804' Professional 50GB $true 19045
Assert-Throws { Assert-Target 'Intel Core i7' '0804' Professional 50GB $true 19045 } 'Wrong CPU accepted'
Assert-Throws { Assert-Target 'Xeon E5-2680 v4' '0404' Professional 50GB $true 19045 } 'Cross-language upgrade accepted'
Assert-Throws { Assert-Target 'Xeon E5-2680 v4' '0804' Enterprise 50GB $true 19045 } 'Unsupported edition accepted'
Assert-Throws { Assert-Target 'Xeon E5-2680 v4' '0804' Professional 44GB $true 19045 } 'Low space accepted'
Assert-Throws { Assert-Target 'Xeon E5-2680 v4' '0804' Professional 50GB $false 19045 } '32-bit OS accepted'
Assert-Throws { Assert-Target 'Xeon E5-2680 v4' '0804' Professional 50GB $true 18363 } 'Old OS accepted'
foreach ($bad in @('http://software.download.prss.microsoft.com/a.iso', 'https://software.download.prss.microsoft.com.evil.example/a.iso', 'https://evil.example/a.iso', 'https://user@software.download.prss.microsoft.com/a.iso', 'https://software.download.prss.microsoft.com:444/a.iso')) {
    Assert-Throws { Assert-OfficialUrl $bad } "Unsafe URL accepted: $bad"
}
Assert-True ((Assert-OfficialUrl 'https://software.download.prss.microsoft.com/a.iso').Scheme -eq 'https') 'Official URL rejected'
$scan = Get-SetupArgument -Scan
$install = Get-SetupArgument
Assert-True ($scan -match '/Compat ScanOnly' -and $scan -match '/NoReboot') 'Scan must not install or reboot'
Assert-True ($install -match '/Auto Upgrade' -and $install -notmatch '/Auto (Clean|DataOnly)' -and $install -notmatch '/NoReboot') 'Preservation/reboot contract broken'
Assert-True ($install -match '/ShowOOBE None' -and $install -match '/Product Server' -and $install -match '/EULA Accept') 'Bypass/consent contract broken'
Assert-True ([BitConverter]::ToUInt32([BitConverter]::GetBytes([int]-1047526896), 0) -eq 0xC1900210L) 'Signed scan exit decoding failed'
$tokens = $null; $parse_errors = $null
[Management.Automation.Language.Parser]::ParseFile("$PSScriptRoot/upgrade_worker.ps1", [ref]$tokens, [ref]$parse_errors) | Out-Null
Assert-True ($parse_errors.Count -eq 0) 'Worker parsing failed'
$clock = [Diagnostics.Stopwatch]::StartNew()
$input_stream = New-Object IO.MemoryStream(,[byte[]](1, 2, 3, 4, 5))
$output_stream = New-Object IO.MemoryStream
try {
    Copy-IsoStream $input_stream $output_stream 0 5 $clock | Out-Null
    Assert-True ([BitConverter]::ToString($output_stream.ToArray()) -eq '01-02-03-04-05') 'Download bytes changed'
    $input_stream.Position = 0; $output_stream.SetLength(0)
    Assert-Throws { Copy-IsoStream $input_stream $output_stream 0 6 $clock } 'Truncated download accepted'
    $input_stream.Position = 0; $output_stream.SetLength(0)
    Assert-Throws { Copy-IsoStream $input_stream $output_stream 0 4 $clock } 'Overlong download accepted'
    Assert-True ($output_stream.Length -eq 0) 'Overlong response wrote past its declared bound'
    $input_stream.Position = 2; $output_stream.SetLength(0)
    Copy-IsoStream $input_stream $output_stream 2 5 $clock | Out-Null
    Assert-True ([BitConverter]::ToString($output_stream.ToArray()) -eq '03-04-05') 'Resume offset handling failed'
    $input_stream.Position = 0; $output_stream.SetLength(0)
    $expired_clock = [pscustomobject]@{ Elapsed = [pscustomobject]@{ TotalHours = 7 } }
    Assert-Throws { Copy-IsoStream $input_stream $output_stream 0 5 $expired_clock } 'Six-hour download bound ignored'
} finally { $input_stream.Dispose(); $output_stream.Dispose() }
$original_attempt = (Get-Item Function:Receive-IsoAttempt).ScriptBlock
$script:attempt_count = 0
$script:retry_delays = @()
try {
    function Start-Sleep([int]$Seconds) { $script:retry_delays += $Seconds }
    function Receive-IsoAttempt {
        $script:attempt_count++
        if ($script:attempt_count -lt 3) { throw (New-Object IO.IOException("simulated interruption $script:attempt_count")) }
    }
    Invoke-Download 'https://software.download.prss.microsoft.com/test.iso' 'unused-test-destination' | Out-Null
    Assert-True ($script:attempt_count -eq 3 -and ($script:retry_delays -join ',') -eq '3,6') 'Transient download recovery failed'
    $script:attempt_count = 0
    function Receive-IsoAttempt { $script:attempt_count++; throw (New-Object IO.IOException("simulated cause $script:attempt_count")) }
    $failure = ''
    try { Invoke-Download 'https://software.download.prss.microsoft.com/test.iso' 'unused-test-destination' | Out-Null } catch { $failure = $_.Exception.Message }
    Assert-True ($script:attempt_count -eq 3 -and $failure -match 'simulated cause 1' -and $failure -match 'simulated cause 3') 'Retry bound or first/last cause lost'
    $script:attempt_count = 0
    Assert-Throws { Invoke-Download 'https://evil.example/test.iso' 'unused-test-destination' } 'Download entry point accepted an unofficial host'
    Assert-True ($script:attempt_count -eq 0) 'Untrusted URL reached the transport'
} finally {
    Set-Item Function:Receive-IsoAttempt $original_attempt
    Remove-Item Function:Start-Sleep
}
if ($Network -or $Download) {
    $hash = Get-OfficialHash
    Assert-True ($hash -match '^[A-F0-9]{64}$') 'Official hash unavailable'
    $url = Resolve-OfficialIso
    Assert-True ($url.AbsolutePath -match '(?i)zh[-_]cn.*\.iso$') 'Resolved image is not Simplified Chinese'
    Write-Output "Verified official ISO resolver and hash: $hash"
    if ($Download) {
        $iso_path = Join-Path $PSScriptRoot 'verification.iso'
        Invoke-Download $url $iso_path
        Assert-True ((Get-FileHash $iso_path -Algorithm SHA256).Hash -eq $hash) 'Downloaded ISO hash mismatch'
        $mounted = Mount-DiskImage -ImagePath $iso_path -PassThru
        try {
            $root = "$((Get-Volume -DiskImage $mounted).DriveLetter):\"
            Assert-MicrosoftSignature (Join-Path $root 'sources/setupprep.exe')
            Assert-MicrosoftSignature (Join-Path $root 'setup.exe')
            $images = @(Get-WindowsImage -ImagePath (Join-Path $root 'sources/install.wim'))
            Assert-True ($images.Count -gt 0) 'No editions in image'
            $image = Get-WindowsImage -ImagePath (Join-Path $root 'sources/install.wim') -Index $images[0].ImageIndex
            Assert-True ($image.Architecture -eq 9 -and $image.Languages -contains 'zh-CN') 'Unexpected image metadata'
            Write-Output "Verified ISO signatures and DISM metadata: $($image.Version) / $($image.EditionId)"
        } finally { Dismount-DiskImage -ImagePath $iso_path | Out-Null }
    }
}
Write-Output "PASS: $script:passed checks"
