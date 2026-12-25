vm.Machine.all['roles'].process.kill(); box = clone('server-2022-ru', 'roles2', memory='5G').start(); box.ready(20); fresh(box)
for part_name in 'iis', 'backup', 'sql': box.run(script('roles', part_name), 60); photo(box, f'roles2-{part_name}')
box.run(script('roles', 'rds-add'), 30, True); box.run(script('roles', 'rds'), 30)
box.run(script('roles', 'net-reset'), 15, True); box.run(script('roles', 'net-after'), 15); photo(box, 'roles2-end'); box.stop()
