<#
Syntax & encoding checks for the PowerShell artifacts:
  - popup.ps1 / install.ps1 / uninstall.ps1 parse cleanly
  - popup.ps1 carries a UTF-8 BOM (Windows PowerShell 5.1 requirement)
  - the embedded XAML in popup.ps1 parses (Windows only: needs WPF assemblies)
Usage: pwsh test/popup-syntax.test.ps1
#>
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$runningOnWindows = ($env:OS -eq 'Windows_NT') -or [bool]$IsWindows

$pass = $true
function Check([bool]$Cond, [string]$Label) {
    Write-Host ("{0} - {1}" -f ($(if ($Cond) { 'PASS' } else { 'FAIL' })), $Label)
    if (-not $Cond) { $script:pass = $false }
}

# --- parse every .ps1 ------------------------------------------------------
foreach ($file in @('popup.ps1', 'install.ps1', 'uninstall.ps1')) {
    $path = Join-Path $root $file
    $tokens = $null; $errors = $null
    [System.Management.Automation.Language.Parser]::ParseFile($path, [ref]$tokens, [ref]$errors) | Out-Null
    Check ($errors.Count -eq 0) "$file parses cleanly"
}

# --- popup.ps1 must keep the UTF-8 BOM -------------------------------------
$bytes = [System.IO.File]::ReadAllBytes((Join-Path $root 'popup.ps1'))
Check ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) 'popup.ps1 has UTF-8 BOM'

# --- embedded XAML parses (Windows only) -----------------------------------
if ($runningOnWindows) {
    Add-Type -AssemblyName PresentationFramework
    Add-Type -AssemblyName PresentationCore
    Add-Type -AssemblyName WindowsBase
    $src = [System.IO.File]::ReadAllText((Join-Path $root 'popup.ps1'), [System.Text.Encoding]::UTF8)
    $m = [regex]::Match($src, "@'\r?\n([\s\S]*?)\r?\n'@")
    Check $m.Success 'XAML block found in popup.ps1'
    if ($m.Success) {
        try {
            $win = [System.Windows.Markup.XamlReader]::Parse($m.Groups[1].Value)
            Check ($null -ne $win.FindName('Root') -and $null -ne $win.FindName('ApproveBtn') -and $null -ne $win.FindName('RejectBtn')) 'XAML parses with key elements'
        } catch {
            Check $false "XAML parse failed: $($_.Exception.Message)"
        }
    }
} else {
    Write-Host 'SKIP - XAML parse (needs Windows WPF)'
}

Write-Host ''
if ($pass) { Write-Host 'ALL SYNTAX TESTS PASSED'; exit 0 } else { Write-Host 'SOME TESTS FAILED'; exit 1 }
