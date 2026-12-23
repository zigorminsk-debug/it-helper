for i in range(20):
    for n in ('server-2022-ru-setup', 'windows-10-setup'):
        m = vm.Machine.all.get(n)
        if m and getattr(m, 'process', None) and m.process.poll() is None and not ready.get(n[:-6]): photo(m, f'{n}-{i:02d}')
    time.sleep(150)
