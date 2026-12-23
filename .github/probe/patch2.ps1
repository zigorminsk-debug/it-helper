$toolsFile = 'C:\it-helper\tools.ps1'; $failed = 0; . C:\it-helper\tests\use.ps1; $ErrorActionPreference = 'Continue'
function Show-State { Use updates; $x = $data.Open; "    $($data.System), сборка $($x.System), заплатка $($x.Last.Kb) $($x.Last.Build) от $($x.Last.Day), внеплановая: $($x.Last.Odd), стоит: $($x.Last.Have), конец поддержки: $($x.End.Day) $($x.End.Paid)"; "    открыто: $((@($x.Cve | Where-Object Open).Id) -join ', ')"; "    .NET: $($x.Net | ConvertTo-Json -Compress -Depth 3)"; "    ждёт перезагрузки: $($data.Restart), свежая: $($data.Fresh) $($data.Why)" }

"загрузилась: $((Get-CimInstance Win32_OperatingSystem).LastBootUpTime)"; Show-State; Get-HotFix | ForEach-Object { "    $($_.HotFixID) $($_.InstalledOn)" }
Get-WinEvent -LogName Setup -MaxEvents 12 -EA 0 | ForEach-Object { "    setup: $($_.TimeCreated) $($_.Id) $($_.Message)" }
$kb = Get-Content C:\vm\kb.txt; Use update-get @{ Name = $kb }
Use updates-find; $data.List | ForEach-Object { "        $($_.Title) | $($_.Size) | драйвер: $($_.Driver) | отмечено: $($_.On)" }
exit 0
