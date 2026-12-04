<#
Self-test for check.ps1.

Proves the tool actually fails a broken plugin, not just passes good ones. A
typechecker that always exits 0 is worse than none, so the fixture below
reproduces the exact three bugs this tool was written to catch:

    1. `Vencord.Api.Notifications.showToast(...)` - no such API
    2. `{ message, type }` - not Discord's toast shape
    3. `settings.__plugin = this` - not assignable on a typed settings object

Then it asserts the real plugins in this tree pass.

    .\tests\selftest.ps1
    .\tests\selftest.ps1 -SkipGood      # only the failing fixture
    .\tests\selftest.ps1 -Fresh         # cold cache

Exit 0 when every assertion holds.
#>

[CmdletBinding()]
param(
    [string]$Ref,
    [switch]$Fresh,
    [switch]$SkipGood
)

$ErrorActionPreference = "Stop"

$here = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Path }
$toolRoot = Split-Path -Parent $here
$check = Join-Path $toolRoot "check.ps1"

if (-not (Test-Path $check)) { throw ("missing " + $check) }

$failures = @()
$checks = 0

function Assert($condition, $label) {
    $script:checks++
    if ($condition) {
        Write-Host ("  ok    " + $label) -ForegroundColor Green
    } else {
        Write-Host ("  FAIL  " + $label) -ForegroundColor Red
        $script:failures += $label
    }
}

function Native {
    param([string]$Exe, [string[]]$Arguments)
    $prev = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    try {
        $text = (& $Exe @Arguments 2>&1) -join "`n"
        return [pscustomobject]@{ code = $LASTEXITCODE; text = $text }
    } finally {
        $ErrorActionPreference = $prev
    }
}

function InvokeCheck {
    param([string[]]$Extra)
    $argv = @("-NoProfile", "-ExecutionPolicy", "Bypass", "-File", $check)
    if ($Ref) { $argv += @("-Ref", $Ref) }
    if ($Fresh) { $argv += "-Fresh" }
    $argv += $Extra
    return (Native powershell $argv)
}

$work = Join-Path $env:TEMP ("vencord-check-selftest-" + [guid]::NewGuid().ToString("N").Substring(0, 8))
New-Item -ItemType Directory -Force -Path $work | Out-Null

try {
    # --- 1. a plugin with the three known bugs must fail ------------------
    Write-Host ""
    Write-Host "== the fixture fails for the right reasons" -ForegroundColor Cyan

    $bad = Join-Path $work "brokenPlugin"
    New-Item -ItemType Directory -Force -Path $bad | Out-Null

    $fixture = @'
import { definePluginSettings } from "@api/Settings";
import { OptionType } from "@utils/types";
import definePlugin from "@utils/types";

const settings = definePluginSettings({
    on: { type: OptionType.BOOLEAN, description: "x", default: false }
});

export default definePlugin({
    name: "BrokenFixture",
    description: "fixture",
    settings,
    start() {
        try {
            Vencord.Api.Notifications.showToast({ message: "hi", type: "success" });
        } catch { }
        settings.__plugin = this;
    }
});
'@
    [System.IO.File]::WriteAllText((Join-Path $bad "index.ts"), $fixture,
        (New-Object System.Text.UTF8Encoding($false)))

    $r = InvokeCheck @("-Plugin", $bad)
    Assert ($r.code -eq 1) "exit code is 1 for a broken plugin"
    Assert ($r.text -match "TS2339: Property 'showToast' does not exist") "flags the phantom showToast API"
    Assert ($r.text -match "TS2339: Property '__plugin' does not exist") "flags settings.__plugin"
    Assert ($r.text -notmatch "0 error\(s\) in your plugins") "does not report zero errors"
    Assert ($r.text -match "brokenPlugin") "names the failing plugin"

    # --- 2. the real plugins must pass -----------------------------------
    if (-not $SkipGood) {
        Write-Host ""
        Write-Host "== the plugins in this tree pass" -ForegroundColor Cyan

        $r = InvokeCheck @()
        Assert ($r.code -eq 0) "exit code is 0 for the tree"
        Assert ($r.text -match "0 error\(s\) in your plugins") "reports zero errors in our plugins"
        Assert ($r.text -match "stealthSpeaking\s+ok") "stealthSpeaking passes"
        Assert ($r.text -match "nitroSniper\s+ok") "nitroSniper passes"
    }
} finally {
    Remove-Item $work -Recurse -Force -ErrorAction SilentlyContinue
}

Write-Host ""
Write-Host ("{0} checks, {1} failed" -f $checks, $failures.Count) -ForegroundColor $(if ($failures.Count) { "Red" } else { "Green" })
Write-Host ""
if ($failures.Count) {
    $failures | ForEach-Object { Write-Host ("  failed: " + $_) -ForegroundColor Red }
    exit 1
}
exit 0
