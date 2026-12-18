#!/usr/bin/env bash
set -euo pipefail

# Downloads and converts the Windows Server 2019 base image for Hyper-V
# (StefanScherer/windows_2019 2020.02.12) to <GOAD_ROOT>/hyperv-vms/base/win2019-base.vhdx
# Usage:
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
  echo "[=] Base disk already exists: ${TARGET_VHDX} (use --force to regenerate)."
  exit 0
fi

for tool in curl tar qemu-img; do
  if ! command -v "${tool}" >/dev/null 2>&1; then
    echo "[ERROR] Missing '${tool}' in WSL (install with: sudo apt install -y curl tar qemu-utils)"
    exit 1
  fi
done

BOX_PATH="${BASE_DIR}/win2019-hyperv.box"
EXTRACT_DIR="$(mktemp -d "${BASE_DIR}/win2019_extract_XXXXXX")"
trap 'rm -rf "${EXTRACT_DIR}" "${BOX_PATH}"' EXIT

echo "[*] Downloading StefanScherer/windows_2019 (Hyper-V, ~6 GB)..."
curl -fL -C - "${BOX_URL}" -o "${BOX_PATH}"

echo "[*] Extracting disk image from .box archive..."
tar -xf "${BOX_PATH}" -C "${EXTRACT_DIR}"

DISK_FILE="$(find "${EXTRACT_DIR}" -type f \( -iname '*.vhdx' -o -iname '*.vhd' \) | head -n 1)"
if [ -z "${DISK_FILE}" ]; then
  echo "[ERROR] No .vhd or .vhdx disk found inside the downloaded box archive."
  exit 1
fi

rm -f "${TARGET_VHDX}"
if [[ "${DISK_FILE,,}" == *.vhdx ]]; then
  echo "[*] Moving VHDX to ${TARGET_VHDX}..."
  mv "${DISK_FILE}" "${TARGET_VHDX}"
else
  echo "[*] Converting $(basename "${DISK_FILE}") -> ${TARGET_VHDX} (dynamic VHDX)..."
  qemu-img convert -O vhdx -o subformat=dynamic "${DISK_FILE}" "${TARGET_VHDX}"
fi

echo "[+] Windows Server 2019 base image ready:"
ls -lh "${TARGET_VHDX}"
