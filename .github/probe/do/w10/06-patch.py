wait('windows-10'); restart = "'перезагружаю'; shutdown.exe /r /t 3 /f; exit 0"
m = clone('windows-10', 'patch2').start(); m.ready(20); fresh(m)
for p in 'get', 'after', 'paid', 'rolled':
    m.run(script('patch', p), 120)
    if p in ('get', 'paid'): m.run(restart, 90, True)
photo(m, 'patch2-end'); m.stop()
