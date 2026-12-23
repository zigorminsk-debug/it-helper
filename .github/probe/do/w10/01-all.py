wait('windows-10')
restart = ("'перезагружаю'; shutdown.exe /r /t 3 /f; exit 0", 90, True)
together(('windows-10', 'test', (ps('test'), 60)), ('windows-10', 'tools', (ps('tools'), 90)), ('windows-10', 'patch', (script('patch', 'get'), 150), restart, (script('patch', 'after'), 60)))
together(('windows-10', 'app', (ps('app'), 60)))
