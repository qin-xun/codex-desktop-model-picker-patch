<#
.Synopsis
    Quits an installed MSIX app before it is upgraded: closes windows normally first,
    then ends whatever processes are still running from the package folder.
    Does not touch processes of other installs (for example a CLI copied elsewhere).
#>
param(
    [Parameter(Mandatory)] [string] $PackageName,   # package name, e.g. OpenAI.Codex (older builds: OpenAI.CodexBeta)
    [int] $GraceSeconds = 8
)
$pattern = "C:\Program Files\WindowsApps\${PackageName}_*"
$procs = Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.Path -like $pattern }
foreach ($p in $procs) { if ($p.MainWindowHandle -ne 0) { $null = $p.CloseMainWindow() } }
$deadline = (Get-Date).AddSeconds($GraceSeconds)
while ((Get-Date) -lt $deadline -and (Get-CimInstance Win32_Process | Where-Object { $_.ExecutablePath -like $pattern })) { Start-Sleep -Milliseconds 800 }

$left = @(Get-CimInstance Win32_Process | Where-Object { $_.ExecutablePath -like $pattern })
if ($left) {
    $left | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
    Start-Sleep -Seconds 2
    "ended $($left.Count) remaining process(es) after the graceful close"
}
$left = @(Get-CimInstance Win32_Process | Where-Object { $_.ExecutablePath -like $pattern })
if ($left) { "STILL RUNNING: " + (($left | ForEach-Object { $_.ProcessId }) -join ','); exit 1 }
"closed"
