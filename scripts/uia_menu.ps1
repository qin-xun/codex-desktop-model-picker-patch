<#
.Synopsis
    Open the Codex model picker without touching the real mouse or keyboard, list its entries, close it.
.Description
    The picker only opens on a real pointer-down. This posts WM_LBUTTONDOWN/UP straight to the window
    under the picker button (the cursor is not moved and the window is not activated), reads the menu
    entries through UI Automation, then posts a click on a non-interactive heading to dismiss the menu.
    Aborts when the button is not on screen or another window covers its position.
#>
param(
    [string] $ProcessName = 'ChatGPT',
    [string] $NamePattern = '',
    # empty = dismiss by clicking the composer editor
    [string] $DismissPattern = ''
)
if (-not $NamePattern) { "pass -NamePattern with part of the model name shown on the picker button"; exit 2 }
Add-Type -AssemblyName UIAutomationClient
Add-Type -AssemblyName UIAutomationTypes
Add-Type -AssemblyName System.Drawing
Add-Type @"
using System;
using System.Runtime.InteropServices;
public static class Native {
    [StructLayout(LayoutKind.Sequential)] public struct POINT { public int X; public int Y; public POINT(int x, int y) { X = x; Y = y; } }
    [DllImport("user32.dll")] public static extern IntPtr WindowFromPoint(POINT p);
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
    [DllImport("user32.dll")] public static extern bool ScreenToClient(IntPtr h, ref POINT p);
    [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr h, uint msg, IntPtr w, IntPtr l);
    public static IntPtr MakeLParam(int x, int y) { return (IntPtr)((y << 16) | (x & 0xFFFF)); }
}
"@
$AE = [System.Windows.Automation.AutomationElement]
$p = @(Get-Process -Name $ProcessName -ErrorAction SilentlyContinue | Where-Object { $_.MainWindowHandle -ne 0 })[0]
if (-not $p) { "NO WINDOW"; exit 2 }
$win = $AE::FromHandle($p.MainWindowHandle)

function Get-Elements { $win.FindAll([System.Windows.Automation.TreeScope]::Descendants, [System.Windows.Automation.Condition]::TrueCondition) }
function Find-One($elements, [string] $type, [string] $pattern) {
    foreach ($e in $elements) {
        $c = $e.Current
        if ($c.ControlType.ProgrammaticName -eq "ControlType.$type" -and $c.Name -match $pattern -and -not $c.IsOffscreen) { return $e }
    }
    return $null
}
function Post-Click($element) {
    $r = $element.Current.BoundingRectangle
    if ($r.IsEmpty -or $r.Width -le 0 -or $r.Height -le 0) { throw "element has no on-screen rectangle" }
    $pt = [Native+POINT]::new([int]($r.Left + $r.Width / 2), [int]($r.Top + $r.Height / 2))
    $h = [Native]::WindowFromPoint($pt)
    $owner = 0
    [void][Native]::GetWindowThreadProcessId($h, [ref]$owner)
    if ($owner -ne $p.Id) { throw "position ($($pt.X),$($pt.Y)) is covered by another window (pid $owner)" }
    [void][Native]::ScreenToClient($h, [ref]$pt)
    $lp = [Native]::MakeLParam($pt.X, $pt.Y)
    [void][Native]::PostMessage($h, 0x0201, [IntPtr]1, $lp)   # WM_LBUTTONDOWN, MK_LBUTTON
    [void][Native]::PostMessage($h, 0x0202, [IntPtr]0, $lp)   # WM_LBUTTONUP
}

$before = Get-Elements
$trigger = Find-One $before 'Button' $NamePattern
if (-not $trigger) { "TRIGGER NOT FOUND"; exit 3 }
try { Post-Click $trigger } catch { "ABORTED: $($_.Exception.Message)"; exit 4 }
Start-Sleep -Seconds 2
$after = Get-Elements
$state = $trigger.GetCurrentPattern([System.Windows.Automation.ExpandCollapsePattern]::Pattern).Current.ExpandCollapseState
"picker state: $state | descendants before=$($before.Count) after=$($after.Count)"
$seen = @{}
foreach ($e in $before) {
    $c = $e.Current
    $key = "$($c.ControlType.ProgrammaticName)|$($c.Name)|$($c.AutomationId)"
    $seen[$key] = 1 + [int]$seen[$key]
}
$menu = @()
for ($i = 0; $i -lt $after.Count; $i++) {
    $e = $after.Item($i)
    $c = $e.Current
    $type = $c.ControlType.ProgrammaticName -replace 'ControlType\.', ''
    if ($type -in 'Pane', 'Group', 'Document') { continue }
    $key = "$($c.ControlType.ProgrammaticName)|$($c.Name)|$($c.AutomationId)"
    if ($seen.ContainsKey($key)) { $seen[$key]--; continue }   # already there before expanding
    $flags = ($e.GetSupportedPatterns() | ForEach-Object {
        $n = $_.ProgrammaticName -replace 'PatternIdentifiers\.Pattern', ''
        if ($n -eq 'SelectionItem') { "selected=$($e.GetCurrentPattern($_).Current.IsSelected)" }
        elseif ($n -eq 'Toggle') { "toggle=$($e.GetCurrentPattern($_).Current.ToggleState)" }
        elseif ($n -eq 'ExpandCollapse') { "state=$($e.GetCurrentPattern($_).Current.ExpandCollapseState)" }
        else { $n }
    }) -join ','
    $menu += "{0,5} {1,-11} off={2,-5} {3} name='{4}'" -f $i, $type, $c.IsOffscreen, $flags, ($c.Name -replace '\s+', ' ')
}
"elements that appeared with the menu ($($menu.Count)):"
$menu

$dismiss = if ($DismissPattern) { Find-One $after 'Text' $DismissPattern } else { Find-One $after 'Edit' '.' }
if ($dismiss) {
    try { Post-Click $dismiss; Start-Sleep -Milliseconds 800 } catch { "dismiss click skipped: $($_.Exception.Message)" }
}
"picker state after dismiss: $($trigger.GetCurrentPattern([System.Windows.Automation.ExpandCollapsePattern]::Pattern).Current.ExpandCollapseState)"
