# Re-sends past calls of ALL phone agents (assistant-id*.txt: Lena, old Lena, Ola, Alexander, Jan) from the Vapi API
# to the n8n call log (POST /webhook/vapi-events) in the end-of-call-report format. Use it to backfill dbo.calls
# (incl. the agent column, sql/20) or to repair gaps. Safe to re-run (upsert by call id).
# Keys come from User env vars: VAPI_API_KEY, VAPI_WEBHOOK_SECRET. Nothing secret is printed.
param([string]$Url = 'http://localhost:5678/webhook/vapi-events', [int]$Limit = 100)
$ErrorActionPreference = 'Stop'
$key = [Environment]::GetEnvironmentVariable('VAPI_API_KEY', 'User').Trim()
$secret = [Environment]::GetEnvironmentVariable('VAPI_WEBHOOK_SECRET', 'User')
foreach ($f in Get-ChildItem "$PSScriptRoot\assistant-id*.txt") {
  $assistantId = ([IO.File]::ReadAllText($f.FullName)).Trim()
  $calls = Invoke-RestMethod -Uri "https://api.vapi.ai/call?assistantId=$assistantId&limit=$Limit" -Headers @{ Authorization = "Bearer $key" } -TimeoutSec 30
  $sent = 0
  foreach ($c in $calls) {
    if ($c.status -ne 'ended') { continue }
    $dur = if ($c.startedAt -and $c.endedAt) { [math]::Round(([datetime]$c.endedAt - [datetime]$c.startedAt).TotalSeconds) } else { $null }
    $report = @{ message = @{
        type = 'end-of-call-report'; endedReason = $c.endedReason; startedAt = $c.startedAt; endedAt = $c.endedAt
        durationSeconds = $dur; cost = $c.cost; analysis = $c.analysis; artifact = $c.artifact
        call = @{ id = $c.id; type = $c.type; customer = $c.customer; assistantId = $c.assistantId } } }
    $body = [Text.Encoding]::UTF8.GetBytes(($report | ConvertTo-Json -Depth 30 -Compress))
    Invoke-RestMethod -Method Post -Uri $Url -Headers @{ 'X-Vapi-Secret' = $secret } -ContentType 'application/json; charset=utf-8' -Body $body -TimeoutSec 30 | Out-Null
    $sent++
  }
  "$($f.Name): sent $sent of $(@($calls).Count) calls"
}
