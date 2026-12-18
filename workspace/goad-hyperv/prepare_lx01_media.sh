#!/usr/bin/env bash
set -euo pipefail

# Prepares GOAD-LX01.vhdx (from ubuntu-22.04-cloudimg.img) and seed.iso (from lx01-cloudinit/)
# Usage:
#   bash workspace/goad-hyperv/prepare_lx01_media.sh [--force-disk]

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
  echo "[ERROR] Missing qemu-img in WSL (install with: sudo apt install -y qemu-utils)"
  exit 1
fi

ISO_TOOL=""
if command -v genisoimage >/dev/null 2>&1; then
  ISO_TOOL="genisoimage"
elif command -v mkisofs >/dev/null 2>&1; then
  ISO_TOOL="mkisofs"
else
  echo "[ERROR] Missing genisoimage/mkisofs in WSL (install with: sudo apt install -y genisoimage)"
  exit 1
fi

if [ ! -f "${BASE_IMG}" ]; then
  echo "[*] Downloading Ubuntu 22.04 cloud image..."
  curl -fL -C - "${UBUNTU_IMG_URL}" -o "${BASE_IMG}"
else
  echo "[=] Base image found: ${BASE_IMG}"
fi

if [ "${FORCE_DISK}" = true ] || [ ! -f "${LX01_VHDX}" ]; then
  echo "[*] Creating ${LX01_VHDX} (20G dynamic) from ${BASE_IMG}..."
  TMP_QCOW2="${LX01_DIR}/.GOAD-LX01.tmp.qcow2"
  TMP_VHDX="${LX01_DIR}/.GOAD-LX01.tmp.vhdx"
  trap 'rm -f "${TMP_QCOW2}" "${TMP_VHDX}"' EXIT
  rm -f "${LX01_VHDX}" "${TMP_QCOW2}" "${TMP_VHDX}"
  qemu-img create -f qcow2 -F qcow2 -b "${BASE_IMG}" "${TMP_QCOW2}" 20G
  qemu-img convert -f qcow2 -O vhdx -o subformat=dynamic "${TMP_QCOW2}" "${TMP_VHDX}"
  mv -f "${TMP_VHDX}" "${LX01_VHDX}"
  rm -f "${TMP_QCOW2}"
  trap - EXIT
  echo "[+] Disk ${LX01_VHDX} created."
else
  echo "[=] Disk ${LX01_VHDX} already exists (use --force-disk to regenerate)."
fi

echo "[*] Building ${SEED_ISO} from ${CLOUDINIT_DIR}..."
"${ISO_TOOL}" -output "${SEED_ISO}" -volid cidata -joliet -rock \
  "${CLOUDINIT_DIR}/user-data" \
  "${CLOUDINIT_DIR}/meta-data" \
  "${CLOUDINIT_DIR}/network-config"

echo "[+] GOAD-LX01 media ready:"
ls -lh "${LX01_VHDX}" "${SEED_ISO}"
