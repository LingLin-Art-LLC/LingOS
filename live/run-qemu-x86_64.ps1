# Boot the LingOS x86_64 live ISO in QEMU (via WSL — qemu-system-x86_64
# only exists there).
param([string]$WslDistribution = "Arch")
$ErrorActionPreference = "Stop"
$LingOSRoot = Split-Path -Parent $PSScriptRoot
$wslLingOS = (wsl.exe -d $WslDistribution wslpath -a "$LingOSRoot").Trim()
if ($LASTEXITCODE -ne 0) { throw "Could not resolve the WSL workspace path" }
wsl.exe -d $WslDistribution bash "$wslLingOS/live/run-qemu-x86_64.sh"
if ($LASTEXITCODE -ne 0) { throw "QEMU failed (exit $LASTEXITCODE)" }
