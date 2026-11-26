# LingOS app suite + Windows-vs-LingOS visual parity, end to end.
#   powershell -File live\tests\run-parity.ps1 [-Kernel dist-t\kernel\lingos-wm-x86_64] [-Apps lingstation,lingmodeler,lingdev] [-SkipWindows]
# 1. app-suite.sh in WSL Arch: QEMU boot, feature tests over SSH, LingOS screenshots
# 2. win-capture.py: each app's Windows build at the same client size
# 3. compare-shots.py: SSIM / colour score + side-by-side heat maps
# Results: live\tests\out\app-suite\ (parity-<app>-side.png, parity-<app>.json, suite logs)
param(
    [string]$Kernel = 'dist-t\kernel\lingos-wm-x86_64',
    [string[]]$Apps = @('lingstation', 'lingmodeler', 'lingdev'),
    [switch]$SkipWindows,
    [double]$Min = 0.80
)
$ErrorActionPreference = 'Continue'
$Root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$Out = Join-Path $PSScriptRoot 'out\app-suite'
$kwsl = '/mnt/c/' + (Join-Path $Root $Kernel).Substring(3).Replace('\', '/')
$env:KERNEL = $kwsl
$env:APPS = ($Apps -join ' ')
$env:WSLENV = 'KERNEL/u:APPS/u'
Write-Output "== LingOS side (QEMU)"
wsl.exe -d Arch -- bash live/tests/app-suite.sh
$suite = $LASTEXITCODE
if ($SkipWindows) { exit $suite }
Write-Output "== Windows side + comparison"
$fails = 0
foreach ($a in $Apps) {
    $win = Join-Path $Out "windows-$a.png"
    $los = Join-Path $Out "lingos-$a.png"
    python (Join-Path $PSScriptRoot 'win-capture.py') $a $win
    if (-not (Test-Path $win) -or -not (Test-Path $los)) { Write-Output "  $a: missing a screenshot"; $fails++; continue }
    python (Join-Path $PSScriptRoot 'compare-shots.py') $win $los (Join-Path $Out "parity-$a") --min $Min
    if ($LASTEXITCODE -ne 0) { $fails++ }
}
Write-Output "== suite exit $suite, parity failures $fails  ($Out)"
if ($suite -ne 0 -or $fails -gt 0) { exit 1 }
