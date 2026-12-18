#Requires -Version 5.1
<#
.SYNOPSIS
    Despliegue unificado, idempotente y desde cero de GOAD completo + LX01 en Hyper-V (192.168.57.0/24).
.DESCRIPTION
    Debe ejecutarse en PowerShell como Administrador.
    Integra en un solo script todas las correcciones descubiertas durante el montaje:
      - Red interna GOAD-Switch (192.168.57.0/24) + segundo adaptador NAT en 'Default Switch' desde el inicio
        (evita conflicto de NetNat unico en Windows).
      - Normalizacion determinista por MAC de los adaptadores en todas las VMs Windows:
          'Ethernet'   = GOAD-Switch (IP estatica, sin puerta de enlace por defecto, RegisterDNS=$true)
          'Ethernet 2' = Default Switch (DHCP con salida a Internet, RegisterDNS=$false)
        Evita el intercambio Ethernet <-> Ethernet 2 (fallo detectado en DC03) y evita registrar IPs NAT en AD DNS.
      - RAM estatica sin Dynamic Memory ni checkpoints automaticos (evita ballooning a 512 MB en LX01).
      - Configuracion de WinRM HTTPS/HTTP por PowerShell Direct y validacion de TCP 5986 / TCP 22.
.PARAMETER SkipLX01
    Omite la creacion y arranque de GOAD-LX01.
.PARAMETER TakePreProvisionCheckpoint
    Toma un checkpoint 'GOAD-PreProvision' en todas las VMs al finalizar la verificacion inicial.
#>
[CmdletBinding()]
param(
    [switch]$SkipLX01,
    [switch]$TakePreProvisionCheckpoint
)

$ErrorActionPreference = "Stop"

# 1. Comprobar privilegios de Administrador
$currentIdentity = [Security.Principal.WindowsIdentity]::GetCurrent()
$principal = New-Object Security.Principal.WindowsPrincipal($currentIdentity)
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Host "[ERROR] Este script debe ejecutarse en PowerShell como Administrador." -ForegroundColor Red
    Write-Host "Abre PowerShell como Administrador y ejecuta:" -ForegroundColor Yellow
    Write-Host "  powershell -ExecutionPolicy Bypass -File D:\GOAD\workspace\goad-hyperv\deploy_goad_full.ps1" -ForegroundColor Cyan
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
    Write-Host "[ERROR] No se encuentra $WinRmScript" -ForegroundColor Red
    exit 1
}

if (-not (Get-VMSwitch -Name $NatSwitch -ErrorAction SilentlyContinue)) {
    Write-Host "[ERROR] No existe el switch '$NatSwitch' de Hyper-V." -ForegroundColor Red
    exit 1
}

# 2. Switch interno GOAD-Switch y red 192.168.57.0/24
Write-Host "`n[1/6] Configurando switch interno '$SwitchName' ($SubnetCIDR)..." -ForegroundColor Cyan
$switch = Get-VMSwitch -Name $SwitchName -ErrorAction SilentlyContinue
if (-not $switch) {
    $switch = New-VMSwitch -Name $SwitchName -SwitchType Internal
    Write-Host "  [+] Switch '$SwitchName' creado." -ForegroundColor Green
} else {
    Write-Host "  [=] Switch '$SwitchName' ya existe." -ForegroundColor Gray
}

$hostAdapterName = "vEthernet ($SwitchName)"
$adapter = $null
for ($i = 0; $i -lt 15; $i++) {
    $adapter = Get-NetAdapter -Name $hostAdapterName -ErrorAction SilentlyContinue
    if ($adapter) { break }
    Start-Sleep -Seconds 1
}
if (-not $adapter) {
    Write-Host "[ERROR] No aparecio el adaptador de red '$hostAdapterName'." -ForegroundColor Red
    exit 1
}

$existingIP = Get-NetIPAddress -InterfaceIndex $adapter.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue |
    Where-Object { $_.IPAddress -eq $GatewayIP }
if (-not $existingIP) {
    Get-NetIPAddress -InterfaceIndex $adapter.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue |
        Remove-NetIPAddress -Confirm:$false -ErrorAction SilentlyContinue
    New-NetIPAddress -InterfaceIndex $adapter.ifIndex -IPAddress $GatewayIP -PrefixLength 24 | Out-Null
    Write-Host "  [+] IP $GatewayIP/24 asignada a '$hostAdapterName'." -ForegroundColor Green
} else {
    Write-Host "  [=] IP $GatewayIP/24 ya asignada a '$hostAdapterName'." -ForegroundColor Gray
}

$existingNats = Get-NetNat -ErrorAction SilentlyContinue
$goadNat = $existingNats | Where-Object { $_.Name -eq $NatName }
if ($goadNat) {
    Write-Host "  [=] NetNat '$NatName' ya existe." -ForegroundColor Gray
} elseif ($existingNats) {
    Write-Host "  [=] Ya existe otro NetNat en Windows; las VMs saldran a Internet por '$NatSwitch'." -ForegroundColor Gray
} else {
    New-NetNat -Name $NatName -InternalIPInterfaceAddressPrefix $SubnetCIDR | Out-Null
    Write-Host "  [+] NetNat '$NatName' ($SubnetCIDR) creado." -ForegroundColor Green
}

# 3. Verificar disco base Windows Server 2019 VHDX
Write-Host "`n[2/6] Preparando disco base Windows Server 2019 VHDX..." -ForegroundColor Cyan
if (-not (Test-Path $BaseVhdx)) {
    if (-not (Test-Path $BaseVhd)) {
        Write-Host "[ERROR] No se encuentra el disco base en $BaseVhdx ni $BaseVhd" -ForegroundColor Red
        exit 1
    }
    Write-Host "  [*] Convirtiendo $BaseVhd -> $BaseVhdx (Dynamic)..." -ForegroundColor Yellow
    Convert-VHD -Path $BaseVhd -DestinationPath $BaseVhdx -VHDType Dynamic
    Write-Host "  [+] Conversion completada." -ForegroundColor Green
} else {
    Write-Host "  [=] Disco base VHDX encontrado: $BaseVhdx" -ForegroundColor Gray
}

$baseFile = Get-Item $BaseVhdx
if (-not $baseFile.IsReadOnly) {
    $baseFile.IsReadOnly = $true
}

# 4. Crear y arrancar las 5 VMs Windows de GOAD
Write-Host "`n[3/6] Creando e iniciando las 5 VMs Windows de GOAD..." -ForegroundColor Cyan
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
        Write-Host "  [+] VM '$vmName' creada ($($vmSpec.CPUs) vCPU, $($vmSpec.MemoryMB) MB RAM estatica, 2 NICs)." -ForegroundColor Green
    } else {
        Write-Host "  [=] VM '$vmName' ya existe." -ForegroundColor Gray
        $natNic = Get-VMNetworkAdapter -VMName $vmName | Where-Object { $_.SwitchName -eq $NatSwitch }
        if (-not $natNic) {
            if ($vm.State -ne "Off") { Stop-VM -Name $vmName -Force }
            Add-VMNetworkAdapter -VMName $vmName -SwitchName $NatSwitch -Name "NAT" -StaticMacAddress $vmSpec.NatMac
            Write-Host "  [+] Adaptador 'NAT' agregado a '$vmName'." -ForegroundColor Green
        }
    }

    $vm = Get-VM -Name $vmName
    if ($vm.State -ne "Running") {
        Start-VM -Name $vmName
        Write-Host "  [+] VM '$vmName' iniciada." -ForegroundColor Green
    } else {
        Write-Host "  [=] VM '$vmName' ya esta en ejecucion." -ForegroundColor Gray
    }
}

# 5. Configurar red determinista por MAC + WinRM en las 5 VMs Windows
Write-Host "`n[4/6] Configurando NICs (por MAC), Internet y WinRM en las 5 VMs Windows..." -ForegroundColor Cyan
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
    Write-Host "  [*] Esperando a PowerShell Direct en '$vmName' ($vmIP)..." -ForegroundColor Yellow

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
        Write-Host "[ERROR] Timeout esperando a PowerShell Direct en '$vmName' tras 10 minutos." -ForegroundColor Red
        exit 1
    }

    $domMac = ((Get-VMNetworkAdapter -VMName $vmName | Where-Object { $_.SwitchName -eq $SwitchName } | Select-Object -First 1).MacAddress -replace '[-:]', '').ToUpperInvariant()
    $natMac = ((Get-VMNetworkAdapter -VMName $vmName | Where-Object { $_.SwitchName -eq $NatSwitch } | Select-Object -First 1).MacAddress -replace '[-:]', '').ToUpperInvariant()

    Write-Host "  [+] '$vmName' accesible (MAC dom=$domMac nat=$natMac). Normalizando red y WinRM..." -ForegroundColor Green
    $inetOk = Invoke-Command -VMName $vmName -Credential $activeCred -ArgumentList $vmIP, $domMac, $natMac, $configureScriptContent -ScriptBlock {
        param($TargetIP, $DomMacClean, $NatMacClean, $ScriptBody)
        $ErrorActionPreference = "Stop"

        Get-NetAdapter | Enable-NetAdapter -Confirm:$false -ErrorAction SilentlyContinue
        Start-Sleep -Seconds 2

        $domNic = Get-NetAdapter | Where-Object { ($_.MacAddress -replace '[-:]', '').ToUpperInvariant() -eq $DomMacClean } | Select-Object -First 1
        $natNic = Get-NetAdapter | Where-Object { ($_.MacAddress -replace '[-:]', '').ToUpperInvariant() -eq $NatMacClean } | Select-Object -First 1

        if (-not $domNic) { throw "No se encontro el adaptador de dominio con MAC $DomMacClean" }
        if (-not $natNic) { throw "No se encontro el adaptador NAT con MAC $NatMacClean" }

        # Normalizar nombres: Ethernet = dominio (GOAD-Switch), Ethernet 2 = NAT (Default Switch)
        if ($domNic.Name -ne "Ethernet" -or $natNic.Name -ne "Ethernet 2") {
            Rename-NetAdapter -Name $domNic.Name -NewName "GOAD_TMP_DOM"
            Rename-NetAdapter -Name $natNic.Name -NewName "GOAD_TMP_NAT"
            Rename-NetAdapter -Name "GOAD_TMP_DOM" -NewName "Ethernet"
            Rename-NetAdapter -Name "GOAD_TMP_NAT" -NewName "Ethernet 2"
            $domNic = Get-NetAdapter -Name "Ethernet"
            $natNic = Get-NetAdapter -Name "Ethernet 2"
        }

        # Configurar IP estatica en Ethernet sin gateway por defecto (el default route va por Ethernet 2)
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

        # Evitar que la NIC NAT registre IPs 172.x en AD DNS
        Set-DnsClient -InterfaceIndex $natNic.ifIndex -RegisterThisConnectionsAddress $false

        # Configurar WinRM HTTPS/HTTP para Ansible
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
        Write-Host "  [OK] '$vmName' ($vmIP): Ethernet/Ethernet 2 normalizadas, Internet y WinRM listos." -ForegroundColor Green
    } else {
        Write-Host "  [AVISO] '$vmName' ($vmIP) configurada pero no verifico salida a 1.1.1.1:443." -ForegroundColor Yellow
    }
}

# 6. Crear y arrancar GOAD-LX01 (si no se paso -SkipLX01)
if (-not $SkipLX01) {
    Write-Host "`n[5/6] Configurando e iniciando '$Lx01Name' ($Lx01IP)..." -ForegroundColor Cyan
    if (-not (Test-Path $Lx01Vhdx) -or -not (Test-Path $Lx01SeedIso)) {
        Write-Host "  [AVISO] Faltan $Lx01Vhdx o $Lx01SeedIso." -ForegroundColor Yellow
        Write-Host "  Genera ambos desde WSL antes de desplegar LX01 con:" -ForegroundColor Yellow
        Write-Host "    bash /mnt/d/GOAD/workspace/goad-hyperv/prepare_lx01_media.sh" -ForegroundColor Cyan
    } else {
        $lxVm = Get-VM -Name $Lx01Name -ErrorAction SilentlyContinue
        if (-not $lxVm) {
            $lxVm = New-VM -Name $Lx01Name -Generation 1 -MemoryStartupBytes 1024MB -VHDPath $Lx01Vhdx -SwitchName $SwitchName -Path $VmRootPath
            Set-VM -Name $Lx01Name -ProcessorCount 2 -StaticMemory -AutomaticCheckpointsEnabled $false
            Set-VMMemory -VMName $Lx01Name -DynamicMemoryEnabled $false -StartupBytes 1024MB
            Get-VMNetworkAdapter -VMName $Lx01Name | Set-VMNetworkAdapter -StaticMacAddress "00155D570132"
            Add-VMNetworkAdapter -VMName $Lx01Name -SwitchName $NatSwitch -Name "NAT" -StaticMacAddress "00155D570232"
            Set-VMDvdDrive -VMName $Lx01Name -Path $Lx01SeedIso
            Write-Host "  [+] VM '$Lx01Name' creada (2 vCPU, 1024 MB RAM estatica, seed.iso montada)." -ForegroundColor Green
        } else {
            Write-Host "  [=] VM '$Lx01Name' ya existe." -ForegroundColor Gray
            if ($lxVm.State -eq "Off") {
                Set-VMMemory -VMName $Lx01Name -DynamicMemoryEnabled $false -StartupBytes 1024MB
            }
        }

        $lxVm = Get-VM -Name $Lx01Name
        if ($lxVm.State -ne "Running") {
            Start-VM -Name $Lx01Name
            Write-Host "  [+] VM '$Lx01Name' iniciada." -ForegroundColor Green
        } else {
            Write-Host "  [=] VM '$Lx01Name' ya esta en ejecucion." -ForegroundColor Gray
        }
    }
} else {
    Write-Host "`n[5/6] Omitiendo GOAD-LX01 (-SkipLX01)." -ForegroundColor Gray
}

# 7. Verificacion final de conectividad (WinRM 5986 y SSH 22)
Write-Host "`n[6/6] Verificando conectividad WinRM (5986) y SSH (22)..." -ForegroundColor Cyan
$allOk = $true
foreach ($vmSpec in $winVms) {
    $res = Test-NetConnection -ComputerName $vmSpec.IP -Port 5986 -WarningAction SilentlyContinue
    if ($res.TcpTestSucceeded) {
        Write-Host "  [OK] $($vmSpec.Name) ($($vmSpec.IP):5986) accesible" -ForegroundColor Green
    } else {
        Write-Host "  [FALLO] $($vmSpec.Name) ($($vmSpec.IP):5986) no responde" -ForegroundColor Red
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
        Write-Host "  [OK] $Lx01Name ($Lx01IP:22) accesible por SSH" -ForegroundColor Green
    } else {
        Write-Host "  [FALLO] $Lx01Name ($Lx01IP:22) no respondio tras 3 min" -ForegroundColor Red
        $allOk = $false
    }
}

if ($TakePreProvisionCheckpoint -and $allOk) {
    Write-Host "`n[*] Tomando checkpoint 'GOAD-PreProvision' en todas las VMs..." -ForegroundColor Cyan
    $names = $winVms.Name
    if (-not $SkipLX01 -and (Get-VM -Name $Lx01Name -ErrorAction SilentlyContinue)) {
        $names += $Lx01Name
    }
    foreach ($n in $names) {
        if (-not (Get-VMSnapshot -VMName $n -Name "GOAD-PreProvision" -ErrorAction SilentlyContinue)) {
            Checkpoint-VM -Name $n -SnapshotName "GOAD-PreProvision"
            Write-Host "  [+] Checkpoint 'GOAD-PreProvision' creado en '$n'." -ForegroundColor Green
        }
    }
}

if (-not $allOk) {
    Write-Host "`n[ERROR] Alguna VM no supero la verificacion de conectividad." -ForegroundColor Red
    exit 1
}

Write-Host "`n[COMPLETADO] Infraestructura Hyper-V lista. Siguientes pasos desde WSL:" -ForegroundColor Green
Write-Host "  1) bash /mnt/d/GOAD/workspace/goad-hyperv/provision.sh" -ForegroundColor Cyan
if (-not $SkipLX01) {
    Write-Host "  2) bash /mnt/d/GOAD/workspace/goad-hyperv/provision_lx01.sh" -ForegroundColor Cyan
}
