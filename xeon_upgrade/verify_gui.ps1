$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
$assembly = [Reflection.Assembly]::LoadFrom((Join-Path $PSScriptRoot 'bin/Release/net48/flyoobe_xeon_upgrade.exe'))
$type = $assembly.GetType('flyoobe_xeon.upgrade_form', $true)
$form = [Activator]::CreateInstance($type, [object[]]@($false))
try {
    $form.Show()
    [Windows.Forms.Application]::DoEvents()
    $buttons = @($form.Controls | Where-Object { $_ -is [Windows.Forms.Button] })
    if ($buttons.Count -ne 1 -or $buttons[0].Text -ne '一键升级') { throw 'Expected exactly one upgrade action' }
    if ($form.Text -notmatch '一键升级' -or $form.ClientSize.Width -ne 540) { throw 'Unexpected localized window' }
    $resource = $assembly.GetManifestResourceStream('upgrade_worker.ps1')
    try {
        $bom = New-Object byte[] 3
        $null = $resource.Read($bom, 0, 3)
        if ([BitConverter]::ToString($bom) -ne 'EF-BB-BF') { throw 'Embedded worker lacks PowerShell 5.1 UTF-8 BOM' }
    } finally { $resource.Dispose() }
    $bitmap = New-Object Drawing.Bitmap($form.Width, $form.Height)
    try {
        $form.DrawToBitmap($bitmap, (New-Object Drawing.Rectangle(0, 0, $form.Width, $form.Height)))
        $bitmap.Save((Join-Path $PSScriptRoot 'preview.png'), [Drawing.Imaging.ImageFormat]::Png)
    } finally { $bitmap.Dispose() }
    Write-Output 'PASS: GUI instantiated; one Simplified Chinese upgrade button; embedded worker UTF-8 BOM; screenshot rendered. No upgrade invoked.'
} finally { $form.Close(); $form.Dispose() }
