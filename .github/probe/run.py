import concurrent.futures, os, pathlib, sys, traceback
sys.path.insert(0, 'tests')
import vm

system, here = os.environ['SYSTEM'], pathlib.Path('.github/probe')
def text(name): return (here / f'{name}.ps1').read_text(encoding='utf-8-sig')

vm.serve()
m = vm.install(system)
m.shot('desktop')
m.run(text('info'), 15)
m.run(text('build'), 15)
m.stop()
vm.say('чистый диск готов')

def part(name, *steps):
    try:
        p = vm.Machine(name, vm.copy(m.disk, name)).start()
        p.ready(15)
        for script, minutes, *restart in steps:
            p.run(text(script), minutes, bool(restart))
        p.shot('end')
        p.process.kill()
        vm.say(f'{name}: закончено')
    except BaseException:
        vm.say(f'{name}: {traceback.format_exc()}')

parts = [('test', ('test', 45)), ('app', ('app', 45)), ('tools', ('tools', 80)), ('patch', ('patch1', 120), ('restart', 60, True), ('patch2', 40))]
with concurrent.futures.ThreadPoolExecutor(3) as pool:
    list(pool.map(lambda p: part(*p), parts))
