<#
Typechecks Vencord / Equicord plugins against a real Vencord checkout.

    .\check.ps1
    .\check.ps1 -Plugin "C:\path\to\myPlugin"
    .\check.ps1 -Ref 4a96887
    .\check.ps1 -Fresh
    .\check.ps1 -All

Why this exists: a plugin written against hand-made API stubs bundles cleanly and
then fails, or silently does nothing, in the real client. Both plugins in this
tree had that exact problem and this found it:

  - `Vencord.Api.Notifications.showToast(...)` is not an API. The call threw,
    a surrounding try/catch ate it, and the plugin never toasted anything.
  - `{ message, type }` is not Discord's toast shape either; it is
    `{ text, variant }`.
  - `settings.__plugin = this` does not typecheck, and a strict build refuses it.

A typecheck against the real source catches all three in about fourteen seconds.

The checkout is cached, so the expensive part happens once:

    %LOCALAPPDATA%\vencord-check\src      shallow clone at the pinned commit
    %LOCALAPPDATA%\vencord-check\src\node_modules

`-Fresh` throws it away. `-Ref` moves the pin.
#>

[CmdletBinding()]
param(
    [string[]]$Plugin = @(),
    [string]$Ref = "4a96887e7ce14119a5f48b5cf13819fc1908ba3b",
    [string]$Cache = (Join-Path $env:LOCALAPPDATA "vencord-check"),
    [switch]$Fresh,
    [switch]$All
)

$ErrorActionPreference = "Stop"

$here = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Path }
$repoRoot = Split-Path -Parent $here

# Native commands write to stderr, which is a terminating error under "Stop".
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

function Step($name) {
    Write-Host ""
    Write-Host ("== " + $name) -ForegroundColor Cyan
}

# Default: the plugins that live in this tree, by the path each one ships from.
if (-not $Plugin) {
    $candidates = @(
        (Join-Path $repoRoot "stealth-speaking\vencord\stealthSpeaking"),
        (Join-Path $repoRoot "nitro-sniper\vencord\nitroSniper")
    )
    $Plugin = @($candidates | Where-Object { Test-Path (Join-Path $_ "index.ts") })
}

if (-not $Plugin -or $Plugin.Count -eq 0) {
    throw "no plugin folders found. Pass -Plugin with a folder that contains index.ts"
}

# Named `$pluginSet`, not `$plugins`: PowerShell variable names are
# case-insensitive, and a loop variable called `$plugin` silently rebinds the
# `-Plugin` parameter. That is what produced "Path is null" at the copy step -
# the copy was reading the parameter, not the list.
$pluginSet = @()
foreach ($folder in $Plugin) {
    $full = (Resolve-Path $folder).Path
    if (-not (Test-Path (Join-Path $full "index.ts"))) {
        throw ("no index.ts in " + $full)
    }
    $pluginSet += [pscustomobject]@{
        name = Split-Path -Leaf $full
        path = $full
    }
}

$src = Join-Path $Cache "src"

if ($Fresh -and (Test-Path $Cache)) {
    Write-Host ("wiping " + $Cache) -ForegroundColor DarkYellow
    Remove-Item $Cache -Recurse -Force
}

New-Item -ItemType Directory -Force -Path $Cache | Out-Null

Step "Vencord source"
if (-not (Test-Path (Join-Path $src ".git"))) {
    Write-Host ("  cloning into " + $src)
    # Blobless clone: the install needs the workspace packages and the plugins
    # need src/, and neither needs every historical blob.
    $r = Native git @("clone", "--depth", "1", "--filter=blob:none", "--no-checkout",
        "https://github.com/Vencord/Vencord.git", $src)
    if ($r.code -ne 0) { throw ("clone failed: " + $r.text) }
    $r = Native git @("-C", $src, "fetch", "--depth", "1", "origin", $Ref)
    if ($r.code -ne 0) { throw ("fetch of " + $Ref + " failed: " + $r.text) }
    $r = Native git @("-C", $src, "checkout", "--quiet", $Ref)
    if ($r.code -ne 0) { throw ("checkout of " + $Ref + " failed: " + $r.text) }
} else {
    $head = (Native git @("-C", $src, "rev-parse", "HEAD")).text.Trim()
    if ($head -ne $Ref) {
        Write-Host ("  moving " + $head.Substring(0, 7) + " -> " + $Ref.Substring(0, 7))
        $r = Native git @("-C", $src, "fetch", "--depth", "1", "origin", $Ref)
        if ($r.code -ne 0) { throw ("fetch of " + $Ref + " failed: " + $r.text) }
        $r = Native git @("-C", $src, "checkout", "--quiet", $Ref)
        if ($r.code -ne 0) { throw ("checkout of " + $Ref + " failed: " + $r.text) }
        Remove-Item (Join-Path $src "node_modules") -Recurse -Force -ErrorAction SilentlyContinue
    } else {
        Write-Host ("  reusing " + $head.Substring(0, 7))
    }
}

Step "dependencies"
if (Test-Path (Join-Path $src "node_modules\typescript")) {
    Write-Host "  already installed"
} else {
    Write-Host "  pnpm install --ignore-scripts (about 20s)"
    $r = Native pnpm @("install", "--ignore-scripts", "--frozen-lockfile", "--dir", $src)
    if ($r.code -ne 0) { throw ("pnpm install failed:`n" + $r.text) }
}

Step "copy the plugins into src/plugins"
foreach ($entry in $pluginSet) {
    $dest = Join-Path $src (Join-Path "src\plugins" $entry.name)
    if (Test-Path $dest) { Remove-Item $dest -Recurse -Force }
    Copy-Item $entry.path $dest -Recurse -Force
    Write-Host ("  " + $entry.name + "  <- " + $entry.path)
}

# Only the plugin folders are included. TypeScript still follows their imports
# into the rest of Vencord, which is the point: the API they call is the real
# one. `types: []` keeps this from needing @types/chrome and friends, and
# skipLibCheck keeps third-party .d.ts noise out of the report. The three
# globals/modules files are load-bearing - without them every build-flag and
# module shim Vencord defines reads as undefined.
$include = @(
    '"src/globals.d.ts"',
    '"src/modules.d.ts"',
    '"src/nativeModules.d.ts"'
)
foreach ($entry in $pluginSet) {
    $include += ('"src/plugins/' + $entry.name + '/**/*"')
}

$tsconfig = @"
{
    "extends": "./tsconfig.json",
    "compilerOptions": {
        "noEmit": true,
        "skipLibCheck": true,
        "types": []
    },
    "include": [
        $(($include | ForEach-Object { "        " + $_ }) -join ",`n")
    ]
}
"@
[System.IO.File]::WriteAllText((Join-Path $src "tsconfig.plugins.json"), $tsconfig,
    (New-Object System.Text.UTF8Encoding($false)))

Step "typecheck"
$started = Get-Date
$r = Native pnpm @("--dir", $src, "exec", "tsc", "-p", "tsconfig.plugins.json")
$seconds = [math]::Round(((Get-Date) - $started).TotalSeconds, 1)

$errors = @($r.text -split "`n" | Where-Object { $_ -match "error TS" })
$ours = @()
$theirs = @()

foreach ($line in $errors) {
    $clean = $line.Trim()
    $isOurs = $false
    foreach ($entry in $pluginSet) {
        if ($clean -match ("plugins/" + [regex]::Escape($entry.name) + "/")) { $isOurs = $true }
    }
    if ($isOurs) { $ours += $clean } else { $theirs += $clean }
}

Write-Host ("  {0:N1}s  {1} error(s) in your plugins, {2} elsewhere" -f $seconds, $ours.Count, $theirs.Count)

if ($All -and $theirs.Count) {
    Write-Host ""
    Write-Host "errors outside your plugins:" -ForegroundColor DarkYellow
    $theirs | Select-Object -First 20 | ForEach-Object { Write-Host ("  " + $_) -ForegroundColor DarkYellow }
}

foreach ($entry in $pluginSet) {
    $mine = @($ours | Where-Object { $_ -match ("plugins/" + [regex]::Escape($entry.name) + "/") })
    $label = "  " + $entry.name.PadRight(28)
    if ($mine.Count -eq 0) {
        Write-Host ($label + "ok") -ForegroundColor Green
    } else {
        Write-Host ($label + $mine.Count + " error(s)") -ForegroundColor Red
        # "src/plugins/x/index.ts(26,35): error TS2339: ..." - keep it whole,
        # the file and line are the useful part.
        $mine | ForEach-Object { Write-Host ("      " + $_) }
    }
}

Write-Host ""
if ($ours.Count -eq 0) {
    Write-Host ("all " + $pluginSet.Count + " plugin(s) typecheck against Vencord " + $Ref.Substring(0, 7)) -ForegroundColor Green
    Write-Host ""
    exit 0
} else {
    Write-Host ("failed: " + $ours.Count + " error(s) in your plugins") -ForegroundColor Red
    Write-Host ""
    exit 1
}
