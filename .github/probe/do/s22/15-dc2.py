new = 'Copy-Item C:\\it-helper\\.github\\probe\\domain.ps1 C:\\it-helper\\tests\\domain.ps1 -Force'
import importlib.util
subprocess.run('command -v dnsmasq || sudo apt-get install -y -qq --no-install-recommends dnsmasq-base > /dev/null', shell=True)
spec = importlib.util.spec_from_file_location('vm2', '.github/probe/vm2.py'); vm2 = importlib.util.module_from_spec(spec); spec.loader.exec_module(vm2)
vm2.Machine.all, vm2.START, vm2.Machine.made = vm.Machine.all, vm.START, 40
threading.Thread(target=install, args=('server-2019-ru=DC2',), daemon=True).start()
one = vm2.Machine('one', vm.copy(vm.WORK / 'server-2022-ru.qcow2', 'one'), lan=True).start(); one.ready(20); fresh(one); one.run(new, 5)
one.do('domain', 'dc-make'); one.do('domain', 'dc-fresh')
wait('server-2019-ru'); two = vm2.Machine('two', vm.copy(vm.WORK / 'server-2019-ru.qcow2', 'two'), lan=True).start(); two.ready(20); fresh(two); two.run(new, 5)
for box_, step_ in (two, 'dc2-make'), (two, 'dc2-fresh'), (one, 'dc-cut'), (two, 'dc2-cut'), (one, 'dc-uncut'), (two, 'dc2-heal'): box_.do('domain', step_); photo(box_, f'dc2-{step_}')
