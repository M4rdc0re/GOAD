import json
import os
import shutil
import subprocess
from goad.provider.provider import Provider
from goad.log import Log
from goad.utils import *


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
            if res.returncode == 0:
                return res.stdout.strip()
        return str(win_path)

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
            ubuntu_url = 'https://cloud-images.ubuntu.com/jammy/current/jammy-server-cloudimg-amd64.img'
            Log.info(f'Downloading Ubuntu 22.04 cloud image to {ubuntu_img_local}...')
            dl = subprocess.run(['curl', '-fL', ubuntu_url, '-o', ubuntu_img_local])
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
                r1 = subprocess.run([qemu_img, 'convert', '-f', 'qcow2', '-O', 'vhdx', '-o', 'subformat=dynamic', ubuntu_img_local, vhdx_path])
                if r1.returncode != 0:
                    Log.error(f'qemu-img convert failed for {vm_name}')
                    return False
                r2 = subprocess.run([qemu_img, 'resize', vhdx_path, disk_size])
                if r2.returncode != 0:
                    Log.error(f'qemu-img resize failed for {vm_name}')
                    return False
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
        win_base = self.config.get_value('hyperv', 'win2019_base_vhdx', fallback='D:\\GOAD\\hyperv-vms\\base\\win2019-base.vhdx')
        win_base_local = self._to_local_path(win_base)
        if os.path.isfile(win_base_local):
            Log.success(f'Windows base VHDX found: {win_base}')
            checks.append(True)
        else:
            Log.error(f'Windows base VHDX not found: {win_base}')
            checks.append(False)

        if Utils.is_wsl():
            for tool in ('qemu-img', 'genisoimage', 'sshpass'):
                if shutil.which(tool):
                    Log.success(f'{tool} found in PATH')
                else:
                    Log.warning(f'{tool} not found in PATH (needed if enabling Linux extensions like lx01)')
        return all(checks)

    def install(self):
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
