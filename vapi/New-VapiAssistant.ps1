# Creates or updates a Vapi phone assistant from the files in this folder (see -Market below).
# Keys come from User env vars (never stored in files): VAPI_API_KEY (server-side key), VAPI_WEBHOOK_SECRET.
# The assistant id is kept in assistant-id.txt (not secret) so a re-run updates instead of creating a duplicate.
# Voice: ElevenLabs "matilda" on eleven_multilingual_v2 (owner's choice 2026-12-04 after listening tests: best German).
# Note: the dashboard's "Talk to Assistant" sends its own voice AND transcriber as overrides - match them there when testing.
# Two phone agents, one per market (owner decision 2026-12-06):
#   -Market BER (default): "Lena", German, Berlin only, EUR      -> assistant-id.txt,    system-prompt.de.md
#   -Market WAW:           "Ola",  Polish, Warsaw only, PLN      -> assistant-id.pl.txt, system-prompt.pl.md
# Both share tools.json and the n8n workflow; the tool URL gets ?market=BER|WAW, so n8n fixes city + currency in code.
# 2026-12-07: second role per market (IVR level 2 "1 Bestellung / 2 Problem oder Reklamation"):
#   -Role order (default): Lena / Ola (orders, menu, status)
#   -Role care:            Alexander (BER) / Jan (WAW): problems + complaints (register_complaint, vouchers by policy in SQL)
# Tools are picked from tools.json by their "roles". Every agent also gets Vapi's transferCall tool: a blind
# transfer by SIP REFER back to Asterisk (Vapi leaves the call, no further Vapi minutes), to the human colleague
# (MicroSIP, extension "human") or to the other agent of the same language. Works on calls that came in via
# Asterisk only (not on dashboard/web test calls). Dialplan: voice-lab/config/asterisk/extensions.conf, context ffp-transfer.
param([ValidateSet('BER', 'WAW')][string]$Market = 'BER',
      [ValidateSet('order', 'care')][string]$Role = 'order',
      [string]$AsteriskHost = 'pbx.example.com',
      # LLM: Groq gpt-oss-120b (owner's choice 2026-12-07; low latency). Previous: -ModelProvider openai -Model gpt-4.1-mini
      [string]$Model = 'openai/gpt-oss-120b', [string]$ModelProvider = 'groq',
      [string]$VoiceProvider = '11labs', [string]$VoiceId = '', [string]$VoiceModel = 'eleven_v4_turbo')   # owner 2026-12-07: "Eleven v3/v4 experimental" (same voice, same cost, lower latency); before: eleven_multilingual_v2
$ErrorActionPreference = 'Stop'
$dir = $PSScriptRoot
$key = [Environment]::GetEnvironmentVariable('VAPI_API_KEY', 'User').Trim()
$secret = [Environment]::GetEnvironmentVariable('VAPI_WEBHOOK_SECRET', 'User')
$careKeyDe = @('Reklamation', 'Gutschein', 'Lieferung', 'verspätet', 'Bestellnummer', 'FitFoodPrep', 'Allergie', 'Tikka Masala', 'Shoyu-Ramen')
$careKeyPl = @('reklamacja', 'reklamację', 'voucher', 'dostawa', 'spóźniona', 'numer zamówienia', 'FitFoodPrep', 'alergia', 'tikka masala', 'ramen shoyu')
$M = @{
  'BER-care' = @{ name = 'Alexander - FFP Service (DE, Berlin)'; lang = 'de'; prompt = 'system-prompt.care.de.md'; idFile = 'assistant-id.care.de.txt'; voice = 'onwK4e9ZLuTAKqWW03F9'   # ElevenLabs premade 'Daniel'
           firstMessage = 'Guten Tag, hier ist Alexander, der digitale Assistent im Kundenservice von FitFoodPrep. Ich helfe Ihnen bei Problemen mit Ihrer Lieferung und bei Reklamationen. Worum geht es?'
           endCall = 'Vielen Dank für Ihren Anruf. Auf Wiederhören!'; keyterm = $careKeyDe
           transfers = @(@{ ext = 'human'; desc = 'A human colleague of the customer service (urgent cases, health issues, caller insists on a person).'; msg = 'Ich verbinde Sie jetzt mit einer Kollegin. Einen Moment bitte.' },
                         @{ ext = 'lena'; desc = 'Lena, the order assistant: the caller wants to place a new order or ask about the menu.'; msg = 'Gern, ich verbinde Sie mit meiner Kollegin Lena für Bestellungen.' }) }
  'WAW-care' = @{ name = 'Jan - FFP Obsługa (PL, Warszawa)'; lang = 'pl'; prompt = 'system-prompt.care.pl.md'; idFile = 'assistant-id.care.pl.txt'; voice = 'nPczCjzI2devNBz1zQrb'   # ElevenLabs premade 'Brian'
           firstMessage = 'Dzień dobry, tu Jan, cyfrowy asystent obsługi klienta FitFoodPrep. Pomagam w problemach z dostawą i w reklamacjach. W czym mogę pomóc?'
           endCall = 'Dziękujemy za telefon. Do usłyszenia!'; keyterm = $careKeyPl
           transfers = @(@{ ext = 'human'; desc = 'A human colleague of the customer service (urgent cases, health issues, caller insists on a person).'; msg = 'Łączę teraz z konsultantką. Proszę chwilę poczekać.' },
                         @{ ext = 'ola'; desc = 'Ola, the order assistant: the caller wants to place a new order or ask about the menu.'; msg = 'Oczywiście, łączę z koleżanką Olą, która przyjmuje zamówienia.' }) }
  'BER-order' = @{ name = 'Lena - FitFoodPrep (DE, Berlin)'; lang = 'de'; prompt = 'system-prompt.de.md'; idFile = 'assistant-id.txt'; voice = 'matilda'
           transfers = @(@{ ext = 'human'; desc = 'A human colleague (caller insists on a person, severe allergy question).'; msg = 'Ich verbinde Sie jetzt mit einer Kollegin. Einen Moment bitte.' },
                         @{ ext = 'alexander'; desc = 'Alexander, customer service: problems with a delivery, complaints, late or missing orders.'; msg = 'Dafür ist mein Kollege Alexander vom Kundenservice da. Ich verbinde Sie.' })
           firstMessage = 'Hallo und herzlich willkommen bei FitFoodPrep! Ich bin Lena, die digitale Assistentin. Wir kochen frische, gesunde Gerichte und liefern sie dienstags und freitags abends in ganz Berlin. Bestellen können Sie bis Mitternacht zwei Tage vorher, also für Dienstag bis Sonntag und für Freitag bis Mittwoch. Das Menü finden Sie auf unserer Webseite, ich stelle es Ihnen aber auch gern vor. Wie kann ich Ihnen helfen?'
           endCall = 'Vielen Dank für Ihren Anruf. Auf Wiederhören!'
           # Nova-3 in pure German (owner: multilingual models hurt German). Keyterms = German dish names (sql/13 name_de) + rare words.
           keyterm = @('Hähnchen-Reis-Bowl', 'Kichererbsen-Curry', 'Lachs-Quinoa-Bowl', 'Rindfleisch-Chili', 'Shoyu-Ramen',
                       'Tikka Masala', 'Sardinen-Aufstrich', 'Quinoa', 'Gerichte', 'Portionen', 'FitFoodPrep', 'Berlin', 'Ortsteil') }
  'WAW-order' = @{ name = 'Ola - FitFoodPrep (PL, Warszawa)'; lang = 'pl'; prompt = 'system-prompt.pl.md'; idFile = 'assistant-id.pl.txt'; voice = 'matilda'
           transfers = @(@{ ext = 'human'; desc = 'A human colleague (caller insists on a person, severe allergy question).'; msg = 'Łączę teraz z konsultantką. Proszę chwilę poczekać.' },
                         @{ ext = 'jan'; desc = 'Jan, customer service: problems with a delivery, complaints, late or missing orders.'; msg = 'Tym zajmuje się mój kolega Jan z obsługi klienta. Już łączę.' })
           firstMessage = 'Dzień dobry, witamy w FitFoodPrep! Nazywam się Ola, jestem cyfrową asystentką. Gotujemy świeże, zdrowe dania i dowozimy je po całej Warszawie we wtorki i piątki wieczorem. Zamówienia przyjmujemy do północy dwa dni wcześniej, czyli na wtorek do niedzieli, a na piątek do środy. Menu jest na naszej stronie internetowej, ale chętnie je też przedstawię. W czym mogę pomóc?'
           endCall = 'Dziękujemy za telefon. Do usłyszenia!'
           # Keyterms = Polish dish names (sql/16 name_pl) + rare words.
           keyterm = @('kurczakiem', 'ciecierzycą', 'łososiem', 'komosą ryżową', 'chili z wołowiną', 'ramen shoyu',
                       'tikka masala', 'pasta z sardynek', 'porcje', 'FitFoodPrep', 'Warszawa', 'dzielnica') }
}["$Market-$Role"]
if (-not $VoiceId) { $VoiceId = $M.voice }
# [IO.File] instead of Get-Content: Get-Content strings carry PSPath/PSDrive metadata that ConvertTo-Json (PS 5.1) tries to serialize -> hangs.
$cfg = [IO.File]::ReadAllText("$dir\tools.json", [Text.Encoding]::UTF8) | ConvertFrom-Json
$prompt = [IO.File]::ReadAllText("$dir\$($M.prompt)", [Text.Encoding]::UTF8)
$server = @{ url = "$($cfg.server.url)?market=$Market&role=$Role"; timeoutSeconds = 20; headers = @{ 'X-Vapi-Secret' = $secret } }
$tools = @($cfg.tools | Where-Object { $_.roles -contains $Role } | ForEach-Object { @{ type = 'function'; function = $_.function; server = $server } })
# Blind transfer by SIP REFER: Asterisk resolves the user part (human, lena, ola, jan, alexander) in context ffp-transfer.
$tools += @{ type = 'transferCall'; destinations = @($M.transfers | ForEach-Object {
  @{ type = 'sip'; sipUri = "sip:$($_.ext)@$AsteriskHost"; description = $_.desc; message = $_.msg
     transferPlan = @{ mode = 'blind-transfer'; sipVerb = 'refer' } } }) }

$assistant = @{
  name                = $M.name
  firstMessage        = $M.firstMessage
  firstMessageMode    = 'assistant-speaks-first'
  model               = @{ provider = $ModelProvider; model = $Model; temperature = 0.3; messages = @(@{ role = 'system'; content = $prompt }); tools = $tools }
  voice               = $(if ($VoiceProvider -eq '11labs') { @{ provider = '11labs'; voiceId = $VoiceId; model = $VoiceModel; language = $M.lang } }
                          else { @{ provider = $VoiceProvider; voiceId = $VoiceId } })
  transcriber         = @{ provider = 'deepgram'; model = 'nova-3'; language = $M.lang; keyterm = $M.keyterm }
  endCallMessage      = $M.endCall
  maxDurationSeconds  = 600
  metadata            = @{ market = $Market; role = $Role }    # end-of-call report -> dbo.calls (KPI per agent)
  # After each call Vapi posts its end-of-call report to n8n -> dbo.calls (sql/12) -> KPI dashboard.
  server              = @{ url = ($cfg.server.url -replace '/vapi-tools$', '/vapi-events'); timeoutSeconds = 20; headers = @{ 'X-Vapi-Secret' = $secret } }
  serverMessages      = @('end-of-call-report')
}
$json = $assistant | ConvertTo-Json -Depth 20
"payload: $($json.Length) chars, tools: $($tools.Count)"
$body = [Text.Encoding]::UTF8.GetBytes($json)
$h = @{ Authorization = "Bearer $key" }
$idFile = "$dir\$($M.idFile)"
try {
  if (Test-Path $idFile) {
    $id = (Get-Content $idFile -Raw).Trim()
    $r = Invoke-RestMethod -Method Patch -Uri "https://api.vapi.ai/assistant/$id" -Headers $h -ContentType 'application/json; charset=utf-8' -Body $body -TimeoutSec 30
    "updated assistant $($r.id)"
  } else {
    $r = Invoke-RestMethod -Method Post -Uri 'https://api.vapi.ai/assistant' -Headers $h -ContentType 'application/json; charset=utf-8' -Body $body -TimeoutSec 30
    Set-Content -Path $idFile -Value $r.id -Encoding ascii
    "created assistant $($r.id)"
  }
} catch {
  $resp = $_.Exception.Response
  if ($_.ErrorDetails -and $_.ErrorDetails.Message) { "HTTP $([int]$resp.StatusCode): $($_.ErrorDetails.Message)" }
  elseif ($resp) { $sr = New-Object IO.StreamReader($resp.GetResponseStream()); "HTTP $([int]$resp.StatusCode): $($sr.ReadToEnd())" } else { throw }
}
