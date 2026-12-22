# A task at the next sign-in of the originating user continues the work after a restart.
Set-StrictMode -Version Latest
$script:continuation_name = 'OneStep Upgrade continuation'

function Get-ContinuationPath {
    # Program Files is writable for administrators only, so the elevated task cannot start a replaced file.
    return Join-Path ([Environment]::GetFolderPath([Environment+SpecialFolder]::ProgramFiles)) 'OneStep Upgrade\onestep_upgrade.exe'
}

function Get-ContinuationTask([string]$Executable, [string]$UserSid, [string]$RunId = '') {
    if ($UserSid -cnotmatch '^S-1-(?:5-21|12-1)-[0-9]+-[0-9]+-[0-9]+-[0-9]+\z') { throw [ArgumentException]::new('The continuation needs the SID of the originating user.') }
    if ($RunId -and $RunId -cnotmatch '^onestep_upgrade_[a-f0-9]{32}\z') { throw [ArgumentException]::new('Invalid run identifier.') }
    if (![IO.Path]::IsPathRooted($Executable) -or $Executable.Contains('"')) { throw [ArgumentException]::new('Invalid continuation path.') }
    $arguments = '--user-sid ' + $UserSid
    if ($RunId) { $arguments = '--finish ' + $RunId + ' ' + $arguments }
    $account = (New-Object Security.Principal.SecurityIdentifier($UserSid)).Translate([Security.Principal.NTAccount]).Value
    return New-ScheduledTask -Action (New-ScheduledTaskAction -Execute ('"' + $Executable + '"') -Argument $arguments) `
        -Trigger (New-ScheduledTaskTrigger -AtLogOn -User $account) `
        -Principal (New-ScheduledTaskPrincipal -UserId $account -LogonType Interactive -RunLevel Highest) `
        -Settings (New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit ([TimeSpan]::Zero))
}

function Register-Continuation([string]$UserSid, [string]$RunId = '') {
    $executable = Get-ContinuationPath
    if (![IO.File]::Exists($executable)) { throw [IO.FileNotFoundException]::new('The program to continue with is missing.', $executable) }
    $null = Register-ScheduledTask -TaskName $script:continuation_name -InputObject (Get-ContinuationTask $executable $UserSid $RunId) -Force -ErrorAction Stop
}

function Unregister-Continuation([switch]$ResumeOnly) {
    $task = Get-ScheduledTask -TaskName $script:continuation_name -ErrorAction Ignore
    if ($null -ne $task) {
        # A task that still has to finish an upgrade stays until that is done.
        if ($ResumeOnly -and $task.Actions[0].Arguments -match '--finish') { return }
        Unregister-ScheduledTask -TaskName $script:continuation_name -Confirm:$false -ErrorAction Stop
    }
}
