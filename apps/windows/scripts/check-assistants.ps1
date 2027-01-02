# Invoke only Delia's own accessible controls on the disposable runner.
using namespace System.Windows.Automation
param(
    [Parameter(Mandatory)][int]$AppProcessId,
    [Parameter(Mandatory)][ValidateSet('navigate', 'copy', 'revoke')][string]$Step
)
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
$plugin = $catalog.'mcp.copy-request-label'.en -f $catalog.'mcp.app.chatgpt'.en
$copilot = $catalog.'mcp.copy-command-label'.en -f $catalog.'mcp.app.copilot'.en
$antigravity = $catalog.'mcp.copy-command-label'.en -f $catalog.'mcp.app.antigravity'.en
$antigravityJson = $catalog.'mcp.copy-entry-label'.en -f $catalog.'mcp.app.antigravity'.en
$claudeJson = $catalog.'mcp.copy-entry-label'.en -f $catalog.'mcp.app.claude-desktop'.en
$editor = $catalog.'mcp.copy-entry-label'.en -f $catalog.'mcp.app.vscode'.en
$profile = $catalog.'mcp.editor-profile-label'.en -f $catalog.'mcp.app.vscode'.en
$pluginError = $catalog.'mcp.copy-failed'.en -f $catalog.'mcp.app.chatgpt'.en
$copyError = $catalog.'mcp.copy-failed'.en -f $catalog.'mcp.app.other'.en
$copilotError = $catalog.'mcp.copy-failed'.en -f $catalog.'mcp.app.copilot'.en
$antigravityError = $catalog.'mcp.copy-failed'.en -f $catalog.'mcp.app.antigravity'.en
$claudeError = $catalog.'mcp.copy-failed'.en -f $catalog.'mcp.app.claude-desktop'.en
$editorError = $catalog.'mcp.copy-failed'.en -f $catalog.'mcp.app.vscode'.en
$ourProcess = [PropertyCondition]::new([AutomationElement]::ProcessIdProperty, $AppProcessId)
$ourTitle = [PropertyCondition]::new([AutomationElement]::NameProperty, $catalog.'app.name'.en)
$main = [AndCondition]::new($ourProcess, $ourTitle)

function Wait-DeliaControl([string]$Name, [switch]$Link, [switch]$Second) {
    $timer = [System.Diagnostics.Stopwatch]::StartNew()
    $elements = @()
    while ($timer.Elapsed.TotalSeconds -lt 30) {
        # A tray program with a floating recording pill has more than one top-level window.
        $window = [AutomationElement]::RootElement.FindFirst([TreeScope]::Children, $main)
        if ($null -ne $window) {
            try {
                $elements = $window.FindAll([TreeScope]::Descendants, [Condition]::TrueCondition)
                $hits = 0
                foreach ($element in $elements) {
                    if ($Step -eq 'copy' -and $element.Current.Name -in @($copyError, $pluginError, $copilotError, $antigravityError, $editorError, $claudeError)) {
                        throw 'WebView2 refused the setup copy'
                    }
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
    $app = Get-Process -Id $AppProcessId
    $webviews = @(Get-CimInstance Win32_Process -Filter "ParentProcessId = $AppProcessId AND Name = 'msedgewebview2.exe'" -Property ProcessId)
    $windows = [AutomationElement]::RootElement.FindAll([TreeScope]::Children, $ourProcess)
    Write-Host "Responding $($app.Responding), $($webviews.Count) runtimes, $($windows.Count) windows, main $($null -ne $window)"
    throw "Missing enabled control '$Name' in the app window ($($elements.Count) elements)"
}

function Open-DeliaPage([string]$Name, [switch]$Second) {
    $link = Wait-DeliaControl $Name -Link -Second:$Second
    $link.GetCurrentPattern([InvokePattern]::Pattern).Invoke()
}

function Confirm-DeliaAccessOff {
    $null = Wait-DeliaControl $copilot
    $null = Wait-DeliaControl $antigravity
    $null = Wait-DeliaControl $antigravityJson
    $null = Wait-DeliaControl $claudeJson
    $null = Wait-DeliaControl $editor
    $null = Wait-DeliaControl $profile
    $null = Wait-DeliaControl $other
    $null = Wait-DeliaControl $plugin
    $control = Wait-DeliaControl $access
    $state = $control.GetCurrentPattern([TogglePattern]::Pattern).Current.ToggleState
    if ($state -ne [ToggleState]::Off) { throw 'Expected call access off' }
}

if ($Step -eq 'copy') {
    $button = Wait-DeliaControl $claudeJson
    $button.GetCurrentPattern([InvokePattern]::Pattern).Invoke()
    $manual = $catalog.'mcp.manual-open'.en + ' ' + $catalog.'mcp.manual'.en + ' ' + $catalog.'mcp.manual-check'.en
    $null = Wait-DeliaControl ($catalog.'mcp.copied'.en + '. ' + $manual)
    $button = Wait-DeliaControl $antigravityJson
    $button.GetCurrentPattern([InvokePattern]::Pattern).Invoke()
    $null = Wait-DeliaControl ($catalog.'mcp.copied'.en + '. ' + $catalog.'mcp.paste-antigravity'.en)
    $button = Wait-DeliaControl $antigravity
    $button.GetCurrentPattern([InvokePattern]::Pattern).Invoke()
    $null = Wait-DeliaControl ($catalog.'mcp.copied'.en + '. ' + $catalog.'mcp.paste-console'.en + ' ' + $catalog.'mcp.check-antigravity'.en)
    $button = Wait-DeliaControl $copilot
    $button.GetCurrentPattern([InvokePattern]::Pattern).Invoke()
    $null = Wait-DeliaControl ($catalog.'mcp.copied'.en + '. ' + $catalog.'mcp.paste-console'.en + ' ' + $catalog.'mcp.check-copilot'.en)
    $button = Wait-DeliaControl $editor
    $button.GetCurrentPattern([InvokePattern]::Pattern).Invoke()
    $null = Wait-DeliaControl ($catalog.'mcp.copied'.en + '. ' + $catalog.'mcp.paste-vscode'.en)
    $button = Wait-DeliaControl $plugin
    $button.GetCurrentPattern([InvokePattern]::Pattern).Invoke()
    $null = Wait-DeliaControl ($catalog.'mcp.copied'.en + '. ' + $catalog.'mcp.paste-plugin'.en)
    $button = Wait-DeliaControl $other
    $button.GetCurrentPattern([InvokePattern]::Pattern).Invoke()
    $null = Wait-DeliaControl ($catalog.'mcp.copied'.en + '. ' + $catalog.'mcp.paste-other'.en)
    return
}
if ($Step -eq 'revoke') {
    $control = Wait-DeliaControl $access
    $toggle = $control.GetCurrentPattern([TogglePattern]::Pattern)
    if ($toggle.Current.ToggleState -ne [ToggleState]::On) { throw 'Expected call access on' }
    $toggle.Toggle()
    return
}

$null = Wait-DeliaControl $catalog.'welcome.assistants-open'.en
Open-DeliaPage $assistant
Confirm-DeliaAccessOff
Open-DeliaPage $catalog.'page.settings'.en
Open-DeliaPage $assistant -Second
Confirm-DeliaAccessOff
Open-DeliaPage $catalog.'mcp.summary-settings'.en
$null = Wait-DeliaControl $catalog.'summary.engine'.en
Open-DeliaPage $assistant
Confirm-DeliaAccessOff
Write-Output 'WebView2 exposed the invitation, setup links, summary engine, off switch and JSON action'
