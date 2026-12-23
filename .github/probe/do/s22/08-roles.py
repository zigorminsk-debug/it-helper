box = vm.Machine.all['roles']; fresh(box)   # имена в командах общие: одинаковые переменные двух команд мешают друг другу
for part_name in 'backup', 'sql': box.run(script('roles', part_name), 60); photo(box, f'roles-{part_name}2')
box.run(script('roles', 'rds-add'), 30, True); box.run(script('roles', 'rds'), 30)
box.run(script('roles', 'net-reset'), 15, True); box.run(script('roles', 'net-after'), 15); box.stop()
