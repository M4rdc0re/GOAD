#!/usr/bin/env bash
set -euo pipefail

# Aplica en LX01 (192.168.57.32) todos los parches post-aprovisionamiento que eliminan
# los cuelgues de SSH (31s-92s) provocados por DNS inverso (PTR SERVFAIL) en SSSD/Kerberos,
# conflictos de sockets SSSD y falta de swap.
# Idempotente: se puede relanzar en cualquier momento tras ejecutar install.yml.

LX01_HOST="${LX01_HOST:-192.168.57.32}"
LX01_USER="${LX01_USER:-vagrant}"
LX01_PASS="${LX01_PASS:-vagrant}"

if ! command -v sshpass >/dev/null 2>&1; then
  echo "[ERROR] Falta sshpass en WSL (instala con: sudo apt install -y sshpass)"
  exit 1
fi

echo "[*] Aplicando parches post-aprovisionamiento en LX01 (${LX01_HOST})..."

sshpass -p "${LX01_PASS}" ssh \
  -o StrictHostKeyChecking=no \
  -o ConnectTimeout=15 \
  "${LX01_USER}@${LX01_HOST}" 'bash -s' << 'REMOTE_EOF'
set -euo pipefail

echo "[1/7] Ajustando /etc/krb5.conf (rdns=false, dns_canonicalize_hostname=false, udp_preference_limit=0)..."
sudo python3 - << 'PY'
path = '/etc/krb5.conf'
with open(path, 'r') as f:
    lines = f.read().splitlines()

desired = [
    ('rdns', 'rdns = false'),
    ('dns_canonicalize_hostname', 'dns_canonicalize_hostname = false'),
    ('udp_preference_limit', 'udp_preference_limit = 0'),
]

present = {k for k, _ in desired if any(l.strip().startswith(k) for l in lines)}
out = []
for l in lines:
    out.append(l)
    if l.strip() == '[libdefaults]':
        for k, entry in desired:
            if k not in present:
                out.append(entry)

with open(path, 'w') as f:
    f.write('\n'.join(out) + '\n')
PY

echo "[2/7] Ajustando /etc/sssd/sssd.conf y deshabilitando sockets SSSD en conflicto..."
sudo python3 - << 'PY'
import configparser

path = '/etc/sssd/sssd.conf'
cfg = configparser.RawConfigParser()
cfg.optionxform = str
cfg.read(path)

for sec in ('nss', 'pam'):
    if not cfg.has_section(sec):
        cfg.add_section(sec)
    cfg.set(sec, 'timeout', '30')

dom = 'domain/sevenkingdoms.local'
if cfg.has_section(dom):
    cfg.set(dom, 'ldap_sasl_canonicalize', 'false')
    cfg.set(dom, 'dyndns_update', 'False')
    cfg.set(dom, 'ad_gpo_access_control', 'permissive')
    cfg.set(dom, 'timeout', '30')

with open(path, 'w') as f:
    cfg.write(f)
PY
sudo chmod 600 /etc/sssd/sssd.conf
sudo sssctl config-check
sudo systemctl disable --now sssd-pam.socket sssd-pam-priv.socket sssd-nss.socket 2>/dev/null || true
sudo systemctl reset-failed sssd-pam.socket sssd-pam-priv.socket sssd-nss.socket 2>/dev/null || true

echo "[3/7] Asegurando entradas estaticas en /etc/hosts y plantilla cloud-init..."
HOSTS_BLOCK='
# GOAD lab hosts (evita timeouts PTR contra DC01)
192.168.57.10 kingslanding.sevenkingdoms.local kingslanding sevenkingdoms.local
192.168.57.11 winterfell.north.sevenkingdoms.local winterfell north.sevenkingdoms.local
192.168.57.12 meereen.essos.local meereen essos.local
192.168.57.32 dragonstone.sevenkingdoms.local dragonstone
192.168.57.1  goad-host.local goad-host
'
if ! grep -q 'kingslanding.sevenkingdoms.local' /etc/hosts; then
  printf '%s' "$HOSTS_BLOCK" | sudo tee -a /etc/hosts >/dev/null
fi
if [ -f /etc/cloud/templates/hosts.debian.tmpl ] && ! grep -q 'kingslanding.sevenkingdoms.local' /etc/cloud/templates/hosts.debian.tmpl; then
  printf '%s' "$HOSTS_BLOCK" | sudo tee -a /etc/cloud/templates/hosts.debian.tmpl >/dev/null
fi

echo "[4/7] Eliminando DNS duplicado en /etc/systemd/resolved.conf..."
sudo sed -i 's/^DNS=192\.168\.57\.10/#DNS=192.168.57.10/' /etc/systemd/resolved.conf

echo "[5/7] Configurando keepalive SSH (ClientAliveInterval 60)..."
printf 'ClientAliveInterval 60\nClientAliveCountMax 3\n' | sudo tee /etc/ssh/sshd_config.d/99-keepalive.conf >/dev/null
sudo chmod 644 /etc/ssh/sshd_config.d/99-keepalive.conf
sudo sshd -t

echo "[6/7] Verificando swapfile de 1G..."
if ! swapon --show | grep -q '/swapfile'; then
  if [ ! -f /swapfile ]; then
    sudo fallocate -l 1G /swapfile
    sudo chmod 600 /swapfile
    sudo mkswap /swapfile
  fi
  sudo swapon /swapfile
  if ! grep -q '^/swapfile ' /etc/fstab; then
    echo '/swapfile none swap sw 0 0' | sudo tee -a /etc/fstab >/dev/null
  fi
fi
sudo sysctl -w vm.swappiness=10 >/dev/null
echo 'vm.swappiness=10' | sudo tee /etc/sysctl.d/99-swappiness.conf >/dev/null

echo "[7/7] Reiniciando servicios y verificando tiempos..."
sudo systemctl restart systemd-resolved
sudo systemctl reload ssh
sudo sss_cache -E || true
sudo systemctl restart sssd

python3 - << 'PY'
import socket, time
t0 = time.time()
res = socket.getnameinfo(('192.168.57.10', 389), 0)
print(f"[OK] getnameinfo(192.168.57.10) -> {res[0]} en {time.time()-t0:.4f}s")
PY
id cersei.lannister >/dev/null && echo "[OK] Resolucion AD (id cersei.lannister) correcta."
sudo sssctl domain-status sevenkingdoms.local -a
REMOTE_EOF

echo "[+] Parches post-aprovisionamiento de LX01 aplicados y verificados."
