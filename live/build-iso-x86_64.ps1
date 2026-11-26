# Build the LingOS x86_64 kernels (text/Rescue + Install GUI+text + Live
# desktop/wm) natively on Windows, then package them into a bootable GRUB
# ISO via WSL (grub-mkrescue/xorriso only exist there). Run from anywhere;
# paths are resolved relative to this script.
param([string]$WslDistribution = "Arch")
$ErrorActionPreference = "Stop"

$LingOSRoot = Split-Path -Parent $PSScriptRoot
$LingRoot = Join-Path (Split-Path -Parent $LingOSRoot) "ling"
$LingExe = Join-Path $LingRoot "target\release\ling.exe"
$Dist = Join-Path $LingOSRoot "dist"

if (-not (Test-Path $LingExe)) {
    Write-Error "ling.exe not found at $LingExe`nBuild it first: cd '$LingRoot'; cargo build --release --bin ling"
}

Write-Host "==> compiling LingOS x86_64 kernels (text/Rescue + Install GUI+text + Live desktop)"
foreach ($KernelTarget in @("x86_64", "x86_64-installer", "x86_64-installer-gui", "x86_64-wm")) {
    & $LingExe build (Join-Path $LingOSRoot "kernel\$KernelTarget") --platform kernel --out $Dist
    if ($LASTEXITCODE -ne 0) { throw "Kernel build failed: $KernelTarget (exit $LASTEXITCODE)" }
}

Write-Host "==> building the UEFI loader (bootloader/uefi -> BOOTX64.EFI)"
Push-Location (Join-Path $LingOSRoot "bootloader\uefi")
try {
    cargo +nightly build --release --target x86_64-unknown-uefi -Z build-std=core,compiler_builtins -Z build-std-features=compiler-builtins-mem
    if ($LASTEXITCODE -ne 0) { throw "UEFI loader build failed (exit $LASTEXITCODE)" }
} finally { Pop-Location }

Write-Host "==> packaging GRUB ISO (WSL)"
# C:\x\y -> /mnt/c/x/y here, not through `wsl wslpath`: the distro's login
# shell (zsh in the Arch one) ate the backslashes of the Windows path
$wslLingOS = "/mnt/" + $LingOSRoot.Substring(0, 1).ToLower() + $LingOSRoot.Substring(2).Replace([char]92, [char]47)
wsl.exe -d $WslDistribution bash "$wslLingOS/live/build-iso-x86_64.sh"
if ($LASTEXITCODE -ne 0) { throw "ISO packaging failed (exit $LASTEXITCODE)" }
