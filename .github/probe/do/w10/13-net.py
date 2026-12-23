nc = vm.Machine.all['def3'].start(); nc.ready(20); fresh(nc)
nc.run(""". C:\\it-helper\\tests\\use.ps1; $toolsFile = 'C:\\it-helper\\tools.ps1'; Use net-share @{ Name = '\\\\localhost\\none' }; Use disk-clean; Use wu-reset; "ошибка: $bad" """, 20); nc.stop()
