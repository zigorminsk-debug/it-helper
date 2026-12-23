def_box = clone('server-2016-ru', 'def3').start(); def_box.ready(20); fresh(def_box)
def_box.run(""". C:\\it-helper\\tests\\use.ps1; $toolsFile = 'C:\\it-helper\\tools.ps1'; Use 'defender-update'; "$bad"; Test-Here; Use updates; "Защитник: $($data.Open.Defender | ConvertTo-Json -Compress)" """, 60); def_box.stop()
