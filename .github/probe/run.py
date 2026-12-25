"""Проба: ставит Windows, держит машины включёнными и выполняет команды, которые приходят коммитами в .github/probe/do/ИМЯ/*.py.
Журнал и снимки экрана выкладывает в check-runs того коммита, с которого началась."""
import base64, concurrent.futures, glob, json, os, pathlib, re, subprocess, sys, threading, time, traceback
sys.path.insert(0, 'tests')
import vm

REPO, SHA, BRANCH, ME = (os.environ[k] for k in ('GITHUB_REPOSITORY', 'GITHUB_SHA', 'GITHUB_REF_NAME', 'PROBE'))
buffer, lock, real, count = [], threading.Lock(), sys.stdout, [0]


class Tee:
    def write(self, s):
        real.write(s)
        with lock: buffer.append(s)
    def flush(self): real.flush()
    def fileno(self): return real.fileno()


def post(name, text):
    body = dict(name=name, head_sha=SHA, status='completed', conclusion='neutral', output=dict(title=name, summary='проба', text=text[:65000] or '-'))
    for i in range(4):
        r = subprocess.run(['gh', 'api', f'repos/{REPO}/check-runs', '--input', '-', '--jq', '.id'], input=json.dumps(body).encode(), capture_output=True)
        if r.returncode == 0: return
        time.sleep(5)
    real.write(f'не выложено {name}: {r.stderr[:300]}\n')


def flush():
    while True:
        time.sleep(45)
        with lock: text = ''.join(buffer); buffer.clear()
        for i in range(0, len(text), 30000):
            count[0] += 1; post(f'log-{ME}-{count[0]:04d}', text[i:i + 30000])


def picture(path, name):
    b = base64.b64encode(pathlib.Path(path).read_bytes()).decode(); n = -(-len(b) // 65000)
    for i in range(n): post(f'img-{ME}-{name}-{i + 1}of{n}', b[i * 65000:(i + 1) * 65000])


def photo(m, name=''):
    name = name or f'{m.name}-{time.strftime("%H%M%S")}'; m.shot('photo'); time.sleep(.5); picture(m.files / 'photo.png', name); print('снимок', name)


KEYS = {'-': 'minus', '.': 'dot', '\\': 'backslash', ' ': 'spc', '\n': 'ret', '\t': 'tab', '/': 'slash', ',': 'comma', ';': 'semicolon', '=': 'equal'}
def tap(m, *keys): m.qmp('send-key', keys=[dict(type='qcode', data=k) for k in keys]); time.sleep(.15)
def type_in(m, text):
    for c in text: tap(m, *(['shift'] if c.isupper() else []), KEYS.get(c, c.lower()))
def click(m, x, y, w=1024, h=768):
    m.qmp('input-send-event', events=[dict(type='abs', data=dict(axis=a, value=int(v * 32767 / s))) for a, v, s in (('x', x, w), ('y', y, h))]); time.sleep(.2)
    for down in True, False: m.qmp('input-send-event', events=[dict(type='btn', data=dict(down=down, button='left'))]); time.sleep(.1)


plain = vm.Answers.do_GET
def get(self):
    if self.path == '/repo.zip': return self.send(subprocess.run(['git', 'archive', '--format=zip', 'HEAD'], capture_output=True, check=True).stdout)
    plain(self)
vm.Answers.do_GET = get
def fresh(m): m.run("$ErrorActionPreference = 'Stop'; (New-Object Net.WebClient).DownloadFile('http://10.0.2.2:8000/repo.zip', 'C:\\vm\\repo.zip'); $ProgressPreference = 'SilentlyContinue'; Expand-Archive C:\\vm\\repo.zip C:\\it-helper -Force; 'файлы обновлены'", 5)
def ps(name): return pathlib.Path(f'.github/probe/{name}.ps1').read_text(encoding='utf-8-sig')
def script(name, *args): return f'powershell -NoProfile -ExecutionPolicy Bypass -File C:\\it-helper\\tests\\{name}.ps1 {" ".join(args)}; "код $LASTEXITCODE"; exit $LASTEXITCODE'
def pictures(m):
    for f in sorted(m.files.glob('*.png')):
        if f.stem not in ('boot', 'photo') and f.stat().st_mtime > m.__dict__.get('shown', 0): picture(f, f'{m.name}-{f.stem}')
    m.shown = time.time()
def part(system, name, *steps, memory='4G'):
    m = clone(system, name, memory=memory).start(); m.ready(20)
    for text, minutes, *restart in steps: m.run(text, minutes, bool(restart)); pictures(m)
    photo(m, f'{name}-end'); m.stop(); return m
def together(*parts):
    all = [threading.Thread(target=lambda p=p: guard(lambda: part(*p)), daemon=True) for p in parts]
    for t in all: t.start(); time.sleep(20)
    for t in all: t.join()
def guard(do):
    try: do()
    except BaseException: print(traceback.format_exc())
def clone(system, name, **more): return vm.Machine(name, vm.copy(vm.WORK / f'{system}.qcow2', name), **more)


ready = {}
def wait(*systems):
    while not all(ready.get(s) for s in systems): time.sleep(5)
def install(what):
    system, _, name = what.partition('=')
    try:
        m = vm.install(system, name or 'PC1', os.environ.get('MEMORY', '6G'), 3)
        m.run(ps('info'), 15); m.run(ps('build'), 15); m.stop(); ready[system] = True; vm.say(f'{system}: чистый диск готов')
    except BaseException:
        vm.say(f'{system}: {traceback.format_exc()}'); m = vm.Machine.all.get(f'{system}-setup')
        if m: photo(m, f'{system}-stuck')


def run(name, code):
    vm.say(f'команда {name}')
    try: exec(compile(code, name, 'exec'), globals())
    except BaseException: print(f'{name}: {traceback.format_exc()}')
    vm.say(f'команда {name} закончена')


sys.stdout = Tee(); threading.Thread(target=flush, daemon=True).start(); vm.serve()
threading.Thread(target=lambda: list(concurrent.futures.ThreadPoolExecutor(3).map(install, os.environ['SYSTEMS'].split())), daemon=True).start()
done, until = set(), time.time() + float(os.environ.get('HOURS', '5')) * 3600
while time.time() < until and not pathlib.Path('/tmp/stop').exists():
    subprocess.run(['git', 'fetch', '-q', 'origin', BRANCH]); subprocess.run(['git', 'reset', '-q', '--hard', 'FETCH_HEAD'])
    for f in sorted(glob.glob(f'.github/probe/do/{ME}/*.py')):
        if f in done: continue
        done.add(f); threading.Thread(target=run, args=(pathlib.Path(f).name, pathlib.Path(f).read_text(encoding='utf-8')), daemon=True).start(); time.sleep(1)
    time.sleep(15)
time.sleep(60)
