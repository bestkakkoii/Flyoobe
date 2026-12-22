# Portable policy tests. No Windows installation, registry writes or native probe execution.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/hardware_policy.ps1"
$script:hardware_checks = 0

function Assert-PolicyCondition([bool]$Condition, [string]$Message) {
    if (!$Condition) { throw $Message }
    $script:hardware_checks++
}

function Assert-PolicyFailure([scriptblock]$Action, [string]$ExpectedContext) {
    $failure = $null
    try { $null = & $Action } catch { $failure = $_ }
    Assert-PolicyCondition ($null -ne $failure -and $failure.Exception.Message -like "*$ExpectedContext*") "Expected a traced failure containing '$ExpectedContext'."
}

function Get-ValidProfile {
    return [pscustomobject]@{
        native_architecture = 'amd64'; cpu_names = @('Intel(R) Core(TM) i5-9400F CPU @ 2.90GHz')
        logical_processors = 6; physical_cores = 6; memory_bytes = 16GB
        has_battery = $false; modern_standby = $false; sse42 = $true; popcnt = $true
    }
}

$tokens = $null
$parse_errors = $null
$null = [Management.Automation.Language.Parser]::ParseFile("$PSScriptRoot/hardware_policy.ps1", [ref]$tokens, [ref]$parse_errors)
Assert-PolicyCondition ($parse_errors.Count -eq 0) 'Hardware policy has syntax errors.'
# Compiles the exact embedded C# source without invoking any Windows entry point.
Assert-PolicyCondition (Initialize-HardwareProbe) 'Hardware interop source did not compile.'
$power_type = [onestep_upgrade.hardware_probe].GetNestedType('power_capabilities', [Reflection.BindingFlags]::NonPublic)
$size_of_type = [Runtime.InteropServices.Marshal].GetMethod('SizeOf', [type[]]@([Type]))
Assert-PolicyCondition ($size_of_type.Invoke($null, @($power_type)) -eq 76) 'SYSTEM_POWER_CAPABILITIES native layout is incorrect.'
Assert-PolicyCondition ([Runtime.InteropServices.Marshal]::OffsetOf($power_type, 'aoac').ToInt32() -eq 20) 'Modern Standby field has an incorrect native offset.'
Assert-PolicyCondition ([Runtime.InteropServices.Marshal]::OffsetOf($power_type, 'batteries_present').ToInt32() -eq 30) 'Battery field has an incorrect native offset.'

foreach ($name in @('Intel(R) Core(TM) i5-9400F', 'Intel(R) Xeon(R) E5-2680 v4', 'AMD Ryzen 9', 'Future measured x64 CPU')) {
    $test_hardware = Get-ValidProfile
    $test_hardware.cpu_names = @($name)
    $validated = Assert-HardwareProfile -Hardware $test_hardware
    Assert-PolicyCondition ($validated.cpu_names[0] -eq $name) 'CPU name whitelist reappeared.'
}
foreach ($architecture in @('arm64', 'x86', 'unknown')) {
    $test_hardware = Get-ValidProfile
    $test_hardware.native_architecture = $architecture
    Assert-PolicyFailure { Assert-HardwareProfile $test_hardware } 'hardware.architecture'
}
foreach ($feature in @('sse42', 'popcnt')) {
    $test_hardware = Get-ValidProfile
    $test_hardware.$feature = $false
    Assert-PolicyFailure { Assert-HardwareProfile $test_hardware } "hardware.$feature"
    $test_hardware.$feature = $null
    Assert-PolicyFailure { Assert-HardwareProfile $test_hardware } "hardware.$feature"
    $test_hardware.$feature = 'true'
    Assert-PolicyFailure { Assert-HardwareProfile $test_hardware } "hardware.$feature"
}
$test_hardware = Get-ValidProfile
$test_hardware.memory_bytes = 4GB - 1
Assert-PolicyFailure { Assert-HardwareProfile $test_hardware } 'hardware.memory'
$test_hardware.memory_bytes = 4GB
$null = Assert-HardwareProfile $test_hardware
Assert-PolicyCondition ($test_hardware.memory_bytes -eq 4GB) 'Exact minimum memory was rejected.'
$test_hardware = Get-ValidProfile
$test_hardware.physical_cores = 1
$test_hardware.logical_processors = 2
Assert-PolicyFailure { Assert-HardwareProfile $test_hardware } 'hardware.processors'
$test_hardware = Get-ValidProfile
$test_hardware.PSObject.Properties.Remove('physical_cores')
Assert-PolicyFailure { Assert-HardwareProfile $test_hardware } 'required probe'
$test_hardware = Get-ValidProfile
$test_hardware.has_battery = $null
Assert-PolicyFailure { Assert-HardwareProfile $test_hardware } 'hardware.has_battery'
$test_hardware = Get-ValidProfile
$test_hardware.modern_standby = 'false'
Assert-PolicyFailure { Assert-HardwareProfile $test_hardware } 'hardware.modern_standby'
$test_hardware = Get-ValidProfile
$test_hardware.cpu_names = @()
Assert-PolicyFailure { Assert-HardwareProfile $test_hardware } 'hardware.cpu_names'

$languages = @(
    @('0804', 'zh-CN', 'Chinese (Simplified)', 'Chinese Simplified 64-bit'),
    @('0404', 'zh-TW', 'Chinese (Traditional)', 'Chinese Traditional 64-bit'),
    @('0409', 'en-US', 'English', 'English 64-bit'),
    @('0809', 'en-GB', 'English International', 'English International 64-bit')
)
foreach ($expected in $languages) {
    $language = Get-LanguageProfile $expected[0]
    Assert-PolicyCondition ($language.culture -eq $expected[1] -and $language.fido_language -eq $expected[2] -and $language.hash_label -eq $expected[3]) "Official media mapping is wrong for $($expected[0])."
}
$catalog = @(Get-LanguageCatalog)
Assert-PolicyCondition ($catalog.Count -eq 38) 'The catalogue does not hold the 38 languages of the Windows 11 page.'
foreach ($column in @('lcid', 'culture', 'sku_name', 'hash_label', 'own_name')) {
    Assert-PolicyCondition (@($catalog.$column | Where-Object { $_ } | Sort-Object -Unique).Count -eq 38) "Language column $column is empty or repeated."
}
foreach ($row in $catalog) {
    Assert-PolicyCondition ((Get-LanguageProfile $row.lcid).culture -ceq $row.culture -and (Get-LanguageProfile $row.culture).install_language -ceq $row.lcid) "$($row.culture) does not resolve both ways."
}
Assert-PolicyCondition ((Get-LanguageProfile 'zh-HK').culture -eq 'zh-TW' -and (Get-LanguageProfile 'sr-Latn-CS').culture -eq 'sr-Latn-RS') 'A retired culture lost its successor.'
$plan = Get-DisplayLanguagePlan 'zh-TW' 'ja-JP' 'ProfessionalWorkstation'
Assert-PolicyCondition ($plan.media_culture -eq 'zh-TW' -and $plan.display_culture -eq 'ja-JP' -and $plan.add_language) 'Another display language changed the media language.'
Assert-PolicyCondition (!(Get-DisplayLanguagePlan 'zh-TW' '' 'Core').add_language -and !(Get-DisplayLanguagePlan 'zh-TW' 'zh-TW' 'CoreSingleLanguage').add_language) 'The present language asked for a language pack.'
Assert-PolicyFailure { Get-DisplayLanguagePlan 'zh-TW' 'ja-JP' 'CoreSingleLanguage' } 'language.single_language_edition'
foreach ($unknown in @('0436', 'af-ZA', '409', '0x0409')) {
    Assert-PolicyFailure { Get-LanguageProfile $unknown } 'language.install_language'
}

$test_hardware = Get-ValidProfile
$before = $test_hardware | ConvertTo-Json -Compress
$plan = @(Get-OptimizationPlan -Hardware $test_hardware)
Assert-PolicyCondition (($test_hardware | ConvertTo-Json -Compress) -eq $before) 'Policy generation mutated its input.'
Assert-PolicyCondition (@($plan | ForEach-Object { $_.path + '/' + $_.name } | Sort-Object -Unique).Count -eq $plan.Count) 'Two plan rows write the same value.'
Assert-PolicyCondition ((@($plan.id | Select-Object -Unique) -join ',') -ceq 'background_apps,edge_preload,suggestions,animations') 'The default list changed.'
Assert-PolicyCondition (@($plan | Where-Object { $_.id -eq 'animations' -and $_.applicability -ne 'not_applicable' }).Count -eq 0) 'Normal hardware was assigned unnecessary animation changes.'
Assert-PolicyCondition (@(Get-OptimizationPlan $test_hardware -Ids @()).Count -eq 0) 'An empty choice was replaced by the default list.'
Assert-PolicyCondition (@(Get-OptimizationPlan $test_hardware -Edition 'Core' | Where-Object { $_.id -eq 'background_apps' -and $_.applicability -eq 'applicable' }).Count -eq 0) 'A Pro policy was promised on Home.'
Assert-PolicyFailure { Get-OptimizationPlan $test_hardware -Ids @('disable_defender') } 'optimization.id'
# Protection stays on: nothing in the whole table touches it, and memory integrity is never a default.
$catalog = @(Get-OptimizationCatalog)
Assert-PolicyCondition (@($catalog | Where-Object { $_.path -match 'Services|WindowsUpdate|Defender|Firewall|SystemRestore|Policies/System|Memory Management|Power' }).Count -eq 0) 'The table changes a protected function.'
Assert-PolicyCondition (@($catalog | Where-Object { $_.path -match 'DeviceGuard' -and ($_.id -ne 'memory_integrity' -or $_.default -ne '0') }).Count -eq 0) 'Memory integrity is part of the default list.'
Assert-PolicyCondition (@($catalog | Where-Object { $_.source -notmatch '^https://(learn|support)\.microsoft\.com/' }).Count -eq 0) 'An item has no Microsoft source.'
foreach ($item in $plan) {
    Assert-PolicyCondition ($item.applicability -in @('applicable', 'not_applicable') -and ![string]::IsNullOrWhiteSpace($item.reason)) "Plan item $($item.id) has no explicit result/reason."
    Assert-PolicyCondition (($item.scope -eq 'machine' -and $item.path.StartsWith('HKLM:/')) -or ($item.scope -eq 'user' -and $item.path.StartsWith('HKCU:/'))) "Registry scope mismatch for $($item.id)."
}
$test_hardware.memory_bytes = 4GB
$low_memory_plan = @(Get-OptimizationPlan $test_hardware)
Assert-PolicyCondition (@($low_memory_plan | Where-Object { $_.id -eq 'animations' -and $_.applicability -eq 'applicable' }).Count -eq 2) 'Low-memory adaptation was not selected.'
$test_hardware = Get-ValidProfile
$test_hardware.physical_cores = 2
$test_hardware.logical_processors = 4
$small_cpu_plan = @(Get-OptimizationPlan $test_hardware)
Assert-PolicyCondition (@($small_cpu_plan | Where-Object { $_.id -eq 'animations' -and $_.applicability -eq 'applicable' }).Count -eq 2) 'Two-core adaptation was not selected.'
$test_hardware = Get-ValidProfile
$test_hardware.has_battery = $true
$test_hardware.modern_standby = $true
$mobile_plan = @(Get-OptimizationPlan $test_hardware)
Assert-PolicyCondition (@($mobile_plan | Where-Object { $_.path -match 'Power' }).Count -eq 0) 'Modern Standby power configuration was overridden.'

Write-Output "PASS: $script:hardware_checks hardware/language/policy checks. Native Windows probing was not executed."
