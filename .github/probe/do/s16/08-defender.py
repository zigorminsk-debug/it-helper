box = clone('server-2016-ru', 'def2').start(); box.ready(20); fresh(box)
box.run(""". C:\\it-helper\\tests\\use.ps1; $toolsFile = 'C:\\it-helper\\tools.ps1'; Use 'defender-update'; "$bad"
Get-MpComputerStatus | Select-Object AMEngineVersion, AMProductVersion, AntivirusSignatureLastUpdated | Format-List | Out-String; Test-Here""", 60); box.stop()
