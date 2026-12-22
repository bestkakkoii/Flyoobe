# Use the engine from the verified ISO, not the older Windows 10 in-box DISM.
# Primary contracts: learn.microsoft.com/windows-hardware/manufacture/desktop/
# dism-supported-platforms and dism-image-management-command-line-options-s14.
Set-StrictMode -Version Latest

function Get-DismField([string]$Text, [string]$Name) {
    $pattern = '(?im)^[\t ]*' + [regex]::Escape($Name) + '[\t ]*:[\t ]*([^\r\n]+?)[\t ]*\r?$'
    $found = [regex]::Matches($Text, $pattern)
    if ($found.Count -ne 1) { throw [IO.InvalidDataException]::new("DISM /English output did not contain one '$Name' field.") }
    return $found[0].Groups[1].Value.Trim()
}

function Get-DismImageIndex([string]$Text) {
    $found = [regex]::Matches($Text, '(?im)^[\t ]*Index[\t ]*:[\t ]*([1-9][0-9]*)[\t ]*\r?$')
    if ($found.Count -eq 0) { throw [IO.InvalidDataException]::new('DISM returned no readable image indexes.') }
    $indexes = @($found | ForEach-Object { [int]$_.Groups[1].Value })
    if (@($indexes | Select-Object -Unique).Count -ne $indexes.Count) { throw [IO.InvalidDataException]::new('DISM returned duplicate image indexes.') }
    return $indexes
}

function ConvertFrom-DismImageInfo([string]$Text, [int]$ExpectedIndex) {
    $index = [int](Get-DismField $Text 'Index')
    if ($index -ne $ExpectedIndex -or $index -lt 1) { throw [IO.InvalidDataException]::new('DISM image index did not match the requested index.') }
    # DISM's banner has its own Version field; inspect only the image block.
    $image_start = [regex]::Match($Text, '(?im)^[\t ]*Index[\t ]*:').Index
    $image_text = $Text.Substring($image_start)
    $edition = Get-DismField $image_text 'Edition'
    $architecture = Get-DismField $image_text 'Architecture'
    $version = [version](Get-DismField $image_text 'Version')
    $language_header = [regex]::Matches($image_text, '(?im)^[\t ]*Languages[\t ]*:[\t ]*([^\r\n]*)\r?$')
    if ($language_header.Count -ne 1) { throw [IO.InvalidDataException]::new('DISM returned no unique language section.') }
    $header = $language_header[0]
    $lines = @($header.Groups[1].Value) + @($image_text.Substring($header.Index + $header.Length) -split '\r?\n')
    $languages = @(); $default_language = ''
    foreach ($line in $lines) {
        if (!$line.Trim()) { continue }
        $language = [regex]::Match($line, '^[\t ]*([A-Za-z]{2,3}(?:-[A-Za-z0-9]{2,8})+)[\t ]*(\(Default\))?[\t ]*$')
        if (!$language.Success) { break }
        $culture = $language.Groups[1].Value
        if ($languages -contains $culture) { throw [IO.InvalidDataException]::new('DISM returned duplicate language entries.') }
        $languages += $culture
        if ($language.Groups[2].Success) {
            if ($default_language) { throw [IO.InvalidDataException]::new('DISM returned multiple default languages.') }
            $default_language = $culture
        }
    }
    if ($languages.Count -eq 0 -or !$default_language) { throw [IO.InvalidDataException]::new('DISM did not identify a default image language.') }
    return [pscustomobject]@{ image_index = $index; edition = $edition; architecture = $architecture; version = $version.ToString(); languages = @($languages); default_language = $default_language }
}

function ConvertTo-DismPathArgument([string]$Path) {
    if (!$Path -or $Path.IndexOfAny([char[]]@('"', "`r", "`n", [char]0)) -ge 0) { throw [ArgumentException]::new('Invalid DISM path argument.') }
    # Every path is a file or named child directory, never a quoted drive root.
    return '"' + $Path.TrimEnd('\', '/') + '"'
}

function Get-MediaDismArgument {
    param(
        [ValidateSet('inventory', 'export', 'mount', 'unmount')][string]$Action,
        [string]$ImagePath = '', [int]$Index = 0, [string]$MountPath = '',
        [string]$DestinationPath = '', [string]$ScratchPath, [string]$LogPath
    )
    $arguments = '/English /ScratchDir:' + (ConvertTo-DismPathArgument $ScratchPath) + ' /LogPath:' + (ConvertTo-DismPathArgument $LogPath) + ' /LogLevel:3'
    switch ($Action) {
        'inventory' {
            $arguments += ' /Get-ImageInfo /ImageFile:' + (ConvertTo-DismPathArgument $ImagePath)
            if ($Index -gt 0) { $arguments += ' /Index:' + $Index }
        }
        'export' {
            if ($Index -lt 1) { throw [ArgumentOutOfRangeException]::new('Index') }
            $arguments += ' /Export-Image /SourceImageFile:' + (ConvertTo-DismPathArgument $ImagePath) + ' /SourceIndex:' + $Index
            $arguments += ' /DestinationImageFile:' + (ConvertTo-DismPathArgument $DestinationPath) + ' /Compress:fast /CheckIntegrity'
        }
        'mount' {
            if ($Index -lt 1) { throw [ArgumentOutOfRangeException]::new('Index') }
            $arguments += ' /Mount-Image /ImageFile:' + (ConvertTo-DismPathArgument $ImagePath) + ' /Index:' + $Index
            $arguments += ' /MountDir:' + (ConvertTo-DismPathArgument $MountPath) + ' /ReadOnly /CheckIntegrity'
        }
        'unmount' { $arguments += ' /Unmount-Image /MountDir:' + (ConvertTo-DismPathArgument $MountPath) + ' /Discard' }
    }
    return $arguments
}

function Invoke-MediaDism([string]$Executable, [string]$Operation, [string]$Arguments) {
    $result = Invoke-RecordedProcess $Operation $Executable $Arguments
    if ($result.exit_code -ne 0) {
        $signed_code = [BitConverter]::ToInt32([BitConverter]::GetBytes([uint32]$result.exit_code), 0)
        throw [ComponentModel.Win32Exception]::new($signed_code, "Media DISM $Operation failed: $($result.exit_hex). See $($result.stdout), $($result.stderr), and the operation's DISM log.")
    }
    return $result
}

function Get-CapturedMediaTarget($Language, $Descriptor, [string]$Edition = 'ProfessionalWorkstation') {
    if ($Edition -notin @('Core', 'CoreSingleLanguage', 'Professional', 'ProfessionalWorkstation')) { throw [ArgumentException]::new("Unsupported target edition: $Edition.") }
    if ($null -eq $Descriptor) { throw [ArgumentNullException]::new('Descriptor', 'Image inspection requires the official media descriptor captured for this run.') }
    foreach ($name in @('release', 'culture', 'architecture', 'sha256')) {
        $property = $Descriptor.PSObject.Properties[$name]
        if ($null -eq $property -or $property.Value -isnot [string] -or [string]::IsNullOrWhiteSpace($property.Value)) {
            throw [IO.InvalidDataException]::new("The captured media descriptor has no valid '$name' field.")
        }
    }
    if ($Descriptor.release -cnotmatch '^[0-9]{2}H[12]\z') { throw [IO.InvalidDataException]::new('The captured Windows release is invalid.') }
    if ($Descriptor.architecture -cne 'x64') { throw [IO.InvalidDataException]::new('The captured media architecture must be x64.') }
    if ($Descriptor.sha256 -notmatch '^[A-Fa-f0-9]{64}\z') { throw [IO.InvalidDataException]::new('The captured official ISO SHA256 is invalid.') }
    if ($null -eq $Language -or $null -eq $Language.PSObject.Properties['culture'] -or
        $Language.culture -isnot [string] -or $Language.culture -notmatch '^[A-Za-z]{2,3}(?:-[A-Za-z0-9]{2,8})+\z' -or
        $Descriptor.culture -ine $Language.culture) { throw [IO.InvalidDataException]::new('The captured media culture does not match the measured installation language.') }
    return [pscustomobject]@{ release = $Descriptor.release; edition = $Edition; culture = $Language.culture; architecture = 'x64'; sha256 = $Descriptor.sha256.ToUpperInvariant() }
}

function Get-InspectedImageTarget($Target, $VersionInfo) {
    foreach ($name in @('DisplayVersion', 'CurrentBuildNumber', 'EditionID', 'CurrentMajorVersionNumber', 'CurrentMinorVersionNumber', 'UBR')) {
        if ($null -eq $VersionInfo -or $null -eq $VersionInfo.PSObject.Properties[$name] -or $null -eq $VersionInfo.$name) {
            throw [IO.InvalidDataException]::new("The offline image SOFTWARE hive has no '$name' value.")
        }
    }
    foreach ($name in @('CurrentMajorVersionNumber', 'CurrentMinorVersionNumber', 'UBR')) {
        if ($VersionInfo.$name -isnot [int] -or $VersionInfo.$name -lt 0) { throw [IO.InvalidDataException]::new("The offline image SOFTWARE hive has an invalid '$name' DWORD value.") }
    }
    $build = 0
    if ($VersionInfo.CurrentBuildNumber -isnot [string] -or $VersionInfo.CurrentBuildNumber -notmatch '^[1-9][0-9]*\z' -or
        ![int]::TryParse($VersionInfo.CurrentBuildNumber, [ref]$build) -or $build -lt 22000 -or
        $VersionInfo.CurrentMajorVersionNumber -ne 10 -or $VersionInfo.CurrentMinorVersionNumber -ne 0) {
        throw [IO.InvalidDataException]::new('The offline image does not report a complete Windows 11 version (10.0, build 22000 or newer).')
    }
    if ($VersionInfo.DisplayVersion -isnot [string] -or $VersionInfo.DisplayVersion -cne $Target.release -or
        $VersionInfo.EditionID -isnot [string] -or $VersionInfo.EditionID -cne $Target.edition) {
        throw [InvalidOperationException]::new("映像实际版本与本次官方目标不符：预期 $($Target.release) / $($Target.edition)，实际 $($VersionInfo.DisplayVersion) / $build / $($VersionInfo.EditionID) / $($VersionInfo.UBR)。")
    }
    return [pscustomobject]@{
        release = $VersionInfo.DisplayVersion; edition = $VersionInfo.EditionID
        version = ([version]::new(10, 0, $build, $VersionInfo.UBR)).ToString()
        culture = $Target.culture; architecture = $Target.architecture
    }
}

# Decodes the key inside a DigitalProductId value, the inverse of what Windows writes there.
function ConvertFrom-DigitalProductId([byte[]]$Value) {
    if ($null -eq $Value -or $Value.Length -lt 67) { throw [IO.InvalidDataException]::new('The DigitalProductId value is too short.') }
    $alphabet = 'BCDFGHJKMPQRTVWXY2346789'
    [byte[]]$packed = $Value[52..66]
    # Bit 3 of the last byte marks the form since Windows 8, where one N stands at the coded place.
    $has_n = ($packed[14] -band 8) -ne 0
    $packed[14] = $packed[14] -band 0xF7
    if (@($packed | Where-Object { $_ -ne 0 }).Count -eq 0) { throw [IO.InvalidDataException]::new('The DigitalProductId value holds no key.') }
    $text = ''; $digit = 0
    for ($place = 24; $place -ge 0; $place--) {
        $digit = 0
        for ($index = 14; $index -ge 0; $index--) {
            $digit = $digit * 256 + $packed[$index]
            $packed[$index] = [byte][Math]::Floor($digit / 24)
            $digit = $digit % 24
        }
        $text = $alphabet[$digit] + $text
    }
    if ($has_n) { $text = $text.Substring(1).Insert($digit, 'N') }
    return ($text -replace '^(.{5})(.{5})(.{5})(.{5})(.{5})$', '$1-$2-$3-$4-$5')
}

# The default key Microsoft stores in each image. It selects the edition and activates nothing.
function Get-ImageDefaultKey($VersionKey, [string]$Edition) {
    $key = $VersionKey.OpenSubKey('DefaultProductKey2')
    if ($null -eq $key) { return $null }
    try {
        if ($key.GetValue('EditionId') -cne $Edition) { return $null }
        return [pscustomobject]@{ edition = $Edition; key = ConvertFrom-DigitalProductId $key.GetValue('DigitalProductId') }
    } finally { $key.Dispose() }
}

function Get-EditionImage([string]$Root, $Language, $Descriptor, [string]$Edition = 'ProfessionalWorkstation') {
    # Capture scalar values before native work; resolving another release mid-run is forbidden.
    $captured_target = Get-CapturedMediaTarget $Language $Descriptor $Edition
    $script:image_default_key = $null
    $dism = Join-Path $Root 'sources/dism.exe'
    if (!(Test-Path -LiteralPath $dism -PathType Leaf -ErrorAction Stop)) { throw [IO.FileNotFoundException]::new('The verified media does not provide a matching DISM engine; older host DISM cannot inspect this image.', $dism) }
    $null = Assert-MicrosoftSignature $dism
    $engine_version = [Diagnostics.FileVersionInfo]::GetVersionInfo($dism)
    if ($engine_version.FileMajorPart -lt 10 -or ($engine_version.FileMajorPart -eq 10 -and $engine_version.FileBuildPart -lt 22000)) {
        throw [InvalidOperationException]::new("The media DISM engine is older than Windows 11: $($engine_version.FileVersion)")
    }
    $wim = Join-Path $Root 'sources/install.wim'
    if (!(Test-Path -LiteralPath $wim -PathType Leaf -ErrorAction Stop)) { $wim = Join-Path $Root 'sources/install.esd' }
    if (!(Test-Path -LiteralPath $wim -PathType Leaf -ErrorAction Stop)) { throw [IO.FileNotFoundException]::new('No install.wim or install.esd exists in the verified media.', $wim) }
    $scratch = Join-Path $script:run_directory 'dism_scratch'
    $null = [IO.Directory]::CreateDirectory($scratch)
    $inventory_args = Get-MediaDismArgument -Action inventory -ImagePath $wim -ScratchPath $scratch -LogPath (Join-Path $script:run_directory 'image_inventory_dism.log')
    $inventory = Invoke-MediaDism $dism 'image_inventory' $inventory_args
    $indexes = @(Get-DismImageIndex ([IO.File]::ReadAllText($inventory.stdout)))
    $matching = @()
    foreach ($index in $indexes) {
        $operation = 'image_index_' + $index
        $arguments = Get-MediaDismArgument -Action inventory -ImagePath $wim -Index $index -ScratchPath $scratch -LogPath (Join-Path $script:run_directory ($operation + '_dism.log'))
        $detail = Invoke-MediaDism $dism $operation $arguments
        $image = ConvertFrom-DismImageInfo ([IO.File]::ReadAllText($detail.stdout)) $index
        if ($image.edition -ceq $captured_target.edition -and $image.architecture -eq $captured_target.architecture -and $image.default_language -eq $captured_target.culture) { $matching += $image }
    }
    if ($matching.Count -ne 1) { throw [InvalidOperationException]::new("官方镜像没有唯一匹配原始默认语言的 x64 $Edition 映像。") }
    $image = $matching[0]
    $mount_wim = $wim; $mount_index = $image.image_index
    if ([IO.Path]::GetExtension($wim) -ieq '.esd') {
        $mount_wim = Join-Path $script:run_directory 'inspection.wim'
        if (Test-Path -LiteralPath $mount_wim -ErrorAction Stop) { throw [IO.IOException]::new('The inspection WIM already exists; start a fresh run instead of appending an image.') }
        $arguments = Get-MediaDismArgument -Action export -ImagePath $wim -Index $image.image_index -DestinationPath $mount_wim -ScratchPath $scratch -LogPath (Join-Path $script:run_directory 'image_export_dism.log')
        $null = Invoke-MediaDism $dism 'image_export' $arguments
        $mount_index = 1
    }
    $mount = Join-Path $script:run_directory 'image_mount'
    $null = [IO.Directory]::CreateDirectory($mount)
    if (@(Get-ChildItem -LiteralPath $mount -Force -ErrorAction Stop).Count -ne 0) { throw [IO.IOException]::new('The inspection mount directory is not empty.') }
    $mounted = $false; $loaded = $false
    $hive_name = 'onestep_image_' + [Guid]::NewGuid().ToString('N')
    $reg = Join-Path $env:SystemRoot 'System32/reg.exe'
    try {
        $arguments = Get-MediaDismArgument -Action mount -ImagePath $mount_wim -Index $mount_index -MountPath $mount -ScratchPath $scratch -LogPath (Join-Path $script:run_directory 'image_mount_dism.log')
        $null = Invoke-MediaDism $dism 'image_mount' $arguments
        $mounted = $true
        # The copied hive is writable for RegLoadKey; the installation image stays read-only.
        $hive = Join-Path $script:run_directory 'image_software.hive'
        Copy-Item -LiteralPath (Join-Path $mount 'Windows/System32/config/SOFTWARE') -Destination $hive -ErrorAction Stop
        [IO.File]::SetAttributes($hive, ([IO.File]::GetAttributes($hive) -band (-bnot [IO.FileAttributes]::ReadOnly)))
        $load = Invoke-RecordedProcess 'load_image_registry' $reg ('load "HKLM\' + $hive_name + '" "' + $hive + '"')
        if ($load.exit_code -ne 0) { throw [InvalidOperationException]::new("映像版本读取失败：$($load.exit_hex)。详见 $($load.stdout) 与 $($load.stderr)。") }
        $loaded = $true
        $key = Get-Item -LiteralPath ('Registry::HKEY_LOCAL_MACHINE\' + $hive_name + '\Microsoft\Windows NT\CurrentVersion') -ErrorAction Stop
        try {
            $version_info = [pscustomobject]@{
                DisplayVersion = $key.GetValue('DisplayVersion', $null); CurrentBuildNumber = $key.GetValue('CurrentBuildNumber', $null)
                EditionID = $key.GetValue('EditionID', $null); UBR = $key.GetValue('UBR', $null)
                CurrentMajorVersionNumber = $key.GetValue('CurrentMajorVersionNumber', $null); CurrentMinorVersionNumber = $key.GetValue('CurrentMinorVersionNumber', $null)
            }
            $inspected = Get-InspectedImageTarget $captured_target $version_info
            # Kept out of the returned image, because that object goes into the run record.
            $script:image_default_key = Get-ImageDefaultKey $key $inspected.edition
            return [pscustomobject]@{ image_path = $wim; image_index = $image.image_index; edition = $inspected.edition; release = $inspected.release; version = $inspected.version; culture = $inspected.culture; architecture = $inspected.architecture; inspection_engine = [pscustomobject]@{ path = $dism; version = $engine_version.FileVersion } }
        } finally { try { $key.Dispose() } catch { Add-CleanupError $_ 'close_image_registry' } }
    } finally {
        if ($loaded) {
            try {
                $unload = Invoke-RecordedProcess 'unload_image_registry' $reg ('unload "HKLM\' + $hive_name + '"')
                if ($unload.exit_code -ne 0) { throw [InvalidOperationException]::new("映像注册表卸载失败：$($unload.exit_hex)") }
            } catch { Add-CleanupError $_ 'unload_image_registry' }
        }
        if ($mounted) {
            try {
                $arguments = Get-MediaDismArgument -Action unmount -MountPath $mount -ScratchPath $scratch -LogPath (Join-Path $script:run_directory 'image_unmount_dism.log')
                $null = Invoke-MediaDism $dism 'image_unmount' $arguments
            } catch { Add-CleanupError $_ 'unmount_inspection_image' }
        }
    }
}
