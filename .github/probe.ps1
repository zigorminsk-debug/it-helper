[Console]::OutputEncoding = [Text.Encoding]::UTF8; $env:DIAG_TEST = 1; . "$PSScriptRoot\..\tools.ps1"; $ErrorActionPreference = 'Continue'
'--- каталог: ссылки на файлы'
foreach ($kb in 'KB5137282', 'KB5137284', 'KB5143580', 'KB5143584', 'KB5143579', 'KB5135566') {
    try { $x = Find-Package $kb; "$kb`: $($x.Title)"; $x.Files | ForEach-Object { "   $_" } } catch { "$kb`: $(Get-Reason $_)" }
}
'--- что отвечает страница загрузки'
foreach ($kb in 'KB5137282', 'KB5137284') {
    $all = @([regex]::Matches((Get-Web "https://www.catalog.update.microsoft.com/Search.aspx?q=$kb"), "(?s)id=.?([0-9a-f-]{36})_link.*?>\s*(.*?)\s*</a>") | ForEach-Object { [pscustomobject]@{ Id = $_.Groups[1].Value; Title = [Net.WebUtility]::HtmlDecode($_.Groups[2].Value) } })
    foreach ($one in $all | Select-Object -First 3) {
        "$kb | $($one.Id) | $($one.Title)"
        $ask = '[{"size":0,"languages":"","uidInfo":"ID","updateID":"ID"}]' -replace 'ID', $one.Id; $page = Get-Web 'https://www.catalog.update.microsoft.com/DownloadDialog.aspx' "updateIDs=$([uri]::EscapeDataString($ask))"
        "   длина $($page.Length)"; $page -split "`n" | Where-Object { $_ -match 'url|enTitle|error|fileName' } | Select-Object -First 14 | ForEach-Object { "   $($_.Trim())" }
    }
}
