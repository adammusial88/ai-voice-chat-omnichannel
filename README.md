# AI Voice & Chat Omni-Channel Platform

Four AI phone agents and a chatbot for a (demo) meal-prep delivery service in **Berlin** and **Warsaw**: customers order, ask for their order status or file a complaint by phone, web chat, Telegram or e-mail. The bots handle the conversation; **business rules, capacity and money stay in code and SQL**, and everything is integrated through **n8n** with CRM, ticketing, calendar and a knowledge base.

Built end to end by one person as a portfolio project (Nov – Dec 2026): telephony, prompt and conversation design, integrations, data model and operations.

> Demo data only: the company, menu and customers are fictional. No keys, passwords or personal data are in this repository; scripts read credentials from environment variables, and n8n workflows reference credentials by name only.

## What it does

| Channel | Agent | Language | Jobs |
|---|---|---|---|
| Phone, IVR 1 → 1 | **Lena** (orders) | German | menu, delivery dates and windows, order with address check, order status |
| Phone, IVR 1 → 2 | **Alexander** (customer care) | German | complaints with automatic voucher policy, order status, handover |
| Phone, IVR 2 → 1 | **Ola** (orders) | Polish | as Lena, for Warsaw |
| Phone, IVR 2 → 2 | **Jan** (customer care) | Polish | as Alexander, for Warsaw |
| Web chat, Telegram, Gmail | chat agent | PL / EN / DE | menu questions, guided ordering, FAQ from the knowledge base |

Agents can hand a call to each other or to a human (SIP REFER, blind transfer). If nobody answers, the caller hears a callback promise and a ticket already exists in HubSpot.

## Architecture

```mermaid
flowchart LR
  subgraph Telephony
    C[Caller] --> D[SIP number<br/>Zadarma]
    D --> K[Kamailio SBC<br/>+ rtpengine]
    K --> A[Asterisk<br/>2-level IVR]
    A -->|SIP| V[Vapi<br/>4 voice agents]
    V -->|SIP REFER| A
    A --> H[Human agent<br/>softphone]
  end
  subgraph Chat
    W[Web chat] --> NC
    T[Telegram] --> NC
    G[Gmail] --> NC[n8n<br/>omni-channel chat<br/>Gemini agent]
  end
  V -->|tool calls<br/>webhook| NV[n8n<br/>voice tools]
  V -->|end-of-call report| NV
  NV --> S[(SQL Server<br/>orders · windows ·<br/>complaints · calls)]
  NC --> S
  NV --> Q[(Qdrant<br/>knowledge base)]
  NC --> Q
  NV --> HS[HubSpot<br/>contacts · tickets]
  NC --> HS
  NV --> TG[Telegram alerts]
  NC --> TG
  S --> CS[n8n calendar sync] --> GC[Google Calendar<br/>one per city]
  S --> KPI[n8n KPI dashboard]
```

**Voice stack:** Vapi (orchestration), Groq `gpt-oss-120b` (LLM, low latency), Deepgram Nova-3 (speech-to-text with per-language keyterms), ElevenLabs (voices). **Chat:** n8n AI Agent with Google Gemini. **Knowledge base:** Markdown FAQ → Gemini embeddings → Qdrant (RAG), shared by voice and chat. **Data:** Microsoft SQL Server. **Runtime:** Docker.

## Design decisions

- **The model talks, the code decides.** Prices, totals, the minimum order, delivery dates, free delivery windows, vouchers and the order state machine are computed in n8n Code nodes and T-SQL, never in the prompt. The LLM only calls tools and phrases the answer. This keeps the bot auditable and stops it from "agreeing" to things the business does not offer.
- **Capacity is shared across channels.** Each city has three delivery windows (17–19, 19–21, 21–23) with 8 stops each. Phone (`usp_place_order`) and chat take the same SQL application lock per area/day/window and re-check free stops inside the transaction, so two callers can never take the last stop.
- **Complaint policy as data.** `usp_register_complaint` computes the delay from the booked window's end and the arrival time the caller reports, applies `voucher_rules` (30/60/120 min → 10/20/30 %) and issues at most one voucher per order (unique constraint). Health-related complaints are escalated as urgent; every complaint becomes a HubSpot ticket.
- **Idempotency everywhere.** The Vapi call id is the idempotency key for orders; calendar events use a deterministic id derived from the order number, so retries return 409 instead of duplicates.
- **Outbox pattern and self-healing sync.** The driver-calendar workflow reads SQL views (`v_calendar_outbox`, `v_calendar_to_remove`) every minute: new orders get an event in their city's calendar, cancelled or moved orders are removed and re-created.
- **Speech-friendly order numbers.** `B1042` (Berlin) / `W1043` (Warsaw): one shared sequence, so the number alone is unique, and a misheard letter ("be"/"we" in German) still finds the order. Old long references still resolve via `order_ref_history`.
- **Telephony through own infrastructure.** The public number terminates on Kamailio (SBC, NAT, RTP relay) and Asterisk (IVR, transfers, human fallback), not directly on the AI platform, so routing, recording notices and fallbacks stay under control.
- **Measurable.** Every call is logged with agent, intent, outcome, duration and cost. The KPI dashboard shows automation rate, handovers, orders, complaints and cost per call per agent, plus stops booked per delivery window.

## Repository

```
n8n/workflows/   7 exported workflows (chat, voice tools, calendar sync, KPI dashboard, KB import, cleanup, error alerts)
n8n/code/        source of the Code nodes (deployed with n8n/deploy-code-node.js)
sql/             numbered, re-runnable T-SQL scripts: schema, procedures, views, KPI queries
vapi/            system prompts per agent, tool definitions, assistant + call-sync scripts (PowerShell)
kb/              knowledge base (German FAQ) and its import script
voice-lab/       telephony layer on OVH Public Cloud: Kamailio SBC, rtpengine, Asterisk IVR, Vapi SIP trunk
                 (9 docs incl. SIP ladder diagrams and lessons learned, configs, install scripts, 12 SIP flow tests)
```

The telephony layer has its own README: [voice-lab/README.md](voice-lab/README.md).

## Running it yourself

1. **Services:** n8n, Microsoft SQL Server and Qdrant (Docker is fine). Run the `sql/` scripts in order.
2. **n8n:** import `n8n/workflows/*.json` and create credentials with the names the nodes reference (Microsoft SQL, Google Gemini, Qdrant, HubSpot, Telegram, Gmail, Google Calendar, header auth "Vapi webhook secret"). Replace the placeholders (`YOUR_TELEGRAM_CHAT_ID`, `BERLIN_CALENDAR_ID`, `WARSAW_CALENDAR_ID`, `*_ASSISTANT_ID`).
3. **Knowledge base:** `kb/Import-Knowledge.ps1`.
4. **Voice agents:** set `VAPI_API_KEY` and `VAPI_WEBHOOK_SECRET` as environment variables, put your n8n URL into `vapi/tools.json`, then run `vapi/New-VapiAssistant.ps1 -Market BER|WAW -Role order|care`.
5. **Telephony (optional):** on a fresh Debian 13 host run the scripts in `voice-lab/scripts/` (see `voice-lab/docs/08-operations.md`); without it you can test the agents with Vapi web calls.

## Author

Adam Musiał — voice engineer (SIP/IMS, SBC, PBX integration) building AI voice and chat solutions. [LinkedIn](https://www.linkedin.com/in/adam-musial-07280b109)
