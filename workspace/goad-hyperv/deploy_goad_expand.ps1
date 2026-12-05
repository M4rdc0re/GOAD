#Requires -Version 5.1
<#
.SYNOPSIS
    Amplia el laboratorio GOAD-Light existente en Hyper-V (192.168.57.0/24) a GOAD completo.
.DESCRIPTION
    Debe ejecutarse en PowerShell como Administrador.
    1. Toma un checkpoint limpio 'GOAD-Light-Clean' de DC01, DC02 y SRV02.
    2. Crea GOAD-DC03 (192.168.57.12) y GOAD-SRV03 (192.168.57.23) desde win2019-base.vhdx
       con adaptador interno GOAD-Switch y adaptador NAT Default Switch.
    3. Configura IP estatica, WinRM HTTPS/HTTP y verifica salida a Internet en ambas VMs.
#>

$ErrorActionPreference = "Stop"

# 1. Comprobar privilegios de Administrador
$currentIdentity = [Security.Principal.WindowsIdentity]::GetCurrent()
$principal = New-Object Security.Principal.WindowsPrincipal($currentIdentity)
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Host "[ERROR] Este script debe ejecutarse en PowerShell como Administrador." -ForegroundColor Red
    Write-Host "Abre PowerShell como Administrador y ejecuta:" -ForegroundColor Yellow
    Write-Host "  powershell -ExecutionPolicy Bypass -File D:\GOAD\workspace\goad-hyperv\deploy_goad_expand.ps1" -ForegroundColor Cyan
    exit 1
}

$SwitchName  = "GOAD-Switch"
$VmRootPath  = "D:\GOAD\hyperv-vms"
$BaseVhdx    = Join-Path $VmRootPath "base\win2019-base.vhdx"
$WinRmScript = "D:\GOAD\vagrant\ConfigureRemotingForAnsible.ps1"

if (-not (Test-Path $BaseVhdx)) {
    Write-Host "[ERROR] No se encuentra el disco base $BaseVhdx" -ForegroundColor Red
    exit 1
}
if (-not (Test-Path $WinRmScript)) {
    Write-Host "[ERROR] No se encuentra $WinRmScript" -ForegroundColor Red
    exit 1
}
if (-not (Get-VMSwitch -Name $SwitchName -ErrorAction SilentlyContinue)) {
    Write-Host "[ERROR] No existe el switch '$SwitchName'. Ejecuta primero el despliegue de GOAD-Light." -ForegroundColor Red
    exit 1
}

$baseFile = Get-Item $BaseVhdx
if (-not $baseFile.IsReadOnly) {
    $baseFile.IsReadOnly = $true
}

# 2. Checkpoint limpio de las 3 VMs de GOAD-Light existentes y asegurar que estan encendidas
Write-Host "`n[1/4] Tomando checkpoint 'GOAD-Light-Clean' de las VMs actuales..." -ForegroundColor Cyan
$existingVms = @("GOAD-Light-DC01", "GOAD-Light-DC02", "GOAD-Light-SRV02")
foreach ($vmName in $existingVms) {
    $vm = Get-VM -Name $vmName -ErrorAction SilentlyContinue
    if (-not $vm) {
        Write-Host "[ERROR] No se encuentra la VM existente '$vmName'." -ForegroundColor Red
        exit 1
    }
    $snap = Get-VMSnapshot -VMName $vmName -Name "GOAD-Light-Clean" -ErrorAction SilentlyContinue
    if (-not $snap) {
        Checkpoint-VM -Name $vmName -SnapshotName "GOAD-Light-Clean"
        Write-Host "  [+] Checkpoint 'GOAD-Light-Clean' creado en '$vmName'." -ForegroundColor Green
    } else {
        Write-Host "  [=] Checkpoint 'GOAD-Light-Clean' ya existe en '$vmName'." -ForegroundColor Gray
    }
    if ($vm.State -ne "Running") {
        Start-VM -Name $vmName
        Write-Host "  [+] '$vmName' iniciada." -ForegroundColor Green
    }
}

# 3. Crear GOAD-DC03 y GOAD-SRV03
Write-Host "`n[2/4] Creando GOAD-DC03 y GOAD-SRV03 (bosque essos.local)..." -ForegroundColor Cyan
$newVms = @(
    @{ Name = "GOAD-DC03";  MemoryMB = 3000; CPUs = 2; IP = "192.168.57.12" },
    @{ Name = "GOAD-SRV03"; MemoryMB = 5000; CPUs = 2; IP = "192.168.57.23" }
)

foreach ($vmSpec in $newVms) {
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
        Set-VM -Name $vmName -ProcessorCount $vmSpec.CPUs -DynamicMemory:$false -AutomaticCheckpointsEnabled $false
        Add-VMNetworkAdapter -VMName $vmName -SwitchName "Default Switch" -Name "NAT"
        $guestSvc = Get-VMIntegrationService -VMName $vmName | Where-Object { $_.Id -match "6C09BB55-D683-4DA0-8931-C9BF705F6480" }
        if ($guestSvc -and -not $guestSvc.Enabled) {
            Enable-VMIntegrationService -VMIntegrationService $guestSvc
        }
        Write-Host "  [+] VM '$vmName' creada ($($vmSpec.CPUs) vCPU, $($vmSpec.MemoryMB) MB RAM)." -ForegroundColor Green
    } else {
        Write-Host "  [=] VM '$vmName' ya existe." -ForegroundColor Gray
    }

    if ($vm.State -ne "Running") {
        Start-VM -Name $vmName
        Write-Host "  [+] VM '$vmName' iniciada." -ForegroundColor Green
    } else {
        Write-Host "  [=] VM '$vmName' ya esta en ejecucion." -ForegroundColor Gray
    }
}

# 4. Configurar red e Internet + WinRM en DC03 y SRV03 mediante PowerShell Direct
Write-Host "`n[3/4] Configurando IP estatica, salida a Internet y WinRM en DC03 y SRV03..." -ForegroundColor Cyan
$secPass = ConvertTo-SecureString "vagrant" -AsPlainText -Force
$cred = New-Object System.Management.Automation.PSCredential("vagrant", $secPass)
$configureScriptContent = Get-Content -Path $WinRmScript -Raw

foreach ($vmSpec in $newVms) {
    $vmName = $vmSpec.Name
    $vmIP   = $vmSpec.IP
    Write-Host "  [*] Esperando a PowerShell Direct en '$vmName' ($vmIP)..." -ForegroundColor Yellow

    $connected = $false
    for ($attempt = 1; $attempt -le 60; $attempt++) {
        try {
            $ready = Invoke-Command -VMName $vmName -Credential $cred -ScriptBlock { $env:COMPUTERNAME } -ErrorAction Stop
            if ($ready) {
                $connected = $true
                break
            }
        } catch {
            Start-Sleep -Seconds 10
        }
    }

    if (-not $connected) {
        Write-Host "[ERROR] Timeout esperando a PowerShell Direct en '$vmName' tras 10 minutos." -ForegroundColor Red
        exit 1
    }

    $domainMac = (Get-VMNetworkAdapter -VMName $vmName | Where-Object { $_.SwitchName -eq $SwitchName } | Select-Object -First 1).MacAddress
    $domainMacClean = ($domainMac -replace '[-:]', '').ToUpperInvariant()

    Write-Host "  [+] '$vmName' accesible (MAC dominio: $domainMacClean). Aplicando IP $vmIP y WinRM..." -ForegroundColor Green
    $inetOk = Invoke-Command -VMName $vmName -Credential $cred -ArgumentList $vmIP, $domainMacClean, $configureScriptContent -ScriptBlock {
        param($TargetIP, $DomainMacClean, $ScriptBody)
        $ErrorActionPreference = "Stop"

        $domNic = Get-NetAdapter | Where-Object { ($_.MacAddress -replace '[-:]', '').ToUpperInvariant() -eq $DomainMacClean } | Select-Object -First 1
        if (-not $domNic) {
            throw "No se encontro el adaptador con MAC $DomainMacClean"
        }

        $hasTargetIp = Get-NetIPAddress -InterfaceIndex $domNic.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue |
            Where-Object { $_.IPAddress -eq $TargetIP }
        if (-not $hasTargetIp) {
            Get-NetIPAddress -InterfaceIndex $domNic.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue |
                Remove-NetIPAddress -Confirm:$false -ErrorAction SilentlyContinue
            Get-NetRoute -InterfaceIndex $domNic.ifIndex -AddressFamily IPv4 -DestinationPrefix "0.0.0.0/0" -ErrorAction SilentlyContinue |
                Remove-NetRoute -Confirm:$false -ErrorAction SilentlyContinue
            New-NetIPAddress -InterfaceIndex $domNic.ifIndex -IPAddress $TargetIP -PrefixLength 24 | Out-Null
        }

        Set-NetConnectionProfile -InterfaceIndex $domNic.ifIndex -NetworkCategory Private -ErrorAction SilentlyContinue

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
        Write-Host "  [OK] '$vmName' ($vmIP) con red interna + Internet configurada." -ForegroundColor Green
    } else {
        Write-Host "  [ERROR] '$vmName' no tiene salida a Internet por 'Default Switch'." -ForegroundColor Red
        exit 1
    }
}

# 5. Verificar WinRM en las 5 VMs
Write-Host "`n[4/4] Verificando WinRM (TCP 5986) en las 5 VMs..." -ForegroundColor Cyan
$allIps = @(
    @{ Name = "GOAD-Light-DC01";  IP = "192.168.57.10" },
    @{ Name = "GOAD-Light-DC02";  IP = "192.168.57.11" },
    @{ Name = "GOAD-DC03";        IP = "192.168.57.12" },
    @{ Name = "GOAD-Light-SRV02"; IP = "192.168.57.22" },
    @{ Name = "GOAD-SRV03";       IP = "192.168.57.23" }
)

$allOk = $true
foreach ($item in $allIps) {
    $res = Test-NetConnection -ComputerName $item.IP -Port 5986 -WarningAction SilentlyContinue
    if ($res.TcpTestSucceeded) {
        Write-Host "  [OK] $($item.Name) ($($item.IP):5986) accesible" -ForegroundColor Green
    } else {
        Write-Host "  [FALLO] $($item.Name) ($($item.IP):5986) no responde" -ForegroundColor Red
        $allOk = $false
    }
}

if (-not $allOk) {
    exit 1
}

Write-Host "`n[COMPLETADO] Las 5 VMs de GOAD estan listas. Vuelve al chat para lanzar Ansible." -ForegroundColor Green
