# Tests

`kamailio_flows.py` runs the real `config/kamailio/kamailio.cfg` against scripted SIP peers on one machine:
fake carrier, fake agent softphone, fake Asterisk core (127.0.0.1:5080) and fake Vapi (127.0.0.50).

```bash
sudo apt-get install kamailio            # 5.7+ is enough for the config
sudo ip addr add 192.0.2.2/32 dev lo     # test address used as PUBLIC_IP and TEST_IP
python3 tests/kamailio_flows.py          # exit code 0 = all flows passed
```

Flows covered (12 checks): REGISTER relayed with Path `;received`, 200 back to the softphone, call to the agent
following the Path through NAT, INVITE to Vapi with Record-Route, 401 relayed to Asterisk, authenticated re-INVITE,
200 back to Asterisk, in-dialog REFER from Vapi to Asterisk, DID call normalised and routed to the core,
out-of-dialog INVITE from Vapi rejected, core call to an arbitrary number rejected.

rtpengine is not required; its connection errors in the log are expected. Media and the Asterisk dialplan were
tested separately with a real Asterisk (see docs/09-lessons-learned.md, "Testing approach").
