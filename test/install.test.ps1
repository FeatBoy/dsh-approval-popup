<#
Tests for install.ps1 / uninstall.ps1 against a scratch DSH home (never
touches a real one). Covers: empty patch, existing sibling blocks, legacy
replacement, CRLF line endings, idempotency, and -WhatIf.
Usage: pwsh test/install.test.ps1
#>
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$testRoot = Join-Path $env:TEMP ("dsh-install-test-" + $PID)
if (Test-Path $testRoot) { Remove-Item $testRoot -Recurse -Force }
$pass = $true
function Check([bool]$Cond, [string]$Label) {
    Write-Host ("{0} - {1}" -f ($(if ($Cond) { 'PASS' } else { 'FAIL' })), $Label)
    if (-not $Cond) { $script:pass = $false }
}
function New-Home([string]$Name, [string]$PatchContent) {
    $homeDir = Join-Path $testRoot $Name
    New-Item -ItemType Directory -Path (Join-Path $homeDir 'profiles\web') -Force | Out-Null
    New-Item -ItemType Directory -Path (Join-Path $homeDir 'profiles\node_modules') -Force | Out-Null
    [System.IO.File]::WriteAllText((Join-Path $homeDir 'profiles\web\cordis.patch.yml'), $PatchContent, (New-Object System.Text.UTF8Encoding($false)))
    return $homeDir
}
function Get-Patch([string]$HomeDir) {
    return [System.IO.File]::ReadAllText((Join-Path $HomeDir 'profiles\web\cordis.patch.yml'), (New-Object System.Text.UTF8Encoding($false)))
}
function Has-Row([string]$Patch) {
    return ($Patch -match '(?m)^[ \t]*-[ \t]*id:[ \t]*approval-popup[ \t]*\r?$')
}
$pkgDirOf = { param($HomeDir) Join-Path $HomeDir 'profiles\node_modules\@featboy\dsh-approval-popup' }
$utf8 = New-Object System.Text.UTF8Encoding($false)

# --- A: empty patch ([]) ---------------------------------------------------
Write-Host '=== A: empty patch ==='
$homeA = New-Home 'homeA' "# test patch`r`n[]"
& (Join-Path $root 'install.ps1') -DSHHome $homeA | Out-Null
$pA = Get-Patch $homeA
Check (Has-Row $pA) 'A1: row added'
Check ($pA -match '@featboy/dsh-approval-popup') 'A2: name points at new package'
Check ($pA -notmatch '(?m)^[ \t]*\[\][ \t]*\r?$') 'A3: [] placeholder replaced'
$pkgA = & $pkgDirOf $homeA
Check (Test-Path (Join-Path $pkgA 'popup.ps1')) 'A4: popup.ps1 copied'
Check (Test-Path (Join-Path $pkgA 'lib\index.js')) 'A5: lib/index.js copied'
$bom = [System.IO.File]::ReadAllBytes((Join-Path $pkgA 'popup.ps1'))
Check ($bom[0] -eq 0xEF -and $bom[1] -eq 0xBB -and $bom[2] -eq 0xBF) 'A6: popup.ps1 BOM preserved'
[System.IO.File]::WriteAllText((Join-Path $pkgA 'lib\index.js'), 'stale-installed-copy', $utf8)
& (Join-Path $root 'install.ps1') -DSHHome $homeA | Out-Null
$pA2 = Get-Patch $homeA
Check ((($pA2 -split 'id:[ \t]*approval-popup' | Measure-Object).Count) -eq 2) 'A7: repeated install keeps one registration'
Check (([System.IO.File]::ReadAllText((Join-Path $pkgA 'lib\index.js'), $utf8)) -notmatch 'stale-installed-copy') 'A8: repeated install refreshes package files'
& (Join-Path $root 'uninstall.ps1') -DSHHome $homeA | Out-Null
$pA3 = Get-Patch $homeA
Check (-not (Has-Row $pA3)) 'A9: row removed'
Check (-not (Test-Path $pkgA)) 'A10: package removed'
Check ($pA3 -match 'test patch') 'A11: unrelated comment preserved'

# --- B: patch with another plugin block ------------------------------------
Write-Host '=== B: existing other block ==='
$patchB = "# dsh web profile`r`n- insert:`r`n    - id: ui-file-mention`r`n      name: '@deepseek-ai/dsh-client-ui-file-mention'`r`n"
$homeB = New-Home 'homeB' $patchB
& (Join-Path $root 'install.ps1') -DSHHome $homeB | Out-Null
$pB = Get-Patch $homeB
Check ($pB -match 'ui-file-mention') 'B1: existing block untouched'
Check (Has-Row $pB) 'B2: new block appended'
& (Join-Path $root 'uninstall.ps1') -DSHHome $homeB | Out-Null
$pB2 = Get-Patch $homeB
Check ($pB2 -match 'ui-file-mention') 'B3: other block preserved'
Check (-not (Has-Row $pB2)) 'B4: approval block removed'

# --- C: legacy replacement (CRLF patch) ------------------------------------
Write-Host '=== C: legacy replacement ==='
$patchC = "# legacy`r`n- insert:`r`n    - id: approval-popup`r`n      name: '@deepseek-ai/dsh-host-approval-popup'`r`n- insert:`r`n    - id: ui-file-mention`r`n      name: '@deepseek-ai/dsh-client-ui-file-mention'`r`n"
$homeC = New-Home 'homeC' $patchC
& (Join-Path $root 'install.ps1') -DSHHome $homeC -Force | Out-Null
$pC = Get-Patch $homeC
Check ($pC -notmatch '@deepseek-ai/dsh-host-approval-popup') 'C1: legacy name gone'
Check ($pC -match '@featboy/dsh-approval-popup') 'C2: new name present'
Check ((($pC -split 'id:[ \t]*approval-popup' | Measure-Object).Count) -eq 2) 'C3: exactly one approval-popup row'
Check ($pC -match 'ui-file-mention') 'C4: sibling block untouched'
& (Join-Path $root 'uninstall.ps1') -DSHHome $homeC | Out-Null
$pC2 = Get-Patch $homeC
Check ((-not (Has-Row $pC2)) -and $pC2 -match 'ui-file-mention') 'C5: uninstall removes only approval block'

# --- D: LF-only patch (no CRLF) --------------------------------------------
Write-Host '=== D: LF-only patch ==='
$homeD = New-Home 'homeD' "# lf only`n[]`n"
& (Join-Path $root 'install.ps1') -DSHHome $homeD | Out-Null
$pD = Get-Patch $homeD
Check (Has-Row $pD) 'D1: row added to LF patch'
Check ($pD -notmatch '(?m)^[ \t]*\[\][ \t]*\r?$') 'D2: [] replaced'
& (Join-Path $root 'uninstall.ps1') -DSHHome $homeD | Out-Null
Check (-not (Has-Row (Get-Patch $homeD))) 'D3: row removed from LF patch'

# --- E: WhatIf writes nothing ----------------------------------------------
Write-Host '=== E: WhatIf ==='
$homeE = New-Home 'homeE' "# test`r`n[]"
& (Join-Path $root 'install.ps1') -DSHHome $homeE -WhatIf | Out-Null
Check (-not (Has-Row (Get-Patch $homeE))) 'E1: WhatIf install writes nothing'
Check (-not (Test-Path (& $pkgDirOf $homeE))) 'E2: WhatIf copies nothing'

Remove-Item $testRoot -Recurse -Force -ErrorAction SilentlyContinue
Write-Host ''
if ($pass) { Write-Host 'ALL INSTALL TESTS PASSED'; exit 0 } else { Write-Host 'SOME TESTS FAILED'; exit 1 }
