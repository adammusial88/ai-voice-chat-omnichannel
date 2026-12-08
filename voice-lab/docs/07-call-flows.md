# 07 — Call flows

Ladder diagrams of the main scenarios as they appear in `sngrep` (edge leg on `<PUBLIC_IP>:5060`, core leg on loopback).

## 1. Caller → IVR → AI agent

```mermaid
sequenceDiagram
    participant C as Caller (Zadarma)
    participant K as Kamailio + rtpengine
    participant A as Asterisk
    participant V as Vapi (sip.vapi.ai)
    C->>K: INVITE sip:48221234567@PUBLIC_IP (SDP PCMA)
    Note over K: CLASSIFY zadarma, strip +, dispatcher set 1,<br/>rtpengine offer pub→lo, Record-Route ×2
    K->>A: INVITE sip:48221234567@... (SDP c=127.0.0.1)
    A-->>K: 200 OK (SDP 127.0.0.1)
    K-->>C: 200 OK (SDP c=PUBLIC_IP)
    C->>K: ACK
    K->>A: ACK
    Note over A: notice → "1 DE / 2 PL" → topic menu (DTMF RFC 4733)
    A->>K: INVITE sip:your-prefix-ola@sip.vapi.ai (Route: Kamailio, From: +48…)
    Note over K: FROM_CORE: host = sip.vapi.ai, rtpengine offer lo→pub
    K->>V: INVITE
    V-->>K: 401 Unauthorized (nonce)
    K-->>A: 401
    A->>K: ACK
    A->>K: INVITE + Authorization (your-sip-auth-user)
    K->>V: INVITE + Authorization
    V-->>K: 200 OK (SDP)
    K-->>A: 200 OK (SDP c=127.0.0.1)
    A->>K: ACK
    K->>V: ACK
    Note over C,V: RTP: Caller ⇄ rtpengine(pub) ⇄ rtpengine(lo) ⇄ Asterisk ⇄ rtpengine(lo) ⇄ rtpengine(pub) ⇄ Vapi
```

## 2. Agent → human (blind transfer with REFER)

```mermaid
sequenceDiagram
    participant C as Caller
    participant A as Asterisk
    participant K as Kamailio
    participant V as Vapi agent
    participant H as MicroSIP agent1 (home NAT)
    V->>K: REFER (Route from Record-Route) Refer-To: sip:human@PUBLIC_IP
    K->>A: REFER
    A-->>K: 202 Accepted
    K-->>V: 202 Accepted
    Note over A: caller channel → ffp-transfer,human,1 (TRANSFER_CONTEXT)
    A->>K: NOTIFY (sipfrag 100 Trying / 200 OK)
    K->>V: NOTIFY
    V-->>A: 200 OK (via Kamailio)
    V->>K: BYE
    K->>A: BYE
    A-->>V: 200 OK (via Kamailio)
    A->>K: INVITE sip:agent1@private-ip (Route: Path received=home-ip:port)
    Note over K: loose_route sets $du from Path ;received,<br/>rtpengine lo→pub
    K->>H: INVITE (to the NAT binding)
    H-->>K: 180 / 200 OK (SDP with private IP)
    Note over K: fix_nated_contact, rtpengine answer SIP-source-address
    K-->>A: 200 OK
    Note over C,H: Caller ⇄ Asterisk ⇄ human agent — Vapi is out of the call
```

Agent → agent works the same way with `Refer-To: sip:lena@…` etc.: the caller is redirected to `ffp-ai,lena` and a
new INVITE goes to the other agent (flow 1 from the `A->>K: INVITE sip:your-prefix-…` step).

## 3. Human agent registration through the SBC

```mermaid
sequenceDiagram
    participant H as MicroSIP agent1 (HOME_IP, NAT)
    participant K as Kamailio
    participant A as Asterisk (registrar)
    H->>K: REGISTER sip:PUBLIC_IP (Contact: private-ip)
    Note over K: only TEST_IP may register,<br/>add "Supported: path", add Path ;received=HOME_IP:port
    K->>A: REGISTER + Path
    A-->>K: 401 (digest challenge)
    K-->>H: 401
    H->>K: REGISTER + Authorization
    K->>A: REGISTER + Authorization + Path
    A-->>K: 200 OK (contact + path stored, support_path=yes)
    K-->>H: 200 OK
    loop every 30 s
        A->>K: OPTIONS (qualify, Route = Path)
        K->>H: OPTIONS
        H-->>A: 200 OK (keeps the NAT binding open)
    end
```

## 4. Fallbacks

| Situation | Result |
|---|---|
| Asterisk down (2 failed OPTIONS) | Kamailio answers new calls with `503` |
| Vapi rejects or does not answer (403, 404, timeout) | Asterisk logs a warning and rings the human agent |
| Agent transfers to an unknown target | warning, human agent |
| Human does not answer within 25 s | callback prompt, hang up |
| Caller presses nothing in the language menu | Polish menu (Polish number); nothing in the topic menu → orders |
