import getpass
while not (ssh / 'authorized_keys').exists(): time.sleep(5)
m = clone('server-2022-ru', 'linux').start(); m.ready(20); fresh(m)
key = re.search(r'ключ: (\S+ \S+)', m.run(script('roles', 'key'), 5)).group(1)
with open(ssh / 'authorized_keys', 'a') as f: f.write(key + ' vm2\n')
m.run(script('roles', f'linux={getpass.getuser()}@10.0.2.2'), 15); m.stop()
