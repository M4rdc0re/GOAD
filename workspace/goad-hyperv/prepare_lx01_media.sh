#!/usr/bin/env bash
set -euo pipefail

# Prepara GOAD-LX01.vhdx (desde ubuntu-22.04-cloudimg.img) y seed.iso (desde lx01-cloudinit/)
# Uso:
#   bash /mnt/d/GOAD/workspace/goad-hyperv/prepare_lx01_media.sh [--force-disk]

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GOAD_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
BASE_DIR="${GOAD_ROOT}/hyperv-vms/base"
LX01_DIR="${GOAD_ROOT}/hyperv-vms/GOAD-LX01"
CLOUDINIT_DIR="${SCRIPT_DIR}/lx01-cloudinit"

BASE_IMG="${BASE_DIR}/ubuntu-22.04-cloudimg.img"
LX01_VHDX="${LX01_DIR}/GOAD-LX01.vhdx"
SEED_ISO="${LX01_DIR}/seed.iso"
UBUNTU_IMG_URL="https://cloud-images.ubuntu.com/jammy/current/jammy-server-cloudimg-amd64.img"

FORCE_DISK=false
if [ "${1:-}" = "--force-disk" ]; then
  FORCE_DISK=true
fi

mkdir -p "${BASE_DIR}" "${LX01_DIR}"

if ! command -v qemu-img >/dev/null 2>&1; then
  echo "[ERROR] Falta qemu-img en WSL (instala con: sudo apt install -y qemu-utils)"
  exit 1
fi

ISO_TOOL=""
if command -v genisoimage >/dev/null 2>&1; then
  ISO_TOOL="genisoimage"
elif command -v mkisofs >/dev/null 2>&1; then
  ISO_TOOL="mkisofs"
else
  echo "[ERROR] Falta genisoimage/mkisofs en WSL (instala con: sudo apt install -y genisoimage)"
  exit 1
fi

if [ ! -f "${BASE_IMG}" ]; then
  echo "[*] Descargando imagen base Ubuntu 22.04 cloudimg..."
  curl -fL "${UBUNTU_IMG_URL}" -o "${BASE_IMG}"
else
  echo "[=] Imagen base encontrada: ${BASE_IMG}"
fi

if [ "${FORCE_DISK}" = true ] || [ ! -f "${LX01_VHDX}" ]; then
  echo "[*] Generando ${LX01_VHDX} (20G dynamic) desde ${BASE_IMG}..."
  rm -f "${LX01_VHDX}"
  qemu-img convert -f qcow2 -O vhdx -o subformat=dynamic "${BASE_IMG}" "${LX01_VHDX}"
  qemu-img resize "${LX01_VHDX}" 20G
  echo "[+] Disco ${LX01_VHDX} creado."
else
  echo "[=] Disco ${LX01_VHDX} ya existe (usa --force-disk para regenerarlo)."
fi

echo "[*] Generando ${SEED_ISO} desde ${CLOUDINIT_DIR}..."
"${ISO_TOOL}" -output "${SEED_ISO}" -volid cidata -joliet -rock \
  "${CLOUDINIT_DIR}/user-data" \
  "${CLOUDINIT_DIR}/meta-data" \
  "${CLOUDINIT_DIR}/network-config"

echo "[+] Medios de GOAD-LX01 listos:"
ls -lh "${LX01_VHDX}" "${SEED_ISO}"
