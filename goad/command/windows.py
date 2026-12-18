import os
from goad.command.cmd import Command
import subprocess
from goad.log import Log


class WindowsCommand(Command):

    def __init__(self):
        super().__init__()
        self.vagrant_bin = 'vagrant.exe'
        self.terraform_bin = 'terraform.exe'

    def file_exist(self, file):
        exist = os.path.isfile(file)
        if exist:
            Log.success(f'File {file} present in the file system')
        return exist

    def is_in_path(self, bin_file):
        command = f'where {bin_file} >nul'
        try:
            subprocess.run(command, shell=True, check=True)
            Log.success(f'{bin_file} found in PATH')
            return True
        except subprocess.CalledProcessError as e:
            Log.error(f'{bin_file} not found in PATH')
            return False

    # CHECK
    def check_gem(self, gem_name):
        # not needed
        pass

    def check_vmware(self):
        return self.file_exist("c:\\Program Files (x86)\\VMware\\VMware Workstation\\vmrun.exe")

    def check_vmware_utility(self):
        return self.file_exist("c:\\Program Files\\VagrantVMwareUtility\\vagrant-vmware-utility.exe")

    def check_ovftool(self):
        return self.file_exist("c:\\Program Files\\VMware\\VMware OVF Tool\\ovftool.exe")

    def check_virtualbox(self):
        return self.file_exist("c:\\Program Files\\Oracle\\VirtualBox\\VBoxManage.exe")

    def check_terraform(self):
        return self.is_in_path('terraform.exe')

    def check_ludus(self):
        return False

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
            Log.error('Hyper-V PowerShell module not found')
        if is_admin:
            Log.success('Running with Windows Administrator privileges')
        else:
            Log.warning('Terminal is NOT running as Administrator. Open PowerShell as Administrator for Hyper-V operations.')
        return has_mod

    def run_powershell_script(self, script_path, args, path):
        import sys
        command = ['powershell.exe', '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', str(script_path)] + list(args)
        try:
            Log.cmd(' '.join(command))
            result = subprocess.run(command, cwd=path, stderr=sys.stderr, stdout=sys.stdout)
            return result.returncode == 0
        except Exception as e:
            Log.error(f"An error occurred while running PowerShell script: {e}")
            return False
