Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/media_inspection.ps1"
$script:passed = 0
function Assert-True([bool]$Condition, [string]$Message) {
    if (!$Condition) { throw $Message }
    $script:passed++
}
function Assert-ActionFailure([scriptblock]$Action, [string]$Message, [string]$ExpectedCause = '') {
    $failure = $null
    try { $null = & $Action } catch { $failure = $_ }
    Assert-True ($null -ne $failure -and (!$ExpectedCause -or $failure.Exception.ToString().Contains($ExpectedCause))) $Message
}
# Documented English fields; image display names deliberately contain unrelated/localized text.
$inventory = "Index : 1`r`nName : Windows 11 Home`r`nIndex : 6`r`nName : Windows 11 Pro for Workstations`r`n"
Assert-True ((@(Get-DismImageIndex $inventory) -join ',') -eq '1,6') 'Image index inventory failed'
Assert-ActionFailure { Get-DismImageIndex 'Name : Windows 11' } 'Missing indexes were accepted'
Assert-ActionFailure { Get-DismImageIndex "Index : 1`nIndex : 1" } 'Duplicate indexes were accepted'
$detail = @'
Deployment Image Servicing and Management tool
Version: 10.0.26100.1

Details for image : D:\sources\install.wim
Index : 6
Name : 任意顯示名稱
Description : This display name is not the edition contract.
Architecture : x64
Version : 10.0.26300
Edition : ProfessionalWorkstation
Languages :
        zh-TW (Default)
        en-US

The operation completed successfully.
'@
# A normal DISM banner also uses 'Version:'; it must not mask the image version.
$image_detail = $detail
$image = ConvertFrom-DismImageInfo $detail 6
Assert-True ($image.edition -eq 'ProfessionalWorkstation' -and $image.architecture -eq 'x64') 'Edition/architecture fields were not parsed'
Assert-True ($image.version -eq '10.0.26300') 'DISM engine version was confused with image version'
Assert-True ($image.default_language -eq 'zh-TW' -and $image.languages.Count -eq 2) 'Default-language parsing failed'
Assert-ActionFailure { ConvertFrom-DismImageInfo $image_detail 5 } 'Mismatched image index was accepted'
Assert-ActionFailure { ConvertFrom-DismImageInfo ($image_detail.Replace('Edition : ProfessionalWorkstation', 'Name : ProfessionalWorkstation')) 6 } 'Display name was accepted as edition'
Assert-ActionFailure { ConvertFrom-DismImageInfo ($image_detail.Replace('zh-TW (Default)', 'zh-TW')) 6 } 'Missing default language was accepted'
Assert-ActionFailure { ConvertFrom-DismImageInfo ($image_detail.Replace('        en-US', '        en-US (Default)')) 6 } 'Multiple default languages were accepted'
Assert-ActionFailure { ConvertFrom-DismImageInfo ($image_detail.Replace('        en-US', '        zh-TW')) 6 } 'Duplicate languages were accepted'
$base = @{ ScratchPath = 'C:\private run\scratch'; LogPath = 'C:\private run\operation.log' }
$query = Get-MediaDismArgument -Action inventory -ImagePath 'D:\sources\install.wim' -Index 6 @base
Assert-True ($query.Contains('/English') -and $query.Contains('/Get-ImageInfo') -and $query.Contains('/Index:6')) 'Inventory command does not identify the exact image'
Assert-True ($query.Contains('/ScratchDir:"C:\private run\scratch"') -and $query.Contains('/LogPath:"C:\private run\operation.log"')) 'DISM scratch/log paths are not explicit and quoted'
$mount = Get-MediaDismArgument -Action mount -ImagePath 'D:\sources\install.wim' -Index 6 -MountPath 'C:\private run\mount' @base
Assert-True ($mount.Contains('/ReadOnly') -and $mount.Contains('/CheckIntegrity') -and $mount.Contains('/Mount-Image')) 'Image inspection must mount read-only with integrity checking'
$unmount = Get-MediaDismArgument -Action unmount -MountPath 'C:\private run\mount' @base
Assert-True ($unmount.Contains('/Discard') -and !$unmount.Contains('/Commit')) 'Inspection cleanup must not commit changes'
$export = Get-MediaDismArgument -Action export -ImagePath 'D:\sources\install.esd' -Index 6 -DestinationPath 'C:\private run\inspection.wim' @base
Assert-True ($export.Contains('/SourceIndex:6') -and $export.Contains('/Compress:fast') -and $export.Contains('/CheckIntegrity')) 'ESD export did not preserve exact image/integrity conditions'
Assert-ActionFailure { Get-MediaDismArgument -Action mount -ImagePath 'D:\sources\install.wim' -Index 0 -MountPath 'C:\mount' @base } 'Zero mount index was accepted'
Assert-ActionFailure { ConvertTo-DismPathArgument 'C:\bad" /OtherOption' } 'Quoted path injection was accepted'
Assert-ActionFailure { ConvertTo-DismPathArgument "C:\bad`npath" } 'Multiline path was accepted'

# These are captured metadata fixtures, not claims that an illustrative future release exists.
$language = [pscustomobject]@{ culture = 'zh-TW' }
$descriptor = [pscustomobject]@{ release = '25H2'; culture = 'zh-TW'; architecture = 'x64'; sha256 = ('a' * 64) }
$captured = Get-CapturedMediaTarget $language $descriptor
Assert-True ($captured.release -eq '25H2' -and $captured.sha256 -ceq ('A' * 64)) 'Captured metadata was replaced by a hardcoded release or changed hash'
$descriptor.release = '26H2'
Assert-True ($captured.release -eq '25H2') 'The captured target changed after the source object was modified'
$descriptor.release = '25H2'
Assert-ActionFailure { Get-EditionImage 'missing_fixture_media' $language } 'Missing descriptor did not fail before native work' 'Descriptor'
foreach ($case in @(
    @('release', 'latest', 'release'), @('release', "25H2`n", 'release'),
    @('culture', 'en-US', 'culture'), @('architecture', 'arm64', 'architecture'),
    @('sha256', 'truncated', 'SHA256'), @('sha256', (('a' * 64) + "`n"), 'SHA256')
)) {
    $invalid = $descriptor.PSObject.Copy(); $invalid.($case[0]) = $case[1]
    Assert-ActionFailure { Get-CapturedMediaTarget $language $invalid } ("Invalid captured $($case[0]) was accepted") $case[2]
}
$missing_hash = $descriptor.PSObject.Copy(); $missing_hash.PSObject.Properties.Remove('sha256')
Assert-ActionFailure { Get-CapturedMediaTarget $language $missing_hash } 'Missing official hash was accepted' 'sha256'
$version_info = [pscustomobject]@{
    DisplayVersion = '25H2'; CurrentBuildNumber = '26200'; EditionID = 'ProfessionalWorkstation'
    CurrentMajorVersionNumber = 10; CurrentMinorVersionNumber = 0; UBR = 1000
}
$inspected = Get-InspectedImageTarget $captured $version_info
Assert-True ($inspected.release -eq '25H2' -and $inspected.version -eq '10.0.26200.1000' -and $inspected.culture -eq 'zh-TW' -and $inspected.architecture -eq 'x64') 'The actual complete image version was not preserved'
$kept = Get-CapturedMediaTarget $language $descriptor Core
$home_image = $version_info.PSObject.Copy(); $home_image.EditionID = 'Core'
Assert-True ((Get-InspectedImageTarget $kept $home_image).edition -ceq 'Core') 'A kept Home edition was not accepted from the image'
Assert-ActionFailure { Get-InspectedImageTarget $kept $version_info } 'A kept Home edition accepted a Workstations image'
Assert-ActionFailure { Get-CapturedMediaTarget $language $descriptor Enterprise } 'An unsupported target edition was accepted'
$future_descriptor = $descriptor.PSObject.Copy(); $future_descriptor.release = '27H2'
$future_image = $version_info.PSObject.Copy(); $future_image.DisplayVersion = '27H2'; $future_image.CurrentBuildNumber = '27000'
$future = Get-InspectedImageTarget (Get-CapturedMediaTarget $language $future_descriptor) $future_image
Assert-True ($future.release -eq '27H2' -and $future.version -eq '10.0.27000.1000') 'Image verification still depends on a fixed release/build table'
foreach ($case in @(
    @('DisplayVersion', '26H2'), @('EditionID', 'Professional'), @('CurrentBuildNumber', '19045'),
    @('CurrentBuildNumber', '2147483648'), @('CurrentBuildNumber', "26200`n"),
    @('CurrentMajorVersionNumber', 6), @('CurrentMinorVersionNumber', 1), @('UBR', -1), @('UBR', '1000')
)) {
    $invalid = $version_info.PSObject.Copy(); $invalid.($case[0]) = $case[1]
    Assert-ActionFailure { Get-InspectedImageTarget $captured $invalid } ("Invalid offline image $($case[0]) was accepted")
}
$missing_revision = $version_info.PSObject.Copy(); $missing_revision.PSObject.Properties.Remove('UBR')
Assert-ActionFailure { Get-InspectedImageTarget $captured $missing_revision } 'Missing image revision was invented' 'UBR'
# Invented keys, packed the way Windows stores them.
function ConvertTo-DigitalProductId([string]$Key) {
    $alphabet = 'BCDFGHJKMPQRTVWXY2346789'
    $plain = $Key.Replace('-', ''); $place = $plain.IndexOf('N')
    if ($place -ge 0) { $plain = $alphabet[$place] + $plain.Remove($place, 1) }
    $number = [Numerics.BigInteger]::Zero
    foreach ($letter in $plain.ToCharArray()) { $number = $number * 24 + $alphabet.IndexOf($letter) }
    $value = New-Object byte[] 164
    $bytes = $number.ToByteArray(); [Array]::Copy($bytes, 0, $value, 52, [Math]::Min(15, $bytes.Length))
    if ($place -ge 0) { $value[66] = $value[66] -bor 8 }
    return ,$value
}
Add-Type -AssemblyName System.Numerics
foreach ($invented in @('BCDFG-HJKMP-QRTVW-XY234-6789B', 'NCDFG-HJKMP-QRTVW-XY234-6789B', 'BCDFG-HJKMN-QRTVW-XY234-6789B', 'BBBBB-BBBBB-BBBBB-BBBBB-BBBBC')) {
    Assert-True ((ConvertFrom-DigitalProductId (ConvertTo-DigitalProductId $invented)) -ceq $invented) "A stored key was read wrongly: $invented"
}
Assert-ActionFailure { ConvertFrom-DigitalProductId (New-Object byte[] 164) } 'An empty value was accepted as a key.'
Assert-ActionFailure { ConvertFrom-DigitalProductId (New-Object byte[] 20) } 'A short value was accepted as a key.'

Write-Output "PASS: $script:passed media metadata/argument checks; Windows DISM, registry mounting and actual ISO inspection were not executed."
