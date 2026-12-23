print(subprocess.run('df -h / /mnt; free -m; du -sh $VM_DIR/*.qcow2; ps aux --sort=-rss | head -6 | cut -c1-120', shell=True, capture_output=True, text=True).stdout)
for name_, box_ in list(vm.Machine.all.items()):
    try: print(name_, box_.process.poll(), box_.qmp('query-status') if box_.process.poll() is None else '')
    except Exception as e_: print(name_, repr(e_))
