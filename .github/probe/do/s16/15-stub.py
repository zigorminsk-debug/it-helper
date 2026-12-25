print('машина', stub.process.poll()); 
if stub.process.poll() is not None: stub.start(); stub.ready(20)
stub.run("""(Get-MpComputerStatus).AMProductVersion; Restart-Service WinDefend -ErrorAction SilentlyContinue; Start-Sleep 20; (Get-MpComputerStatus).AMProductVersion; shutdown.exe /r /t 3 /f; exit 0""", 60, True); fresh(stub)
stub.run(""". C:\\it-helper\\tests\\use.ps1; $toolsFile = 'C:\\it-helper\\tools.ps1'; (Get-MpComputerStatus).AMProductVersion; Use 'defender-update'; "$bad"; (Get-MpComputerStatus).AMProductVersion""", 60); stub.stop()
