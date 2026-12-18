#!/usr/bin/env bash
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GOAD_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
ANSIBLE_DIR="${GOAD_ROOT}/ansible"
VENV_ACTIVATE="${HOME}/.goad/.venv/bin/activate"

export ANSIBLE_CONFIG="${ANSIBLE_DIR}/ansible.cfg"

if [ ! -f "${VENV_ACTIVATE}" ]; then
  echo "[ERROR] No se encuentra el entorno virtual de GOAD en ${VENV_ACTIVATE}"
  exit 1
fi

# shellcheck disable=SC1090
source "${VENV_ACTIVATE}"

INVENTORY_ARGS=(
  -i "${GOAD_ROOT}/ad/GOAD/data/inventory"
  -i "${SCRIPT_DIR}/inventory"
  -i "${GOAD_ROOT}/globalsettings.ini"
)

echo "[*] Comprobando conectividad WinRM con win_ping en las 5 VMs..."
cd "${ANSIBLE_DIR}" || exit 1
if ! ansible "${INVENTORY_ARGS[@]}" all -m ansible.windows.win_ping; then
  echo "[ERROR] win_ping fallo. Verifica red/WinRM antes de ejecutar los playbooks."
  exit 1
fi

PLAYBOOKS=(
  "build.yml"
  "ad-servers.yml"
  "ad-parent_domain.yml"
  "ad-child_domain.yml"
  "wait5m.yml"
  "ad-members.yml"
  "ad-trusts.yml"
  "ad-data.yml"
  "ad-gmsa.yml"
  "laps.yml"
  "ad-relations.yml"
  "adcs.yml"
  "ad-acl.yml"
  "servers.yml"
  "security.yml"
  "vulnerabilities.yml"
)

START_FROM="${1:-}"
SKIP=false
if [ -n "${START_FROM}" ]; then
  SKIP=true
fi

for pb in "${PLAYBOOKS[@]}"; do
  if [ "${SKIP}" = true ]; then
    if [ "${pb}" = "${START_FROM}" ]; then
      SKIP=false
    else
      echo "[*] Saltando ${pb}"
      continue
    fi
  fi

  SUCCESS=false
  for attempt in 1 2 3; do
    echo "================================================================"
    echo "[*] Ejecutando playbook: ${pb} (intento ${attempt}/3)"
    echo "================================================================"
    if ansible-playbook "${INVENTORY_ARGS[@]}" "${pb}"; then
      SUCCESS=true
      break
    fi
    echo "[!] Fallo ${pb} en intento ${attempt}/3. Esperando 15s antes de reintentar..."
    sleep 15
  done

  if [ "${SUCCESS}" != true ]; then
    echo "[ERROR] ${pb} fallo tras 3 intentos. Puedes reanudar con: $0 ${pb}"
    exit 1
  fi
done

echo "[+] GOAD completo aprovisionado correctamente con Ansible!"
