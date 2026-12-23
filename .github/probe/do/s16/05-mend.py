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
n = 'server-2016-ru-setup'; big = 0
while n not in vm.Machine.all or not getattr(vm.Machine.all[n], 'process', None): time.sleep(5)
m = vm.Machine.all[n]
while not m.hello.is_set() and big < 4:   # снимок рабочего стола весит больше 150 КБ, снимок установщика — меньше
    time.sleep(30); m.shot('photo'); time.sleep(1); big = big + 1 if (m.files / 'photo.png').stat().st_size > 150000 else 0
if not m.hello.is_set(): photo(m, 'before-mend'); mend(m)
