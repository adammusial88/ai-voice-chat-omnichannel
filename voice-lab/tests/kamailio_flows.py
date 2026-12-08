#!/usr/bin/env python3
"""SIP flow tests for config/kamailio/kamailio.cfg with scripted peers:
fake Asterisk core (127.0.0.1:5080), fake Vapi, fake agent softphone, fake carrier.

Requirements: Linux, kamailio installed (5.7+), python3; the test address 192.0.2.2 on loopback:
    sudo ip addr add 192.0.2.2/32 dev lo
Run (no root needed otherwise):  python3 tests/kamailio_flows.py
rtpengine is not needed: its errors are expected and ignored (media is not tested here)."""
import os, socket, subprocess, tempfile, time, re, threading
from pathlib import Path

CFG_SRC = str(Path(__file__).resolve().parent.parent / "config" / "kamailio" / "kamailio.cfg")
WORK = tempfile.mkdtemp(prefix="kamtest-")
EDGE = "192.0.2.2"            # PUBLIC_IP == TEST_IP in the sandbox
VAPI = "127.0.0.50"           # fake sip.vapi.ai
VAPI_SRC = "127.0.0.60"       # fake Vapi signalling IP for out-of-dialog test
results = []

def check(name, cond, detail=""):
    results.append((name, cond))
    print(("PASS " if cond else "FAIL ") + name + (("  -> " + detail) if detail else ""))

def cfg():
    s = open(CFG_SRC).read().replace("__PUBLIC_IP__", EDGE).replace("__TEST_IP__", EDGE)
    s = s.replace("!VAPI_HOST!sip.vapi.ai!", "!VAPI_HOST!%s!" % VAPI)
    s = s.replace("!VAPI_NET!44.229.228.186/32,44.238.177.138/32!", "!VAPI_NET!%s/32,%s/32!" % (VAPI_SRC, VAPI))
    s = s.replace("log_stderror=no", "log_stderror=yes")
    s = s.replace("/opt/voice-lab/kamailio/dispatcher.list", os.path.join(WORK, "dispatcher.list"))
    open(os.path.join(WORK, "dispatcher.list"), "w").write("1 sip:127.0.0.1:5080 0 0 socket=udp:127.0.0.1:5060\n")
    open(os.path.join(WORK, "kamailio.cfg"), "w").write(s)

def sock(addr):
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); s.bind(addr); s.settimeout(0.3); return s

def recv_all(s, secs):
    out, end = [], time.time() + secs
    while time.time() < end:
        try:
            d, a = s.recvfrom(65535); out.append((d.decode(errors="replace"), a))
        except socket.timeout:
            pass
    return out

def hdr(msg, name):
    for l in msg.split("\r\n"):
        if l.lower().startswith(name.lower() + ":"):
            return l.split(":", 1)[1].strip()
    return None

def hdrs(msg, name):
    return [l.split(":", 1)[1].strip() for l in msg.split("\r\n") if l.lower().startswith(name.lower() + ":")]

def response(req, code, reason, extra=(), body="", totag="t1"):
    lines = req.split("\r\n")
    keep = [l for l in lines if l.split(":")[0].lower() in ("via", "from", "call-id", "cseq", "record-route")]
    to = hdr(req, "To"); to = "To: " + to + ("" if ";tag=" in to or code < 200 else ";tag=" + totag)
    h = ["SIP/2.0 %d %s" % (code, reason)] + keep + [to] + list(extra)
    if body: h.append("Content-Type: application/sdp")
    h.append("Content-Length: %d" % len(body))
    return ("\r\n".join(h) + "\r\n\r\n" + body).encode()

def sdp(ip):
    return "v=0\r\no=- 1 1 IN IP4 %s\r\ns=-\r\nc=IN IP4 %s\r\nt=0 0\r\nm=audio 40000 RTP/AVP 0 8\r\n" % (ip, ip)

def request(method, ruri, via_host, via_port, frm, to, callid, cseq, extra=(), body=""):
    h = ["%s %s SIP/2.0" % (method, ruri),
         "Via: SIP/2.0/UDP %s:%d;branch=z9hG4bK-%s-%d;rport" % (via_host, via_port, callid, cseq),
         "Max-Forwards: 70", "From: " + frm, "To: " + to, "Call-ID: " + callid, "CSeq: %d %s" % (cseq, method)] + list(extra)
    if body: h.append("Content-Type: application/sdp")
    h.append("Content-Length: %d" % len(body))
    return ("\r\n".join(h) + "\r\n\r\n" + body).encode()

def main():
    cfg()
    core = sock(("127.0.0.1", 5080))
    laptop = sock((EDGE, 5090))
    vapi = sock((VAPI, 5060))
    carrier = sock((EDGE, 5091))
    vsrc = sock((VAPI_SRC, 5060))
    kam = subprocess.Popen(["kamailio", "-f", os.path.join(WORK, "kamailio.cfg"), "-DD", "-E", "-m", "64", "-M", "8",
                            "-P", os.path.join(WORK, "k.pid"), "-Y", WORK],
                           stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    time.sleep(2)
    K = (EDGE, 5060); KL = ("127.0.0.1", 5060)

    # --- 1. REGISTER from the agent softphone (test IP) is relayed to the core with a Path header
    laptop.sendto(request("REGISTER", "sip:%s" % EDGE, "10.0.0.5", 5090, "<sip:agent1@%s>;tag=r1" % EDGE,
                          "<sip:agent1@%s>" % EDGE, "reg1", 1, ["Contact: <sip:agent1@10.0.0.5:5090>", "Expires: 300"]), K)
    got = [m for m, a in recv_all(core, 1.5) if m.startswith("REGISTER")]
    path = hdr(got[0], "Path") if got else None
    check("REGISTER relayed to Asterisk with Path(received)", bool(path and "received" in path), str(path))
    if got:  # core answers 200
        core.sendto(response(got[0], 200, "OK", ["Contact: <sip:agent1@10.0.0.5:5090>;expires=300"]), KL)
    r = [m.split("\r\n")[0] for m, a in recv_all(laptop, 1)]
    check("softphone receives 200 for REGISTER", any(x.startswith("SIP/2.0 200") for x in r), str(r))

    # --- 2. Asterisk calls the agent: INVITE with Route = Path, R-URI = private contact -> must reach the laptop
    route = path.strip("<>").split(">")[0] if path else "sip:127.0.0.1:5060;lr"
    core.sendto(request("INVITE", "sip:agent1@10.0.0.5:5090", "127.0.0.1", 5080, "<sip:48600111222@127.0.0.1>;tag=a1",
                        "<sip:agent1@10.0.0.5:5090>", "agentcall", 1,
                        ["Route: <%s>" % route, "Contact: <sip:asterisk@127.0.0.1:5080>"], sdp("127.0.0.1")), KL)
    inv = [m for m, a in recv_all(laptop, 1.5) if m.startswith("INVITE")]
    check("INVITE to agent follows Path to the softphone's public address", bool(inv),
          inv[0].split("\r\n")[0] if inv else "nothing received")

    # --- 3. Asterisk -> Vapi: 401 back to Asterisk, re-INVITE with auth -> 200, then Vapi REFERs in-dialog
    core.sendto(request("INVITE", "sip:your-prefix-lena@%s" % VAPI, "127.0.0.1", 5080, "<sip:48600111222@%s>;tag=v1" % EDGE,
                        "<sip:your-prefix-lena@%s>" % VAPI, "vapicall", 1,
                        ["Route: <sip:127.0.0.1:5060;lr>", "Contact: <sip:asterisk@127.0.0.1:5080>"], sdp("127.0.0.1")), KL)
    v1 = [m for m, a in recv_all(vapi, 1.5) if m.startswith("INVITE")]
    check("INVITE to Vapi leaves the SBC (R-URI host = Vapi)", bool(v1), v1[0].split("\r\n")[0] if v1 else "nothing")
    if v1:
        check("  Record-Route points to the SBC public side", any(EDGE in rr for rr in hdrs(v1[0], "Record-Route")), str(hdrs(v1[0], "Record-Route")))
        vapi.sendto(response(v1[0], 401, "Unauthorized", ['WWW-Authenticate: Digest realm="sip.vapi.ai", nonce="abc"']), K)
    c401 = [m.split("\r\n")[0] for m, a in recv_all(core, 1.2) if m.startswith("SIP/2.0 401")]
    check("401 challenge relayed back to Asterisk", bool(c401), str(c401))
    core.sendto(request("ACK", "sip:your-prefix-lena@%s" % VAPI, "127.0.0.1", 5080, "<sip:48600111222@%s>;tag=v1" % EDGE,
                        "<sip:your-prefix-lena@%s>;tag=t1" % VAPI, "vapicall", 1, ["Route: <sip:127.0.0.1:5060;lr>"]), KL)
    core.sendto(request("INVITE", "sip:your-prefix-lena@%s" % VAPI, "127.0.0.1", 5080, "<sip:48600111222@%s>;tag=v1" % EDGE,
                        "<sip:your-prefix-lena@%s>" % VAPI, "vapicall", 2,
                        ["Route: <sip:127.0.0.1:5060;lr>", "Contact: <sip:asterisk@127.0.0.1:5080>",
                         'Authorization: Digest username="your-sip-auth-user", realm="sip.vapi.ai", nonce="abc", uri="sip:x", response="00"'],
                        sdp("127.0.0.1")), KL)
    v2 = [m for m, a in recv_all(vapi, 1.2) if m.startswith("INVITE") and "Authorization" in m]
    check("authenticated re-INVITE reaches Vapi", bool(v2))
    if v2:
        rr = hdrs(v2[0], "Record-Route")
        vapi.sendto(response(v2[0], 200, "OK", ["Contact: <sip:vapi@%s:5060>" % VAPI], sdp(VAPI), totag="vt"), K)
        ok = [m for m, a in recv_all(core, 1.2) if m.startswith("SIP/2.0 200")]
        check("200 OK from Vapi reaches Asterisk", bool(ok))
        # Vapi sends REFER in-dialog using the route set (Record-Route reversed for UAS = as received)
        routes = ["Route: <%s>" % x.strip("<>") for x in reversed(rr)] if rr else []
        # UAS (Vapi) uses Record-Route in received order
        routes = ["Route: " + x for x in rr]
        vapi.sendto(request("REFER", "sip:asterisk@127.0.0.1:5080", VAPI, 5060, "<sip:your-prefix-lena@%s>;tag=vt" % VAPI,
                            "<sip:48600111222@%s>;tag=v1" % EDGE, "vapicall", 1,
                            routes + ["Refer-To: <sip:human@%s>" % EDGE, "Contact: <sip:vapi@%s:5060>" % VAPI]), K)
        refer = [m for m, a in recv_all(core, 1.2) if m.startswith("REFER")]
        check("in-dialog REFER from Vapi reaches Asterisk", bool(refer), hdr(refer[0], "Refer-To") if refer else "nothing")

    # --- 4. carrier call to the DID goes to the core IVR
    carrier.sendto(request("INVITE", "sip:+48221234567@%s" % EDGE, EDGE, 5091, "<sip:48600111222@%s>;tag=c1" % EDGE,
                           "<sip:48221234567@%s>" % EDGE, "didcall", 1, ["Contact: <sip:48600111222@%s:5091>" % EDGE], sdp(EDGE)), K)
    d = [m for m, a in recv_all(core, 1.2) if m.startswith("INVITE")]
    check("DID call reaches Asterisk with normalised number", bool(d) and d[0].startswith("INVITE sip:48221234567@"),
          d[0].split("\r\n")[0] if d else "nothing")

    # --- 5. out-of-dialog INVITE from a Vapi IP is refused
    vsrc.sendto(request("INVITE", "sip:human@%s" % EDGE, VAPI_SRC, 5060, "<sip:x@%s>;tag=z1" % VAPI_SRC,
                        "<sip:human@%s>" % EDGE, "vapiooD", 1, [], sdp(VAPI_SRC)), K)
    r = [m.split("\r\n")[0] for m, a in recv_all(vsrc, 1)]
    check("out-of-dialog INVITE from Vapi -> 403", any(x.startswith("SIP/2.0 403") for x in r), str(r))

    # --- 6. core trying to call an arbitrary outside number -> 403
    core.sendto(request("INVITE", "sip:48600999888@%s" % EDGE, "127.0.0.1", 5080, "<sip:x@127.0.0.1>;tag=o1",
                        "<sip:48600999888@%s>" % EDGE, "outcall", 1, ["Contact: <sip:a@127.0.0.1:5080>"], sdp("127.0.0.1")), KL)
    r = [m.split("\r\n")[0] for m, a in recv_all(core, 1) if m.startswith("SIP/2.0")]
    check("core -> PSTN without route -> 403", any(x.startswith("SIP/2.0 403") for x in r), str(r))

    kam.terminate(); out = kam.communicate(timeout=5)[0]
    print("\n--- kamailio notices")
    for l in out.splitlines():
        if "<script>" in l:
            print("   ", l.split("<script>:")[-1].strip())
    errs = [l for l in out.splitlines() if "ERROR" in l and "rtpengine" not in l]
    print("--- non-rtpengine errors:", len(errs))
    for l in errs[:10]: print("   ", l[-160:])
    ok = sum(1 for _, c in results if c)
    print("\nSUMMARY: %d/%d passed" % (ok, len(results)))
    raise SystemExit(0 if ok == len(results) else 1)

main()
