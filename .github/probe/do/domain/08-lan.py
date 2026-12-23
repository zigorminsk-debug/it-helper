# Проба началась со старой сетью: её vm.py держит двух машин на своей сети qemu. Переводим обе на мост
import importlib.util
domain = False
subprocess.run('command -v dnsmasq || sudo apt-get install -y -qq --no-install-recommends dnsmasq-base > /dev/null', shell=True)
spec = importlib.util.spec_from_file_location('vm2', 'tests/vm.py'); vm2 = importlib.util.module_from_spec(spec); spec.loader.exec_module(vm2)
vm2.Machine.all, vm2.START, vm2.Machine.made = vm.Machine.all, vm.START, 16
vm.Machine.all['pc'].process.kill(); time.sleep(5); old = vm.Machine.all['dc']; old.code = 0; time.sleep(5); old.stop()
dc = vm2.Machine('dc', old.disk, lan=True); dc.mac = '52:54:00:00:00:03'; dc.start(); dc.ready(15); fresh(dc)
print(subprocess.run('ip -br a; ip r; sudo iptables -S FORWARD | head; pgrep -a dnsmasq; ping -c 2 10.0.2.10', shell=True, capture_output=True, text=True).stdout)
dc.run("ipconfig.exe /all | Out-Null; Get-NetIPAddress -AddressFamily IPv4 | ForEach-Object { \"$($_.InterfaceAlias) $($_.IPAddress)\" }; Get-NetConnectionProfile | ForEach-Object { \"$($_.InterfaceAlias) $($_.NetworkCategory)\" }; Resolve-DnsName microsoft.com -Type A | ForEach-Object IPAddress; Test-Connection 10.0.2.2 -Count 2 | ForEach-Object ResponseTime", 5)
dc.run(script('domain', 'dc-fresh'), 40); photo(dc, 'dc-fresh2')
pc = vm2.Machine('pc', vm.copy(vm.WORK / 'windows-10.qcow2', 'pc'), lan=True); pc.start(); pc.ready(15); fresh(pc)
pc.run(script('domain', 'pc-join'), 20, restart=True); photo(pc, 'pc-joined2')
pc.run(script('domain', 'pc-fresh'), 40); photo(pc, 'pc-fresh2')
domain = True
exec(compile(pathlib.Path('.github/probe/do/domain/02-break.py').read_text(), '02-break again', 'exec'), globals())
