<#
.Synopsis
    Installs a signed MSIX as an upgrade of the currently installed package and
    reports the resulting package state. Writes a log next to the package by default.
#>
param(
    [Parameter(Mandatory)] [string] $MsixPath,
    [string] $PackageName = '',      # for the state report, e.g. OpenAI.Codex; derived from build-info.json if omitted
    [string] $LogPath = ''
)
$out = [System.Collections.Generic.List[string]]::new()
try {
    Add-AppxPackage -Path $MsixPath -ForceApplicationShutdown -ErrorAction Stop
    $out.Add('INSTALLED')
} catch {
    $out.Add('FAILED: ' + $_.Exception.Message)
    $out.Add(($_ | Format-List * -Force | Out-String).Trim())
    try {
        $out.Add((Get-AppxLog -ActivityId $_.Exception.Data.ActivityId | Select-Object -First 12 Time, Id, Message | Format-List | Out-String).Trim())
    } catch { $out.Add('Get-AppxLog: ' + $_.Exception.Message) }
}
if (-not $PackageName) {
    $info = Join-Path (Split-Path -Parent $MsixPath) 'build-info.json'
    if (Test-Path -LiteralPath $info) { $PackageName = (Get-Content -LiteralPath $info -Raw | ConvertFrom-Json).package }
}
if ($PackageName) {
    $out.Add((Get-AppxPackage $PackageName | Select-Object Name, Version, SignatureKind, InstallLocation | Format-List | Out-String).Trim())
}
if (-not $LogPath) { $LogPath = [IO.Path]::ChangeExtension($MsixPath, '.install.log') }
$out | Set-Content -LiteralPath $LogPath -Encoding UTF8
$out
