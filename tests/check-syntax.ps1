# Syntax checker for the PoE1 CN pipeline scripts.
# Works in Windows PowerShell 5.1 and PowerShell 7.
# Usage: powershell -NoProfile -File tests\check-syntax.ps1
$ErrorActionPreference = "Stop"
$root = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
$files = @()
$files += Get-ChildItem -Path (Join-Path $root "lib") -Filter "*.ps1" -File -ErrorAction SilentlyContinue
$files += Get-Item (Join-Path $root "PoE1CN.ps1") -ErrorAction SilentlyContinue
$testsDir = Join-Path $root "tests"
if (Test-Path $testsDir) {
    $files += Get-ChildItem -Path $testsDir -Filter "*.ps1" -File -Recurse -ErrorAction SilentlyContinue
}
$failed = 0
foreach ($f in $files) {
    try {
        $tokens = $null
        $errors = $null
        [void][System.Management.Automation.PSParser]::Tokenize((Get-Content -Raw -Encoding UTF8 $f.FullName), [ref]$errors)
        if ($errors -ne $null -and $errors.Count -gt 0) {
            $failed++
            Write-Host ("FAIL: " + $f.FullName) -ForegroundColor Red
            foreach ($e in $errors) { Write-Host ("   " + $e.Message) }
        } else {
            Write-Host ("PASS: " + $f.FullName)
        }
    } catch {
        $failed++
        Write-Host ("FAIL: " + $f.FullName + " -> " + $_.Exception.Message) -ForegroundColor Red
    }
}
Write-Host ""
Write-Host ("Checked " + $files.Count + " file(s), failed: " + $failed)
if ($failed -gt 0) { exit 1 }
exit 0
