while vm.Machine.all['patch2'].process.poll() is None: time.sleep(5)
stub = vm.Machine.all['patch2'].start(); stub.ready(20); fresh(stub)
stub.run("""[Net.ServicePointManager]::SecurityProtocol = 3072; $w = New-Object Net.WebClient; $w.DownloadFile('https://go.microsoft.com/fwlink/?LinkID=870379&arch=x64', 'C:\\vm\\up.exe'); (Get-Item C:\\vm\\up.exe).VersionInfo.FileVersion
$log = 'C:\\Windows\\Temp\\MpSigStub.log'; Remove-Item $log -ErrorAction SilentlyContinue
$p = Start-Process C:\\vm\\up.exe -Wait -PassThru; "код $('0x{0:x8}' -f $p.ExitCode)"; Get-Content $log -Tail 60; Get-ChildItem 'C:\\ProgramData\\Microsoft\\Windows Defender' | ForEach-Object Name
. C:\\it-helper\\tests\\use.ps1; $toolsFile = 'C:\\it-helper\\tools.ps1'; Use updates-find; $data.List | ForEach-Object { "$($_.Id) | $($_.Title) | $($_.On)" }
$one = @($data.List | Where-Object { $_.Title -match 'KB4052623|KB2267602' }); if ($one) { Use updates-install @{ Ids = @($one.Id) }; Get-MpComputerStatus | Select-Object AMProductVersion, AMEngineVersion | Format-List | Out-String }""", 60)
