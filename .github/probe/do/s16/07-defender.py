wait('server-2016-ru'); m = clone('server-2016-ru', 'def').start(); m.ready(20); fresh(m)
m.run(ps('look'), 15)
m.run("""Get-MpComputerStatus | Select-Object AMEngineVersion, AMProductVersion, AntivirusSignatureLastUpdated, AMServiceEnabled | Format-List | Out-String
foreach ($s in 'MicrosoftUpdateServer', 'MMPC') { try { Update-MpSignature -UpdateSource $s -ErrorAction Stop; "$s вышло" } catch { "$s $_ | $($_.FullyQualifiedErrorId)" } }
. C:\\it-helper\\tests\\use.ps1; $toolsFile = 'C:\\it-helper\\tools.ps1'; Use 'defender-update'; "$bad"
Get-MpComputerStatus | Select-Object AMEngineVersion, AMProductVersion, AntivirusSignatureLastUpdated | Format-List | Out-String""", 40)
m.stop()
