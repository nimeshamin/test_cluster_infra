#Requires -RunAsAdministrator
<#
.SYNOPSIS
  Creates an Ubuntu 24.04 Hyper-V VM with nested virtualization, for Firecracker
  and eBPF work. Image preparation runs in WSL (prepare-image.sh).
.EXAMPLE
  powershell -ExecutionPolicy Bypass -File .\New-FcDevVm.ps1 -MemoryGB 32
#>
param(
    [string]$Name = 'fc-dev',
    [int]$Cpus = 8,
    [int]$MemoryGB = 16,
    [int]$DiskGB = 200,
    [string]$SwitchName = 'Default Switch',
    [string]$Distro = '',                       # WSL distro; default distro if empty
    [string]$Root = "$env:SystemDrive\HyperV"
)
$ErrorActionPreference = 'Stop'

if (-not (Get-Command New-VM -ErrorAction SilentlyContinue)) {
    throw "Hyper-V is not enabled. Run: Enable-WindowsOptionalFeature -Online -FeatureName Microsoft-Hyper-V -All   then reboot."
}
if (Get-VM -Name $Name -ErrorAction SilentlyContinue) { throw "VM '$Name' already exists." }
Get-VMSwitch -Name $SwitchName | Out-Null

$dir  = Join-Path $Root $Name
$vhdx = Join-Path $dir "$Name.vhdx"
$seed = Join-Path $dir 'seed.iso'
if (Test-Path $vhdx) { throw "$vhdx already exists; move or delete it first." }
New-Item -ItemType Directory -Force -Path $dir | Out-Null

$wsl = @(); if ($Distro) { $wsl = @('-d', $Distro) }

# SSH keys allowed into the VM: the Windows user's, plus the WSL user's id_ed25519 if present.
$key = "$env:USERPROFILE\.ssh\id_ed25519"
if (-not (Test-Path "$key.pub")) {
    New-Item -ItemType Directory -Force -Path (Split-Path $key) | Out-Null
    ssh-keygen -t ed25519 -f $key
    if ($LASTEXITCODE -ne 0) { throw 'ssh-keygen failed' }
}
$keys = @(Get-Content "$key.pub")
$keys += @(wsl @wsl -- sh -c 'cat ~/.ssh/id_ed25519.pub 2>/dev/null')
$keyFile = Join-Path $dir 'authorized_keys'
[IO.File]::WriteAllText($keyFile, (($keys | Where-Object { $_ }) -join "`n") + "`n")

function ConvertTo-WslPath([string]$p) {
    $out = wsl @wsl -- wslpath -a ($p -replace '\\', '/')
    if ($LASTEXITCODE -ne 0) { throw "wslpath failed for $p" }
    $out.Trim()
}
$script = ConvertTo-WslPath (Join-Path $PSScriptRoot 'prepare-image.sh')
wsl @wsl -u root -- bash $script (ConvertTo-WslPath $dir) $Name
if ($LASTEXITCODE -ne 0) { throw 'image preparation failed' }

# Hyper-V refuses sparse, compressed or encrypted virtual disks.
fsutil sparse setflag $vhdx 0 | Out-Null
compact /u $vhdx | Out-Null
Resize-VHD -Path $vhdx -SizeBytes ($DiskGB * 1GB)

New-VM -Name $Name -Generation 2 -MemoryStartupBytes ($MemoryGB * 1GB) `
       -VHDPath $vhdx -Path $Root -SwitchName $SwitchName | Out-Null
# Nested virtualization needs static memory and must be set while the VM is off.
Set-VMMemory -VMName $Name -DynamicMemoryEnabled $false
Set-VMProcessor -VMName $Name -Count $Cpus -ExposeVirtualizationExtensions $true
# Secure Boot off: it puts the kernel in lockdown and blocks self-built kernels.
Set-VMFirmware -VMName $Name -EnableSecureBoot Off
Set-VM -Name $Name -AutomaticCheckpointsEnabled $false -AutomaticStopAction ShutDown
Add-VMDvdDrive -VMName $Name -Path $seed
Set-VMFirmware -VMName $Name -FirstBootDevice (Get-VMHardDiskDrive -VMName $Name)
Start-VM -Name $Name

Write-Host "Started $Name. First boot installs packages and reboots once (several minutes)."
Write-Host "  ssh ubuntu@$Name.mshome.net        # Default Switch name; or use the IP from:"
Write-Host "  (Get-VMNetworkAdapter -VMName $Name).IPAddresses"
Write-Host "  cloud-init status --wait          # run inside the VM"
