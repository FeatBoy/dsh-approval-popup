<#
.SYNOPSIS
Uninstalls @featboy/dsh-approval-popup from a DSH profile.

.DESCRIPTION
Removes ONLY the insert block that registers `id: approval-popup` from
$DSH_HOME/profiles/<Profile>/cordis.patch.yml (other registrations and user
content are left untouched), then deletes the package directory.

.PARAMETER Profile
DSH profile name. Defaults to 'web'.

.PARAMETER DSHHome
DSH home directory. Defaults to $env:DSH_HOME or ~/.dsh.

.PARAMETER WhatIf
Show what would change without writing anything.

.EXAMPLE
.\uninstall.ps1
#>
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [string]$Profile = 'web',
    [string]$DSHHome = ''
)

$ErrorActionPreference = 'Stop'

$PkgName = '@featboy/dsh-approval-popup'
if ($DSHHome -eq '') {
    $DSHHome = if ($env:DSH_HOME) { $env:DSH_HOME } else { Join-Path $env:USERPROFILE '.dsh' }
}
$ProfileDir = Join-Path $DSHHome "profiles\$Profile"
$PatchFile = Join-Path $ProfileDir 'cordis.patch.yml'
$PkgDir = Join-Path $DSHHome "profiles\node_modules\$PkgName"
$utf8 = New-Object System.Text.UTF8Encoding($false)

$changed = $false

if (Test-Path $PatchFile) {
    $lines = [System.Collections.ArrayList]@([System.IO.File]::ReadAllLines($PatchFile, $utf8))
    $rowIdx = -1
    for ($i = 0; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -match '^[ \t]*-[ \t]*id:[ \t]*approval-popup[ \t]*$') { $rowIdx = $i; break }
    }
    if ($rowIdx -ge 0) {
        # find the owning "- insert:" line (nearest above)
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
        } else {
            # orphan row without an owning insert block — remove just the row
            $insertIdx = $rowIdx
            $endIdx = $rowIdx + 1
        }
        if ($PSCmdlet.ShouldProcess($PatchFile, "remove approval-popup registration (lines $($insertIdx + 1)-$endIdx)")) {
            $lines.RemoveRange($insertIdx, $endIdx - $insertIdx)
            [System.IO.File]::WriteAllLines($PatchFile, $lines.ToArray(), $utf8)
            Write-Host "[uninstall] registration removed from $PatchFile"
            $changed = $true
        }
    } else {
        Write-Host '[uninstall] no approval-popup registration found in the patch.'
    }
} else {
    Write-Host "[uninstall] patch file not found: $PatchFile (skipping)."
}

if (Test-Path $PkgDir) {
    if ($PSCmdlet.ShouldProcess($PkgDir, "remove package directory")) {
        Remove-Item $PkgDir -Recurse -Force
        Write-Host "[uninstall] package directory removed: $PkgDir"
        $changed = $true
    }
} else {
    Write-Host "[uninstall] package directory not found: $PkgDir (skipping)."
}

Write-Host ''
if ($changed) {
    Write-Host '[uninstall] done. Restart `dsh web` for the removal to take effect.'
} else {
    Write-Host '[uninstall] nothing to do.'
}
