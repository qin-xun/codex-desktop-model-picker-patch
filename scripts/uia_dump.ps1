<#
.Synopsis
    Read-only dump of the UI Automation tree of an app window (no focus change, no key presses).
.Description
    Lists descendant elements of every main window owned by the given process, filtered by
    control type and optionally by a name/automation-id regex. Also reports which patterns
    each element supports, so a later step can invoke or expand exactly that element.
#>
param(
    [string] $ProcessName = 'ChatGPT',
    [string] $Types = 'Button,ListItem,MenuItem,ComboBox,Edit,Hyperlink,Text,TreeItem',
    [string] $NamePattern = '',
    [int] $Max = 400
)
Add-Type -AssemblyName UIAutomationClient
Add-Type -AssemblyName UIAutomationTypes
$AE = [System.Windows.Automation.AutomationElement]
$wanted = $Types.Split(',')
$procs = @(Get-Process -Name $ProcessName -ErrorAction SilentlyContinue | Where-Object { $_.MainWindowHandle -ne 0 })
if (-not $procs) { "NO WINDOW: no $ProcessName process with a main window"; exit 2 }
foreach ($p in $procs) {
    $win = $AE::FromHandle($p.MainWindowHandle)
    "WINDOW pid=$($p.Id) name='$($win.Current.Name)' class='$($win.Current.ClassName)'"
    $all = $win.FindAll([System.Windows.Automation.TreeScope]::Descendants, [System.Windows.Automation.Condition]::TrueCondition)
    "descendants: $($all.Count)"
    $shown = 0
    for ($i = 0; $i -lt $all.Count -and $shown -lt $Max; $i++) {
        $e = $all.Item($i)
        $c = $e.Current
        $type = $c.ControlType.ProgrammaticName -replace 'ControlType\.', ''
        if ($wanted -notcontains $type) { continue }
        if ($NamePattern -and ($c.Name -notmatch $NamePattern) -and ($c.AutomationId -notmatch $NamePattern)) { continue }
        $patterns = ($e.GetSupportedPatterns() | ForEach-Object { $_.ProgrammaticName -replace 'PatternIdentifiers\.Pattern', '' }) -join ','
        "{0,5} {1,-10} name='{2}' id='{3}' class='{4}' off={5} patterns=[{6}]" -f $i, $type, ($c.Name -replace '\s+', ' '), $c.AutomationId, $c.ClassName, $c.IsOffscreen, $patterns
        $shown++
    }
}
