#Requires -Version 5.1
<#
.SYNOPSIS
    Unified, idempotent, from-scratch deployment of full GOAD + LX01 on Hyper-V (192.168.57.0/24).
.DESCRIPTION
    Must be run in PowerShell as Administrator.
    Consolidates all Hyper-V deployment fixes in a single script:
      - Internal switch GOAD-Switch (192.168.57.0/24) + second NAT adapter on 'Default Switch'
        from initial VM creation (avoids Windows single-NetNat limitation).
      - Deterministic MAC-based NIC normalization on all Windows VMs:
          'Ethernet'   = GOAD-Switch (static IP, no default gateway, RegisterDNS=$true)
          'Ethernet 2' = Default Switch (DHCP Internet route, RegisterDNS=$false)
        Prevents swapped Ethernet <-> Ethernet 2 names and avoids registering NAT IPs in AD DNS.
      - Static RAM (-StaticMemory / DynamicMemoryEnabled=$false) and no automatic checkpoints.
      - WinRM HTTPS/HTTP configuration via PowerShell Direct and TCP 5986 / TCP 22 checks.
.PARAMETER SkipLX01
    Skips creating and starting GOAD-LX01.
.PARAMETER TakePreProvisionCheckpoint
    Takes a clean 'GOAD-PreProvision' checkpoint on all VMs after connectivity checks pass.
#>
[CmdletBinding()]
param(
    [switch]$SkipLX01,
    [switch]$TakePreProvisionCheckpoint
)

$ErrorActionPreference = "Stop"

# 1. Check Administrator privileges
$currentIdentity = [Security.Principal.WindowsIdentity]::GetCurrent()
$principal = New-Object Security.Principal.WindowsPrincipal($currentIdentity)
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Host "[ERROR] This script must be run in PowerShell as Administrator." -ForegroundColor Red
    Write-Host "Open PowerShell as Administrator and run:" -ForegroundColor Yellow
    Write-Host "  powershell -ExecutionPolicy Bypass -File .\workspace\goad-hyperv\deploy_goad_full.ps1" -ForegroundColor Cyan
    exit 1
}

$GoadRoot     = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$SwitchName   = "GOAD-Switch"
$NatSwitch    = "Default Switch"
$NatName      = "GOAD-NAT"
$SubnetPrefix = "192.168.57"
$GatewayIP    = "$SubnetPrefix.1"
$SubnetCIDR   = "$SubnetPrefix.0/24"
$VmRootPath   = Join-Path $GoadRoot "hyperv-vms"
$BaseVhd      = Join-Path $VmRootPath "base\win2019-base.vhd"
$BaseVhdx     = Join-Path $VmRootPath "base\win2019-base.vhdx"
$WinRmScript  = Join-Path $GoadRoot "vagrant\ConfigureRemotingForAnsible.ps1"

$Lx01Name     = "GOAD-LX01"
$Lx01Dir      = Join-Path $VmRootPath $Lx01Name
$Lx01Vhdx     = Join-Path $Lx01Dir "$Lx01Name.vhdx"
$Lx01SeedIso  = Join-Path $Lx01Dir "seed.iso"
$Lx01IP       = "$SubnetPrefix.32"

if (-not (Test-Path $WinRmScript)) {
    Write-Host "[ERROR] WinRM setup script not found: $WinRmScript" -ForegroundColor Red
    exit 1
}

if (-not (Get-VMSwitch -Name $NatSwitch -ErrorAction SilentlyContinue)) {
    Write-Host "[ERROR] Hyper-V switch '$NatSwitch' does not exist." -ForegroundColor Red
    exit 1
}

# 2. Internal switch GOAD-Switch and 192.168.57.0/24 network
Write-Host "`n[1/6] Configuring internal switch '$SwitchName' ($SubnetCIDR)..." -ForegroundColor Cyan
$switch = Get-VMSwitch -Name $SwitchName -ErrorAction SilentlyContinue
if (-not $switch) {
    $switch = New-VMSwitch -Name $SwitchName -SwitchType Internal
    Write-Host "  [+] Switch '$SwitchName' created." -ForegroundColor Green
} else {
    Write-Host "  [=] Switch '$SwitchName' already exists." -ForegroundColor Gray
}

$hostAdapterName = "vEthernet ($SwitchName)"
$adapter = $null
for ($i = 0; $i -lt 15; $i++) {
    $adapter = Get-NetAdapter -Name $hostAdapterName -ErrorAction SilentlyContinue
    if ($adapter) { break }
    Start-Sleep -Seconds 1
}
if (-not $adapter) {
    Write-Host "[ERROR] Network adapter '$hostAdapterName' did not appear." -ForegroundColor Red
    exit 1
}

$existingIP = Get-NetIPAddress -InterfaceIndex $adapter.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue |
    Where-Object { $_.IPAddress -eq $GatewayIP }
if (-not $existingIP) {
    Get-NetIPAddress -InterfaceIndex $adapter.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue |
        Remove-NetIPAddress -Confirm:$false -ErrorAction SilentlyContinue
    New-NetIPAddress -InterfaceIndex $adapter.ifIndex -IPAddress $GatewayIP -PrefixLength 24 | Out-Null
    Write-Host "  [+] Assigned $GatewayIP/24 to '$hostAdapterName'." -ForegroundColor Green
} else {
    Write-Host "  [=] $GatewayIP/24 already assigned to '$hostAdapterName'." -ForegroundColor Gray
}

$existingNats = Get-NetNat -ErrorAction SilentlyContinue
$goadNat = $existingNats | Where-Object { $_.Name -eq $NatName }
if ($goadNat) {
    Write-Host "  [=] NetNat '$NatName' already exists." -ForegroundColor Gray
} elseif ($existingNats) {
    Write-Host "  [=] Another NetNat already exists on Windows; VMs will use '$NatSwitch' for Internet." -ForegroundColor Gray
} else {
    New-NetNat -Name $NatName -InternalIPInterfaceAddressPrefix $SubnetCIDR | Out-Null
    Write-Host "  [+] Created NetNat '$NatName' ($SubnetCIDR)." -ForegroundColor Green
}

# 3. Verify Windows Server 2019 base VHDX
Write-Host "`n[2/6] Preparing Windows Server 2019 base VHDX..." -ForegroundColor Cyan
if (-not (Test-Path $BaseVhdx)) {
    if (-not (Test-Path $BaseVhd)) {
        Write-Host "[ERROR] Base disk not found at $BaseVhdx or $BaseVhd" -ForegroundColor Red
        Write-Host "Download it from WSL with: bash workspace/goad-hyperv/prepare_win2019_base.sh" -ForegroundColor Yellow
        exit 1
    }
    Write-Host "  [*] Converting $BaseVhd -> $BaseVhdx (Dynamic)..." -ForegroundColor Yellow
    Convert-VHD -Path $BaseVhd -DestinationPath $BaseVhdx -VHDType Dynamic
    Write-Host "  [+] Conversion complete." -ForegroundColor Green
} else {
    Write-Host "  [=] Base VHDX found: $BaseVhdx" -ForegroundColor Gray
}

$baseFile = Get-Item $BaseVhdx
if (-not $baseFile.IsReadOnly) {
    $baseFile.IsReadOnly = $true
}

# 4. Create and start the 5 GOAD Windows VMs
Write-Host "`n[3/6] Creating and starting the 5 GOAD Windows VMs..." -ForegroundColor Cyan
$winVms = @(
    @{ Name = "GOAD-DC01";  MemoryMB = 3000; CPUs = 2; IP = "$SubnetPrefix.10"; DomMac = "00155D570110"; NatMac = "00155D570210" },
    @{ Name = "GOAD-DC02";  MemoryMB = 3000; CPUs = 2; IP = "$SubnetPrefix.11"; DomMac = "00155D570111"; NatMac = "00155D570211" },
    @{ Name = "GOAD-DC03";  MemoryMB = 3000; CPUs = 2; IP = "$SubnetPrefix.12"; DomMac = "00155D570112"; NatMac = "00155D570212" },
    @{ Name = "GOAD-SRV02"; MemoryMB = 6000; CPUs = 2; IP = "$SubnetPrefix.22"; DomMac = "00155D570122"; NatMac = "00155D570222" },
    @{ Name = "GOAD-SRV03"; MemoryMB = 5000; CPUs = 2; IP = "$SubnetPrefix.23"; DomMac = "00155D570123"; NatMac = "00155D570223" }
)

foreach ($vmSpec in $winVms) {
    $vmName = $vmSpec.Name
    $vmDir  = Join-Path $VmRootPath $vmName
    $vmVhdx = Join-Path $vmDir "$vmName.vhdx"

    $vm = Get-VM -Name $vmName -ErrorAction SilentlyContinue
    if (-not $vm) {
        New-Item -ItemType Directory -Force -Path $vmDir | Out-Null
        if (-not (Test-Path $vmVhdx)) {
            New-VHD -ParentPath $BaseVhdx -Path $vmVhdx -Differencing | Out-Null
        }
        $memBytes = [int64]$vmSpec.MemoryMB * 1MB
        $vm = New-VM -Name $vmName -Generation 1 -MemoryStartupBytes $memBytes -VHDPath $vmVhdx -SwitchName $SwitchName -Path $VmRootPath
        Set-VM -Name $vmName -ProcessorCount $vmSpec.CPUs -StaticMemory -AutomaticCheckpointsEnabled $false
        Set-VMMemory -VMName $vmName -DynamicMemoryEnabled $false -StartupBytes $memBytes
        Get-VMNetworkAdapter -VMName $vmName | Set-VMNetworkAdapter -StaticMacAddress $vmSpec.DomMac
        Add-VMNetworkAdapter -VMName $vmName -SwitchName $NatSwitch -Name "NAT" -StaticMacAddress $vmSpec.NatMac

        $guestSvc = Get-VMIntegrationService -VMName $vmName | Where-Object { $_.Id -match "6C09BB55-D683-4DA0-8931-C9BF705F6480" }
        if ($guestSvc -and -not $guestSvc.Enabled) {
            Enable-VMIntegrationService -VMIntegrationService $guestSvc
        }
        Write-Host "  [+] VM '$vmName' created ($($vmSpec.CPUs) vCPU, $($vmSpec.MemoryMB) MB static RAM, 2 NICs)." -ForegroundColor Green
    } else {
        Write-Host "  [=] VM '$vmName' already exists." -ForegroundColor Gray
        $natNic = Get-VMNetworkAdapter -VMName $vmName | Where-Object { $_.SwitchName -eq $NatSwitch }
        if (-not $natNic) {
            if ($vm.State -ne "Off") { Stop-VM -Name $vmName -Force }
            Add-VMNetworkAdapter -VMName $vmName -SwitchName $NatSwitch -Name "NAT" -StaticMacAddress $vmSpec.NatMac
            Write-Host "  [+] Added 'NAT' adapter to '$vmName'." -ForegroundColor Green
        }
    }

    $vm = Get-VM -Name $vmName
    if ($vm.State -ne "Running") {
        Start-VM -Name $vmName
        Write-Host "  [+] VM '$vmName' started." -ForegroundColor Green
    } else {
        Write-Host "  [=] VM '$vmName' is already running." -ForegroundColor Gray
    }
}

# 5. Deterministic MAC-based NIC configuration + WinRM on the 5 Windows VMs
Write-Host "`n[4/6] Configuring NICs (by MAC), Internet and WinRM on the 5 Windows VMs..." -ForegroundColor Cyan
$credPairs = @(
    @{ User = "vagrant"; Pass = "vagrant" },
    @{ User = "SEVENKINGDOMS\vagrant"; Pass = "vagrant" },
    @{ User = "NORTH\vagrant"; Pass = "vagrant" },
    @{ User = "ESSOS\vagrant"; Pass = "vagrant" }
)
$configureScriptContent = Get-Content -Path $WinRmScript -Raw

foreach ($vmSpec in $winVms) {
    $vmName = $vmSpec.Name
    $vmIP   = $vmSpec.IP
    Write-Host "  [*] Waiting for PowerShell Direct on '$vmName' ($vmIP)..." -ForegroundColor Yellow

    $activeCred = $null
    for ($attempt = 1; $attempt -le 60; $attempt++) {
        foreach ($pair in $credPairs) {
            $sec = ConvertTo-SecureString $pair.Pass -AsPlainText -Force
            $c = New-Object System.Management.Automation.PSCredential($pair.User, $sec)
            try {
                $ready = Invoke-Command -VMName $vmName -Credential $c -ScriptBlock { $env:COMPUTERNAME } -ErrorAction Stop
                if ($ready) {
                    $activeCred = $c
                    break
                }
            } catch {
            }
        }
        if ($activeCred) { break }
        Start-Sleep -Seconds 10
    }

    if (-not $activeCred) {
        Write-Host "[ERROR] Timed out waiting for PowerShell Direct on '$vmName' after 10 minutes." -ForegroundColor Red
        exit 1
    }

    $domMac = ((Get-VMNetworkAdapter -VMName $vmName | Where-Object { $_.SwitchName -eq $SwitchName } | Select-Object -First 1).MacAddress -replace '[-:]', '').ToUpperInvariant()
    $natMac = ((Get-VMNetworkAdapter -VMName $vmName | Where-Object { $_.SwitchName -eq $NatSwitch } | Select-Object -First 1).MacAddress -replace '[-:]', '').ToUpperInvariant()

    Write-Host "  [+] '$vmName' reachable (MAC dom=$domMac nat=$natMac). Normalizing NICs and WinRM..." -ForegroundColor Green
    $inetOk = Invoke-Command -VMName $vmName -Credential $activeCred -ArgumentList $vmIP, $domMac, $natMac, $configureScriptContent -ScriptBlock {
        param($TargetIP, $DomMacClean, $NatMacClean, $ScriptBody)
        $ErrorActionPreference = "Stop"

        Get-NetAdapter | Enable-NetAdapter -Confirm:$false -ErrorAction SilentlyContinue
        Start-Sleep -Seconds 2

        $domNic = Get-NetAdapter | Where-Object { ($_.MacAddress -replace '[-:]', '').ToUpperInvariant() -eq $DomMacClean } | Select-Object -First 1
        $natNic = Get-NetAdapter | Where-Object { ($_.MacAddress -replace '[-:]', '').ToUpperInvariant() -eq $NatMacClean } | Select-Object -First 1

        if (-not $domNic) { throw "Domain adapter with MAC $DomMacClean not found" }
        if (-not $natNic) { throw "NAT adapter with MAC $NatMacClean not found" }

        # Normalize names: Ethernet = domain (GOAD-Switch), Ethernet 2 = NAT (Default Switch)
        if ($domNic.Name -ne "Ethernet" -or $natNic.Name -ne "Ethernet 2") {
            Rename-NetAdapter -Name $domNic.Name -NewName "GOAD_TMP_DOM"
            Rename-NetAdapter -Name $natNic.Name -NewName "GOAD_TMP_NAT"
            Rename-NetAdapter -Name "GOAD_TMP_DOM" -NewName "Ethernet"
            Rename-NetAdapter -Name "GOAD_TMP_NAT" -NewName "Ethernet 2"
            $domNic = Get-NetAdapter -Name "Ethernet"
            $natNic = Get-NetAdapter -Name "Ethernet 2"
        }

        # Configure static IP on Ethernet with no default gateway (default route goes through Ethernet 2)
        $hasTargetIp = Get-NetIPAddress -InterfaceIndex $domNic.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue |
            Where-Object { $_.IPAddress -eq $TargetIP }
        Get-NetRoute -InterfaceIndex $domNic.ifIndex -AddressFamily IPv4 -DestinationPrefix "0.0.0.0/0" -ErrorAction SilentlyContinue |
            Remove-NetRoute -Confirm:$false -ErrorAction SilentlyContinue
        if (-not $hasTargetIp) {
            Get-NetIPAddress -InterfaceIndex $domNic.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue |
                Remove-NetIPAddress -Confirm:$false -ErrorAction SilentlyContinue
            New-NetIPAddress -InterfaceIndex $domNic.ifIndex -IPAddress $TargetIP -PrefixLength 24 | Out-Null
        }

        Set-NetConnectionProfile -InterfaceIndex $domNic.ifIndex -NetworkCategory Private -ErrorAction SilentlyContinue
        Set-DnsClient -InterfaceIndex $domNic.ifIndex -RegisterThisConnectionsAddress $true

        # Prevent NAT NIC from registering 172.x IPs in AD DNS
        Set-DnsClient -InterfaceIndex $natNic.ifIndex -RegisterThisConnectionsAddress $false

        # Configure WinRM HTTPS/HTTP for Ansible
        $tempScript = Join-Path $env:TEMP "ConfigureRemotingForAnsible.ps1"
        Set-Content -Path $tempScript -Value $ScriptBody -Encoding UTF8
        & $tempScript -SkipNetworkProfileCheck -ForceNewSSLCert -GlobalHttpFirewallAccess
        Remove-Item -Path $tempScript -Force -ErrorAction SilentlyContinue

        $ok = $false
        for ($i = 1; $i -le 12; $i++) {
            $ok = Test-NetConnection 1.1.1.1 -Port 443 -InformationLevel Quiet -WarningAction SilentlyContinue
            if ($ok) { break }
            Start-Sleep -Seconds 5
        }
        return $ok
    }

    if ($inetOk) {
        Write-Host "  [OK] '$vmName' ($vmIP): Ethernet/Ethernet 2 normalized, Internet and WinRM ready." -ForegroundColor Green
    } else {
        Write-Host "  [WARN] '$vmName' ($vmIP) configured, but 1.1.1.1:443 check did not succeed." -ForegroundColor Yellow
    }
}

# 6. Create and start GOAD-LX01 (unless -SkipLX01 is passed)
if (-not $SkipLX01) {
    Write-Host "`n[5/6] Configuring and starting '$Lx01Name' ($Lx01IP)..." -ForegroundColor Cyan
    if (-not (Test-Path $Lx01Vhdx) -or -not (Test-Path $Lx01SeedIso)) {
        Write-Host "  [WARN] Missing $Lx01Vhdx or $Lx01SeedIso." -ForegroundColor Yellow
        Write-Host "  Generate both from WSL before deploying LX01:" -ForegroundColor Yellow
        Write-Host "    bash workspace/goad-hyperv/prepare_lx01_media.sh" -ForegroundColor Cyan
    } else {
        $lxVm = Get-VM -Name $Lx01Name -ErrorAction SilentlyContinue
        if (-not $lxVm) {
            $lxVm = New-VM -Name $Lx01Name -Generation 1 -MemoryStartupBytes 1024MB -VHDPath $Lx01Vhdx -SwitchName $SwitchName -Path $VmRootPath
            Set-VM -Name $Lx01Name -ProcessorCount 2 -StaticMemory -AutomaticCheckpointsEnabled $false
            Set-VMMemory -VMName $Lx01Name -DynamicMemoryEnabled $false -StartupBytes 1024MB
            Get-VMNetworkAdapter -VMName $Lx01Name | Set-VMNetworkAdapter -StaticMacAddress "00155D570132"
            Add-VMNetworkAdapter -VMName $Lx01Name -SwitchName $NatSwitch -Name "NAT" -StaticMacAddress "00155D570232"
            Set-VMDvdDrive -VMName $Lx01Name -Path $Lx01SeedIso
            Write-Host "  [+] VM '$Lx01Name' created (2 vCPU, 1024 MB static RAM, seed.iso mounted)." -ForegroundColor Green
        } else {
            Write-Host "  [=] VM '$Lx01Name' already exists." -ForegroundColor Gray
            if ($lxVm.State -eq "Off") {
                Set-VMMemory -VMName $Lx01Name -DynamicMemoryEnabled $false -StartupBytes 1024MB
            }
        }

        $lxVm = Get-VM -Name $Lx01Name
        if ($lxVm.State -ne "Running") {
            Start-VM -Name $Lx01Name
            Write-Host "  [+] VM '$Lx01Name' started." -ForegroundColor Green
        } else {
            Write-Host "  [=] VM '$Lx01Name' is already running." -ForegroundColor Gray
        }
    }
} else {
    Write-Host "`n[5/6] Skipping GOAD-LX01 (-SkipLX01)." -ForegroundColor Gray
}

# 7. Final connectivity check (WinRM 5986 and SSH 22)
Write-Host "`n[6/6] Verifying WinRM (5986) and SSH (22) connectivity..." -ForegroundColor Cyan
$allOk = $true
foreach ($vmSpec in $winVms) {
    $res = Test-NetConnection -ComputerName $vmSpec.IP -Port 5986 -WarningAction SilentlyContinue
    if ($res.TcpTestSucceeded) {
        Write-Host "  [OK] $($vmSpec.Name) ($($vmSpec.IP):5986) reachable" -ForegroundColor Green
    } else {
        Write-Host "  [FAIL] $($vmSpec.Name) ($($vmSpec.IP):5986) unreachable" -ForegroundColor Red
        $allOk = $false
    }
}

if (-not $SkipLX01 -and (Get-VM -Name $Lx01Name -ErrorAction SilentlyContinue)) {
    $sshOk = $false
    for ($i = 1; $i -le 36; $i++) {
        $res = Test-NetConnection -ComputerName $Lx01IP -Port 22 -WarningAction SilentlyContinue
        if ($res.TcpTestSucceeded) {
            $sshOk = $true
            break
        }
        Start-Sleep -Seconds 5
    }
    if ($sshOk) {
        Write-Host "  [OK] $Lx01Name ($Lx01IP:22) reachable over SSH" -ForegroundColor Green
    } else {
        Write-Host "  [FAIL] $Lx01Name ($Lx01IP:22) did not respond after 3 minutes" -ForegroundColor Red
        $allOk = $false
    }
}

if ($TakePreProvisionCheckpoint -and $allOk) {
    Write-Host "`n[*] Taking 'GOAD-PreProvision' checkpoint on all VMs..." -ForegroundColor Cyan
    $names = $winVms.Name
    if (-not $SkipLX01 -and (Get-VM -Name $Lx01Name -ErrorAction SilentlyContinue)) {
        $names += $Lx01Name
    }
    foreach ($n in $names) {
        if (-not (Get-VMSnapshot -VMName $n -Name "GOAD-PreProvision" -ErrorAction SilentlyContinue)) {
            Checkpoint-VM -Name $n -SnapshotName "GOAD-PreProvision"
            Write-Host "  [+] Checkpoint 'GOAD-PreProvision' created on '$n'." -ForegroundColor Green
        }
    }
}

if (-not $allOk) {
    Write-Host "`n[ERROR] One or more VMs failed connectivity checks." -ForegroundColor Red
    exit 1
}

Write-Host "`n[DONE] Hyper-V infrastructure is ready. Next steps from WSL (repository root):" -ForegroundColor Green
Write-Host "  1) bash workspace/goad-hyperv/provision.sh" -ForegroundColor Cyan
if (-not $SkipLX01) {
    Write-Host "  2) bash workspace/goad-hyperv/provision_lx01.sh" -ForegroundColor Cyan
}
