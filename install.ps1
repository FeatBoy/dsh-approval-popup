<#
.SYNOPSIS
Installs @featboy/dsh-approval-popup into a DSH profile.

.DESCRIPTION
Copies the package into $DSH_HOME/profiles/node_modules and merges the
loader registration into $DSH_HOME/profiles/<Profile>/cordis.patch.yml
without touching any existing content. Idempotent: running twice is a no-op.

Legacy detection: if the patch already registers an approval-popup row that
points at a DIFFERENT package name (e.g. the old @deepseek-ai package), the
script warns and replaces that row only with -Force (or interactive
confirmation). This keeps the old and new plugin from running side by side
(they would collide on the same HTTP route paths).

.PARAMETER Profile
DSH profile name. Defaults to 'web'.

.PARAMETER DSHHome
DSH home directory. Defaults to $env:DSH_HOME or ~/.dsh.

.PARAMETER Force
Replace a legacy approval-popup registration without prompting.

.PARAMETER WhatIf
Show what would change without writing anything.

.EXAMPLE
.\install.ps1
.EXAMPLE
.\install.ps1 -Profile web -Force
#>
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [string]$Profile = 'web',
    [string]$DSHHome = '',
    [switch]$Force
)

$ErrorActionPreference = 'Stop'

$PkgName = '@featboy/dsh-approval-popup'
if ($DSHHome -eq '') {
    $DSHHome = if ($env:DSH_HOME) { $env:DSH_HOME } else { Join-Path $env:USERPROFILE '.dsh' }
}
$ProfileDir = Join-Path $DSHHome "profiles\$Profile"
$PatchFile = Join-Path $ProfileDir 'cordis.patch.yml'
$PkgDir = Join-Path $DSHHome "profiles\node_modules\$PkgName"
$SrcDir = Split-Path -Parent $MyInvocation.MyCommand.Path

function Fail {
    param([string]$Message)
    Write-Error $Message
    exit 1
}

# --- preflight -------------------------------------------------------------
if (-not (Test-Path $ProfileDir)) { Fail "profile directory not found: $ProfileDir" }
if (-not (Test-Path $PatchFile)) { Fail "patch file not found: $PatchFile" }
foreach ($rel in @('package.json', 'lib\index.js', 'popup.ps1', 'README.md')) {
    if (-not (Test-Path (Join-Path $SrcDir $rel))) { Fail "package file missing in source directory: $rel" }
}

# --- patch inspection ------------------------------------------------------
$utf8 = New-Object System.Text.UTF8Encoding($false)
$patch = [System.IO.File]::ReadAllText($PatchFile, $utf8)
# NOTE: line anchors must tolerate CRLF (`\r?` before `$`): in multiline mode
# `$` matches just before `\n`, and a trailing `\r` would otherwise break it.
$rowPattern = '(?m)^[ \t]*-[ \t]*id:[ \t]*approval-popup[ \t]*\r?$'
$namePattern = "(?m)^[ \t]*name:[ \t]*'@featboy/dsh-approval-popup'[ \t]*\r?$"
$insertPattern = '(?m)^[ \t]*-[ \t]*insert:[ \t]*\r?$'
$hasRow = $patch -match $rowPattern
$hasCorrectName = $patch -match $namePattern

$action = ''
if ($hasRow -and $hasCorrectName) {
    $action = 'refresh'
    Write-Host "[install] registration already present; refreshing package files."
} elseif ($hasRow -and -not $hasCorrectName) {
    $action = 'replace-legacy'
    Write-Warning "[install] found an existing 'approval-popup' row pointing at a DIFFERENT package."
    Write-Warning "Running both the legacy and this plugin would collide on HTTP routes."
    if (-not $Force) {
        $answer = Read-Host 'Replace the legacy registration with @featboy/dsh-approval-popup? [y/N]'
        if ($answer -notmatch '^(y|yes)$') {
            Write-Host '[install] cancelled by user.'
            exit 0
        }
    }
} else {
    $action = 'add'
}

# --- package copy ----------------------------------------------------------
if ($PSCmdlet.ShouldProcess($PkgDir, "install package $PkgName")) {
    New-Item -ItemType Directory -Path $PkgDir -Force | Out-Null
    Copy-Item (Join-Path $SrcDir 'package.json') (Join-Path $PkgDir 'package.json') -Force
    Copy-Item (Join-Path $SrcDir 'README.md') (Join-Path $PkgDir 'README.md') -Force
    New-Item -ItemType Directory -Path (Join-Path $PkgDir 'lib') -Force | Out-Null
    Copy-Item (Join-Path $SrcDir 'lib\index.js') (Join-Path $PkgDir 'lib\index.js') -Force
    Copy-Item (Join-Path $SrcDir 'popup.ps1') (Join-Path $PkgDir 'popup.ps1') -Force
    Write-Host "[install] package copied to $PkgDir"
}

# --- patch merge -----------------------------------------------------------
if ($action -eq 'refresh') {
    Write-Host "[install] registration already present in $PatchFile"
} elseif ($PSCmdlet.ShouldProcess($PatchFile, "merge registration for $PkgName")) {
    $newBlock = "`n# dsh-approval-popup: Windows approval popup plugin (managed by install.ps1)`n- insert:`n    - id: approval-popup`n      name: '$PkgName'`n"
    if ($action -eq 'replace-legacy') {
        # Replace the whole insert block that owns the legacy row.
        $lines = [System.Collections.ArrayList]@([System.IO.File]::ReadAllLines($PatchFile, $utf8))
        $rowIdx = -1
        for ($i = 0; $i -lt $lines.Count; $i++) {
            if ($lines[$i] -match '^[ \t]*-[ \t]*id:[ \t]*approval-popup[ \t]*$') { $rowIdx = $i; break }
        }
        if ($rowIdx -ge 0) {
            $insertIdx = -1
            for ($i = $rowIdx; $i -ge 0; $i--) {
                if ($lines[$i] -match '^[ \t]*-[ \t]*insert:[ \t]*$') { $insertIdx = $i; break }
            }
            $endIdx = $lines.Count
            if ($insertIdx -ge 0) {
                $insertIndent = ($lines[$insertIdx] -replace '^([ \t]*).*$', '$1').Length
                for ($i = $insertIdx + 1; $i -lt $lines.Count; $i++) {
                    $line = $lines[$i]
                    if ($line.Trim() -eq '') { continue }
                    $indent = ($line -replace '^([ \t]*).*$', '$1').Length
                    # Any row at or above the insert's indentation (including a
                    # following "- insert:") ends the block.
                    if ($indent -le $insertIndent) { $endIdx = $i; break }
                }
            }
            $lines.RemoveRange($insertIdx, $endIdx - $insertIdx)
            [System.IO.File]::WriteAllLines($PatchFile, $lines.ToArray(), $utf8)
            $patch = [System.IO.File]::ReadAllText($PatchFile, $utf8)
            Write-Host "[install] legacy registration removed"
        }
        # fall through to append the new block
        $patch = [System.IO.File]::ReadAllText($PatchFile, $utf8)
        if (-not $patch.EndsWith("`n")) { $patch += "`n" }
        $patch += $newBlock
        [System.IO.File]::WriteAllText($PatchFile, $patch, $utf8)
    } else {
        # add: strip any bare `[]` list placeholder first, then append
        $patch = $patch -replace '(?m)^[ \t]*\[\][ \t]*\r?\n?', ''
        if (-not $patch.EndsWith("`n")) { $patch += "`n" }
        $patch += $newBlock
        [System.IO.File]::WriteAllText($PatchFile, $patch, $utf8)
    }
    Write-Host "[install] registration merged into $PatchFile"
}

Write-Host ''
Write-Host '[install] done. Restart `dsh web` for the plugin to load.'
Write-Host '[install] To remove it later, run: .\uninstall.ps1'
