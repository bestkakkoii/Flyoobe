# A write-ahead registry journal shared by preflight bypasses and post-setup preferences.
Set-StrictMode -Version Latest
$script:user_hive_map = @{}
$script:journal_ready = $false

function Resolve-RegistryAccessPath([string]$Path) {
    $canonical = $Path.Replace('\', '/')
    foreach ($prefix in $script:user_hive_map.Keys) {
        if ($canonical.StartsWith($prefix + '/', [StringComparison]::OrdinalIgnoreCase)) {
            $Path = $script:user_hive_map[$prefix] + $canonical.Substring($prefix.Length)
            break
        }
    }
    # The registry provider finds nothing behind 'Registry::HKEY_USERS/...'; only drive paths accept '/'.
    if ($Path.StartsWith('Registry::', [StringComparison]::OrdinalIgnoreCase)) { return $Path.Replace('/', '\') }
    return $Path
}

function Get-RegistryValueState([string]$Path, [string]$Name) {
    $Path = Resolve-RegistryAccessPath $Path
    if (!(Test-Path -LiteralPath $Path -ErrorAction Stop)) {
        return [pscustomobject]@{ exists = $false; value = $null; kind = $null }
    }
    $key = Get-Item -LiteralPath $Path -ErrorAction Stop
    try {
        if ($key.GetValueNames() -notcontains $Name) { return [pscustomobject]@{ exists = $false; value = $null; kind = $null } }
        return [pscustomobject]@{
            exists = $true
            value = $key.GetValue($Name, $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
            kind = $key.GetValueKind($Name).ToString()
        }
    } finally { try { $key.Dispose() } catch { Add-CleanupError $_ 'registry_key_dispose' } }
}

function Test-RegistryValueEqual($Left, $Right) {
    if ([bool]$Left.exists -ne [bool]$Right.exists) { return $false }
    if (!$Left.exists) { return $true }
    if ($Left.kind -ne $Right.kind) { return $false }
    return (ConvertTo-Json -InputObject @($Left.value) -Compress) -ceq (ConvertTo-Json -InputObject @($Right.value) -Compress)
}

function Set-RegistryValueState {
    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Low')]
    param([string]$Path, [string]$Name, $State)
    if (!$PSCmdlet.ShouldProcess("$Path/$Name", 'Write or restore registry value')) { return }
    $Path = Resolve-RegistryAccessPath $Path
    if (!$State.exists) {
        $current = Get-RegistryValueState $Path $Name
        if ($current.exists) { Remove-ItemProperty -LiteralPath $Path -Name $Name -ErrorAction Stop }
        return
    }
    if (!(Test-Path -LiteralPath $Path -ErrorAction Stop)) {
        # -Force creates missing parents; it is safe here because the key itself does not exist.
        $created_key = New-Item -Path $Path -Force -ErrorAction Stop
        if ($created_key -is [IDisposable]) { try { $created_key.Dispose() } catch { Add-CleanupError $_ 'created_registry_key_dispose' } }
    }
    $value = $State.value
    switch ($State.kind) {
        'Binary' { $value = [byte[]]$value }
        'MultiString' { $value = [string[]]$value }
        'DWord' { $value = [int]$value }
        'QWord' { $value = [long]$value }
        'String' { $value = [string]$value }
        'ExpandString' { $value = [string]$value }
        default { throw [InvalidOperationException]::new("Unsupported registry value kind: $($State.kind)") }
    }
    $null = New-ItemProperty -LiteralPath $Path -Name $Name -Value $value -PropertyType $State.kind -Force -ErrorAction Stop
}

function Open-RegistryJournal([string]$Path, [switch]$RequireExisting, [string]$ExpectedRunId = $script:run_state.run_id) {
    $script:journal_ready = $false
    $script:journal_path = $Path
    if (Test-Path -LiteralPath $Path -ErrorAction Stop) {
        $script:registry_journal = Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($script:registry_journal.schema_version -ne 1 -or $script:registry_journal.run_id -cne $ExpectedRunId) {
            throw [InvalidOperationException]::new('The registry journal belongs to a different run or schema.')
        }
    } else {
        if ($RequireExisting) { throw [IO.FileNotFoundException]::new('The original registry journal is missing; restoration cannot be claimed.', $Path) }
        $script:registry_journal = [pscustomobject]@{ schema_version = 1; run_id = $script:run_state.run_id; entries = @() }
        $null = Write-AtomicJson $script:journal_path $script:registry_journal
    }
    $script:journal_ready = $true
}

function Set-RecordedRegistryValue {
    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Low')]
    param($Plan, [string]$Group)
    $result = [pscustomobject]@{ id = $Plan.id; group = $Group; path = $Plan.path; name = $Plan.name; status = 'not_applicable'; reason = $Plan.reason; error = $null }
    $script:run_state.settings += $result
    if ($Plan.applicability -ne 'applicable') { return $result }
    if (!$PSCmdlet.ShouldProcess("$($Plan.path)/$($Plan.name)", 'Apply journaled preference')) { $result.status = 'skipped_by_request'; return $result }
    try {
        $original = Get-RegistryValueState $Plan.path $Plan.name
        if ($original.exists -and $original.kind -notin @('Binary', 'MultiString', 'DWord', 'QWord', 'String', 'ExpandString')) {
            throw [NotSupportedException]::new("The original registry kind cannot be restored exactly; refusing to overwrite $($Plan.path)/$($Plan.name): $($original.kind)")
        }
        $desired = [pscustomobject]@{ exists = $true; value = $Plan.value; kind = $Plan.kind }
        if (Test-RegistryValueEqual $original $desired) { $result.status = 'already_satisfied'; return $result }
        $entry = [pscustomobject]@{ id = $Plan.id; group = $Group; path = $Plan.path; name = $Plan.name; original = $original; desired = $desired; status = 'prepared' }
        $script:registry_journal.entries += $entry
        # Persist the exact old type/value before any mutation. No successful journal, no write.
        $null = Write-AtomicJson $script:journal_path $script:registry_journal
        Set-RegistryValueState $Plan.path $Plan.name $desired
        if (!(Test-RegistryValueEqual (Get-RegistryValueState $Plan.path $Plan.name) $desired)) {
            throw [InvalidOperationException]::new("Registry read-back mismatch: $($Plan.path)/$($Plan.name)")
        }
        $entry.status = 'applied'; $result.status = 'applied'
        $null = Write-AtomicJson $script:journal_path $script:registry_journal
        Write-RunState -Required
        return $result
    } catch {
        $result.status = 'failed'; $result.error = ConvertTo-ErrorDetail $_ ('setting_' + $Plan.id)
        throw
    }
}

function Restore-RegistryJournal([string]$Group = '') {
    $results = @()
    $entries = @($script:registry_journal.entries)
    [array]::Reverse($entries)
    foreach ($entry in $entries) {
        if ($Group -and $entry.group -ne $Group) { continue }
        if ($entry.status -eq 'restored') { continue }
        try {
            $current = Get-RegistryValueState $entry.path $entry.name
            if (Test-RegistryValueEqual $current $entry.original) { $entry.status = 'restored' }
            elseif (Test-RegistryValueEqual $current $entry.desired) {
                Set-RegistryValueState $entry.path $entry.name $entry.original
                if (!(Test-RegistryValueEqual (Get-RegistryValueState $entry.path $entry.name) $entry.original)) {
                    throw [InvalidOperationException]::new("Registry restoration read-back mismatch: $($entry.path)/$($entry.name)")
                }
                $entry.status = 'restored'
            } else {
                $entry.status = 'conflict'
                throw [InvalidOperationException]::new("Registry value changed since this run; preserving the newer value: $($entry.path)/$($entry.name)")
            }
            $null = Write-AtomicJson $script:journal_path $script:registry_journal
            $results += [pscustomobject]@{ id = $entry.id; status = 'restored'; error = $null }
        } catch {
            $results += [pscustomobject]@{ id = $entry.id; status = 'restore_failed'; error = ConvertTo-ErrorDetail $_ 'restore_registry' }
            Add-CleanupError $_ 'restore_registry'
        }
    }
    return $results
}

function Get-UserRegistryRoot([string]$Sid) {
    $identity = New-Object Security.Principal.SecurityIdentifier($Sid)
    $Sid = $identity.Value
    if ($Sid -notmatch '^S-1-(?:5-21|12-1)-[0-9]+-[0-9]+-[0-9]+-[0-9]+$') { throw [ArgumentException]::new('The optimization target must be a local, domain or Azure AD account SID.') }
    $profile_key = 'HKLM:/SOFTWARE/Microsoft/Windows NT/CurrentVersion/ProfileList/' + $Sid
    $user_profile = Get-ItemProperty -LiteralPath $profile_key -Name ProfileImagePath -ErrorAction Stop
    $profile_path = [Environment]::ExpandEnvironmentVariables($user_profile.ProfileImagePath)
    $loaded_root = 'Registry::HKEY_USERS/' + $Sid
    if (Test-Path -LiteralPath (Resolve-RegistryAccessPath $loaded_root) -ErrorAction Stop) {
        return [pscustomobject]@{ path = $loaded_root; mount_name = $null; sid = $Sid }
    }
    $hive = Join-Path $profile_path 'NTUSER.DAT'
    if (!(Test-Path -LiteralPath $hive -PathType Leaf -ErrorAction Stop)) { throw [IO.FileNotFoundException]::new('The originating user profile hive is unavailable.', $hive) }
    $mount_name = 'onestep_' + [Guid]::NewGuid().ToString('N')
    $reg = Join-Path $env:SystemRoot 'System32/reg.exe'
    $process = Invoke-RecordedProcess 'load_user_hive' $reg ('load "HKU\' + $mount_name + '" "' + $hive + '"')
    if ($process.exit_code -ne 0) { throw [InvalidOperationException]::new("User hive load failed: $($process.exit_hex); see $($process.stderr).") }
    $script:user_hive_map[$loaded_root] = 'Registry::HKEY_USERS/' + $mount_name
    # Journal the stable account SID, never the temporary mount name.
    return [pscustomobject]@{ path = $loaded_root; mount_name = $mount_name; sid = $Sid }
}

function Close-UserRegistryRoot($Root) {
    if ($null -eq $Root -or !$Root.mount_name) { return }
    $reg = Join-Path $env:SystemRoot 'System32/reg.exe'
    $process = Invoke-RecordedProcess 'unload_user_hive' $reg ('unload "HKU\' + $Root.mount_name + '"')
    if ($process.exit_code -ne 0) { throw [InvalidOperationException]::new("User hive unload failed: $($process.exit_hex); see $($process.stderr).") }
    $script:user_hive_map.Remove($Root.path)
}

function Resolve-UserSettingPath([string]$Path, [string]$UserRoot) {
    if ($Path -match '^HKCU:[/\\]') { return $UserRoot + '/' + $Path.Substring(6) }
    return $Path
}

function Invoke-DefaultOptimization($Hardware, [string]$UserSid, [string]$Edition = 'ProfessionalWorkstation', $Ids = $null) {
    $user_root = $null
    try {
        $user_root = Get-UserRegistryRoot $UserSid
        $plans = @(Get-OptimizationPlan -Hardware $Hardware -Edition $Edition -Ids $Ids); $completed = 0
        foreach ($plan in $plans) {
            $plan.path = Resolve-UserSettingPath $plan.path $user_root.path
            $null = Set-RecordedRegistryValue $plan 'optimization'
            $completed++
            Write-UpgradeProgress -Kind percent -Percent (100.0 * $completed / [Math]::Max(1, $plans.Count)) -Activity 'apply_default_settings' -Message ("设置已处理 $completed/$($plans.Count)：$($plan.id)") -Force
        }
        $script:run_state.settings += [pscustomobject]@{ id = 'power_scheme'; status = 'preserved'; reason = "Keep the existing OEM/user power scheme; battery=$($Hardware.has_battery), modern_standby=$($Hardware.modern_standby). No measured basis for forcing maximum power." }
        $script:run_state.settings += [pscustomobject]@{ id = 'page_file'; status = 'preserved'; reason = 'Keep existing memory and crash-dump policy; no arbitrary fixed size or disabled page file.' }
        return [pscustomobject]@{ status = 'applied'; settings = @($script:run_state.settings) }
    } catch {
        $failure = $_
        if ($null -eq $script:primary_error_record) { $script:primary_error_record = $failure }
        # Restore while this user's temporary hive is still mounted.
        try { $null = Restore-RegistryJournal -Group 'optimization' } catch { Add-CleanupError $_ 'restore_failed_optimization' }
        throw $failure
    } finally {
        if ($null -ne $user_root) { try { Close-UserRegistryRoot $user_root } catch { Add-CleanupError $_ 'close_user_registry' } }
    }
}
