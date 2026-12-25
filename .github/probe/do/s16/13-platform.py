while vm.Machine.all['patch2'].process.poll() is None: time.sleep(10)
again = vm.Machine.all['patch2'].start(); again.ready(20); fresh(again)
again.run(""". C:\\it-helper\\tests\\use.ps1; $toolsFile = 'C:\\it-helper\\tools.ps1'; Use 'defender-update'; "$bad"; Test-Here; Use updates; "Защитник: $($data.Open.Defender | ConvertTo-Json -Compress) .NET: $($data.Open.Net | ConvertTo-Json -Compress)" """, 60); again.stop()
