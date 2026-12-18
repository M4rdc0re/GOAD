#!/usr/bin/env bash
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GOAD_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
LX01_ANSIBLE_DIR="${GOAD_ROOT}/extensions/lx01/ansible"
VENV_ACTIVATE="${HOME}/.goad/.venv/bin/activate"

export ANSIBLE_CONFIG="${LX01_ANSIBLE_DIR}/ansible.cfg"

if [ ! -f "${VENV_ACTIVATE}" ]; then
  echo "[ERROR] No se encuentra el entorno virtual de GOAD en ${VENV_ACTIVATE}"
  exit 1
fi

# shellcheck disable=SC1090
source "${VENV_ACTIVATE}"

INVENTORY_ARGS=(
  -i "${GOAD_ROOT}/ad/GOAD/data/inventory"
  -i "${SCRIPT_DIR}/inventory"
  -i "${SCRIPT_DIR}/lx01_inventory"
  -i "${GOAD_ROOT}/globalsettings.ini"
)

cd "${LX01_ANSIBLE_DIR}" || exit 1

echo "[*] Comprobando conectividad SSH con lx01..."
PING_OK=false
for i in $(seq 1 12); do
  if ansible "${INVENTORY_ARGS[@]}" lx01 -m ping; then
    PING_OK=true
    break
  fi
  echo "[*] Esperando a que cloud-init termine de habilitar SSH con password (intento ${i}/12)..."
  sleep 10
done

if [ "${PING_OK}" != true ]; then
  echo "[ERROR] No se pudo conectar por Ansible SSH a lx01 (192.168.57.32)."
  exit 1
fi

INSTALLED=false
for attempt in 1 2 3; do
  echo "================================================================"
  echo "[*] Ejecutando extensions/lx01/ansible/install.yml (intento ${attempt}/3)"
  echo "================================================================"
  if ansible-playbook "${INVENTORY_ARGS[@]}" install.yml; then
    echo "[+] Extension lx01 (dragonstone.sevenkingdoms.local) instalada correctamente!"
    INSTALLED=true
    break
  fi
  echo "[!] Fallo install.yml en intento ${attempt}/3. Esperando 15s..."
  sleep 15
done

if [ "${INSTALLED}" != true ]; then
  echo "[ERROR] install.yml fallo tras 3 intentos."
  exit 1
fi

echo "================================================================"
echo "[*] Aplicando parches post-aprovisionamiento (SSSD/Kerberos/DNS/SSH/Swap)"
echo "================================================================"
if bash "${SCRIPT_DIR}/fix_lx01_post_provision.sh"; then
  echo "[+] LX01 completamente aprovisionada y optimizada!"
  exit 0
fi

echo "[ERROR] Fallo fix_lx01_post_provision.sh."
exit 1
