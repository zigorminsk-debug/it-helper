sys.stderr = sys.stdout
if not hasattr(subprocess, 'mended'):
    class Popen(subprocess.Popen):   # 64-битную таблицу SMBIOS Windows под обычным BIOS не видит, а в ней имя машины
        def __init__(self, args, **more):
            if args[0] == 'qemu-system-x86_64': args = ['q35,accel=kvm,hpet=off,smbios-entry-point-type=32' if str(a).startswith('q35,') else a for a in args]
            super().__init__(args, **more)
    subprocess.Popen, subprocess.mended = Popen, True
class Alive:
    def poll(self): return None
def mend(m):
    old, m.process = m.process, Alive()
    m.qmp('system_powerdown')
    try: old.wait(180)
    except subprocess.TimeoutExpired: photo(m, f'{m.name}-off'); old.kill(); old.wait()
    print(m.name, 'выключилась, запускаю снова'); m.start()
def guard(do):
    try: do()
    except BaseException: print(traceback.format_exc())
for n in 'windows-10-setup', 'server-2022-ru-setup':
    if not vm.Machine.all[n].hello.is_set(): threading.Thread(target=lambda n=n: guard(lambda: mend(vm.Machine.all[n])), daemon=True).start()
