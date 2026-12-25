#!/usr/bin/env python3
"""Испытывает программу в виртуальных машинах с Windows, которых на GitHub нет: русская, старая, без обновлений, в домене.

Ставит Windows с пробного образа Microsoft без участия человека, снимает с неё чистые копии и в каждой выполняет свою часть испытаний.
Внутри машины задания выполняет vm.ps1: берёт их отсюда по HTTP и отдаёт всё, что они напечатали.
Запуск: tests/vm.py server-2019-ru (или другая Windows из списка WINDOWS), tests/vm.py domain. Снимки экрана и журналы остаются в папке files.
Нужны KVM, qemu-system-x86, qemu-utils, genisoimage, 40 ГБ на диске, а для домена ещё sudo и dnsmasq-base."""
import concurrent.futures, getpass, http.server, json, os, pathlib, re, shutil, socket, subprocess, sys, threading, time, traceback

ROOT = pathlib.Path(__file__).resolve().parent.parent
WORK = pathlib.Path(os.environ.get('VM_DIR', '/mnt/vm'))
PASSWORD = 'Vm-2026-pass'
EVAL = 'https://go.microsoft.com/fwlink/p/?LinkID={}&clcid=0x419&culture=ru-ru&country=RU'
WINDOWS = {   # образ, язык, какая редакция в образе, встроенный администратор
    'server-2022-ru': (EVAL.format(2195280), 'ru-RU', 2, 'Администратор'),
    'server-2019-ru': (EVAL.format(2195167), 'ru-RU', 2, 'Администратор'),
    'server-2016-ru': (EVAL.format(2195174), 'ru-RU', 2, 'Администратор'),
    'windows-10': ('https://software-static.download.prss.microsoft.com/dbazure/988969d5-f34g-4e03-ac9d-1f9786c66750/19045.2006.220908-0225.22h2_release_svc_refresh_CLIENTENTERPRISEEVAL_OEMRET_x64FRE_en-us.iso', 'en-US', 1, 'Administrator'),
}
START = time.time()
ITSELF = 'dc-make', 'dc2-make', 'pc-join', 'pc-ivan', 'rds-add', 'net-reset'   # эти части перезагружают машину сами
KEYS = {' ': 'spc', '\n': 'ret', '\t': 'tab', '-': 'minus', '.': 'dot', '\\': 'backslash'}
failed = []


def say(text):
    print(f'[{(time.time() - START) / 60:5.1f}] {text}', flush=True)


def fail(name, text):
    failed.append(f'{name}: {text}')
    if os.environ.get('GITHUB_ACTIONS'):
        print(f'::error title={name}::{text.strip()[:900]}', flush=True)


def sh(*args, **more):
    return subprocess.run([str(a) for a in args], check=True, **more)


def lan_port(number):
    """Место в общей сети для ещё одной машины. Сеть — мост на хосте, адреса и имена раздаёт dnsmasq. Хост в ней 10.0.2.2, DNS 10.0.2.3, как в сети, которую qemu даёт одной машине.
    Своя сеть qemu на двоих не годится: она отвечает и на чужие пакеты и рвёт машинам соединения между собой."""
    if not pathlib.Path('/sys/class/net/vm0').exists():
        for line in ('ip link add vm0 type bridge', 'ip addr add 10.0.2.2/24 dev vm0', 'ip addr add 10.0.2.3/24 dev vm0', 'ip link set vm0 up', 'sysctl -qw net.ipv4.ip_forward=1',
                     'iptables -I FORWARD -i vm0 -j ACCEPT', 'iptables -I FORWARD -o vm0 -j ACCEPT', 'iptables -t nat -A POSTROUTING -s 10.0.2.0/24 ! -d 10.0.2.0/24 -j MASQUERADE',
                     'dnsmasq --interface=vm0 --except-interface=lo --bind-interfaces --no-hosts --dhcp-range=10.0.2.16,10.0.2.99,12h --dhcp-option=3,10.0.2.2 --dhcp-option=6,10.0.2.3'):
            sh('sudo', *line.split())
    port = f'vm0-{number}'
    sh('sudo', 'ip', 'tuntap', 'add', 'dev', port, 'mode', 'tap', 'user', getpass.getuser())
    sh('sudo', 'ip', 'link', 'set', port, 'master', 'vm0', 'up')
    return port


class Machine:
    all, made = {}, 0

    def __init__(self, name, disk, memory='4G', cpus=2, lan=False):
        self.name, self.disk, self.memory, self.cpus = name, disk, memory, cpus
        self.job, self.out, self.code, self.hello = '', [], None, threading.Event()
        self.files = WORK / 'files' / name
        self.files.mkdir(parents=True, exist_ok=True)
        Machine.all[name] = self
        Machine.made += 1
        self.mac = f'52:54:00:00:00:{Machine.made:02x}'
        self.net = f'tap,id=n0,ifname={lan_port(Machine.made)},script=no,downscript=no' if lan else 'user,id=n0'

    def start(self, *more):
        self.hello.clear()
        self.control = WORK / f'{self.name}.qmp'
        self.process = subprocess.Popen([   # smbios…=32: 64-битную таблицу Windows под обычным BIOS не видит, а по серийному номеру из неё машина узнаёт своё имя
            'qemu-system-x86_64', '-name', self.name, '-machine', 'q35,accel=kvm,hpet=off,smbios-entry-point-type=32', '-smp', str(self.cpus), '-m', self.memory,
            '-cpu', 'host,hv-relaxed,hv-vapic,hv-spinlocks=0x1fff,hv-vpindex,hv-synic,hv-stimer,hv-time,hv-frequencies',
            '-smbios', f'type=1,serial={self.name}', '-rtc', 'base=utc,driftfix=slew', '-vga', 'std', '-display', 'none', '-usb', '-device', 'usb-tablet',
            '-drive', f'file={self.disk},if=none,id=d0,cache=unsafe,discard=unmap,detect-zeroes=unmap', '-device', 'ide-hd,drive=d0,bus=ide.0,rotation_rate=1',
            '-netdev', self.net, '-device', f'e1000e,netdev=n0,mac={self.mac}',
            '-qmp', f'unix:{self.control},server=on,wait=off', *more], stdout=sys.stdout, stderr=sys.stdout)
        return self

    def qmp(self, command, **arguments):
        with socket.socket(socket.AF_UNIX) as s:
            s.settimeout(20)
            s.connect(str(self.control))
            f = s.makefile('rw')
            f.readline()
            for line in {'execute': 'qmp_capabilities'}, {'execute': command, 'arguments': arguments}:
                f.write(json.dumps(line) + '\n')
                f.flush()
                while 'event' in (answer := json.loads(f.readline())):
                    pass
        return answer

    def shot(self, name):
        try:
            return self.qmp('screendump', filename=str(self.files / f'{name}.png'), format='png')
        except (OSError, ValueError) as e:
            say(f'{self.name}: снимка нет, {e}')

    def ready(self, minutes, step=2):
        """Ждёт, пока внутри запустится vm.ps1. По дороге снимает экран: если установка встала, видно, на чём."""
        for i in range(int(minutes * 60 / 15)):
            if self.hello.wait(15):
                return self
            if self.process.poll() is not None:
                raise SystemExit(f'{self.name}: qemu закончил с кодом {self.process.returncode}')
            if i % (4 * step) == 0:
                self.shot('boot')
        self.shot('stuck')
        raise TimeoutError(f'{self.name}: Windows не ответила за {minutes} мин')

    def run(self, script, minutes=60, restart=False):
        """Выполняет сценарий PowerShell и возвращает его вывод. restart — сценарий сам перезагружает машину."""
        self.out, self.code, self.job = [], None, script
        self.hello.clear()
        until, look, last, still = time.time() + minutes * 60, 0, None, 0
        while time.time() < until:
            if time.time() > look:   # на экране часы: не меняется четверть часа — машина зависла
                self.shot('look')
                now, look = (self.files / 'look.png').read_bytes(), time.time() + 180
                still, last = (still + 1 if now == last else 0), now
                if still == 5:
                    self.process.kill()
                    raise RuntimeError('машина зависла')
            if self.hello.wait(1) if restart else self.code is not None:
                break
            if restart and self.code:   # до перезагрузки не дошло
                break
            if self.process.poll() is not None:
                raise SystemExit(f'{self.name}: qemu закончил с кодом {self.process.returncode}')
            time.sleep(1)
        else:
            self.shot('timeout')
            tail = ''.join(self.out)[-400:].replace('\r', '').replace('\n', ' | ')
            fail(self.name, f'задание не закончилось за {minutes} мин. Остановилось на: {tail}')
        return ''.join(self.out)

    def do(self, name, *args):
        """Выполняет сценарий из папки tests или перезагружает машину: reboot."""
        if name == 'reboot':
            return self.run('shutdown.exe /r /t 3 /f; exit 0', 120, True)
        return self.run(f'powershell -NoProfile -ExecutionPolicy Bypass -File C:\\it-helper\\tests\\{name}.ps1 {" ".join(args)}; exit $LASTEXITCODE', 180, bool(args) and args[0] in ITSELF)

    def type(self, text):
        """Нажимает клавиши, как человек: сценарию недоступен защищённый экран, где Windows спрашивает имя и пароль администратора."""
        for c in text:
            self.qmp('send-key', keys=[dict(type='qcode', data=k) for k in (['shift'] if c.isupper() else []) + [KEYS.get(c, c.lower())]])
            time.sleep(.15)

    def stop(self):
        if self.process.poll() is None:
            self.job = 'Stop-Computer -Force'
            try:
                self.process.wait(240)
            except subprocess.TimeoutExpired:
                self.shot('shutdown')
                self.process.kill()
                self.process.wait()


class Answers(http.server.BaseHTTPRequestHandler):
    protocol_version = 'HTTP/1.1'

    def send(self, body=b''):
        self.send_response(200)
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        m = Machine.all[self.path.split('/')[1]]
        m.job, job = '', m.job
        self.send(job.encode())

    def do_POST(self):
        _, name, what, *rest = self.path.split('/')
        m, body = Machine.all[name], self.rfile.read(int(self.headers['Content-Length']))
        if what == 'hello':
            say(f'{name}: {body.decode()}')
            m.hello.set()
        elif what == 'out':
            m.out.append(body.decode(errors='replace'))
            print(f'{name}| {m.out[-1]}', end='', flush=True)
            if m.out[-1].startswith('СБОЙ'):
                fail(name, m.out[-1])
            with open(m.files / 'log.txt', 'a', encoding='utf-8') as log:
                log.write(m.out[-1])
        elif what == 'file':
            (m.files / pathlib.PurePosixPath(rest[0]).name).write_bytes(body)
        elif what == 'end':
            m.code = int(body)
        self.send()

    def log_message(self, *args):
        pass


def install(system, name='PC1', memory='8G', cpus=4):
    """Ставит Windows и возвращает диск, с которого можно снимать копии. Вставшая установка начинается заново."""
    url, lang, image, admin = WINDOWS[system]
    WORK.mkdir(parents=True, exist_ok=True)
    disk, iso, answers = WORK / f'{system}.qcow2', WORK / f'{system}.iso', WORK / f'{system}-answers'
    if not iso.exists():
        say(f'{system}: скачиваю образ')
        sh('curl', '-sSL', '--fail', '--retry', 5, '-o', iso, url)
    for n in (1, 2):
        m = None
        try:
            say(f'{system}: {iso.stat().st_size / 2**30:.1f} ГБ, ставлю')
            shutil.rmtree(answers, ignore_errors=True)
            answers.mkdir()
            keys = '0409:00000409;0419:00000419' if lang == 'ru-RU' else '0409:00000409'
            text = (ROOT / 'tests/vm.xml').read_text(encoding='utf-8')
            for word, value in dict(LANG=lang, KEYS=keys, IMAGE=image, NAME=name, ADMIN=admin, PASSWORD=PASSWORD).items():
                text = text.replace(f'%{word}%', str(value))
            (answers / 'Autounattend.xml').write_text(text, encoding='utf-8')
            shutil.copy(ROOT / 'tests/vm.ps1', answers)
            shutil.copytree(ROOT, answers / 'repo', ignore=shutil.ignore_patterns('.git'))
            sh('genisoimage', '-quiet', '-J', '-joliet-long', '-r', '-input-charset', 'utf-8', '-V', 'ANSWERS', '-o', WORK / f'{system}-answers.iso', answers)
            if disk.exists():
                disk.unlink()
            sh('qemu-img', 'create', '-q', '-f', 'qcow2', disk, '64G')
            m = Machine(f'{system}-setup', disk, memory, cpus)
            m.start('-boot', 'order=c,once=d', '-drive', f'file={iso},if=none,id=c0,media=cdrom,readonly=on', '-device', 'ide-cd,drive=c0,bus=ide.1',
                    '-drive', f'file={WORK}/{system}-answers.iso,if=none,id=c1,media=cdrom,readonly=on', '-device', 'ide-cd,drive=c1,bus=ide.2')
            m.ready(90)
            return m
        except (TimeoutError, RuntimeError, SystemExit) as e:
            if n == 2:
                raise
            say(f'{system}: установка встала, пробую заново: {e}')
            if m is not None and m.process.poll() is None:
                m.process.kill()
                m.process.wait()


_copy = threading.Lock()


def copy(base, name):
    disk = WORK / f'{name}.qcow2'
    if disk.exists():
        disk.unlink()   # после сбоя могла остаться полукопия
    with _copy:   # одновременные копии не дерутся за один исходный образ
        try:
            sh('qemu-img', 'create', '-q', '-f', 'qcow2', '-F', 'qcow2', '-b', base, disk, stderr=subprocess.STDOUT)
        except subprocess.CalledProcessError as e:
            raise RuntimeError(f'qemu-img: {((e.output or b"").decode(errors="replace")).strip() or e}') from e
    return disk


def serve():
    server = http.server.ThreadingHTTPServer(('0.0.0.0', 8000), Answers)
    server.handle_error = lambda *args: None if isinstance(sys.exc_info()[1], ConnectionError) else traceback.print_exc()   # машина выключилась, не договорив
    threading.Thread(target=server.serve_forever, daemon=True).start()


def part(system, name, *steps, memory='4G', again=True):
    """Одна часть испытаний в своей чистой копии машины."""
    try:
        m = Machine(name, copy(WORK / f'{system}.qcow2', name), memory).start()
        m.ready(20)
        for step in steps:
            meet(m) if step == 'linux' else m.do(*step.split())
            if m.code and name not in ' '.join(failed):
                fail(name, f'{step}: код {m.code}')
        m.shot('end')
        m.stop()
    except RuntimeError as e:   # изредка виртуальная машина на GitHub встаёт насмерть
        say(f'{name}: {e}')
        part(system, name, *steps, memory=memory, again=False) if again else fail(name, f'{e} дважды')
    except BaseException as e:
        fail(name, f'{type(e).__name__}: {e}')


def meet(m):
    """Пускает машину по SSH на этот хост: он и есть настоящий Linux, который она проверит."""
    key = re.search(r'ключ: (\S+ \S+)', m.do('roles', 'key')).group(1)
    home = pathlib.Path.home() / '.ssh'
    home.mkdir(mode=0o700, exist_ok=True)
    with open(home / 'authorized_keys', 'a') as f:
        f.write(f'{key} vm\n')
    (home / 'authorized_keys').chmod(0o600)
    sh('sudo', 'systemctl', 'start', 'ssh')
    m.do('roles', f'linux={getpass.getuser()}@10.0.2.2')


def prepare(system, name='PC1'):
    m = install(system, name, '6G')
    m.run('powershell -NoProfile -ExecutionPolicy Bypass -File C:\\it-helper\\build.ps1; exit $LASTEXITCODE', 20)
    m.stop()


def single(system):
    prepare(system)
    patch = ['patch get', 'reboot', 'patch after'] + (['patch paid', 'reboot', 'patch rolled'] if system == 'windows-10' else [])
    parts = [('test', 'test'), ('tools', 'tools'), ('patch', *patch), ('app', 'app -Shots C:\\vm\\files')]
    if system == 'server-2022-ru':
        parts.append(('roles', 'linux', *(f'roles {p}' for p in ('iis', 'backup', 'sql', 'rds-add', 'rds', 'net-reset', 'net-after'))))
    with concurrent.futures.ThreadPoolExecutor(3) as pool:   # больше трёх машин сразу на GitHub не помещается: там 4 процессора и 16 ГБ памяти
        list(pool.map(lambda p: part(system, *p), parts))


def domain():
    """Два контроллера домена и компьютер в нём. Поломки настоящие, а чинят их команды из отчёта."""
    # по очереди: одновременно установки упирались в медленный день и не отвечали за отведённое время
    for p in [('server-2022-ru', 'DC1'), ('windows-10', 'PC1'), ('server-2019-ru', 'DC2')]:
        prepare(*p)   # у копии с диска DC1 был бы тот же SID, и домен её не принял бы
    dc = Machine('dc', copy(WORK / 'server-2022-ru.qcow2', 'dc'), lan=True).start()
    dc.ready(20)
    for step in 'dc-make', 'dc-fresh', 'dc-helpdesk':
        dc.do('domain', step)
    pc = Machine('pc', copy(WORK / 'windows-10.qcow2', 'pc'), lan=True).start()
    pc.ready(20)
    for m, step in ((pc, 'pc-join'), (pc, 'pc-fresh'), (pc, 'pc-dns'), (pc, 'pc-time'), (pc, 'pc-lock'), (dc, 'dc-unlock'), (pc, 'pc-lock'), (dc, 'dc-lock'), (pc, 'pc-smb'),
                    (dc, 'dc-trust'), (pc, 'pc-trust'), (dc, 'dc-sysvol'), (pc, 'pc-ivan'), (pc, 'ivan-open')):
        m.do('domain', step)
    time.sleep(20)
    pc.shot('uac')
    pc.type(f'helpdesk\t{PASSWORD}\n')
    pc.do('domain', 'ivan-see')
    pc.shot('end')
    pc.stop()
    dc2 = Machine('dc2', copy(WORK / 'server-2019-ru.qcow2', 'dc2'), lan=True).start()
    dc2.ready(20)
    for m, step in (dc2, 'dc2-make'), (dc2, 'dc2-fresh'), (dc, 'dc-cut'), (dc2, 'dc2-cut'), (dc, 'dc-uncut'), (dc2, 'dc2-heal'):
        m.do('domain', step)
    dc2.stop()
    dc.stop()


if __name__ == '__main__':
    serve()
    try:
        domain() if sys.argv[1] == 'domain' else single(sys.argv[1])
    except BaseException as e:
        fail(sys.argv[1], f'{type(e).__name__}: {e}')
    say(f'сбоев: {len(failed)}')
    print('\n'.join(failed))
    sys.exit(bool(failed))
