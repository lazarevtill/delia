# Read WebView2's accessibility tree on the disposable runner. Invoke only links in Delia's own window.
using namespace System.Windows.Automation
param([Parameter(Mandatory)][int]$AppProcessId)
$ErrorActionPreference = 'Stop'
if ($env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or $env:GITHUB_EVENT_NAME -ne 'workflow_dispatch') {
    throw 'Run through tools/check-desktop-ui.py on a disposable runner.'
}
Add-Type -AssemblyName UIAutomationClient
Add-Type -AssemblyName UIAutomationTypes
$catalog = (Get-Content -Raw -Encoding UTF8 "$PSScriptRoot/../../../shared/strings/catalog.json" | ConvertFrom-Json).strings
$assistant = $catalog.'mcp.open-assistants'.en
$access = $catalog.'mcp.switch'.en
$other = $catalog.'mcp.copy-entry-label'.en -f $catalog.'mcp.app.other'.en

function Wait-DeliaControl([string]$Name, [switch]$Link, [switch]$Second) {
    $timer = [System.Diagnostics.Stopwatch]::StartNew()
    $elements = @()
    while ($timer.Elapsed.TotalSeconds -lt 30) {
        $handle = (Get-Process -Id $AppProcessId).MainWindowHandle
        if ($handle -ne [IntPtr]::Zero) {
            try {
                $window = [AutomationElement]::FromHandle($handle)
                $elements = $window.FindAll([TreeScope]::Descendants, [Condition]::TrueCondition)
                $hits = 0
                foreach ($element in $elements) {
                    if ($Link -and $element.Current.ControlType -ne [ControlType]::Hyperlink) { continue }
                    if ($element.Current.Name -eq $Name -or ($Name -eq $access -and $element.Current.Name.StartsWith($access))) {
                        $hits++
                        if ($Second -and $hits -eq 1) { continue }
                        if ($element.Current.IsEnabled) { return $element }
                    }
                }
            } catch [ElementNotAvailableException] {
                # A navigation can replace the document between two reads.
            }
        }
        Start-Sleep -Milliseconds 250
    }
    throw "Missing enabled control '$Name' in the app window ($($elements.Count) elements)"
}

function Open-DeliaPage([string]$Name, [switch]$Second) {
    $link = Wait-DeliaControl $Name -Link -Second:$Second
    $link.GetCurrentPattern([InvokePattern]::Pattern).Invoke()
}

function Confirm-DeliaAccessOff {
    $null = Wait-DeliaControl $other
    $control = Wait-DeliaControl $access
    $state = $control.GetCurrentPattern([TogglePattern]::Pattern).Current.ToggleState
    if ($state -ne [ToggleState]::Off) { throw 'Expected call access off' }
}

$null = Wait-DeliaControl $catalog.'welcome.assistants-open'.en
Open-DeliaPage $assistant
Confirm-DeliaAccessOff
Open-DeliaPage $catalog.'page.settings'.en
Open-DeliaPage $assistant -Second
Confirm-DeliaAccessOff
Write-Output 'WebView2 exposed the invitation, both links, the off switch and the JSON action'
