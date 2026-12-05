#Requires -Version 5.1
<#
.SYNOPSIS
    Despliega la VM Linux GOAD-LX01 (dragonstone.sevenkingdoms.local, 192.168.57.32) en Hyper-V.
#>

$ErrorActionPreference = "Stop"

# 1. Comprobar privilegios de Administrador
$currentIdentity = [Security.Principal.WindowsIdentity]::GetCurrent()
$principal = New-Object Security.Principal.WindowsPrincipal($currentIdentity)
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Host "[ERROR] Este script debe ejecutarse en PowerShell como Administrador." -ForegroundColor Red
    Write-Host "Abre PowerShell como Administrador y ejecuta:" -ForegroundColor Yellow
    Write-Host "  powershell -ExecutionPolicy Bypass -File D:\GOAD\workspace\goad-hyperv\deploy_lx01.ps1" -ForegroundColor Cyan
    exit 1
}

$SwitchName = "GOAD-Switch"
$VmRootPath = "D:\GOAD\hyperv-vms"
$VmName     = "GOAD-LX01"
$VmDir      = Join-Path $VmRootPath $VmName
$VmVhdx     = Join-Path $VmDir "$VmName.vhdx"
$SeedIso    = Join-Path $VmDir "seed.iso"
$TargetIP   = "192.168.57.32"

if (-not (Test-Path $VmVhdx)) {
    Write-Host "[ERROR] No se encuentra $VmVhdx" -ForegroundColor Red
    exit 1
}
if (-not (Test-Path $SeedIso)) {
    Write-Host "[ERROR] No se encuentra $SeedIso" -ForegroundColor Red
    exit 1
}
if (-not (Get-VMSwitch -Name $SwitchName -ErrorAction SilentlyContinue)) {
    Write-Host "[ERROR] No existe el switch '$SwitchName'." -ForegroundColor Red
    exit 1
}

# Asegurar que DC01 esta encendido (necesario para unir al dominio y registrar DNS)
$dc01 = Get-VM -Name "GOAD-Light-DC01" -ErrorAction SilentlyContinue
if ($dc01 -and $dc01.State -ne "Running") {
    Start-VM -Name "GOAD-Light-DC01"
    Write-Host "  [+] 'GOAD-Light-DC01' iniciada." -ForegroundColor Green
}

# 2. Crear VM GOAD-LX01
Write-Host "`n[1/3] Configurando VM '$VmName' en Hyper-V..." -ForegroundColor Cyan
$vm = Get-VM -Name $VmName -ErrorAction SilentlyContinue
if (-not $vm) {
    $vm = New-VM -Name $VmName -Generation 1 -MemoryStartupBytes 1024MB -VHDPath $VmVhdx -SwitchName $SwitchName -Path $VmRootPath
    Set-VM -Name $VmName -ProcessorCount 1 -DynamicMemory:$false -AutomaticCheckpointsEnabled $false
    Get-VMNetworkAdapter -VMName $VmName | Set-VMNetworkAdapter -StaticMacAddress "00155D570132"
    Add-VMNetworkAdapter -VMName $VmName -SwitchName "Default Switch" -Name "NAT" -StaticMacAddress "00155D570232"
    Set-VMDvdDrive -VMName $VmName -Path $SeedIso
    Write-Host "  [+] VM '$VmName' creada (1 vCPU, 1024 MB RAM, seed.iso montada)." -ForegroundColor Green
} else {
    Write-Host "  [=] VM '$VmName' ya existe." -ForegroundColor Gray
}

# 3. Iniciar VM
Write-Host "`n[2/3] Iniciando '$VmName'..." -ForegroundColor Cyan
$vm = Get-VM -Name $VmName
if ($vm.State -ne "Running") {
    Start-VM -Name $VmName
    Write-Host "  [+] VM '$VmName' iniciada." -ForegroundColor Green
} else {
    Write-Host "  [=] VM '$VmName' ya esta en ejecucion." -ForegroundColor Gray
}

# 4. Esperar a SSH (puerto 22)
Write-Host "`n[3/3] Esperando a SSH en $TargetIP:22 (cloud-init puede tardar ~1-2 min)..." -ForegroundColor Cyan
$sshOk = $false
for ($i = 1; $i -le 36; $i++) {
    $res = Test-NetConnection -ComputerName $TargetIP -Port 22 -WarningAction SilentlyContinue
    if ($res.TcpTestSucceeded) {
        $sshOk = $true
        break
    }
    Start-Sleep -Seconds 5
}

if ($sshOk) {
    Write-Host "`n[COMPLETADO] '$VmName' ($TargetIP) accesible por SSH (puerto 22)." -ForegroundColor Green
    Write-Host "Vuelve al chat para lanzar provision_lx01.sh desde WSL." -ForegroundColor Cyan
} else {
    Write-Host "`n[ERROR] Timeout esperando a $TargetIP:22 tras 3 minutos." -ForegroundColor Red
    exit 1
}
