#!/usr/bin/env bash
set -euo pipefail

# Descarga y convierte la imagen base Windows Server 2019 para Hyper-V
# (StefanScherer/windows_2019 2020.02.12) en <GOAD_ROOT>/hyperv-vms/base/win2019-base.vhdx
# Uso:
#   bash workspace/goad-hyperv/prepare_win2019_base.sh [--force]

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GOAD_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
BASE_DIR="${GOAD_ROOT}/hyperv-vms/base"
TARGET_VHDX="${BASE_DIR}/win2019-base.vhdx"
BOX_URL="${WIN2019_BOX_URL:-https://app.vagrantup.com/StefanScherer/boxes/windows_2019/versions/2020.02.12/providers/hyperv.box}"

FORCE=false
if [ "${1:-}" = "--force" ]; then
  FORCE=true
fi

mkdir -p "${BASE_DIR}"

if [ "${FORCE}" != true ] && [ -f "${TARGET_VHDX}" ]; then
  echo "[=] Disco base ya existe: ${TARGET_VHDX} (usa --force para regenerarlo)."
  exit 0
fi

for tool in curl tar qemu-img; do
  if ! command -v "${tool}" >/dev/null 2>&1; then
    echo "[ERROR] Falta '${tool}' en WSL (instala con: sudo apt install -y curl tar qemu-utils)"
    exit 1
  fi
done

BOX_PATH="${BASE_DIR}/win2019-hyperv.box"
EXTRACT_DIR="$(mktemp -d "${BASE_DIR}/win2019_extract_XXXXXX")"
trap 'rm -rf "${EXTRACT_DIR}" "${BOX_PATH}"' EXIT

echo "[*] Descargando StefanScherer/windows_2019 (Hyper-V, ~6 GB)..."
curl -fL -C - "${BOX_URL}" -o "${BOX_PATH}"

echo "[*] Extrayendo disco del archivo .box..."
tar -xf "${BOX_PATH}" -C "${EXTRACT_DIR}"

DISK_FILE="$(find "${EXTRACT_DIR}" -type f \( -iname '*.vhdx' -o -iname '*.vhd' \) | head -n 1)"
if [ -z "${DISK_FILE}" ]; then
  echo "[ERROR] No se encontro ningun .vhd/.vhdx dentro de la box descargada."
  exit 1
fi

rm -f "${TARGET_VHDX}"
if [[ "${DISK_FILE,,}" == *.vhdx ]]; then
  echo "[*] Moviendo VHDX a ${TARGET_VHDX}..."
  mv "${DISK_FILE}" "${TARGET_VHDX}"
else
  echo "[*] Convirtiendo $(basename "${DISK_FILE}") -> ${TARGET_VHDX} (VHDX dinamico)..."
  qemu-img convert -O vhdx -o subformat=dynamic "${DISK_FILE}" "${TARGET_VHDX}"
fi

echo "[+] Imagen base Windows Server 2019 lista:"
ls -lh "${TARGET_VHDX}"
