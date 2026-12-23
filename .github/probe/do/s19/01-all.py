wait('server-2019-ru')
restart = ("'перезагружаю'; shutdown.exe /r /t 3 /f; exit 0", 90, True)
together(('server-2019-ru', 'test', (ps('test'), 60)), ('server-2019-ru', 'tools', (ps('tools'), 90)), ('server-2019-ru', 'patch', (script('patch', 'get'), 150), restart, (script('patch', 'after'), 60)))
together(('server-2019-ru', 'app', (ps('app'), 60)))
