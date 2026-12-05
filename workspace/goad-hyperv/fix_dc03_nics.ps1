#Requires -Version 5.1
<#
.SYNOPSIS
    Corrige los adaptadores de red en GOAD-DC03 (Ethernet <-> Ethernet 2 intercambiados)
    y reactiva Ethernet 2 en GOAD-Light-DC01.
#>

$ErrorActionPreference = "Stop"

# 1. Comprobar privilegios de Administrador
$currentIdentity = [Security.Principal.WindowsIdentity]::GetCurrent()
$principal = New-Object Security.Principal.WindowsPrincipal($currentIdentity)
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Host "[ERROR] Este script debe ejecutarse en PowerShell como Administrador." -ForegroundColor Red
    Write-Host "Abre PowerShell como Administrador y ejecuta:" -ForegroundColor Yellow
    Write-Host "  powershell -ExecutionPolicy Bypass -File D:\GOAD\workspace\goad-hyperv\fix_dc03_nics.ps1" -ForegroundColor Cyan
    exit 1
}

function Invoke-VMDirect {
    param(
        [string]$VMName,
        [array]$CredList,
        [scriptblock]$ScriptBlock,
        [object[]]$ArgumentList = @()
    )

    $lastErr = $null
    foreach ($pair in $CredList) {
        $sec = ConvertTo-SecureString $pair.Pass -AsPlainText -Force
        $c = New-Object System.Management.Automation.PSCredential($pair.User, $sec)
        try {
            return Invoke-Command -VMName $VMName -Credential $c -ScriptBlock $ScriptBlock -ArgumentList $ArgumentList -ErrorAction Stop
        } catch {
            $lastErr = $_
        }
    }
    throw "No se pudo autenticar por PowerShell Direct en '$VMName': $lastErr"
}

$dc01Creds = @(
    @{ User = "SEVENKINGDOMS\vagrant";       Pass = "vagrant" },
    @{ User = "SEVENKINGDOMS\Administrator"; Pass = "8dCT-DJjgScp" },
    @{ User = "vagrant";                     Pass = "vagrant" }
)

$dc03Creds = @(
    @{ User = "ESSOS\vagrant";       Pass = "vagrant" },
    @{ User = "ESSOS\Administrator"; Pass = "Ufe-bVXSx9rk" },
    @{ User = "vagrant";             Pass = "vagrant" }
)

# 2. Reactivar Ethernet 2 (NAT) en GOAD-Light-DC01
Write-Host "`n[1/3] Reactivando adaptador 'Ethernet 2' en GOAD-Light-DC01..." -ForegroundColor Cyan
Invoke-VMDirect -VMName "GOAD-Light-DC01" -CredList $dc01Creds -ScriptBlock {
    Enable-NetAdapter -Name "Ethernet 2" -Confirm:$false -ErrorAction SilentlyContinue
    Get-NetAdapter | Select-Object Name, Status, MacAddress | Format-Table -AutoSize
}

# 3. Normalizar y reactivar adaptadores en GOAD-DC03
Write-Host "`n[2/3] Corrigiendo adaptadores en GOAD-DC03 (Ethernet=192.168.57.12, Ethernet 2=NAT)..." -ForegroundColor Cyan
$domMac = ((Get-VMNetworkAdapter -VMName "GOAD-DC03" | Where-Object { $_.SwitchName -eq "GOAD-Switch" } | Select-Object -First 1).MacAddress -replace '[-:]', '').ToUpperInvariant()
$natMac = ((Get-VMNetworkAdapter -VMName "GOAD-DC03" | Where-Object { $_.SwitchName -eq "Default Switch" } | Select-Object -First 1).MacAddress -replace '[-:]', '').ToUpperInvariant()

if (-not $domMac -or -not $natMac) {
    Write-Host "[ERROR] No se pudieron obtener las MACs de GOAD-DC03." -ForegroundColor Red
    exit 1
}

Invoke-VMDirect -VMName "GOAD-DC03" -CredList $dc03Creds -ArgumentList @($domMac, $natMac) -ScriptBlock {
    param($DomMacClean, $NatMacClean)
    $ErrorActionPreference = "Stop"

    Get-NetAdapter | Enable-NetAdapter -Confirm:$false -ErrorAction SilentlyContinue
    Start-Sleep -Seconds 3

    $domNic = Get-NetAdapter | Where-Object { ($_.MacAddress -replace '[-:]', '').ToUpperInvariant() -eq $DomMacClean } | Select-Object -First 1
    $natNic = Get-NetAdapter | Where-Object { ($_.MacAddress -replace '[-:]', '').ToUpperInvariant() -eq $NatMacClean } | Select-Object -First 1

    if (-not $domNic -or -not $natNic) {
        throw "No se encontraron ambos adaptadores en GOAD-DC03 (dom=$DomMacClean nat=$NatMacClean)"
    }

    if ($domNic.Name -ne "Ethernet" -or $natNic.Name -ne "Ethernet 2") {
        if ($domNic.Name -ne "GOAD_TMP_DOM") {
            Rename-NetAdapter -Name $domNic.Name -NewName "GOAD_TMP_DOM"
        }
        if ($natNic.Name -ne "GOAD_TMP_NAT") {
            Rename-NetAdapter -Name $natNic.Name -NewName "GOAD_TMP_NAT"
        }
        Rename-NetAdapter -Name "GOAD_TMP_DOM" -NewName "Ethernet"
        Rename-NetAdapter -Name "GOAD_TMP_NAT" -NewName "Ethernet 2"
    }

    Set-DnsClientServerAddress -InterfaceAlias "Ethernet" -ServerAddresses @("192.168.57.12")
    Set-DnsClient -InterfaceAlias "Ethernet" -RegisterThisConnectionsAddress $true
    Set-DnsClientServerAddress -InterfaceAlias "Ethernet 2" -ResetServerAddresses
    Set-DnsClient -InterfaceAlias "Ethernet 2" -RegisterThisConnectionsAddress $false

    Get-NetAdapter | Select-Object Name, Status, MacAddress | Format-Table -AutoSize
    Get-NetIPAddress -AddressFamily IPv4 | Select-Object InterfaceAlias, IPAddress | Format-Table -AutoSize
}

# 4. Verificar TCP 5986 en DC01 y DC03
Write-Host "`n[3/3] Verificando WinRM (TCP 5986) en DC01 y DC03..." -ForegroundColor Cyan
$ok1 = (Test-NetConnection -ComputerName "192.168.57.10" -Port 5986 -WarningAction SilentlyContinue).TcpTestSucceeded
$ok3 = (Test-NetConnection -ComputerName "192.168.57.12" -Port 5986 -WarningAction SilentlyContinue).TcpTestSucceeded
Write-Host "  192.168.57.10 (dc01): $ok1"
Write-Host "  192.168.57.12 (dc03): $ok3"

if (-not ($ok1 -and $ok3)) {
    Write-Host "[ERROR] Alguna VM no respondio en 5986." -ForegroundColor Red
    exit 1
}

Write-Host "`n[COMPLETADO] Adaptadores corregidos. Vuelve al chat para reanudar Ansible desde ad-trusts.yml." -ForegroundColor Green
