$r = "$(& powershell.exe -NoProfile -ExecutionPolicy Bypass -File C:\it-helper\diag.ps1 -Json)" | ConvertFrom-Json
"$($r.Host), $($r.OS), $($r.Took) с"
foreach ($f in $r.Facts) { "    $($f.Name): $($f.Value)" }
foreach ($f in $r.Findings) { "[$($f.Level)] $($f.Key): $($f.Title)$(if ($f.After) { " <- $($f.After)" })"; $f.Seen | ForEach-Object { "      $_" }; "    почему: $($f.Why)"; $f.Fix | ForEach-Object { "    - $_" } }
"В порядке: $($r.Ok -join '; ')"
$r.Skipped | ForEach-Object { "Не проверено: $_" }
$r.Other | ForEach-Object { "Другие: $($_ | ConvertTo-Json -Compress)" }
