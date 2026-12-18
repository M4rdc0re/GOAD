import sys
import os
from goad.command.cmd import Command
import subprocess
from goad.goadpath import GoadPath
from goad.log import Log
from goad.utils import Utils


class WslCommand(Command):

    def __init__(self):
        super().__init__()
        self.vagrant_bin = 'vagrant.exe'
        self.terraform_bin = 'terraform.exe'

    def file_exist(self, file):
        exist = os.path.isfile(file)
        if exist:
            Log.success(f'File {file} present in the file system')
        return exist

    # CHECK
    def check_gem(self, gem_name):
        # not needed
        pass

    def check_vmware(self):
        return self.file_exist("/mnt/c/Program Files (x86)/VMware/VMware Workstation/vmrun.exe")

    def check_vmware_utility(self):
        return self.file_exist("/mnt/c/Program Files/VagrantVMwareUtility/vagrant-vmware-utility.exe")

    def check_ovftool(self):
        return self.file_exist("/mnt/c/Program Files/VMware/VMware OVF Tool/ovftool.exe")

    def check_virtualbox(self):
        return self.file_exist("/mnt/c/Program Files/Oracle/VirtualBox/VBoxManage.exe")

    def check_terraform(self):
        return self.is_in_path('terraform.exe')

    def check_ludus(self):
        return False

    def _to_windows_path(self, linux_path):
        res = subprocess.run(['wslpath', '-w', str(linux_path)], stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        if res.returncode == 0:
            return res.stdout.strip()
        return str(linux_path)

    def check_hyperv(self):
        if not self.is_in_path('powershell.exe'):
            return False
        ps_check = (
            "$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent())"
            ".IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator); "
            "$hasMod = [bool](Get-Module -ListAvailable -Name Hyper-V); "
            "Write-Output \"ADMIN=$isAdmin;MODULE=$hasMod\""
        )
        res = subprocess.run(['powershell.exe', '-NoProfile', '-Command', ps_check], stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        out = res.stdout.strip()
        has_mod = 'MODULE=True' in out
        is_admin = 'ADMIN=True' in out
        if has_mod:
            Log.success('Hyper-V PowerShell module found')
        else:
            Log.error('Hyper-V PowerShell module not found on Windows host')
        if is_admin:
            Log.success('Running with Windows Administrator privileges (required for Hyper-V)')
        else:
            Log.warning('WSL is NOT running as Administrator. Open your WSL terminal as Administrator before running install/start/stop/destroy on Hyper-V.')
        return has_mod

    def run_powershell_script(self, script_path, args, path):
        win_script = self._to_windows_path(script_path)
        command = ['powershell.exe', '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', win_script] + list(args)
        try:
            Log.info('CWD: ' + Utils.get_relative_path(str(path)))
            Log.cmd(' '.join(command))
            result = subprocess.run(command, cwd=path, stderr=sys.stderr, stdout=sys.stdout)
            return result.returncode == 0
        except Exception as e:
            Log.error(f"An error occurred while running PowerShell script: {e}")
            return False

    # RUN
    # see Command
