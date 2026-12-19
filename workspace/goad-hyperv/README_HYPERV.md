# GOAD Full + LX01 on Hyper-V (From-Scratch Deployment Guide)

`hyperv` is integrated as a **native provider in `goad.py`** (supporting `GOAD`, `GOAD-Light`, `GOAD-Mini`, and the `lx01` and `exchange` extensions, with dynamic `set_ip_range`, project-relative paths, and **automatic download of base images** `win2019-base.vhdx` and `ubuntu-22.04-cloudimg.img`).

---

## 0. Fresh PC Setup (From Absolute Scratch)

If you are starting on a **brand-new Windows machine** with no pre-existing files:

### A. Enable Hyper-V and WSL2 (PowerShell as Administrator + reboot)
```powershell
Enable-WindowsOptionalFeature -Online -FeatureName Microsoft-Hyper-V -All -NoRestart
Enable-WindowsOptionalFeature -Online -FeatureName Microsoft-Hyper-V-Management-PowerShell -All -NoRestart
wsl --install -d Ubuntu
```
*(Reboot Windows when finished and create your WSL user on first launch.)*

### B. Install WSL dependencies and clone the repository (open WSL **as Administrator**)
```bash
sudo apt update && sudo apt install -y git python3 python3-venv python3-pip qemu-utils genisoimage sshpass curl tar
git clone https://github.com/M4rdc0re/GOAD.git /mnt/c/GOAD
cd /mnt/c/GOAD
```
*(You can clone it to `/mnt/c/GOAD`, `/mnt/d/GOAD`, or any other Windows drive path — all `hyperv` paths are resolved dynamically.)*

### C. Bootstrap Python/Ansible environment and run prerequisite checks
```bash
./goad.sh -t check -l GOAD -p hyperv
```
On first run, `./goad.sh` automatically creates `~/.goad/.venv`, installs Ansible and required Galaxy collections, and generates `~/.goad/goad.ini` with the `[hyperv]` section pointing to your project directory.

### D. Deploy full GOAD + `LX01` via `goad.py`
```bash
./goad.sh
```
Inside the interactive `goad.py` console:
```text
set_lab GOAD
set_provider hyperv
set_ip_range 192.168.57
set_extensions lx01
check
install
```
*(Or in a single CLI command: `./goad.sh -t install -l GOAD -p hyperv -ip 192.168.57 -m local -e lx01`.)*

During `install`, `HypervProvider` automatically:
1. Downloads and converts `win2019-base.vhdx` (official `StefanScherer/windows_2019` `2020.02.12` Hyper-V box, ~6 GB) if it does not yet exist in `<project>\hyperv-vms\base\`.
2. Downloads `ubuntu-22.04-cloudimg.img` and builds `GOAD-LX01.vhdx` + `seed.iso` when `lx01` is enabled.
3. Creates the internal switch, deploys all VMs with static RAM and 2 MAC-normalized NICs, configures WinRM/SSH, and runs all Ansible playbooks (including the anti-hang fixes on `LX01`).
4. Automatically removes the Internet/NAT (`Default Switch`) network adapter from all VMs once provisioning (and all enabled extensions) finishes, isolating the vulnerable lab on the internal Hyper-V switch *(set `remove_nat_after_install = false` under `[hyperv]` in `~/.goad/goad.ini` to keep Internet access)*.

Lifecycle commands natively supported by `hyperv` in `goad.py`: `check`, `install`, `provide`, `provision_lab`, `install_extension`, `status`, `start`, `stop`, `start_vm <key>`, `stop_vm <key>`, `snapshot`, `reset`, `remove_nat`, `destroy`, `delete`.

> **Note on base disks:** `hyperv-vms/` is excluded from Git due to file size (`.vhdx`/`.img`/`.iso`). On a new machine they are downloaded automatically during the first `install` (or you can copy `win2019-base.vhdx` manually into `<project>\hyperv-vms\base\` to skip downloading).

---

## 1. Lab Topology (example with `192.168.57.0/24`)

- **Internal switch:** `GOAD-Switch` (if already bound to another subnet, `goad.py` creates `GOAD-Switch-<ip_range>`; host gateway: `<ip_range>.1/24`)
- **Internet switch:** `Default Switch` (2nd NAT NIC on all VMs)

| Hyper-V VM | Hostname / Domain | Internal IP (`Ethernet` / `eth0`) | Resources | Role |
|---|---|---|---|---|
| `GOAD-DC01` | `kingslanding.sevenkingdoms.local` | `<ip_range>.10` | 2 vCPU, 3000 MB | Root DC + ADCS + DNS |
| `GOAD-DC02` | `winterfell.north.sevenkingdoms.local` | `<ip_range>.11` | 2 vCPU, 3000 MB | Child domain DC (`north`) |
| `GOAD-DC03` | `meereen.essos.local` | `<ip_range>.12` | 2 vCPU, 3000 MB | Second forest DC (`essos.local`) + trust |
| `GOAD-SRV02` | `castelblack.north.sevenkingdoms.local` | `<ip_range>.22` | 2 vCPU, 6000 MB | IIS + MSSQL + WebDAV |
| `GOAD-SRV03` | `braavos.essos.local` | `<ip_range>.23` | 2 vCPU, 5000 MB | ADCS + MSSQL + WebDAV |
| `GOAD-LX01` | `dragonstone.sevenkingdoms.local` | `<ip_range>.32` | 2 vCPU, 1024 MB + 1 GB swap | Ubuntu 22.04 domain-joined Linux |

*(Domain and NAT MAC addresses are deterministically assigned using Hyper-V's `00:15:5d` OUI: in `goad.py` derived in hex from the 3rd and 4th octets of the chosen IP range, e.g., `00:15:5d:39:01:0a` / `00:15:5d:39:02:0a` for `192.168.57.10`; in `deploy_goad_full.ps1` static for `192.168.57`.)*

---

## 2. Prerequisites

To complete a clean installation from scratch:

1. **Recommended host hardware:**
   - **RAM:** 24–32 GB for **full GOAD + `LX01`** (the 6 VMs reserve **21 GB static RAM**: 3+3+3+6+5+1 GB; `GOAD-Light` requires ~12 GB; adding `exchange` requires an extra 8–12 GB).
   - **Free disk space:** >= 100–120 GB on the drive holding `hyperv-vms/` (~17 GB for `win2019-base.vhdx` + differencing disks + checkpoints).
   - **CPU:** hardware virtualization enabled in BIOS/UEFI (VT-x / AMD-V).
2. **Windows and Hyper-V:**
   - Windows 10/11 Pro, Enterprise, or Education with **Hyper-V**, **Hyper-V Management PowerShell module**, and **`Default Switch`** enabled.
   - **Administrator privileges:** open your **WSL** (for `goad.py`) or **PowerShell** terminal as Administrator so Hyper-V cmdlets and PowerShell Direct work.
   - **Internet access** during deployment (GOAD downloads, `apt` on `LX01`, and Windows Server 180-day evaluation activation).
3. **Base images in `<project>\hyperv-vms\base\` (auto-downloaded):**
   - `win2019-base.vhdx`: if missing, `HypervProvider` automatically downloads and converts `StefanScherer/windows_2019` (`2020.02.12`, Hyper-V) during `install` (for standalone mode, run `bash workspace/goad-hyperv/prepare_win2019_base.sh`).
   - `ubuntu-22.04-cloudimg.img` *(only needed for `lx01`)*: automatically downloaded by both `HypervProvider` and `prepare_lx01_media.sh`.
   - *(Paths and `win2019_box_url` can be customized under the `[hyperv]` section in `~/.goad/goad.ini`.)*
4. **WSL2 (Ubuntu or Kali) tools and Ansible environment:**
   - System packages in WSL:
     ```bash
     sudo apt update && sudo apt install -y python3 python3-venv python3-pip qemu-utils genisoimage sshpass curl tar
     ```
   - `~/.goad/.venv` virtual environment with Ansible and Galaxy collections (`ansible.windows`, `community.general`, `community.windows`) — created automatically on the first `./goad.sh` invocation:
     ```bash
     cd <goad-repo-path>
     ./goad.sh -t check -l GOAD -p hyperv
     ```

---

## 3. Standalone Alternative (Without `goad.py`, Fixed `192.168.57.0/24`)

If you prefer running the deployment step by step without the `goad.py` console:

### Step 0 (only if wiping previous VMs for a clean rebuild)
In **PowerShell as Administrator** (from the repository root):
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
*(Preserves `<project>\hyperv-vms\base\`.)*

### Step 1: Prepare base images and `seed.iso` (in WSL, from repository root)
```bash
# Download and convert win2019-base.vhdx if not present yet:
bash workspace/goad-hyperv/prepare_win2019_base.sh

# Build GOAD-LX01.vhdx and seed.iso (pass --force-disk to recreate the VHDX):
bash workspace/goad-hyperv/prepare_lx01_media.sh
```

### Step 2: Create and configure all 6 VMs in Hyper-V (PowerShell as Administrator, from repository root)
```powershell
powershell -ExecutionPolicy Bypass -File .\workspace\goad-hyperv\deploy_goad_full.ps1 -TakePreProvisionCheckpoint
```
This single script:
- Configures `GOAD-Switch` (`192.168.57.1/24`).
- Creates all 5 Windows VMs (differencing disks from `win2019-base.vhdx`) and `GOAD-LX01` with static RAM and 2 NICs each.
- Normalizes Windows NICs by MAC (`Ethernet` = domain, `Ethernet 2` = NAT with DNS registration disabled), enables WinRM, and checks Internet access.
- Verifies TCP `5986` on all 5 Windows VMs and TCP `22` on `GOAD-LX01`.
- With `-TakePreProvisionCheckpoint`, takes a clean `GOAD-PreProvision` checkpoint before Ansible runs.

### Step 3: Provision the 5 Windows VMs with Ansible (in WSL, from repository root)
```bash
bash workspace/goad-hyperv/provision.sh
```
To resume from a specific playbook if needed:
```bash
bash workspace/goad-hyperv/provision.sh ad-trusts.yml
```

### Step 4: Join and optimize `GOAD-LX01` (in WSL, from repository root)
```bash
bash workspace/goad-hyperv/provision_lx01.sh
```
Runs `extensions/lx01/ansible/install.yml` (which includes the Kerberos, SSSD, DNS/hosts, SSH keepalive, and swap fixes) and verifies the final state with `fix_lx01_post_provision.sh`.

*(You can also re-run `bash workspace/goad-hyperv/fix_lx01_post_provision.sh` standalone at any time.)*

### Step 5 (recommended): Take a clean final checkpoint
In **PowerShell as Administrator**, once the lab is verified:
```powershell
$vms = @("GOAD-DC01","GOAD-DC02","GOAD-DC03","GOAD-SRV02","GOAD-SRV03","GOAD-LX01")
$vms | ForEach-Object { Checkpoint-VM -Name $_ -SnapshotName "GOAD-Clean" }
```

---

## 4. Known Issues Encountered & Integrated Fixes

| # | Issue | Root Cause | Integrated Fix |
|---|---|---|---|
| 1 | **VMs had no Internet access when creating `GOAD-NAT`** | Windows allows only a single active `NetNat` object per host. | `template/provider/hyperv/hyperv.ps1` (`goad.py`) and `deploy_goad_full.ps1` attach a 2nd NIC (`Default Switch`) from initial VM creation and remove any default gateway from `Ethernet`. |
| 2 | **Swapped NIC names (`Ethernet` ↔ `Ethernet 2`) on DC03 and NAT IPs in AD DNS** | Windows assigned arbitrary adapter names and registered `172.x` NAT IPs in AD DNS, breaking `ad-trusts.yml` (`data.yml` detects adapter names with `run_once` on `dc01`). | `template/provider/hyperv/hyperv.ps1` and `deploy_goad_full.ps1` match each NIC by exact MAC, rename them to `Ethernet` (domain) and `Ethernet 2` (NAT), and set `RegisterThisConnectionsAddress = $false` on `Ethernet 2`. |
| 3 | **31s–92s SSH authentication hangs on `LX01`** | DC01 lacks a reverse DNS zone and takes ~4.5s to return `SERVFAIL` per PTR query; `/etc/resolv.conf` had duplicate DC DNS (`netplan` + `resolved.conf`); `cloud-init` (`manage_etc_hosts: true`) wiped `/etc/hosts` on reboot; every 15 min single-threaded `sssd_be` ran 2 synchronous `getnameinfo()` calls in `SASL: GSSAPI client step 1`, freezing all SSH logins for 31–92s. | `cloud-init` templates (`extensions/lx01/providers/hyperv/cloudinit/` and `lx01-cloudinit/`) set `manage_etc_hosts: false`, `use-dns: false` on `nat0`, and pre-seed `/etc/hosts`. Both `extensions/lx01/ansible/install.yml` (`goad.py`) and `fix_lx01_post_provision.sh` set `rdns = false`, `dns_canonicalize_hostname = false`, `udp_preference_limit = 0` in `/etc/krb5.conf`; `ldap_sasl_canonicalize = false`, `dyndns_update = False`, `ad_gpo_access_control = permissive`, `timeout = 30` in `/etc/sssd/sssd.conf`; persist DC entries in `/etc/hosts` and `hosts.debian.tmpl`; and deduplicate `DNS=` in `/etc/systemd/resolved.conf`. |
| 4 | **Repeated SSSD socket-activation errors in `journalctl`** | `sssd.conf` declared `services = nss, pam` while `systemd` tried to socket-activate `sssd-pam.socket`, `sssd-pam-priv.socket`, and `sssd-nss.socket`. | `extensions/lx01/ansible/install.yml` and `fix_lx01_post_provision.sh` disable and reset those 3 sockets. |
| 5 | **Aggressive Hyper-V ballooning down to ~509 MB with 0 swap on `LX01`** | Dynamic Memory shrank `LX01` RAM to its floor (`hv_balloon: Balloon floor reached`). | `template/provider/hyperv/hyperv.ps1` and `deploy_goad_full.ps1` enforce static RAM (1024 MB via `-StaticMemory` + `Set-VMMemory -DynamicMemoryEnabled $false`) and 2 vCPU; `user-data`, `install.yml`, and `fix_lx01_post_provision.sh` configure a 1 GB `/swapfile` with `vm.swappiness=10`. |
| 6 | **Idle SSH session drops/freezes** | `ClientAliveInterval` defaulted to `0` in `sshd_config`. | `user-data`, `install.yml`, and `fix_lx01_post_provision.sh` drop `/etc/ssh/sshd_config.d/99-keepalive.conf` with `ClientAliveInterval 60` and `ClientAliveCountMax 3`. |

---

## 5. File Overview

- **Primary recommended flow (native `goad.py`):**
  - `goad/provider/hyperv/hyperv.py` — Native `HypervProvider` (auto-downloads `win2019-base.vhdx` and Ubuntu 22.04, full VM lifecycle).
  - `template/provider/hyperv/hyperv.ps1` — Parameterized Hyper-V PowerShell controller (`install`, `start`, `stop`, `status`, `snapshot`, `reset`, `destroy`).
  - `ad/{GOAD,GOAD-Light,GOAD-Mini}/providers/hyperv/` — Dynamic `vms.json` and `inventory` templates.
  - `extensions/lx01/providers/hyperv/` and `extensions/lx01/ansible/install.yml` — Dynamic `cloud-init` templates and Ansible-integrated anti-hang fixes.
  - `extensions/exchange/providers/hyperv/vms.json` — Hyper-V support for the `exchange` extension.
- **Standalone alternative (`workspace/goad-hyperv/`):**
  - `deploy_goad_full.ps1` — Unified Hyper-V deployment for all 6 VMs (`192.168.57.0/24`).
  - `prepare_win2019_base.sh` — Downloads and converts `win2019-base.vhdx` from scratch.
  - `prepare_lx01_media.sh` — Builds `GOAD-LX01.vhdx` and `seed.iso`.
  - `provision.sh` — Provisions all 5 Windows VMs with Ansible.
  - `provision_lx01.sh` — Provisions `GOAD-LX01` with Ansible and verifies `fix_lx01_post_provision.sh`.
  - `fix_lx01_post_provision.sh` — Idempotent Kerberos/SSSD/DNS/SSH/swap fix script for `LX01`.
  - `inventory`, `lx01_inventory`, and `lx01-cloudinit/` — Inventories and cloud-init templates for `192.168.57.0/24`.
- **Legacy scripts (kept for reference only):**
  - `deploy_goad_expand.ps1`, `deploy_lx01.ps1`, `fix_dc03_nics.ps1` (superseded by `hyperv.ps1` and `deploy_goad_full.ps1`).

---

## 6. Windows Evaluation Licenses (180 Days & `slmgr /rearm`)

- **On a fresh rebuild:** `<project>\hyperv-vms\base\win2019-base.vhdx` is kept read-only and was sysprepped with `<SkipRearm>0</SkipRearm>`. Every time you deploy fresh VMs using differencing disks with Internet access via `Default Switch`, Windows Server 2019 Evaluation automatically activates a fresh **180-day** period with **5 rearms** remaining.
- **Extend by another 180 days without rebuilding (up to 5 additional times, ~3 years total):**

  From the repository root in WSL (set `INV` to `workspace/<instance_id>/inventory` for `goad.py` instances, or `workspace/goad-hyperv/inventory` for standalone):

  Check remaining days and rearm count:
  ```bash
  source ~/.goad/.venv/bin/activate
  INV="workspace/<instance_id>/inventory"   # or workspace/goad-hyperv/inventory
  ansible -i ad/GOAD/data/inventory -i "$INV" -i globalsettings.ini domain -m ansible.windows.win_shell -a "cscript //nologo C:\Windows\System32\slmgr.vbs /dli"
  ```

  Rearm for another 180 days and reboot all 5 Windows VMs:
  ```bash
  source ~/.goad/.venv/bin/activate
  INV="workspace/<instance_id>/inventory"   # or workspace/goad-hyperv/inventory
  ansible -i ad/GOAD/data/inventory -i "$INV" -i globalsettings.ini domain -m ansible.windows.win_shell -a "slmgr /rearm"
  ansible -i ad/GOAD/data/inventory -i "$INV" -i globalsettings.ini domain -m ansible.windows.win_reboot
  ```
