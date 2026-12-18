# GOAD Completo + LX01 en Hyper-V (Runbook de Regeneración desde 0)

`hyperv` está integrado como **proveedor nativo en `goad.py`** (soportando `GOAD`, `GOAD-Light`, `GOAD-Mini` y las extensiones `lx01` y `exchange`, con `set_ip_range` dinámico, rutas relativas al proyecto y **descarga automática de las imágenes base** `win2019-base.vhdx` y `ubuntu-22.04-cloudimg.img`).

---

## 0. Instalación en un ordenador nuevo (desde cero absoluto)

Si partes en un **PC Windows nuevo** sin ningún archivo previo de este equipo:

### A. Activar Hyper-V y WSL2 (PowerShell como Administrador + reiniciar)
```powershell
Enable-WindowsOptionalFeature -Online -FeatureName Microsoft-Hyper-V -All -NoRestart
Enable-WindowsOptionalFeature -Online -FeatureName Microsoft-Hyper-V-Management-PowerShell -All -NoRestart
wsl --install -d Ubuntu
```
*(Reinicia Windows cuando termine y crea tu usuario de WSL al primer arranque.)*

### B. Instalar dependencias en WSL y clonar el repo (abre tu terminal de WSL **como Administrador**)
```bash
sudo apt update && sudo apt install -y git python3 python3-venv python3-pip qemu-utils genisoimage sshpass curl tar
git clone https://github.com/M4rdc0re/GOAD.git /mnt/c/GOAD
cd /mnt/c/GOAD
```
*(Puedes clonarlo en `/mnt/c/GOAD`, `/mnt/d/GOAD` o cualquier otra ruta en disco Windows: todas las rutas de `hyperv` se calculan dinámicamente.)*

### C. Preparar el entorno Python/Ansible y verificar requisitos
```bash
./goad.sh -t check -l GOAD -p hyperv
```
La primera vez `./goad.sh` crea automáticamente `~/.goad/.venv`, instala Ansible y sus colecciones Galaxy, y genera `~/.goad/goad.ini` con la sección `[hyperv]` apuntando a tu carpeta del proyecto.

### D. Desplegar GOAD completo + `LX01` desde `goad.py`
```bash
./goad.sh
```
Dentro de la consola interactiva de `goad.py`:
```text
set_lab GOAD
set_provider hyperv
set_ip_range 192.168.57
set_extensions lx01
check
install
```
*(O en una sola línea CLI: `./goad.sh -t install -l GOAD -p hyperv -ip 192.168.57 -m local -e lx01`.)*

Durante `install`, `HypervProvider` se encarga automáticamente de:
1. Descargar y convertir `win2019-base.vhdx` (box oficial `StefanScherer/windows_2019` `2020.02.12` Hyper-V, ~6 GB) si aún no existe en `<proyecto>\hyperv-vms\base\`.
2. Descargar `ubuntu-22.04-cloudimg.img` y generar `GOAD-LX01.vhdx` + `seed.iso` si `lx01` está habilitada.
3. Crear el switch interno, desplegar todas las VMs con RAM estática y 2 NICs normalizadas por MAC, habilitar WinRM/SSH y ejecutar todo el aprovisionamiento de Ansible (incluidos los parches anti-cuelgues de `LX01`).

Comandos de gestión soportados nativamente por `hyperv` en `goad.py`: `check`, `install`, `provide`, `provision_lab`, `install_extension`, `status`, `start`, `stop`, `start_vm <key>`, `stop_vm <key>`, `snapshot`, `reset`, `destroy`, `delete`.

> **Nota sobre discos base:** la carpeta `hyperv-vms/` está excluida de Git por tamaño (`.vhdx`/`.img`/`.iso`). En un equipo nuevo se descargan automáticamente en el primer `install` (o puedes copiar `win2019-base.vhdx` manualmente en `<proyecto>\hyperv-vms\base\` para ahorrar la descarga).

---

## 1. Topología del laboratorio (ejemplo con `192.168.57.0/24`)

- **Switch interno:** `GOAD-Switch` (si ya existe en otra subred, `goad.py` crea `GOAD-Switch-<ip_range>`; gateway en host Windows: `<ip_range>.1/24`)
- **Switch de salida a Internet:** `Default Switch` (2ª NIC NAT en todas las VMs)

| VM Hyper-V | Hostname / Dominio | IP interna (`Ethernet` / `eth0`) | Recursos | Rol |
|---|---|---|---|---|
| `GOAD-DC01` | `kingslanding.sevenkingdoms.local` | `<ip_range>.10` | 2 vCPU, 3000 MB | DC raíz + ADCS + DNS |
| `GOAD-DC02` | `winterfell.north.sevenkingdoms.local` | `<ip_range>.11` | 2 vCPU, 3000 MB | DC subdominio `north` |
| `GOAD-DC03` | `meereen.essos.local` | `<ip_range>.12` | 2 vCPU, 3000 MB | DC bosque `essos.local` + trust |
| `GOAD-SRV02` | `castelblack.north.sevenkingdoms.local` | `<ip_range>.22` | 2 vCPU, 6000 MB | IIS + MSSQL + WebDAV |
| `GOAD-SRV03` | `braavos.essos.local` | `<ip_range>.23` | 2 vCPU, 5000 MB | ADCS + MSSQL + WebDAV |
| `GOAD-LX01` | `dragonstone.sevenkingdoms.local` | `<ip_range>.32` | 2 vCPU, 1024 MB + 1 GB swap | Ubuntu 22.04 unido a AD |

*(Las MACs de dominio y NAT se asignan de forma determinista con prefijo Hyper-V `00:15:5d`: en `goad.py` derivadas en hexadecimal del 3.º y 4.º octeto del rango elegido, p. ej. `00:15:5d:39:01:0a` / `00:15:5d:39:02:0a` para `192.168.57.10`; en `deploy_goad_full.ps1` fijas para `192.168.57`.)*

---

## 2. Requisitos previos

Para completar la instalación desde cero sin errores necesitas:

1. **Hardware recomendado en el host:**
   - **RAM:** 24–32 GB para **GOAD completo + `LX01`** (las 6 VMs reservan **21 GB de RAM estática**: 3+3+3+6+5+1 GB; `GOAD-Light` requiere ~12 GB; añadir `exchange` suma 8–12 GB extra).
   - **Disco libre:** >= 100–120 GB en la unidad de `hyperv-vms/` (~17 GB del disco base `win2019-base.vhdx` + discos diferenciales + checkpoints).
   - **CPU:** virtualización por hardware activada en BIOS/UEFI (VT-x / AMD-V).
2. **Windows y Hyper-V:**
   - Windows 10/11 Pro, Enterprise o Education con la característica **Hyper-V** y **Herramientas de administración de Hyper-V (módulo PowerShell)** habilitadas, además del switch **`Default Switch`** activo.
   - **Privilegios de Administrador:** abrir la terminal de **WSL** (para `goad.py`) o **PowerShell** como Administrador para crear switches, VMs y usar PowerShell Direct.
   - **Conexión a Internet** durante el despliegue (descarga de dependencias de GOAD, `apt` en `LX01` y activación de la evaluación de 180 días de Windows Server).
3. **Imágenes base en `<proyecto>\hyperv-vms\base\` (descarga automática):**
   - `win2019-base.vhdx`: si no existe, `HypervProvider` la descarga y convierte automáticamente desde `StefanScherer/windows_2019` (`2020.02.12`, Hyper-V) al ejecutar `install` (en modo standalone puedes prepararla con `bash workspace/goad-hyperv/prepare_win2019_base.sh`).
   - `ubuntu-22.04-cloudimg.img` *(solo para `lx01`)*: si falta, tanto `HypervProvider` como `prepare_lx01_media.sh` la descargan automáticamente.
   - *(Puedes personalizar las rutas o `win2019_box_url` en la sección `[hyperv]` de `~/.goad/goad.ini`.)*
4. **WSL2 (Kali o Ubuntu) con utilidades y entorno Ansible:**
   - Paquetes del sistema en WSL:
     ```bash
     sudo apt update && sudo apt install -y python3 python3-venv python3-pip qemu-utils genisoimage sshpass curl
     ```
   - Entorno virtual `~/.goad/.venv` con Ansible y las colecciones (`ansible.windows`, `community.general`, `community.windows`): se instala automáticamente al ejecutar `./goad.sh` por primera vez desde la raíz del repositorio:
     ```bash
     cd <ruta-repo-GOAD>
     ./goad.sh -t check -l GOAD -p hyperv
     ```

---

## 3. Alternativa standalone (sin `goad.py`, usando scripts directos en `192.168.57.0/24`)

Si prefieres lanzar el despliegue paso a paso sin usar la consola de `goad.py`:

### Paso 0 (solo si quieres destruir las VMs anteriores y empezar limpio)
En **PowerShell como Administrador** (desde la raíz del repositorio, sustituyendo `$GoadRoot` si usas otra ruta):
```powershell
$GoadRoot = (Get-Location).Path
$vms = @("GOAD-DC01","GOAD-DC02","GOAD-DC03","GOAD-SRV02","GOAD-SRV03","GOAD-LX01","GOAD-Light-DC01","GOAD-Light-DC02","GOAD-Light-SRV02")
foreach ($v in $vms) {
    if (Get-VM -Name $v -ErrorAction SilentlyContinue) {
        Stop-VM -Name $v -TurnOff -Force -ErrorAction SilentlyContinue
        Remove-VM -Name $v -Force
    }
    Remove-Item -Path "$GoadRoot\hyperv-vms\$v" -Recurse -Force -ErrorAction SilentlyContinue
}
```
*(No borra `<proyecto>\hyperv-vms\base\`.)*

### Paso 1: Preparar imágenes base y `seed.iso` (en WSL, desde la raíz del repo)
```bash
# Descarga y convierte win2019-base.vhdx si no existe todavia:
bash workspace/goad-hyperv/prepare_win2019_base.sh

# Genera GOAD-LX01.vhdx y seed.iso (usa --force-disk para regenerar el disco):
bash workspace/goad-hyperv/prepare_lx01_media.sh
```

### Paso 2: Crear y configurar las 6 VMs en Hyper-V (PowerShell como Administrador, desde la raíz del repo)
```powershell
powershell -ExecutionPolicy Bypass -File .\workspace\goad-hyperv\deploy_goad_full.ps1 -TakePreProvisionCheckpoint
```
Este único script:
- Configura `GOAD-Switch` (`192.168.57.1/24`).
- Crea las 5 VMs Windows (con discos diferenciales desde `win2019-base.vhdx`) y `GOAD-LX01` con RAM estática y 2 NICs cada una.
- Normaliza por MAC las NICs Windows (`Ethernet` = dominio, `Ethernet 2` = NAT sin registro DNS), habilita WinRM y valida salida a Internet.
- Verifica TCP `5986` en las 5 VMs Windows y TCP `22` en `GOAD-LX01`.
- Si pasas `-TakePreProvisionCheckpoint`, toma un checkpoint `GOAD-PreProvision` limpio antes de Ansible.

### Paso 3: Aprovisionar las 5 VMs Windows con Ansible (en WSL, desde la raíz del repo)
```bash
bash workspace/goad-hyperv/provision.sh
```
Si algún playbook falla puntualmente, puedes reanudar exactamente desde ese playbook:
```bash
bash workspace/goad-hyperv/provision.sh ad-trusts.yml
```

### Paso 4: Unir y optimizar `GOAD-LX01` (en WSL, desde la raíz del repo)
```bash
bash workspace/goad-hyperv/provision_lx01.sh
```
Ejecuta `extensions/lx01/ansible/install.yml` (que ya incluye los parches de Kerberos, SSSD, DNS/hosts, keepalive SSH y swap) y verifica el estado final con `fix_lx01_post_provision.sh`.

*(También puedes re-ejecutar `bash workspace/goad-hyperv/fix_lx01_post_provision.sh` de forma independiente en cualquier momento.)*

### Paso 5 (recomendado): Tomar checkpoint limpio final
En **PowerShell como Administrador**, una vez verificado el laboratorio:
```powershell
$vms = @("GOAD-DC01","GOAD-DC02","GOAD-DC03","GOAD-SRV02","GOAD-SRV03","GOAD-LX01")
$vms | ForEach-Object { Checkpoint-VM -Name $_ -SnapshotName "GOAD-Clean" }
```

---

## 4. Fallos detectados y cómo quedaron resueltos

| # | Fallo detectado | Causa raíz | Solución integrada |
|---|---|---|---|
| 1 | **VMs sin salida a Internet al crear `GOAD-NAT`** | Windows solo permite un objeto `NetNat` activo simultáneamente (ya existía otro en el host). | `template/provider/hyperv/hyperv.ps1` (`goad.py`) y `deploy_goad_full.ps1` añaden una 2ª NIC (`Default Switch`) a todas las VMs desde su creación y eliminan el gateway por defecto de `Ethernet`. |
| 2 | **NICs intercambiadas (`Ethernet` ↔ `Ethernet 2`) en DC03 e IPs NAT en AD DNS** | Windows asignaba nombres arbitrarios al detectar 2 NICs y registraba la IP `172.x` de `Default Switch` en DNS, rompiendo `ad-trusts.yml` (`data.yml` detecta los nombres con `run_once` en `dc01`). | `template/provider/hyperv/hyperv.ps1` y `deploy_goad_full.ps1` identifican cada NIC por MAC exacta, la renombran a `Ethernet` (dominio) y `Ethernet 2` (NAT), y fijan `RegisterThisConnectionsAddress = $false` en `Ethernet 2`. |
| 3 | **Cuelgues de SSH de 31 s a 92 s en `LX01`** | DC01 carece de zona inversa y tarda ~4,5 s en devolver `SERVFAIL` a cada PTR; `/etc/resolv.conf` tenía el DNS duplicado (`netplan` + `resolved.conf`); `cloud-init` (`manage_etc_hosts: true`) borraba `/etc/hosts` al reiniciar; cada 15 min SSSD (`sssd_be`, monohilo) ejecutaba 2 `getnameinfo()` síncronos en `SASL: GSSAPI client step 1` bloqueando toda autenticación SSH ~31–92 s. | Las plantillas `cloud-init` (`extensions/lx01/providers/hyperv/cloudinit/` y `lx01-cloudinit/`) fijan `manage_etc_hosts: false`, `use-dns: false` en `nat0` y pre-siembran `/etc/hosts`. Tanto `extensions/lx01/ansible/install.yml` (flujo `goad.py`) como `fix_lx01_post_provision.sh` configuran `rdns = false`, `dns_canonicalize_hostname = false` y `udp_preference_limit = 0` en `/etc/krb5.conf`; `ldap_sasl_canonicalize = false`, `dyndns_update = False`, `ad_gpo_access_control = permissive` y `timeout = 30` en `/etc/sssd/sssd.conf`; persisten los DCs en `/etc/hosts` y `hosts.debian.tmpl`; y eliminan el `DNS=` duplicado en `/etc/systemd/resolved.conf`. |
| 4 | **Errores continuos de sockets SSSD en `journalctl`** | `sssd.conf` definía `services = nss, pam` mientras `systemd` intentaba activar por socket `sssd-pam.socket`, `sssd-pam-priv.socket` y `sssd-nss.socket`. | `extensions/lx01/ansible/install.yml` y `fix_lx01_post_provision.sh` deshabilitan y resetean esos 3 sockets. |
| 5 | **Ballooning agresivo a ~509 MB sin swap en `LX01`** | Dynamic Memory de Hyper-V reducía la RAM de `LX01` al mínimo (512 MB) con 0 swap (`hv_balloon: Balloon floor reached`). | `template/provider/hyperv/hyperv.ps1` y `deploy_goad_full.ps1` fijan RAM estática (1024 MB con `-StaticMemory` y `Set-VMMemory -DynamicMemoryEnabled $false`) y 2 vCPU; `user-data`, `install.yml` y `fix_lx01_post_provision.sh` crean `/swapfile` de 1 GB con `vm.swappiness=10`. |
| 6 | **Cortes/cuelgues en sesiones SSH inactivas** | `ClientAliveInterval` estaba a `0` en `sshd_config`. | `user-data`, `install.yml` y `fix_lx01_post_provision.sh` crean `/etc/ssh/sshd_config.d/99-keepalive.conf` con `ClientAliveInterval 60` y `ClientAliveCountMax 3`. |

---

## 5. Resumen de ficheros

- **Flujo principal recomendado (`goad.py` nativo):**
  - `goad/provider/hyperv/hyperv.py` — Proveedor nativo `HypervProvider` (auto-descarga de `win2019-base.vhdx` y Ubuntu 22.04, gestión completa de VMs).
  - `template/provider/hyperv/hyperv.ps1` — Controlador PowerShell Hyper-V parametrizado por instancia (`install`, `start`, `stop`, `status`, `snapshot`, `reset`, `destroy`).
  - `ad/{GOAD,GOAD-Light,GOAD-Mini}/providers/hyperv/` — Definiciones `vms.json` e `inventory` dinámicos.
  - `extensions/lx01/providers/hyperv/` y `extensions/lx01/ansible/install.yml` — Plantillas `cloud-init` dinámicas y parches anti-cuelgues integrados en Ansible.
  - `extensions/exchange/providers/hyperv/vms.json` — Soporte Hyper-V para la extensión `exchange`.
- **Flujo alternativo standalone (`workspace/goad-hyperv/`):**
  - `deploy_goad_full.ps1` — Despliegue Hyper-V unificado de las 6 VMs (`192.168.57.0/24`).
  - `prepare_win2019_base.sh` — Descarga y convierte `win2019-base.vhdx` desde cero.
  - `prepare_lx01_media.sh` — Genera `GOAD-LX01.vhdx` y `seed.iso`.
  - `provision.sh` — Aprovisiona las 5 VMs Windows con Ansible.
  - `provision_lx01.sh` — Aprovisiona `GOAD-LX01` con Ansible y verifica `fix_lx01_post_provision.sh`.
  - `fix_lx01_post_provision.sh` — Parches idempotentes de Kerberos/SSSD/DNS/SSH/swap para `LX01`.
  - `inventory`, `lx01_inventory` y `lx01-cloudinit/` — Inventarios y plantillas cloud-init para `192.168.57.0/24`.
- **Scripts históricos (mantenidos solo como referencia):**
  - `deploy_goad_expand.ps1`, `deploy_lx01.ps1`, `fix_dc03_nics.ps1` (ya absorbidos por `hyperv.ps1` y `deploy_goad_full.ps1`).

---

## 6. Licencias de evaluación de Windows (180 días y `slmgr /rearm`)

- **Al regenerar desde 0:** `<proyecto>\hyperv-vms\base\win2019-base.vhdx` está marcada como solo lectura y fue preparada con Sysprep (`<SkipRearm>0</SkipRearm>`). Cada vez que despliegas VMs nuevas con discos diferenciales y salida a Internet por `Default Switch`, Windows Server 2019 Evaluation activa automáticamente un periodo limpio de **180 días** con **5 rearms** disponibles.
- **Extender 180 días sin regenerar el laboratorio (hasta 5 veces más, ~3 años en total):**

  Desde la raíz del repo en WSL (sustituye `INV` por `workspace/<instance_id>/inventory` si desplegaste con `goad.py`, o `workspace/goad-hyperv/inventory` si usaste el flujo standalone):

  Comprobar días y rearms restantes:
  ```bash
  source ~/.goad/.venv/bin/activate
  INV="workspace/<instance_id>/inventory"   # o workspace/goad-hyperv/inventory
  ansible -i ad/GOAD/data/inventory -i "$INV" -i globalsettings.ini domain -m ansible.windows.win_shell -a "cscript //nologo C:\Windows\System32\slmgr.vbs /dli"
  ```

  Renovar otros 180 días y reiniciar las 5 VMs Windows:
  ```bash
  source ~/.goad/.venv/bin/activate
  INV="workspace/<instance_id>/inventory"   # o workspace/goad-hyperv/inventory
  ansible -i ad/GOAD/data/inventory -i "$INV" -i globalsettings.ini domain -m ansible.windows.win_shell -a "slmgr /rearm"
  ansible -i ad/GOAD/data/inventory -i "$INV" -i globalsettings.ini domain -m ansible.windows.win_reboot
  ```
