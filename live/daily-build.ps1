# Daily LingOS release build: rebuilds every artifact the website publishes
# (x86_64 ISO + disk image, Pi studio kernel8.img + FAT boot image) -- but
# only when the sources changed since the last daily build -- boot-tests them
# in QEMU, then hands them to ../os.ling-lang.org/scripts/sync-downloads.ps1.
#
#   powershell -File live\daily-build.ps1            # build if out of date
#   powershell -File live\daily-build.ps1 -Force     # build regardless
#   powershell -File live\daily-build.ps1 -CheckOnly # just say whether it is up to date
#
# Scheduled by live\install-daily-build.ps1 (Windows Task Scheduler, runs as
# you -- the Arch WSL distro, rustup and cargo are per-user).
#
# "Up to date" = a fingerprint of every repo the images are built from
# (LingOS itself, ../ling, and every [app.*] root in the kernel manifests):
# git HEAD + the size/mtime of each uncommitted or untracked file, plus the
# ling.exe used to build. Stored in dist\daily-build\stamp.json.
#
# While it runs, dist\.daily-build.lock tells sync-downloads.ps1 (and so the
# site's watcher) not to publish half-built artifacts. A build that fails its
# QEMU boot test writes dist\.publish-hold, and sync-downloads.ps1 refuses to
# publish exactly those artifacts; any later build replaces them and publishes
# normally.
param([switch]$Force, [switch]$CheckOnly, [int]$WaitBusyMinutes = 120)
$ErrorActionPreference = "Stop"

$LingOS = Split-Path -Parent $PSScriptRoot
$Programs = Split-Path -Parent $LingOS
$LingRoot = Join-Path $Programs "ling"
$LingExe = Join-Path $LingRoot "target\release\ling.exe"
$Dist = Join-Path $LingOS "dist"
$StateDir = Join-Path $Dist "daily-build"
$StampFile = Join-Path $StateDir "stamp.json"
$Lock = Join-Path $Dist ".daily-build.lock"
$Hold = Join-Path $Dist ".publish-hold"
$Site = Join-Path $Programs "os.ling-lang.org"
$Wsl = "Arch"
$X86Kernels = @("x86_64", "x86_64-installer", "x86_64-installer-gui", "x86_64-wm")
$PiKernel = "rpi-studio"

New-Item -ItemType Directory -Force -Path $StateDir | Out-Null
$LogFile = Join-Path $StateDir ("build-" + (Get-Date -Format "yyyyMMdd-HHmmss") + ".log")
function Log($msg) {
    $line = "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') $msg"
    Write-Host $line
    if (-not $CheckOnly) { Add-Content -Path $LogFile -Value $line -Encoding UTF8 }
}

# Runs a native command, teeing its output into the log; throws on failure.
function Step($what, [scriptblock]$cmd) {
    Log "==> $what"
    $global:LASTEXITCODE = 0
    # Continue, not Stop: in Windows PowerShell 5.1 a native tool's stderr
    # line under 2>&1 is an ErrorRecord, and Stop would abort on the first one
    $ErrorActionPreference = "Continue"
    & $cmd 2>&1 | ForEach-Object { "$_" } | Tee-Object -FilePath $LogFile -Append | Out-Host
    $ErrorActionPreference = "Stop"
    if ($LASTEXITCODE -ne 0) { throw "$what failed (exit $LASTEXITCODE)" }
}

function ToWsl($p) { "/mnt/" + $p.Substring(0, 1).ToLower() + $p.Substring(2).Replace([char]92, [char]47) }

# ---- fingerprint --------------------------------------------------------
# Directories the images are built from: LingOS, ../ling, and each app root.
function Get-SourceDirs {
    $dirs = [System.Collections.Generic.List[string]]::new()
    $dirs.Add($LingOS); $dirs.Add($LingRoot)
    foreach ($k in $X86Kernels + $PiKernel) {
        $kdir = Join-Path $LingOS "kernel\$k"
        $toml = Join-Path $kdir "Ling.toml"
        if (-not (Test-Path $toml)) { continue }
        foreach ($m in Select-String -Path $toml -Pattern '^\s*root\s*=\s*"([^"]+)"') {
            $p = [System.IO.Path]::GetFullPath((Join-Path $kdir $m.Matches[0].Groups[1].Value))
            if ((Test-Path $p) -and -not $dirs.Contains($p)) { $dirs.Add($p) }
        }
    }
    $dirs | Sort-Object
}

# Paths that change without changing what gets built (test output, docs, logs).
$Noise = '(^|/)(live/tests/|docs/|dist/|dist-[^/]*/|target[^/]*/|\.ling-build/)|\.(stackdump|log|tmp)$'

# git with stderr swallowed (EAP=Stop would turn its stderr into a throw)
function G {
    $ErrorActionPreference = "Continue"
    git -c safe.directory=* -c core.quotepath=off @args 2>$null
}

function Get-DirFingerprint($dir) {
    $top = G -C $dir rev-parse --show-toplevel
    if ($LASTEXITCODE -ne 0 -or -not $top) {
        # not a git checkout: newest file wins
        $newest = Get-ChildItem $dir -Recurse -File -ErrorAction SilentlyContinue |
            Sort-Object LastWriteTimeUtc -Descending | Select-Object -First 1
        return "$dir=nogit:$($newest.LastWriteTimeUtc.Ticks)"
    }
    $head = G -C $dir rev-parse HEAD
    $dirty = G -C $dir status --porcelain=v1 -uall -- .
    $parts = foreach ($line in $dirty) {
        $rel = $line.Substring(3).Trim('"')
        if ($rel -match ' -> ') { $rel = ($rel -split ' -> ')[-1] }
        if ($rel -match $Noise) { continue }
        $full = Join-Path $top $rel
        if (Test-Path -LiteralPath $full -PathType Leaf) {
            $i = Get-Item -LiteralPath $full
            "$($line.Substring(0,2))$rel@$($i.Length):$($i.LastWriteTimeUtc.Ticks)"
        } else { "$($line.Substring(0,2))$rel" }
    }
    "$dir=$head;" + (($parts | Sort-Object) -join ",")
}

function Get-Fingerprint {
    $lines = @(Get-SourceDirs | ForEach-Object { Get-DirFingerprint $_ })
    $exe = Get-Item $LingExe
    $lines += "ling.exe=$($exe.Length):$($exe.LastWriteTimeUtc.Ticks)"
    $text = $lines -join "`n"
    $sha = [System.Security.Cryptography.SHA256]::Create()
    $hash = ($sha.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($text)) | ForEach-Object { $_.ToString("x2") }) -join ""
    [pscustomobject]@{ Hash = $hash; Text = $text }
}

# ---- is someone else building? ---------------------------------------------
# Every ling.exe kernel build of a project shares kernel/<target>/.ling-build,
# so two at once clobber each other's objects. Wait for other builds to finish.
function Get-OtherBuilds {
    Get-CimInstance Win32_Process -ErrorAction SilentlyContinue | Where-Object {
        $_.ProcessId -ne $PID -and $_.CommandLine -and (
            ($_.Name -like "ling*.exe" -and $_.CommandLine -match '\sbuild\s.*kernel') -or
            ($_.Name -eq "cargo.exe" -and $_.CommandLine -match 'LingOS[\\/]kernel') -or
            ($_.Name -eq "powershell.exe" -and $_.CommandLine -match 'build-(iso|sdcard)'))
    }
}

# ---- main -----------------------------------------------------------------
if (-not (Test-Path $LingExe)) { throw "ling.exe not found at $LingExe -- build ../ling first" }

$fp = Get-Fingerprint
$stamp = if (Test-Path $StampFile) { Get-Content $StampFile -Raw | ConvertFrom-Json } else { $null }
$missing = @("lingos-x86_64.iso", "diskboot-x86_64.img", "rpi\kernel8.img", "lingos-rpi-boot.img") |
    Where-Object { -not (Test-Path (Join-Path $Dist $_)) }

if ($stamp -and $stamp.fingerprint -eq $fp.Hash -and -not $missing -and -not $Force) {
    Log "up to date (last daily build $($stamp.finished), result: $($stamp.result)) -- nothing to do"
    exit 0
}
$why = if ($Force) { "forced" } elseif ($missing) { "missing: $($missing -join ', ')" } elseif ($stamp) { "sources changed since $($stamp.finished)" } else { "no previous daily build" }
if ($CheckOnly) { Write-Host "OUT OF DATE ($why)"; exit 1 }
Log "building: $why"

if (Test-Path $Lock) {
    $age = (Get-Date) - (Get-Item $Lock).LastWriteTime
    $owner = Get-Content $Lock -ErrorAction SilentlyContinue
    if ($age.TotalHours -lt 6 -and $owner -and (Get-Process -Id $owner -ErrorAction SilentlyContinue)) {
        Log "another daily build (pid $owner) is running -- exiting"; exit 0
    }
    Log "removing stale lock (pid $owner, $([int]$age.TotalMinutes) min old)"
    Remove-Item $Lock -Force
}

$deadline = (Get-Date).AddMinutes($WaitBusyMinutes)
while ($busy = @(Get-OtherBuilds)) {
    if ((Get-Date) -gt $deadline) { Log "other builds still running after $WaitBusyMinutes min -- giving up until next run"; exit 2 }
    Log "waiting: $($busy.Count) other build process(es) running (pid $($busy.ProcessId -join ', '))"
    Start-Sleep -Seconds 300
}

Set-Content -Path $Lock -Value $PID
$result = "failed"
try {
    $start = Get-Date
    foreach ($k in $X86Kernels) {
        Step "kernel $k" { & $LingExe build (Join-Path $LingOS "kernel\$k") --platform kernel --out $Dist }
    }
    Push-Location (Join-Path $LingOS "bootloader\uefi")
    try {
        Step "UEFI loader" { cargo +nightly build --release --target x86_64-unknown-uefi -Z build-std=core,compiler_builtins -Z build-std-features=compiler-builtins-mem }
    } finally { Pop-Location }
    Step "x86_64 ISO + disk image (WSL $Wsl)" { wsl.exe -d $Wsl bash "$(ToWsl $LingOS)/live/build-iso-x86_64.sh" }
    Step "kernel $PiKernel" { & $LingExe build (Join-Path $LingOS "kernel\$PiKernel") --platform rpi --out $Dist }
    Step "Pi FAT boot image (WSL $Wsl)" { wsl.exe -d $Wsl bash "$(ToWsl $LingOS)/live/build-sdcard-rpi.sh" }
    Log "build took $([int]((Get-Date) - $start).TotalMinutes) min"

    try {
        # 180 s per boot: the ~146 MB desktop kernel loads slowly from the emulated CD under TCG
        # One retry: a QEMU that can't take the shared test disk (another
        # session testing at the same moment) exits 1 without booting.
        $bootTest = { wsl.exe -d $Wsl bash -c "LINGOS_BOOT_TIMEOUT=180 bash '$(ToWsl $LingOS)/live/boot-test.sh'" }
        try { Step "QEMU boot test" $bootTest } catch { Log "boot test failed once -- retrying"; Step "QEMU boot test (retry)" $bootTest }
        $result = "ok"
        Remove-Item $Hold -ErrorAction SilentlyContinue
    } catch {
        $result = "boot-test-failed"
        Log "boot test FAILED -- holding these artifacts back from the website"
        & (Join-Path $Site "scripts\sync-downloads.ps1") -PrintFingerprint | Set-Content $Hold -Encoding UTF8
    }
} catch {
    Log "BUILD FAILED: $_"
    $result = "build-failed"
} finally {
    Remove-Item $Lock -ErrorAction SilentlyContinue
    [ordered]@{
        fingerprint = $fp.Hash
        result      = $result
        finished    = (Get-Date).ToString("o")
        log         = $LogFile
        sources     = $fp.Text
    } | ConvertTo-Json | Set-Content $StampFile -Encoding UTF8
}

if ($result -eq "ok" -and (Test-Path (Join-Path $Site "scripts\sync-downloads.ps1"))) {
    Log "==> publishing to $Site"
    & (Join-Path $Site "scripts\sync-downloads.ps1") *>&1 | ForEach-Object { "$_" } | Tee-Object -FilePath $LogFile -Append | Out-Host
}
Log "done: $result"
if ($result -ne "ok") { exit 1 }
