# Register a separate LingOS VM with the Live ISO and persistent game data.
param(
    [string]$Name = 'LingOS-LingForFun',
    [int]$MemoryMB = 2048,
    [string]$VBoxManage = 'C:\Program Files\Oracle\VirtualBox\VBoxManage.exe'
)
$ErrorActionPreference = 'Continue'
$Root = Split-Path -Parent $PSScriptRoot
$ISO = Join-Path $Root 'dist\lingos-x86_64.iso'
$DataRaw = Join-Path $Root 'dist\lingforfun-data.img'
$Base = Join-Path $Root 'dist\virtualbox'
$VMDir = Join-Path $Base $Name
foreach ($Required in @($VBoxManage, $ISO, $DataRaw)) {
    if (-not (Test-Path -LiteralPath $Required)) { throw "Required file missing: $Required" }
}
function Invoke-VBox {
    & $VBoxManage @args
    if ($LASTEXITCODE -ne 0) { throw "VBoxManage failed (exit $LASTEXITCODE): $args" }
}
$Registered = & $VBoxManage list vms
if ($LASTEXITCODE -ne 0) { throw 'Could not list registered VMs' }
if ($Registered | Where-Object { $_.StartsWith('"' + $Name + '" ') }) {
    throw "A VM named '$Name' already exists; choose a different -Name."
}
if (Test-Path -LiteralPath $VMDir) { throw "VM directory already exists: $VMDir" }
Invoke-VBox createvm --name $Name --ostype Other_64 --basefolder $Base --register
Invoke-VBox modifyvm $Name --memory $MemoryMB --cpus 1 --vram 128 `
    --firmware bios --chipset piix3 --ioapic on --x86-pae on --x86-long-mode on `
    --nested-paging on --paravirt-provider none --rtc-use-utc on `
    --graphicscontroller vboxvga --accelerate-3d off --mouse ps2 --keyboard ps2 `
    --boot1 dvd --boot2 disk --boot3 none --boot4 none `
    --nic1 nat --nic-type1 82540EM --cable-connected1 on `
    --audio-enabled on --audio-controller ac97 --audio-driver default --audio-out on --audio-in off `
    --usb-ohci off --usb-ehci off --usb-xhci off `
    --uart1 0x3f8 4 --uart-mode1 file (Join-Path $VMDir 'serial.log')
Invoke-VBox createmedium disk --filename (Join-Path $VMDir 'system.vdi') --size 8192 --format VDI --variant Standard
Invoke-VBox convertfromraw $DataRaw (Join-Path $VMDir 'lingforfun-data.vdi') --format VDI --variant Standard
Invoke-VBox storagectl $Name --name IDE --add ide --controller PIIX4 --hostiocache on
Invoke-VBox storageattach $Name --storagectl IDE --port 0 --device 0 --type hdd --medium (Join-Path $VMDir 'system.vdi')
Invoke-VBox storageattach $Name --storagectl IDE --port 0 --device 1 --type hdd --medium (Join-Path $VMDir 'lingforfun-data.vdi')
Invoke-VBox storageattach $Name --storagectl IDE --port 1 --device 0 --type dvddrive --medium $ISO
Invoke-VBox setextradata $Name CustomVideoMode1 1280x720x32
Invoke-VBox setextradata $Name GUI/LastGuestSizeHint '1280,720'
Invoke-VBox modifyvm $Name --description 'LingOS with Ling For Fun and Pi-style sign-in, 2FA and Settings. Live account: live / live. Games > Ling For Fun. Persistent system and game-data disks on IDE; UTC RTC for TOTP.'
Invoke-VBox showvminfo $Name --machinereadable
Write-Output "Ready: $VMDir\$Name.vbox"
