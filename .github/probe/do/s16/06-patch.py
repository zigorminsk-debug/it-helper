wait('server-2016-ru'); restart = "'перезагружаю'; shutdown.exe /r /t 3 /f; exit 0"
m = clone('server-2016-ru', 'patch2').start(); m.ready(20); fresh(m)
m.run("Get-ChildItem C:\\Windows\\servicing\\Version | ForEach-Object Name; Get-ChildItem 'HKLM:\\SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Component Based Servicing\\Version' -ErrorAction SilentlyContinue | Out-String; (Get-Item 'HKLM:\\SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Component Based Servicing\\Version').Property", 5)
for p in 'get', 'after':
    m.run(script('patch', p), 150)
    if p == 'get': m.run(restart, 120, True)
photo(m, 'patch2-end'); m.stop()
