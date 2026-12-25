patched = vm.Machine.all['patch2']; patched.run("'перезагружаю'; shutdown.exe /r /t 3 /f; exit 0", 120, True)
patched.run(script('patch', 'after'), 60); photo(patched, 'patch2-end'); patched.stop()
