import json
import os
import shutil
import subprocess
import tempfile
from goad.goadpath import GoadPath
from goad.provider.provider import Provider
from goad.log import Log
from goad.utils import *

DEFAULT_WIN2019_BOX_URL = (
    'https://app.vagrantup.com/StefanScherer/boxes/windows_2019/'
    'versions/2020.02.12/providers/hyperv.box'
)
DEFAULT_UBUNTU_IMG_URL = (
    'https://cloud-images.ubuntu.com/jammy/current/'
    'jammy-server-cloudimg-amd64.img'
)


class HypervProvider(Provider):
    provider_name = HYPERV
    default_provisioner = PROVISIONING_LOCAL
    allowed_provisioners = [PROVISIONING_LOCAL, PROVISIONING_RUNNER, PROVISIONING_DOCKER]

    def __init__(self, lab_name, config):
        super().__init__(lab_name)
        self.config = config

    def _script_path(self):
        return os.path.join(self.path, 'hyperv.ps1')

    def _vms_json_path(self):
        return os.path.join(self.path, 'vms.json')

    def _to_local_path(self, win_path):
        if Utils.is_wsl():
            res = subprocess.run(['wslpath', '-u', str(win_path)], stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
            if res.returncode == 0 and res.stdout.strip():
                return res.stdout.strip()
        return str(win_path)

    def _default_win_base_local(self):
        return os.path.join(GoadPath.get_project_path(), 'hyperv-vms', 'base', 'win2019-base.vhdx')

    def _prepare_windows_base(self):
        vms_file = self._vms_json_path()
        if not os.path.isfile(vms_file):
            return True

        with open(vms_file, 'r', encoding='utf-8') as f:
            spec = json.load(f)

        win_vms = [v for v in spec.get('vms', []) if v.get('os') == 'windows']
        if not win_vms:
            return True

        win_base_local = self._to_local_path(spec['win2019_base_vhdx'])
        if os.path.isfile(win_base_local):
            Log.success(f'Windows base VHDX ready: {win_base_local}')
            return True

        box_url = spec.get('win2019_box_url') or self.config.get_value(
            'hyperv', 'win2019_box_url', fallback=DEFAULT_WIN2019_BOX_URL
        )
        base_dir = os.path.dirname(win_base_local)
        os.makedirs(base_dir, exist_ok=True)

        if not shutil.which('curl') or not shutil.which('tar'):
            Log.error('curl and tar are required to download/extract win2019-base.vhdx automatically.')
            return False

        box_path = os.path.join(base_dir, 'win2019-hyperv.box')
        Log.info(f'Windows base VHDX not found. Downloading StefanScherer/windows_2019 Hyper-V box (~6 GB)...')
        Log.info(f'Source URL: {box_url}')
        dl = subprocess.run(['curl', '-fL', '-C', '-', box_url, '-o', box_path])
        if dl.returncode != 0:
            Log.error('Failed to download Windows Server 2019 Hyper-V box')
            return False

        extract_dir = tempfile.mkdtemp(prefix='win2019_extract_', dir=base_dir)
        try:
            Log.info('Extracting disk image from vagrant .box archive...')
            ext = subprocess.run(['tar', '-xf', box_path, '-C', extract_dir])
            if ext.returncode != 0:
                Log.error('Failed to extract win2019-hyperv.box')
                return False

            disk_file = None
            for root, _, files in os.walk(extract_dir):
                for fname in files:
                    lower = fname.lower()
                    if lower.endswith('.vhdx') or lower.endswith('.vhd'):
                        disk_file = os.path.join(root, fname)
                        break
                if disk_file:
                    break

            if not disk_file:
                Log.error('No .vhd or .vhdx disk found inside the downloaded box archive')
                return False

            if disk_file.lower().endswith('.vhdx'):
                Log.info(f'Moving extracted VHDX to {win_base_local}...')
                shutil.move(disk_file, win_base_local)
            else:
                qemu_img = shutil.which('qemu-img')
                if qemu_img:
                    Log.info(f'Converting {os.path.basename(disk_file)} -> {win_base_local} (dynamic VHDX)...')
                    conv = subprocess.run([qemu_img, 'convert', '-O', 'vhdx', '-o', 'subformat=dynamic', disk_file, win_base_local])
                    if conv.returncode != 0:
                        Log.error('qemu-img convert failed for Windows Server 2019 base disk')
                        return False
                else:
                    Log.error('Missing qemu-img to convert .vhd -> .vhdx. Install with: sudo apt install -y qemu-utils')
                    return False

            Log.success(f'Windows base VHDX prepared: {win_base_local}')
            return True
        finally:
            shutil.rmtree(extract_dir, ignore_errors=True)
            if os.path.isfile(box_path):
                os.remove(box_path)

    def _prepare_linux_media(self):
        vms_file = self._vms_json_path()
        if not os.path.isfile(vms_file):
            return True

        with open(vms_file, 'r', encoding='utf-8') as f:
            spec = json.load(f)

        linux_vms = [v for v in spec.get('vms', []) if v.get('os') == 'linux']
        if not linux_vms:
            return True

        if not Utils.is_wsl() and Utils.is_windows():
            Log.warning('Linux cloud-init ISO/VHDX preparation requires WSL (qemu-img + genisoimage). Assuming media already exists.')
            return True

        qemu_img = shutil.which('qemu-img')
        iso_tool = shutil.which('genisoimage') or shutil.which('mkisofs')
        if not qemu_img:
            Log.error('Missing qemu-img in WSL. Install with: sudo apt install -y qemu-utils')
            return False
        if not iso_tool:
            Log.error('Missing genisoimage/mkisofs in WSL. Install with: sudo apt install -y genisoimage')
            return False

        vm_root_local = self._to_local_path(spec['vm_root_path'])
        ubuntu_img_local = self._to_local_path(spec['ubuntu_base_img'])
        os.makedirs(os.path.dirname(ubuntu_img_local), exist_ok=True)

        if not os.path.isfile(ubuntu_img_local):
            Log.info(f'Downloading Ubuntu 22.04 cloud image to {ubuntu_img_local}...')
            dl = subprocess.run(['curl', '-fL', '-C', '-', DEFAULT_UBUNTU_IMG_URL, '-o', ubuntu_img_local])
            if dl.returncode != 0:
                Log.error('Failed to download Ubuntu 22.04 cloud image')
                return False

        for vm in linux_vms:
            vm_name = vm['name']
            vm_key = vm['key']
            disk_size = vm.get('disk_size', '20G')
            vm_dir = os.path.join(vm_root_local, vm_name)
            os.makedirs(vm_dir, exist_ok=True)

            vhdx_path = os.path.join(vm_dir, f'{vm_name}.vhdx')
            seed_iso_path = os.path.join(vm_dir, 'seed.iso')
            cloudinit_dir = os.path.join(self.path, 'cloudinit', vm_key)

            if not os.path.isfile(vhdx_path):
                Log.info(f'Creating {vhdx_path} ({disk_size}) from {ubuntu_img_local}...')
                tmp_qcow2 = os.path.join(vm_dir, f'.{vm_name}.tmp.qcow2')
                tmp_vhdx = os.path.join(vm_dir, f'.{vm_name}.tmp.vhdx')
                try:
                    for tmp_file in (tmp_qcow2, tmp_vhdx):
                        if os.path.isfile(tmp_file):
                            os.remove(tmp_file)
                    r1 = subprocess.run([
                        qemu_img, 'create', '-f', 'qcow2', '-F', 'qcow2',
                        '-b', ubuntu_img_local, tmp_qcow2, disk_size
                    ])
                    if r1.returncode != 0:
                        Log.error(f'qemu-img create overlay failed for {vm_name}')
                        return False
                    r2 = subprocess.run([
                        qemu_img, 'convert', '-f', 'qcow2', '-O', 'vhdx',
                        '-o', 'subformat=dynamic', tmp_qcow2, tmp_vhdx
                    ])
                    if r2.returncode != 0:
                        Log.error(f'qemu-img convert failed for {vm_name}')
                        return False
                    os.replace(tmp_vhdx, vhdx_path)
                finally:
                    for tmp_file in (tmp_qcow2, tmp_vhdx):
                        if os.path.isfile(tmp_file):
                            os.remove(tmp_file)
                Log.success(f'Created Linux VHDX: {vhdx_path}')

            if os.path.isdir(cloudinit_dir):
                user_data = os.path.join(cloudinit_dir, 'user-data')
                meta_data = os.path.join(cloudinit_dir, 'meta-data')
                net_cfg = os.path.join(cloudinit_dir, 'network-config')
                iso_inputs = [p for p in (user_data, meta_data, net_cfg) if os.path.isfile(p)]
                Log.info(f'Building cloud-init seed.iso for {vm_name}...')
                r3 = subprocess.run([iso_tool, '-output', seed_iso_path, '-volid', 'cidata', '-joliet', '-rock'] + iso_inputs)
                if r3.returncode != 0:
                    Log.error(f'Failed to generate seed.iso for {vm_name}')
                    return False
                Log.success(f'Generated cloud-init ISO: {seed_iso_path}')

        return True

    def check(self):
        checks = [
            self.command.check_hyperv(),
            self.command.check_ansible(),
        ]
        win_base_cfg = self.config.get_value('hyperv', 'win2019_base_vhdx', fallback=None)
        win_base_local = self._to_local_path(win_base_cfg) if win_base_cfg else self._default_win_base_local()
        if os.path.isfile(win_base_local):
            Log.success(f'Windows base VHDX found: {win_base_local}')
        else:
            Log.warning(
                f'Windows base VHDX not found at {win_base_local}. '
                'It will be downloaded and converted automatically during install.'
            )

        if Utils.is_wsl():
            for tool in ('curl', 'tar', 'qemu-img'):
                if shutil.which(tool):
                    Log.success(f'{tool} found in PATH')
                else:
                    Log.error(f'{tool} not found in PATH (install with: sudo apt install -y curl tar qemu-utils)')
                    checks.append(False)
            for tool in ('genisoimage', 'sshpass'):
                if shutil.which(tool):
                    Log.success(f'{tool} found in PATH')
                else:
                    Log.warning(f'{tool} not found in PATH (needed for Linux extensions like lx01)')
        return all(checks)

    def install(self):
        if not self._prepare_windows_base():
            return False
        if not self._prepare_linux_media():
            return False
        return self.command.run_powershell_script(self._script_path(), ['-Action', 'install'], self.path)

    def destroy(self):
        return self.command.run_powershell_script(self._script_path(), ['-Action', 'destroy'], self.path)

    def start(self):
        return self.command.run_powershell_script(self._script_path(), ['-Action', 'start'], self.path)

    def stop(self):
        return self.command.run_powershell_script(self._script_path(), ['-Action', 'stop'], self.path)

    def status(self):
        return self.command.run_powershell_script(self._script_path(), ['-Action', 'status'], self.path)

    def snapshot(self):
        return self.command.run_powershell_script(self._script_path(), ['-Action', 'snapshot'], self.path)

    def reset(self):
        return self.command.run_powershell_script(self._script_path(), ['-Action', 'reset'], self.path)

    def start_vm(self, vm_name):
        return self.command.run_powershell_script(self._script_path(), ['-Action', 'start_vm', '-VmName', vm_name], self.path)

    def stop_vm(self, vm_name):
        return self.command.run_powershell_script(self._script_path(), ['-Action', 'stop_vm', '-VmName', vm_name], self.path)

    def destroy_vm(self, vm_name):
        return self.command.run_powershell_script(self._script_path(), ['-Action', 'destroy_vm', '-VmName', vm_name], self.path)

    def remove_nat(self):
        return self.command.run_powershell_script(self._script_path(), ['-Action', 'remove_nat'], self.path)

    def post_install(self):
        auto_remove = self.config.get_value('hyperv', 'remove_nat_after_install', fallback='true')
        if str(auto_remove).strip().lower() in ('true', 'yes', '1'):
            Log.info('Removing Internet/NAT adapter from Hyper-V VMs to isolate the lab')
            return self.remove_nat()
        return True
