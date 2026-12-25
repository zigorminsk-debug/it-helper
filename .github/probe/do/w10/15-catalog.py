cat_box = vm.Machine.all['def3'].start(); cat_box.ready(20); fresh(cat_box)
cat_box.run("""$env:DIAG_TEST = 1; . ([scriptblock]::Create([IO.File]::ReadAllText('C:\\it-helper\\diag.ps1')))
foreach ($q in 'KB4052623 4.18.2001.10', 'KB4052623') {
  "== $q"; $all = @([regex]::Matches((Get-Web "https://www.catalog.update.microsoft.com/Search.aspx?q=$([uri]::EscapeDataString($q))"), '(?s)id=.?([0-9a-f-]{36})_link.*?>\\s*(.*?)\\s*</a>') | ForEach-Object { [pscustomobject]@{ Id = $_.Groups[1].Value; Title = $_.Groups[2].Value } })
  $all | Select-Object -First 8 | ForEach-Object { "$($_.Id) $($_.Title)" }
  foreach ($one in $all | Select-Object -First 2) { $ask = '[{"size":0,"languages":"","uidInfo":"GUID","updateID":"GUID"}]'.Replace('GUID', $one.Id); $page = Get-Web 'https://www.catalog.update.microsoft.com/DownloadDialog.aspx' "updateIDs=$([uri]::EscapeDataString($ask))"
    [regex]::Matches($page, "downloadInformation\\[0\\]\\.files\\[\\d+\\]\\.(url|architectures|fileName|languages)\\s*=\\s*'([^']*)'") | ForEach-Object { "   $($_.Groups[1].Value): $($_.Groups[2].Value)" } } }""", 10); cat_box.stop()
