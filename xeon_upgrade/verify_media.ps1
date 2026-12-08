Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/media_inspection.ps1"
$script:passed = 0
function Assert-True([bool]$Condition, [string]$Message) {
    if (!$Condition) { throw $Message }
    $script:passed++
}
function Assert-ActionFailure([scriptblock]$Action, [string]$Message) {
    $failure = $null
    try { $null = & $Action } catch { $failure = $_ }
    Assert-True ($null -ne $failure) $Message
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
Write-Output "PASS: $script:passed media metadata/argument checks; Windows DISM, registry mounting and actual ISO inspection were not executed."
