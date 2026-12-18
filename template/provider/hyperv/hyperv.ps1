#Requires -Version 5.1
<#
.SYNOPSIS
    Controlador Hyper-V generado por goad.py para la instancia {{ instance_id }} ({{ lab_name }}, {{ ip_range }}.0/24).
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [ValidateSet("install", "start", "stop", "status", "destroy", "snapshot", "reset", "start_vm", "stop_vm", "destroy_vm")]
    [string]$Action,

    [string]$VmName = ""
)

$ErrorActionPreference = "Stop"

$SpecPath = Join-Path $PSScriptRoot "vms.json"
if (-not (Test-Path $SpecPath)) {
    Write-Host "[ERROR] No se encuentra $SpecPath" -ForegroundColor Red
    exit 1
}
$Spec = Get-Content -Path $SpecPath -Raw | ConvertFrom-Json

function Assert-Admin {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        Write-Host "[ERROR] Hyper-V requiere privilegios de Administrador en Windows." -ForegroundColor Red
        Write-Host "Abre tu terminal de WSL o PowerShell como Administrador y vuelve a ejecutar goad.py." -ForegroundColor Yellow
        exit 1
    }
}

function Resolve-TargetVm {
    param([string]$Query)
    $match = $Spec.vms | Where-Object {
        $_.name -ieq $Query -or $_.key -ieq $Query
    } | Select-Object -First 1
    if (-not $match) {
        Write-Host "[ERROR] VM '$Query' no encontrada en esta instancia. Disponibles: $(($Spec.vms | ForEach-Object { $_.key + '/' + $_.name }) -join ', ')" -ForegroundColor Red
        exit 1
    }
    return $match
}

function Resolve-SwitchName {
    param([string]$IpRange)
    $gatewayIP = "$IpRange.1"
    $defaultSw = Get-VMSwitch -Name "GOAD-Switch" -ErrorAction SilentlyContinue
    if ($defaultSw) {
        $adapter = Get-NetAdapter -Name "vEthernet (GOAD-Switch)" -ErrorAction SilentlyContinue
        if ($adapter) {
            $ips = Get-NetIPAddress -InterfaceIndex $adapter.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue
            if (-not $ips -or ($ips | Where-Object { $_.IPAddress -eq $gatewayIP })) {
                return "GOAD-Switch"
            }
            return "GOAD-Switch-$IpRange"
        }
        return "GOAD-Switch"
    }
    return "GOAD-Switch"
}

function Ensure-Network {
    param([string]$SwitchName, [string]$IpRange, [string]$NatSwitch)
    $gatewayIP = "$IpRange.1"
    $subnetCIDR = "$IpRange.0/24"

    if (-not (Get-VMSwitch -Name $NatSwitch -ErrorAction SilentlyContinue)) {
        Write-Host "[ERROR] No existe el switch '$NatSwitch' de Hyper-V." -ForegroundColor Red
        exit 1
    }

    $sw = Get-VMSwitch -Name $SwitchName -ErrorAction SilentlyContinue
    if (-not $sw) {
        New-VMSwitch -Name $SwitchName -SwitchType Internal | Out-Null
        Write-Host "  [+] Switch interno '$SwitchName' creado." -ForegroundColor Green
    } else {
        Write-Host "  [=] Switch interno '$SwitchName' ya existe." -ForegroundColor Gray
    }

    $hostAdapterName = "vEthernet ($SwitchName)"
    $adapter = $null
    for ($i = 0; $i -lt 15; $i++) {
        $adapter = Get-NetAdapter -Name $hostAdapterName -ErrorAction SilentlyContinue
        if ($adapter) { break }
        Start-Sleep -Seconds 1
    }
    if (-not $adapter) {
        Write-Host "[ERROR] No aparecio el adaptador '$hostAdapterName'." -ForegroundColor Red
        exit 1
    }

    $existingIP = Get-NetIPAddress -InterfaceIndex $adapter.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue |
        Where-Object { $_.IPAddress -eq $gatewayIP }
    if (-not $existingIP) {
        Get-NetIPAddress -InterfaceIndex $adapter.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue |
            Remove-NetIPAddress -Confirm:$false -ErrorAction SilentlyContinue
        New-NetIPAddress -InterfaceIndex $adapter.ifIndex -IPAddress $gatewayIP -PrefixLength 24 | Out-Null
        Write-Host "  [+] IP $gatewayIP/24 asignada a '$hostAdapterName'." -ForegroundColor Green
    } else {
        Write-Host "  [=] IP $gatewayIP/24 ya asignada a '$hostAdapterName'." -ForegroundColor Gray
    }

    $existingNats = Get-NetNat -ErrorAction SilentlyContinue
    if (-not $existingNats) {
        New-NetNat -Name "GOAD-NAT" -InternalIPInterfaceAddressPrefix $subnetCIDR | Out-Null
        Write-Host "  [+] NetNat 'GOAD-NAT' ($subnetCIDR) creado." -ForegroundColor Green
    } else {
        Write-Host "  [=] NetNat existente en Windows; las VMs usan '$NatSwitch' para salida a Internet." -ForegroundColor Gray
    }
}

function Invoke-Install {
    Assert-Admin
    $ipRange    = $Spec.ip_range
    $vmRootPath = $Spec.vm_root_path
    $baseVhdx   = $Spec.win2019_base_vhdx
    $natSwitch  = $Spec.nat_switch
    $winRmPath  = $Spec.winrm_script
    $switchName = Resolve-SwitchName -IpRange $ipRange

    Write-Host "`n[1/4] Configurando red Hyper-V ($switchName, $ipRange.0/24)..." -ForegroundColor Cyan
    Ensure-Network -SwitchName $switchName -IpRange $ipRange -NatSwitch $natSwitch

    $winVms   = @($Spec.vms | Where-Object { $_.os -eq "windows" })
    $linuxVms = @($Spec.vms | Where-Object { $_.os -eq "linux" })

    if ($winVms.Count -gt 0) {
        if (-not (Test-Path $baseVhdx)) {
            Write-Host "[ERROR] No se encuentra el disco base Windows: $baseVhdx" -ForegroundColor Red
            exit 1
        }
        if (-not (Test-Path $winRmPath)) {
            Write-Host "[ERROR] No se encuentra $winRmPath" -ForegroundColor Red
            exit 1
        }
        $baseFile = Get-Item $baseVhdx
        if (-not $baseFile.IsReadOnly) { $baseFile.IsReadOnly = $true }
    }

    Write-Host "`n[2/4] Creando e iniciando VMs en Hyper-V..." -ForegroundColor Cyan
    foreach ($vmSpec in $Spec.vms) {
        $name   = $vmSpec.name
        $vmDir  = Join-Path $vmRootPath $name
        $vmVhdx = Join-Path $vmDir "$name.vhdx"
        $memBytes = [int64]$vmSpec.memory_mb * 1MB

        $vm = Get-VM -Name $name -ErrorAction SilentlyContinue
        if (-not $vm) {
            New-Item -ItemType Directory -Force -Path $vmDir | Out-Null
            if ($vmSpec.os -eq "windows") {
                if (-not (Test-Path $vmVhdx)) {
                    New-VHD -ParentPath $baseVhdx -Path $vmVhdx -Differencing | Out-Null
                }
            } else {
                if (-not (Test-Path $vmVhdx)) {
                    Write-Host "[ERROR] Falta el disco Linux $vmVhdx" -ForegroundColor Red
                    exit 1
                }
            }

            $vm = New-VM -Name $name -Generation 1 -MemoryStartupBytes $memBytes -VHDPath $vmVhdx -SwitchName $switchName -Path $vmRootPath
            Set-VM -Name $name -ProcessorCount ([int]$vmSpec.cpus) -StaticMemory -AutomaticCheckpointsEnabled $false
            Set-VMMemory -VMName $name -DynamicMemoryEnabled $false -StartupBytes $memBytes
            Get-VMNetworkAdapter -VMName $name | Set-VMNetworkAdapter -StaticMacAddress $vmSpec.mac_domain
            Add-VMNetworkAdapter -VMName $name -SwitchName $natSwitch -Name "NAT" -StaticMacAddress $vmSpec.mac_nat

            if ($vmSpec.os -eq "windows") {
                $guestSvc = Get-VMIntegrationService -VMName $name | Where-Object { $_.Id -match "6C09BB55-D683-4DA0-8931-C9BF705F6480" }
                if ($guestSvc -and -not $guestSvc.Enabled) {
                    Enable-VMIntegrationService -VMIntegrationService $guestSvc
                }
            } else {
                $seedIso = Join-Path $vmDir "seed.iso"
                if (Test-Path $seedIso) {
                    Set-VMDvdDrive -VMName $name -Path $seedIso
                }
            }
            Write-Host "  [+] VM '$name' creada ($($vmSpec.cpus) vCPU, $($vmSpec.memory_mb) MB RAM estatica, $($vmSpec.ip))." -ForegroundColor Green
        } else {
            Write-Host "  [=] VM '$name' ya existe." -ForegroundColor Gray
            if ($vm.State -eq "Off") {
                Set-VMMemory -VMName $name -DynamicMemoryEnabled $false -StartupBytes $memBytes
            }
        }

        $vm = Get-VM -Name $name
        if ($vm.State -ne "Running") {
            Start-VM -Name $name
            Write-Host "  [+] VM '$name' iniciada." -ForegroundColor Green
        }
    }

    if ($winVms.Count -gt 0) {
        Write-Host "`n[3/4] Configurando NICs por MAC, Internet y WinRM en VMs Windows..." -ForegroundColor Cyan
        $configureScriptContent = Get-Content -Path $winRmPath -Raw
        $credPairs = @(
            @{ User = "vagrant"; Pass = "vagrant" },
            @{ User = "SEVENKINGDOMS\vagrant"; Pass = "vagrant" },
            @{ User = "NORTH\vagrant"; Pass = "vagrant" },
            @{ User = "ESSOS\vagrant"; Pass = "vagrant" }
        )

        foreach ($vmSpec in $winVms) {
            $name = $vmSpec.name
            $vmIP = $vmSpec.ip
            Write-Host "  [*] Esperando a PowerShell Direct en '$name' ($vmIP)..." -ForegroundColor Yellow

            $activeCred = $null
            for ($attempt = 1; $attempt -le 60; $attempt++) {
                foreach ($pair in $credPairs) {
                    $sec = ConvertTo-SecureString $pair.Pass -AsPlainText -Force
                    $c = New-Object System.Management.Automation.PSCredential($pair.User, $sec)
                    try {
                        $ready = Invoke-Command -VMName $name -Credential $c -ScriptBlock { $env:COMPUTERNAME } -ErrorAction Stop
                        if ($ready) { $activeCred = $c; break }
                    } catch {}
                }
                if ($activeCred) { break }
                Start-Sleep -Seconds 10
            }

            if (-not $activeCred) {
                Write-Host "[ERROR] Timeout esperando a PowerShell Direct en '$name'." -ForegroundColor Red
                exit 1
            }

            $domMac = ((Get-VMNetworkAdapter -VMName $name | Where-Object { $_.SwitchName -eq $switchName } | Select-Object -First 1).MacAddress -replace '[-:]', '').ToUpperInvariant()
            $natMac = ((Get-VMNetworkAdapter -VMName $name | Where-Object { $_.SwitchName -eq $natSwitch } | Select-Object -First 1).MacAddress -replace '[-:]', '').ToUpperInvariant()

            $inetOk = Invoke-Command -VMName $name -Credential $activeCred -ArgumentList $vmIP, $domMac, $natMac, $configureScriptContent -ScriptBlock {
                param($TargetIP, $DomMacClean, $NatMacClean, $ScriptBody)
                $ErrorActionPreference = "Stop"

                Get-NetAdapter | Enable-NetAdapter -Confirm:$false -ErrorAction SilentlyContinue
                Start-Sleep -Seconds 2

                $domNic = Get-NetAdapter | Where-Object { ($_.MacAddress -replace '[-:]', '').ToUpperInvariant() -eq $DomMacClean } | Select-Object -First 1
                $natNic = Get-NetAdapter | Where-Object { ($_.MacAddress -replace '[-:]', '').ToUpperInvariant() -eq $NatMacClean } | Select-Object -First 1
                if (-not $domNic) { throw "No se encontro el adaptador de dominio con MAC $DomMacClean" }
                if (-not $natNic) { throw "No se encontro el adaptador NAT con MAC $NatMacClean" }

                if ($domNic.Name -ne "Ethernet" -or $natNic.Name -ne "Ethernet 2") {
                    Rename-NetAdapter -Name $domNic.Name -NewName "GOAD_TMP_DOM"
                    Rename-NetAdapter -Name $natNic.Name -NewName "GOAD_TMP_NAT"
                    Rename-NetAdapter -Name "GOAD_TMP_DOM" -NewName "Ethernet"
                    Rename-NetAdapter -Name "GOAD_TMP_NAT" -NewName "Ethernet 2"
                    $domNic = Get-NetAdapter -Name "Ethernet"
                    $natNic = Get-NetAdapter -Name "Ethernet 2"
                }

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
                Set-DnsClient -InterfaceIndex $natNic.ifIndex -RegisterThisConnectionsAddress $false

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
                Write-Host "  [OK] '$name' ($vmIP): NICs normalizadas, Internet y WinRM listos." -ForegroundColor Green
            } else {
                Write-Host "  [AVISO] '$name' ($vmIP): configurada pero sin verificacion de 1.1.1.1:443." -ForegroundColor Yellow
            }
        }
    }

    Write-Host "`n[4/4] Verificando conectividad WinRM (5986) y SSH (22)..." -ForegroundColor Cyan
    $allOk = $true
    foreach ($vmSpec in $winVms) {
        $res = Test-NetConnection -ComputerName $vmSpec.ip -Port 5986 -WarningAction SilentlyContinue
        if ($res.TcpTestSucceeded) {
            Write-Host "  [OK] $($vmSpec.name) ($($vmSpec.ip):5986)" -ForegroundColor Green
        } else {
            Write-Host "  [FALLO] $($vmSpec.name) ($($vmSpec.ip):5986)" -ForegroundColor Red
            $allOk = $false
        }
    }
    foreach ($vmSpec in $linuxVms) {
        $sshOk = $false
        for ($i = 1; $i -le 36; $i++) {
            $res = Test-NetConnection -ComputerName $vmSpec.ip -Port 22 -WarningAction SilentlyContinue
            if ($res.TcpTestSucceeded) { $sshOk = $true; break }
            Start-Sleep -Seconds 5
        }
        if ($sshOk) {
            Write-Host "  [OK] $($vmSpec.name) ($($vmSpec.ip):22)" -ForegroundColor Green
        } else {
            Write-Host "  [FALLO] $($vmSpec.name) ($($vmSpec.ip):22)" -ForegroundColor Red
            $allOk = $false
        }
    }

    if (-not $allOk) { exit 1 }
    Write-Host "`n[COMPLETADO] VMs Hyper-V listas para aprovisionamiento con Ansible." -ForegroundColor Green
}

switch ($Action) {
    "install" {
        Invoke-Install
    }
    "start" {
        Assert-Admin
        foreach ($vmSpec in $Spec.vms) {
            $vm = Get-VM -Name $vmSpec.name -ErrorAction SilentlyContinue
            if ($vm -and $vm.State -ne "Running") {
                Start-VM -Name $vmSpec.name
                Write-Host "[+] $($vmSpec.name) iniciada." -ForegroundColor Green
            } elseif ($vm) {
                Write-Host "[=] $($vmSpec.name) ya esta en ejecucion." -ForegroundColor Gray
            } else {
                Write-Host "[!] $($vmSpec.name) no existe." -ForegroundColor Yellow
            }
        }
    }
    "stop" {
        Assert-Admin
        foreach ($vmSpec in $Spec.vms) {
            $vm = Get-VM -Name $vmSpec.name -ErrorAction SilentlyContinue
            if ($vm -and $vm.State -ne "Off") {
                Stop-VM -Name $vmSpec.name -Force
                Write-Host "[+] $($vmSpec.name) detenida." -ForegroundColor Green
            }
        }
    }
    "status" {
        Assert-Admin
        $rows = foreach ($vmSpec in $Spec.vms) {
            $vm = Get-VM -Name $vmSpec.name -ErrorAction SilentlyContinue
            [PSCustomObject]@{
                Key      = $vmSpec.key
                Name     = $vmSpec.name
                IP       = $vmSpec.ip
                State    = if ($vm) { $vm.State } else { "NotCreated" }
                MemoryMB = if ($vm) { [math]::Round($vm.MemoryAssigned / 1MB) } else { 0 }
                Uptime   = if ($vm) { $vm.Uptime.ToString("hh\:mm\:ss") } else { "-" }
            }
        }
        $rows | Format-Table -AutoSize
    }
    "snapshot" {
        Assert-Admin
        foreach ($vmSpec in $Spec.vms) {
            $vm = Get-VM -Name $vmSpec.name -ErrorAction SilentlyContinue
            if ($vm) {
                Checkpoint-VM -Name $vmSpec.name -SnapshotName "GOAD-Snapshot"
                Write-Host "[+] Snapshot 'GOAD-Snapshot' creado en $($vmSpec.name)." -ForegroundColor Green
            }
        }
    }
    "reset" {
        Assert-Admin
        foreach ($vmSpec in $Spec.vms) {
            $snap = Get-VMSnapshot -VMName $vmSpec.name -Name "GOAD-Snapshot" -ErrorAction SilentlyContinue | Select-Object -Last 1
            if ($snap) {
                Restore-VMSnapshot -VMSnapshot $snap -Confirm:$false
                Write-Host "[+] $($vmSpec.name) restaurada a 'GOAD-Snapshot'." -ForegroundColor Green
            } else {
                Write-Host "[!] No existe snapshot 'GOAD-Snapshot' en $($vmSpec.name)." -ForegroundColor Yellow
            }
        }
    }
    "destroy" {
        Assert-Admin
        foreach ($vmSpec in $Spec.vms) {
            $vm = Get-VM -Name $vmSpec.name -ErrorAction SilentlyContinue
            if ($vm) {
                if ($vm.State -ne "Off") { Stop-VM -Name $vmSpec.name -TurnOff -Force }
                Remove-VM -Name $vmSpec.name -Force
                Write-Host "[-] VM $($vmSpec.name) eliminada." -ForegroundColor Yellow
            }
            $vmDir = Join-Path $Spec.vm_root_path $vmSpec.name
            if (Test-Path $vmDir) {
                Remove-Item -Path $vmDir -Recurse -Force
                Write-Host "[-] Disco eliminado: $vmDir" -ForegroundColor Yellow
            }
        }
    }
    "start_vm" {
        Assert-Admin
        $target = Resolve-TargetVm -Query $VmName
        Start-VM -Name $target.name
        Write-Host "[+] $($target.name) iniciada." -ForegroundColor Green
    }
    "stop_vm" {
        Assert-Admin
        $target = Resolve-TargetVm -Query $VmName
        Stop-VM -Name $target.name -Force
        Write-Host "[+] $($target.name) detenida." -ForegroundColor Green
    }
    "destroy_vm" {
        Assert-Admin
        $target = Resolve-TargetVm -Query $VmName
        $vm = Get-VM -Name $target.name -ErrorAction SilentlyContinue
        if ($vm) {
            if ($vm.State -ne "Off") { Stop-VM -Name $target.name -TurnOff -Force }
            Remove-VM -Name $target.name -Force
        }
        $vmDir = Join-Path $Spec.vm_root_path $target.name
        if (Test-Path $vmDir) { Remove-Item -Path $vmDir -Recurse -Force }
        Write-Host "[-] $($target.name) eliminada." -ForegroundColor Yellow
    }
}
