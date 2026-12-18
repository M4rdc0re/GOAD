#!/usr/bin/env bash
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GOAD_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
LX01_ANSIBLE_DIR="${GOAD_ROOT}/extensions/lx01/ansible"
VENV_ACTIVATE="${HOME}/.goad/.venv/bin/activate"

export ANSIBLE_CONFIG="${LX01_ANSIBLE_DIR}/ansible.cfg"

if [ ! -f "${VENV_ACTIVATE}" ]; then
  echo "[ERROR] GOAD virtual environment not found at ${VENV_ACTIVATE}"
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

echo "[*] Checking SSH connectivity to lx01..."
PING_OK=false
for i in $(seq 1 12); do
  if ansible "${INVENTORY_ARGS[@]}" lx01 -m ping; then
    PING_OK=true
    break
  fi
  echo "[*] Waiting for cloud-init to enable SSH password auth (attempt ${i}/12)..."
  sleep 10
done

if [ "${PING_OK}" != true ]; then
  echo "[ERROR] Could not connect via Ansible SSH to lx01 (192.168.57.32)."
  exit 1
fi

INSTALLED=false
for attempt in 1 2 3; do
  echo "================================================================"
  echo "[*] Running extensions/lx01/ansible/install.yml (attempt ${attempt}/3)"
  echo "================================================================"
  if ansible-playbook "${INVENTORY_ARGS[@]}" install.yml; then
    echo "[+] Extension lx01 (dragonstone.sevenkingdoms.local) installed successfully!"
    INSTALLED=true
    break
  fi
  echo "[!] install.yml failed on attempt ${attempt}/3. Waiting 15s..."
  sleep 15
done

if [ "${INSTALLED}" != true ]; then
  echo "[ERROR] install.yml failed after 3 attempts."
  exit 1
fi

echo "================================================================"
echo "[*] Verifying LX01 post-provisioning fixes (SSSD/Kerberos/DNS/SSH/Swap)"
echo "================================================================"
if bash "${SCRIPT_DIR}/fix_lx01_post_provision.sh"; then
  echo "[+] LX01 fully provisioned and optimized!"
  exit 0
fi

echo "[ERROR] fix_lx01_post_provision.sh failed."
exit 1
