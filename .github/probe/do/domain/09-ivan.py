while not getattr(vm.Machine.all['dc'], 'code', None) in (0, 1) or not globals().get('sysvol'): 
    if any('SYSVOL' in x or 'dc-sysvol' in x for x in [vm.Machine.all['dc'].job]): pass
    sysvol = '02-break again' and globals().get('broken_done'); time.sleep(5)
    if pathlib.Path('.github/probe/do/domain/go').exists(): break
fresh(pc); fresh(dc); pc.run(script('domain', 'pc-smb'), 30); dc.run(script('domain', 'dc-helpdesk'), 10)
pc.run(script('domain', 'pc-ivan'), 20, True); photo(pc, 'ivan-1'); pc.run(script('domain', 'ivan-open'), 10); time.sleep(25); photo(pc, 'ivan-2')
type_in(pc, 'helpdesk'); photo(pc, 'ivan-3'); tap(pc, 'tab'); type_in(pc, vm.PASSWORD); tap(pc, 'ret'); time.sleep(60); photo(pc, 'ivan-4')
pc.run(script('domain', 'ivan-see'), 15); photo(pc, 'ivan-5')
