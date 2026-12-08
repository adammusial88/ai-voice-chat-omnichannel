# Loads the knowledge base (kb/*.md, German FAQ/terms; NO prices or menu - those stay in SQL) into Qdrant
# via the n8n workflow "Knowledge base import" (POST /webhook/kb-import, Gemini embeddings).
# Each "## question" section becomes one search entry, prefixed with the document title for context.
# Re-run after editing a file: the collection is deleted first, so the import always replaces everything.
# Keys from User env vars (never printed): QDRANT_API_KEY, VAPI_WEBHOOK_SECRET (header auth of the import webhook).
param([string]$Url = 'http://localhost:5678/webhook/kb-import', [string]$Collection = 'fitfoodprep_kb')
$ErrorActionPreference = 'Stop'
$qk = [Environment]::GetEnvironmentVariable('QDRANT_API_KEY', 'User')
$secret = [Environment]::GetEnvironmentVariable('VAPI_WEBHOOK_SECRET', 'User')

$sections = @()
foreach ($f in Get-ChildItem "$PSScriptRoot\*.md" | Sort-Object Name) {
  $text = [IO.File]::ReadAllText($f.FullName, [Text.Encoding]::UTF8)
  $title = ([regex]::Match($text, '(?m)^#\s+(.+)$').Groups[1].Value -replace '\s*\(DEMO-Inhalt\)', '').Trim()
  foreach ($part in [regex]::Split($text, '(?m)^(?=##\s)') | Where-Object { $_ -match '^##\s' }) {
    $sections += @{ source = $f.Name; title = $title; text = "$title`n$($part.Trim())" }
  }
}
try { Invoke-RestMethod -Method Delete -Uri "http://127.0.0.1:6333/collections/$Collection" -Headers @{ 'api-key' = $qk } -TimeoutSec 20 | Out-Null } catch { }
$body = [Text.Encoding]::UTF8.GetBytes((@{ sections = $sections } | ConvertTo-Json -Depth 5 -Compress))
Invoke-RestMethod -Method Post -Uri $Url -Headers @{ 'X-Vapi-Secret' = $secret } -ContentType 'application/json; charset=utf-8' -Body $body -TimeoutSec 300 | Out-Null
$info = Invoke-RestMethod -Uri "http://127.0.0.1:6333/collections/$Collection" -Headers @{ 'api-key' = $qk } -TimeoutSec 20
"imported $($sections.Count) sections from $(@(Get-ChildItem "$PSScriptRoot\*.md").Count) files -> Qdrant '$Collection': $($info.result.points_count) points, vector size $($info.result.config.params.vectors.size)"
