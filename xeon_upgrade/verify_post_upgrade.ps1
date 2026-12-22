Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/post_upgrade.ps1" -LibraryOnly
$script:post_checks = 0

function Assert-PostCondition([bool]$Condition, [string]$Message) {
    if (!$Condition) { throw [InvalidOperationException]::new($Message) }
    $script:post_checks++
}

function Assert-PostFailure([scriptblock]$Action, [string]$Message, [string]$ExpectedCause = '') {
    $failure = $null
    try { $null = & $Action } catch { $failure = $_ }
    Assert-PostCondition ($null -ne $failure -and (!$ExpectedCause -or $failure.Exception.ToString().Contains($ExpectedCause))) $Message
}

$run_id = 'onestep_upgrade_' + [Guid]::NewGuid().ToString('N')
$config = [pscustomobject]@{
    schema_version = 3; run_id = $run_id; target_release = '25H2'; target_edition = 'ProfessionalWorkstation'
    target_version = '10.0.26200.1000'; target_culture = 'zh-TW'; display_culture = 'ja-JP'; optimizations = @('suggestions'); target_user_sid = 'S-1-5-21-10-20-30-1001'
}
$validated = Assert-PostUpgradeConfiguration $config $run_id
Assert-PostCondition ($validated.target_version -eq '10.0.26200.1000' -and $validated.target_release -eq '25H2') 'The captured target was not retained'
$current = [pscustomobject]@{
    DisplayVersion = '25H2'; CurrentBuildNumber = '26200'; EditionID = 'ProfessionalWorkstation'
    CurrentMajorVersionNumber = 10; CurrentMinorVersionNumber = 0; UBR = 1000
}
$installed = Get-InstalledTarget $config $current
Assert-PostCondition ($installed.version -eq '10.0.26200.1000' -and $installed.target_version -eq $config.target_version -and $installed.culture -eq $config.target_culture) 'Exact media revision or captured culture did not survive installed-target verification'
$updated = $current.PSObject.Copy(); $updated.UBR = 1001
Assert-PostCondition ((Get-InstalledTarget $config $updated).version -eq '10.0.26200.1001') 'A newer cumulative revision within the captured build was rejected'

# Future values prove that verification follows captured data, without claiming availability.
$future_config = $config.PSObject.Copy(); $future_config.target_release = '27H2'; $future_config.target_version = '10.0.27000.10'
$future_system = $current.PSObject.Copy(); $future_system.DisplayVersion = '27H2'; $future_system.CurrentBuildNumber = '27000'; $future_system.UBR = 11
Assert-PostCondition ((Get-InstalledTarget $future_config $future_system).version -eq '10.0.27000.11') 'Post-upgrade verification still uses a hardcoded release/build'

foreach ($case in @(
    @('DisplayVersion', '26H2'), @('EditionID', 'Professional'), @('CurrentBuildNumber', '26300'),
    @('CurrentBuildNumber', '26100'), @('CurrentBuildNumber', '2147483648'), @('CurrentBuildNumber', "26200`n"),
    @('CurrentMajorVersionNumber', 6), @('CurrentMinorVersionNumber', 1), @('UBR', 999), @('UBR', -1), @('UBR', '1000')
)) {
    $invalid = $current.PSObject.Copy(); $invalid.($case[0]) = $case[1]
    Assert-PostFailure { Get-InstalledTarget $config $invalid } ("Installed-target verification accepted invalid $($case[0])")
}
$missing_revision = $current.PSObject.Copy(); $missing_revision.PSObject.Properties.Remove('UBR')
Assert-PostFailure { Get-InstalledTarget $config $missing_revision } 'A missing installed revision was accepted' 'UBR'
foreach ($case in @(
    @('target_release', 'latest'), @('target_edition', 'Enterprise'), @('target_version', '10.0.26200'),
    @('target_version', '10.0.19045.1000'), @('target_version', '10.0.2147483648.1'),
    @('target_culture', ''), @('target_user_sid', 'S-1-5-18'), @('display_culture', ''), @('optimizations', @('disable_defender')), @('schema_version', 4), @('schema_version', '3')
)) {
    $invalid = $config.PSObject.Copy(); $invalid.($case[0]) = $case[1]
    Assert-PostFailure { Assert-PostUpgradeConfiguration $invalid $run_id } ("Hook configuration accepted invalid $($case[0])")
}
$missing_version = $config.PSObject.Copy(); $missing_version.PSObject.Properties.Remove('target_version')
Assert-PostFailure { Assert-PostUpgradeConfiguration $missing_version $run_id } 'A missing captured media version was invented' 'target_version'
Assert-PostFailure { Assert-PostUpgradeConfiguration $config ('onestep_upgrade_' + [Guid]::NewGuid().ToString('N')) } 'A configuration from another run was accepted'

foreach ($edition in @('Core', 'CoreSingleLanguage', 'Professional')) {
    $kept = $config.PSObject.Copy(); $kept.target_edition = $edition
    $kept_system = $current.PSObject.Copy(); $kept_system.EditionID = $edition
    Assert-PostCondition ((Get-InstalledTarget $kept $kept_system).edition -ceq $edition) "A kept $edition was rejected"
}
foreach ($old_schema in @(1, 2)) {
    $old = $config.PSObject.Copy(); $old.schema_version = $old_schema
    Assert-PostFailure { Assert-PostUpgradeConfiguration $old $run_id } "Schema $old_schema was accepted" 'schema'
}
$script:run_state = [pscustomobject]@{ run_id = $run_id }
Assert-PostFailure { Invoke-PostUpgrade $old } 'Configuration validation did not precede journal/native work' 'schema'
Assert-PostFailure { Invoke-PostUpgrade $config -UndoUpgrade -UndoSettings } 'Conflicting recovery operations were accepted' 'mutually exclusive'
Write-Output "PASS: $script:post_checks captured-target/recovery checks; no registry access, native subprocess, reboot or OS upgrade was executed."
