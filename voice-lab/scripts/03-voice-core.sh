#!/usr/bin/env bash
# 03-voice-core.sh — FitFoodPrep voice lab: Kamailio SBC (host) + Asterisk IVR core (Docker)
#
#   Zadarma DID -> Kamailio + rtpengine -> Asterisk IVR (language -> topic) -> Kamailio -> Vapi agent
#   Vapi REFER -> Asterisk [ffp-transfer]: human (agent1 = MicroSIP, registered through Kamailio with Path) or another agent
#
# Prerequisites: 01-bootstrap.sh and 02-rtpengine.sh have run on this host.
# Run:   sudo TEST_IP=${SSH_CLIENT%% *} bash 03-voice-core.sh
#   TEST_IP            public IP of the PC with the agent softphone (only it may REGISTER / call in for tests)
#   VAPI_SIP_PASSWORD  digest password Vapi expects (asked interactively if not set; kept on re-runs)
#   AGENT1_PASSWORD    MicroSIP agent1 password (generated if not set; kept on re-runs)
#   JAN_USER           user part of Jan's Vapi SIP URI (default your-prefix-jan)
# Safe to re-run (install = update). A backup of /opt/voice-lab is taken first.
set -euo pipefail
[[ $EUID -eq 0 ]] || { echo "Run with sudo"; exit 1; }
export DEBIAN_FRONTEND=noninteractive
LAB=/opt/voice-lab
OLD=$LAB/kamailio/kamailio.cfg
SECRETS=$LAB/asterisk/pjsip-secrets.conf
ZADARMA_NETS="185.45.152.0/22, 195.122.19.0/27, 31.31.222.192/27, 15.235.128.64/28"   # Zadarma panel: External server -> subnets
VAPI_IPS="44.229.228.186, 44.238.177.138"                                             # Vapi US SIP signalling
JAN_USER=${JAN_USER:-your-prefix-jan}

PUBLIC_IP=$(ip -4 -o route get 1.1.1.1 | sed -n 's/.* src \([0-9.]*\).*/\1/p')
OLD_TEST_IP=$( [[ -f "$OLD" ]] && sed -n 's/^#!substdef "!TEST_IP!\([0-9.]*\)!g"/\1/p' "$OLD" || true )
TEST_IP=${TEST_IP:-$OLD_TEST_IP}
[[ -n "$PUBLIC_IP" ]] || { echo "Cannot detect the public IP"; exit 1; }
[[ "$TEST_IP" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo 'Set the softphone IP: sudo TEST_IP=${SSH_CLIENT%% *} bash 03-voice-core.sh'; exit 1; }
[[ "$JAN_USER" =~ ^[A-Za-z0-9._-]+$ ]] || { echo "JAN_USER must be the user part only, e.g. your-prefix-jan"; exit 1; }
echo ">>> Public IP $PUBLIC_IP, agent/test softphone IP $TEST_IP, Jan = $JAN_USER"

echo ">>> 1/8 Passwords"
old_pw() { [[ -f "$SECRETS" ]] && awk -v s="[$1]" '$0==s{f=1;next} /^\[/{f=0} f&&/^password=/{sub(/^password=/,"");print;exit}' "$SECRETS" || true; }
VAPI_SIP_PASSWORD=${VAPI_SIP_PASSWORD:-$(old_pw vapi-auth)}
if [[ -z "$VAPI_SIP_PASSWORD" ]]; then
  read -rsp "    Vapi SIP password (user your-sip-auth-user): " VAPI_SIP_PASSWORD; echo
fi
[[ -n "$VAPI_SIP_PASSWORD" ]] || { echo "Vapi password is required"; exit 1; }
[[ "$VAPI_SIP_PASSWORD" != *";"* ]] || { echo "The password contains ';' (comment character in Asterisk configs) - change it in Vapi"; exit 1; }
AGENT1_PASSWORD=${AGENT1_PASSWORD:-$(old_pw agent1-auth)}
NEW_AGENT_PW=no
if [[ -z "$AGENT1_PASSWORD" ]]; then
  AGENT1_PASSWORD=$(head -c 64 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' | cut -c1-20); NEW_AGENT_PW=yes   # no SIGPIPE under pipefail
fi

echo ">>> 2/8 Kamailio packages"
apt-get update -qq
if ! apt-cache policy kamailio | grep 'Candidate: [0-9]' >/dev/null; then
  echo "    adding the official Kamailio repository"
  install -m 0755 -d /etc/apt/keyrings
  curl -fsSL https://deb.kamailio.org/kamailiodebkey.gpg | gpg --dearmor --yes -o /etc/apt/keyrings/kamailio.gpg
  echo "deb [signed-by=/etc/apt/keyrings/kamailio.gpg] http://deb.kamailio.org/kamailio60 $(. /etc/os-release; echo "$VERSION_CODENAME") main" \
    >/etc/apt/sources.list.d/kamailio.list
  apt-get update -qq
fi
apt-get -y -qq install kamailio python3 >/dev/null
echo "    kamailio $(dpkg-query -W -f='${Version}' kamailio)"

echo ">>> 3/8 Backup and config files"
if [[ -d "$LAB" ]]; then
  BK=/opt/voice-lab-backup-$(date +%Y%m%d-%H%M%S).tar.gz
  tar --exclude='voice-lab/asterisk/sounds' -czf "$BK" -C /opt voice-lab; chmod 600 "$BK"; echo "    backup: $BK"
else
  BK=""
fi
mkdir -p "$LAB/kamailio" "$LAB/asterisk/sounds"
cat >"$LAB/kamailio/kamailio.cfg" <<'VC_KAMAILIO_KAMAILIO_CFG'
#!KAMAILIO
#
# voice-lab SBC — Kamailio edge proxy in front of the Asterisk IVR core
#
#   carrier (Zadarma) / test softphone --(public)--> Kamailio + rtpengine --(loopback)--> Asterisk (IVR)
#   Asterisk --(loopback)--> Kamailio + rtpengine --(public)--> Vapi AI agents (sip.vapi.ai, digest auth by Asterisk)
#   agent softphone REGISTER --> Kamailio (Path) --> Asterisk registrar; calls to the agent follow the Path back
#   Vapi in-dialog REFER/BYE --> Kamailio (Record-Route) --> Asterisk (blind transfer)
#
# Values below are filled in by the install/update scripts.

#!substdef "!PUBLIC_IP!__PUBLIC_IP__!g"
#!substdef "!CARRIER_NET!185.45.152.0/22,195.122.19.0/27,31.31.222.192/27,15.235.128.64/28!g"
#!substdef "!TEST_IP!__TEST_IP__!g"
#!substdef "!CORE_SOCK!udp:127.0.0.1:5060!g"
#!substdef "!EDGE_SOCK!udp:PUBLIC_IP:5060!g"
#!substdef "!CORE_URI!sip:127.0.0.1:5080!g"

# Vapi (US region): static SIP signalling IPs and SIP host
#!substdef "!VAPI_NET!44.229.228.186/32,44.238.177.138/32!g"
#!substdef "!VAPI_HOST!sip.vapi.ai!g"

#!define FLT_NATS 5

####### Global parameters #########
debug=2
log_stderror=no
log_facility=LOG_LOCAL0
log_prefix="{$mt $hdr(CSeq) $ci} "
memdbg=5
memlog=5

children=4
tcp_children=2
auto_aliases=no
server_signature=no
user_agent_header="User-Agent: voice-lab-sbc"
server_header="Server: voice-lab-sbc"
sip_warning=0

# edge (public) and core (loopback) sockets
listen=udp:PUBLIC_IP:5060
listen=tcp:PUBLIC_IP:5060
listen=udp:127.0.0.1:5060

####### Modules ########
loadmodule "jsonrpcs.so"
loadmodule "kex.so"
loadmodule "corex.so"
loadmodule "tm.so"
loadmodule "tmx.so"
loadmodule "sl.so"
loadmodule "rr.so"
loadmodule "path.so"
loadmodule "pv.so"
loadmodule "maxfwd.so"
loadmodule "textops.so"
loadmodule "siputils.so"
loadmodule "xlog.so"
loadmodule "sanity.so"
loadmodule "ctl.so"
loadmodule "cfgutils.so"
loadmodule "ipops.so"
loadmodule "pike.so"
loadmodule "nathelper.so"
loadmodule "dispatcher.so"
loadmodule "rtpengine.so"

# ----- tm
modparam("tm", "fr_timer", 10000)
modparam("tm", "fr_inv_timer", 60000)

# ----- rr
modparam("rr", "enable_full_lr", 0)
modparam("rr", "append_fromtag", 1)

# ----- path: REGISTER relay; calls to the agent are routed to the 'received' address
modparam("path", "use_received", 1)

# ----- pike (flood protection for anything that is not loopback)
modparam("pike", "sampling_time_unit", 2)
modparam("pike", "reqs_density_per_unit", 30)
modparam("pike", "remove_latency", 4)

# ----- nathelper (only used for NATed softphones)
modparam("nathelper", "natping_interval", 0)

# ----- dispatcher: core destinations with OPTIONS health checks
modparam("dispatcher", "list_file", "/opt/voice-lab/kamailio/dispatcher.list")
modparam("dispatcher", "ds_ping_interval", 15)
modparam("dispatcher", "ds_probing_mode", 1)
modparam("dispatcher", "ds_ping_from", "sip:sbc@127.0.0.1")
modparam("dispatcher", "ds_probing_threshold", 2)
modparam("dispatcher", "ds_inactive_threshold", 2)

# ----- rtpengine (control socket on localhost)
modparam("rtpengine", "rtpengine_sock", "udp:127.0.0.1:2223")

# ----- jsonrpcs / ctl for kamcmd / kamctl
modparam("jsonrpcs", "pretty_format", 1)


####### Routing logic ########

request_route {
	route(REQINIT);
	route(NATDETECT);

	# keepalives towards us
	if (is_method("OPTIONS") && uri==myself && $rU==$null) {
		sl_send_reply("200", "OK");
		exit;
	}

	if (is_method("CANCEL")) {
		if (t_check_trans()) {
			route(RELAY);
		}
		exit;
	}

	if (has_totag()) {
		route(WITHINDLG);
		exit;
	}

	# retransmissions
	if (!is_method("ACK")) {
		if (t_precheck_trans()) {
			t_check_trans();
			exit;
		}
		t_check_trans();
	}

	if (!is_method("INVITE|ACK|BYE|CANCEL|OPTIONS|REGISTER|NOTIFY")) {
		sl_send_reply("405", "Method Not Allowed");
		exit;
	}

	if (is_method("ACK")) {
		exit;
	}

	route(CLASSIFY);

	if (is_method("INVITE")) {
		xlog("L_NOTICE", "INVITE src=$var(peer) from=$fU to=$rU@$rd ip=$si:$sp ua=$ua\n");
	}

	if ($var(src) == "core") {
		route(FROM_CORE);
		exit;
	}

	if (is_method("REGISTER")) {
		route(REGISTRAR_RELAY);
		exit;
	}

	if ($var(src) == "vapi") {
		# with REFER-based transfers Vapi never starts new dialogs towards us
		xlog("L_WARN", "Unexpected out-of-dialog $rm from Vapi to $rU - rejected\n");
		sl_send_reply("403", "Forbidden");
		exit;
	}

	# edge (carrier / test softphone) -> core
	remove_hf("Route");
	record_route();
	route(TO_CORE);
	exit;
}

# ---------- sanity, flood and scanner protection
route[REQINIT] {
	if (!mf_process_maxfwd_header("10")) {
		sl_send_reply("483", "Too Many Hops");
		exit;
	}

	if ($ua =~ "friendly-scanner|sipcli|sipvicious|VaxSIPUserAgent|pplsip|sundayddr") {
		exit;
	}

	if (!is_in_subnet("$si", "127.0.0.0/8")) {
		if (!pike_check_req()) {
			xlog("L_ALERT", "PIKE blocked $si:$sp ($rm)\n");
			exit;
		}
	}

	if (!sanity_check("17895", "7")) {
		xlog("L_WARN", "Malformed SIP from $si:$sp\n");
		exit;
	}
}

# ---------- who sent this? only known sources are served
route[CLASSIFY] {
	$var(src) = "";
	if (is_in_subnet("$si", "CARRIER_NET")) {
		$var(src) = "edge";
		$var(peer) = "zadarma";
	} else if ($si == "TEST_IP") {
		$var(src) = "edge";
		$var(peer) = "test";
	} else if (is_in_subnet("$si", "VAPI_NET")) {
		$var(src) = "vapi";
		$var(peer) = "vapi";
	} else if ($si == "127.0.0.1" && $sp == 5080) {
		$var(src) = "core";
		$var(peer) = "asterisk";
	}

	if ($var(src) == "") {
		xlog("L_WARN", "Rejected $rm from unknown source $si:$sp to=$rU ua=$ua\n");
		sl_send_reply("403", "Forbidden");
		exit;
	}
}

# ---------- NAT detection (softphones behind home routers)
route[NATDETECT] {
	force_rport();
	if (nat_uac_test("19")) {
		if (!is_method("REGISTER") && is_first_hop()) {
			set_contact_alias();
		}
		setflag(FLT_NATS);
	}
}

# ---------- agent softphone registers at the Asterisk registrar through the SBC
route[REGISTRAR_RELAY] {
	if ($var(peer) != "test") {
		sl_send_reply("403", "Registration not allowed from here");
		exit;
	}
	# Path with received=<public ip:port of the softphone> -> calls to the agent find the way back through NAT.
	# Asterisk accepts Path only if the UA declared 'Supported: path' (MicroSIP does not) -> the SBC declares it.
	if (!search("^Supported:.*path")) {
		append_hf("Supported: path\r\n");
	}
	add_path_received();
	if (!ds_select_dst("1", "4")) {
		sl_send_reply("503", "Service Unavailable");
		exit;
	}
	force_send_socket(CORE_SOCK);
	route(RELAY);
}

# ---------- edge -> core (Asterisk IVR)
route[TO_CORE] {
	# normalise the called number: strip a leading +
	if ($rU =~ "^\+") {
		$rU = $(rU{s.substr,1,0});
	}
	if (!ds_select_dst("1", "4")) {
		xlog("L_ERR", "No core destination available for $rU\n");
		sl_send_reply("503", "Service Unavailable");
		exit;
	}
	force_send_socket(CORE_SOCK);
	$avp(target) = "core";
	$avp(rtpdir) = "direction=pub direction=lo";
	route(RELAY_MEDIA);
}

# ---------- core -> outside: Vapi agents, registered agent softphone
route[FROM_CORE] {
	if (is_method("INVITE") && $rd == "VAPI_HOST") {
		# Asterisk -> Vapi assistant; 401/407 challenges go back to Asterisk, which re-sends with credentials
		remove_hf("Route");
		record_route();
		force_send_socket(EDGE_SOCK);
		$avp(target) = "vapi";
		$avp(rtpdir) = "direction=lo direction=pub";
		xlog("L_NOTICE", "Core -> Vapi agent $rU from=$fU\n");
		route(RELAY_MEDIA);
	}

	# request following the Path of a registered softphone (call to the agent, qualify OPTIONS):
	# for an initial request whose only Route is ours, loose_route() returns <0 but sets $du from Path ;received
	if (is_present_hf("Route")) {
		loose_route();
	}
	if (isdsturiset()) {
		record_route();
		force_send_socket(EDGE_SOCK);
		$avp(target) = "agent";
		$avp(rtpdir) = "direction=lo direction=pub";
		if (is_method("INVITE")) {
			xlog("L_NOTICE", "Core -> agent softphone $rU via $du\n");
		}
		route(RELAY_MEDIA);
	}

	xlog("L_NOTICE", "Outbound $rm from core to $ru not allowed\n");
	sl_send_reply("403", "Outbound not enabled");
	exit;
}

route[RELAY_MEDIA] {
	t_on_branch("MANAGE_BRANCH");
	t_on_reply("MANAGE_REPLY");
	t_on_failure("MANAGE_FAILURE");
	route(RELAY);
}

# ---------- in-dialog requests (BYE, re-INVITE, REFER, NOTIFY ...)
route[WITHINDLG] {
	if (loose_route()) {
		route(DLGURI);
		if (is_method("BYE")) {
			rtpengine_manage();
		} else if (is_method("INVITE|UPDATE|ACK") && has_body("application/sdp")) {
			rtpengine_manage("replace-origin replace-session-connection ICE=remove RTP/AVP");
		}
		if (is_method("REFER")) {
			xlog("L_NOTICE", "REFER from $si to $hdr(Refer-To)\n");
		}
		if (is_method("INVITE|UPDATE")) {
			t_on_reply("MANAGE_REPLY");
		}
		route(RELAY);
		exit;
	}

	if (is_method("ACK")) {
		if (t_check_trans()) {
			route(RELAY);
		}
		exit;
	}
	sl_send_reply("404", "Not here");
	exit;
}

# restore the real contact of NATed endpoints for in-dialog requests
route[DLGURI] {
	if (!isdsturiset()) {
		handle_ruri_alias();
	}
}

route[RELAY] {
	if (!t_relay()) {
		sl_reply_error();
	}
	exit;
}

####### rtpengine hooks ########

branch_route[MANAGE_BRANCH] {
	if (has_body("application/sdp")) {
		$var(rtpf) = $avp(rtpdir) + " replace-origin replace-session-connection ICE=remove RTP/AVP";
		if (isflagset(FLT_NATS)) {
			$var(rtpf) = $var(rtpf) + " SIP-source-address";
		}
		rtpengine_manage("$var(rtpf)");
	}
}

onreply_route[MANAGE_REPLY] {
	if (status =~ "[12][0-9][0-9]" && nat_uac_test("1")) {
		fix_nated_contact();
	}
	if (has_body("application/sdp")) {
		if ($avp(target) == "agent") {
			# the agent softphone sits behind NAT: trust the packet source, not its private SDP address
			rtpengine_manage("replace-origin replace-session-connection ICE=remove RTP/AVP SIP-source-address");
		} else {
			rtpengine_manage("replace-origin replace-session-connection ICE=remove RTP/AVP");
		}
	}
}

failure_route[MANAGE_FAILURE] {
	rtpengine_delete();
	if (t_is_canceled()) {
		exit;
	}
	xlog("L_NOTICE", "$rm to $rU@$rd failed: $T_reply_code $T_reply_reason (target=$avp(target))\n");
}
VC_KAMAILIO_KAMAILIO_CFG
cat >"$LAB/kamailio/dispatcher.list" <<'VC_KAMAILIO_DISPATCHER_LIST'
# setid  destination              flags  priority  attrs
# set 1 = core (Asterisk on loopback)
1 sip:127.0.0.1:5080 0 0 socket=udp:127.0.0.1:5060
VC_KAMAILIO_DISPATCHER_LIST
cat >"$LAB/asterisk/pjsip.conf" <<'VC_ASTERISK_PJSIP_CONF'
; voice-lab core — Asterisk talks only to the SBC (Kamailio) over loopback.
; Passwords live in pjsip-secrets.conf (not in git).

[global]
type=global
user_agent=voice-lab-core
; username first: the agent softphone (From: agent1) is recognised even though every packet comes from Kamailio (127.0.0.1)
endpoint_identifier_order=username,ip

[transport-udp]
type=transport
protocol=udp
bind=127.0.0.1:5080

; ---------------------------------------------------------------- the SBC: carrier + test calls arrive here
[sbc]
type=endpoint
transport=transport-udp
context=from-sbc
disallow=all
allow=alaw,ulaw
dtmf_mode=rfc4733
direct_media=no
media_address=127.0.0.1
bind_rtp_to_media_address=yes
rtp_symmetric=no
force_rport=no
rewrite_contact=no
aors=sbc

[sbc]
type=aor
contact=sip:127.0.0.1:5060

[sbc]
type=identify
endpoint=sbc
match=127.0.0.1

; ---------------------------------------------------------------- Vapi AI agents (US region), via Kamailio
[vapi]
type=endpoint
transport=transport-udp
context=from-vapi
disallow=all
allow=ulaw,alaw
dtmf_mode=rfc4733
outbound_auth=vapi-auth
outbound_proxy=sip:127.0.0.1:5060\;lr
from_domain=__PUBLIC_IP__
direct_media=no
media_address=127.0.0.1
bind_rtp_to_media_address=yes
rtp_symmetric=no
force_rport=no
rewrite_contact=no
send_pai=yes
trust_id_outbound=yes
allow_transfer=yes

; ---------------------------------------------------------------- human agent: MicroSIP registers through Kamailio (Path)
[agent1]
type=endpoint
transport=transport-udp
context=internal-test
disallow=all
allow=alaw,ulaw
dtmf_mode=rfc4733
auth=agent1-auth
aors=agent1
direct_media=no
media_address=127.0.0.1
bind_rtp_to_media_address=yes
; NAT is handled by Kamailio/rtpengine, so Asterisk must keep the contact and Path as registered
rtp_symmetric=no
force_rport=no
rewrite_contact=no

[agent1]
type=aor
max_contacts=1
remove_existing=yes
qualify_frequency=30
support_path=yes

#include "pjsip-secrets.conf"
VC_ASTERISK_PJSIP_CONF
cat >"$LAB/asterisk/extensions.conf" <<'VC_ASTERISK_EXTENSIONS_CONF'
; voice-lab core dialplan — FitFoodPrep IVR in front of four Vapi agents
;
;   DID -> notice -> language (1 DE / 2 PL) -> topic (1 order / 2 problem) -> Vapi agent
;   agents: Lena (DE orders), Alexander (DE service), Ola (PL orders), Jan (PL service; replaced Olek)
;   Vapi agent -> SIP REFER -> [ffp-transfer]: human (MicroSIP agent1) or another agent
;
; Prompts live in /var/lib/asterisk/sounds/custom/<name>.wav (record them with 700-704 from agent1).
; Until a prompt exists, a short tone is played instead, so the IVR already works.

[general]
static=yes
writeprotect=yes

[globals]
PROMPTS=/var/lib/asterisk/sounds/custom

; ------------------------------------------------------------------ calls from the SBC (carrier, test softphone)
[from-sbc]
exten => 600,1,Goto(echo-test,s,1)
exten => _X.,1,Goto(ffp-ivr,s,1)

[from-vapi]
; Vapi never starts calls towards us (transfers use REFER) — nothing to do here
exten => s,1,Hangup()
exten => _X.,1,Hangup()

[echo-test]
exten => s,1,Answer()
 same => n,Wait(0.5)
 same => n,Playtones(1000/400)
 same => n,Wait(0.4)
 same => n,StopPlaytones()
 same => n,Echo()
 same => n,Hangup()

; ------------------------------------------------------------------ level 1: notice + language
[ffp-ivr]
exten => s,1,NoOp(FitFoodPrep IVR, caller ${CALLERID(num)})
 same => n,Answer()
 same => n,Wait(0.5)
 same => n,ExecIf($[${STAT(e,${PROMPTS}/ffp-notice.wav)}]?Playback(custom/ffp-notice))
 same => n,Set(TIMEOUT(digit)=3)
 same => n,Set(TRIES=0)
 same => n(menu),Set(TRIES=$[${TRIES} + 1])
 same => n,GotoIf($[${STAT(e,${PROMPTS}/ffp-language-menu.wav)}]?prompt)
 same => n,Playtones(440/250)
 same => n,Wait(0.3)
 same => n,StopPlaytones()
 same => n,Goto(wait)
 same => n(prompt),Background(custom/ffp-language-menu)
 same => n(wait),WaitExten(6)
 same => n,Goto(t,1)
exten => 1,1,Goto(ffp-de,s,1)
exten => 2,1,Goto(ffp-pl,s,1)
exten => t,1,Goto(ffp-pl,s,1)                       ; no input -> Polish (Polish number)
exten => i,1,GotoIf($[${TRIES} < 3]?s,menu:ffp-pl,s,1)

; ------------------------------------------------------------------ level 2: topic
[ffp-de]
exten => s,1,GotoIf($[${STAT(e,${PROMPTS}/ffp-topic-de.wav)}]?prompt)
 same => n,Playtones(440/250)
 same => n,Wait(0.3)
 same => n,StopPlaytones()
 same => n,Goto(wait)
 same => n(prompt),Background(custom/ffp-topic-de)
 same => n(wait),WaitExten(6)
 same => n,Goto(1,1)                                ; no input -> orders
exten => 1,1,Goto(ffp-ai,lena,1)
exten => 2,1,Goto(ffp-ai,alexander,1)
exten => i,1,Goto(s,1)

[ffp-pl]
exten => s,1,GotoIf($[${STAT(e,${PROMPTS}/ffp-topic-pl.wav)}]?prompt)
 same => n,Playtones(440/250)
 same => n,Wait(0.3)
 same => n,StopPlaytones()
 same => n,Goto(wait)
 same => n(prompt),Background(custom/ffp-topic-pl)
 same => n(wait),WaitExten(6)
 same => n,Goto(1,1)
exten => 1,1,Goto(ffp-ai,ola,1)
exten => 2,1,Goto(ffp-ai,jan,1)
exten => i,1,Goto(s,1)

; ------------------------------------------------------------------ the Vapi agents
; AGENT = name used in the dialplan, VAPI_USER = user part of the agent's Vapi SIP URI
[ffp-ai]
exten => lena,1,Set(AGENT=lena)
 same => n,Set(VAPI_USER=your-prefix-lena)
 same => n,Goto(dial,1)
exten => alexander,1,Set(AGENT=alexander)
 same => n,Set(VAPI_USER=your-prefix-alexander)
 same => n,Goto(dial,1)
exten => ola,1,Set(AGENT=ola)
 same => n,Set(VAPI_USER=your-prefix-ola)
 same => n,Goto(dial,1)
exten => jan,1,Set(AGENT=jan)
 same => n,Set(VAPI_USER=__JAN_USER__)
 same => n,Goto(dial,1)
exten => olek,1,Goto(jan,1)                         ; old name, kept so nothing breaks
; __TRANSFER_CONTEXT is inherited by the Vapi channel: a REFER to sip:<ext>@... lands in [ffp-transfer]
exten => dial,1,NoOp(Caller ${CALLERID(num)} -> Vapi agent ${AGENT})
 ; E.164 for Vapi (call.customer.number is used to look up orders): 48600111222 -> +48600111222
 same => n,ExecIf($["${CALLERID(num):0:1}" != "+" & ${LEN(${CALLERID(num)})} >= 10]?Set(CALLERID(num)=+${CALLERID(num)}))
 same => n,Set(__TRANSFER_CONTEXT=ffp-transfer)
 same => n,Dial(PJSIP/vapi/sip:${VAPI_USER}@sip.vapi.ai,60)
 same => n,GotoIf($["${DIALSTATUS}" = "ANSWER"]?end)
 same => n,Log(WARNING,VAPI agent ${AGENT} (${VAPI_USER}) not reached: DIALSTATUS=${DIALSTATUS} cause=${HANGUPCAUSE} - check the SIP URI and SIP credentials of this number in Vapi - caller goes to a human)
 same => n,Goto(ffp-transfer,human,1)               ; AI unavailable -> human
 same => n(end),Hangup()

; ------------------------------------------------------------------ REFER targets
[ffp-transfer]
exten => human,1,NoOp(AI -> human, caller ${CALLERID(num)})
 same => n,Dial(PJSIP/agent1,25,r)
 same => n,ExecIf($[${STAT(e,${PROMPTS}/ffp-callback.wav)}]?Playback(custom/ffp-callback))
 same => n,Hangup()
exten => lena,1,Goto(ffp-ai,lena,1)
exten => alexander,1,Goto(ffp-ai,alexander,1)
exten => ola,1,Goto(ffp-ai,ola,1)
exten => jan,1,Goto(ffp-ai,jan,1)
exten => olek,1,Goto(ffp-ai,jan,1)                  ; old transfer target name -> Jan
exten => i,1,Log(WARNING,Unknown transfer target ${INVALID_EXTEN} from a Vapi agent - sending the caller to a human)
 same => n,Goto(human,1)                          ; unknown target -> human

; ------------------------------------------------------------------ agent1 (MicroSIP): tests and prompt recording
[internal-test]
exten => 600,1,Goto(echo-test,s,1)
exten => 100,1,Goto(ffp-ivr,s,1)                    ; full IVR without the mobile
; record prompts: speak after the beep, press # to finish; you hear the result afterwards
exten => 700,1,Set(P=ffp-language-menu)
 same => n,Goto(rec,1)
exten => 701,1,Set(P=ffp-topic-de)
 same => n,Goto(rec,1)
exten => 702,1,Set(P=ffp-topic-pl)
 same => n,Goto(rec,1)
exten => 703,1,Set(P=ffp-notice)
 same => n,Goto(rec,1)
exten => 704,1,Set(P=ffp-callback)
 same => n,Goto(rec,1)
exten => rec,1,Answer()
 same => n,Wait(0.5)
 same => n,Record(${PROMPTS}/${P}.wav,3,20,k)
 same => n,Wait(0.5)
 same => n,Playback(custom/${P})
 same => n,Hangup()
; direct agent tests without the IVR
exten => 811,1,Goto(ffp-ai,lena,1)
exten => 812,1,Goto(ffp-ai,alexander,1)
exten => 813,1,Goto(ffp-ai,ola,1)
exten => 814,1,Goto(ffp-ai,jan,1)
VC_ASTERISK_EXTENSIONS_CONF
cat >"$LAB/asterisk/rtp.conf" <<'VC_ASTERISK_RTP_CONF'
[general]
; loopback-only media between Asterisk and rtpengine (not reachable from outside)
rtpstart=20000
rtpend=20999
VC_ASTERISK_RTP_CONF
cat >"$LAB/asterisk/modules.conf" <<'VC_ASTERISK_MODULES_CONF'
[modules]
autoload=yes
; channel drivers we don't use (avoid extra listening ports)
noload => chan_iax2.so
noload => chan_unistim.so
noload => chan_mgcp.so
noload => chan_skinny.so
noload => chan_dahdi.so
noload => chan_motif.so
noload => res_xmpp.so
noload => res_pjsip_phoneprov_provider.so
noload => res_phoneprov.so
noload => cdr_radius.so
noload => cel_radius.so
; legacy / unused (chan_sip no longer exists in Asterisk 21+, harmless to list)
noload => chan_sip.so
noload => pbx_lua.so
noload => pbx_ael.so
VC_ASTERISK_MODULES_CONF
cat >"$LAB/docker-compose.yml" <<'VC_DOCKER_COMPOSE_YML'
services:
  asterisk:
    image: andrius/asterisk:22-cert
    container_name: asterisk
    network_mode: host          # binds 127.0.0.1:5080 (SIP) and 127.0.0.1:20000-20999 (RTP) on the host
    restart: unless-stopped
    volumes:
      - ./asterisk/pjsip.conf:/etc/asterisk/pjsip.conf:ro
      - ./asterisk/pjsip-secrets.conf:/etc/asterisk/pjsip-secrets.conf:ro
      - ./asterisk/extensions.conf:/etc/asterisk/extensions.conf:ro
      - ./asterisk/rtp.conf:/etc/asterisk/rtp.conf:ro
      - ./asterisk/modules.conf:/etc/asterisk/modules.conf:ro
      - ./asterisk/sounds:/var/lib/asterisk/sounds/custom     # IVR prompts (recorded with 700-704)
VC_DOCKER_COMPOSE_YML

sed -i -e "s/__PUBLIC_IP__/${PUBLIC_IP}/" -e "s/__TEST_IP__/${TEST_IP}/" "$LAB/kamailio/kamailio.cfg"
sed -i -e "s/__PUBLIC_IP__/${PUBLIC_IP}/" "$LAB/asterisk/pjsip.conf"
sed -i -e "s/__JAN_USER__/${JAN_USER}/" "$LAB/asterisk/extensions.conf"
umask 077
cat >"$SECRETS" <<EOF
; generated by 03-voice-core.sh — keep out of git
[vapi-auth]
type=auth
auth_type=userpass
username=your-sip-auth-user
password=${VAPI_SIP_PASSWORD}
realm=sip.vapi.ai

[agent1-auth]
type=auth
auth_type=userpass
username=agent1
password=${AGENT1_PASSWORD}
EOF
umask 022
cat >"$LAB/.gitignore" <<'EOF'
asterisk/pjsip-secrets.conf
asterisk/sounds/
*.bak-*
EOF
chown -R "${SUDO_USER:-debian}:${SUDO_USER:-debian}" "$LAB"
chmod -R a+rX "$LAB"; chmod 600 "$SECRETS"
mkdir -p /etc/default/kamailio.d
cat >/etc/default/kamailio.d/voice-lab <<EOF
CFGFILE=$LAB/kamailio/kamailio.cfg
SHM_MEMORY=128
PKG_MEMORY=16
EOF
if ! kamailio -c -f "$LAB/kamailio/kamailio.cfg" >/dev/null 2>&1; then
  kamailio -c -f "$LAB/kamailio/kamailio.cfg"
  echo "Kamailio config check failed${BK:+ — restore with: sudo tar -xzf $BK -C /opt}"; exit 4
fi

echo ">>> 4/8 rtpengine: public + loopback interfaces"
RTPCONF=/etc/rtpengine/rtpengine.conf
sed -i -E "s|^interface *=.*|interface = pub/${PUBLIC_IP};lo/127.0.0.1|" "$RTPCONF"
grep '^interface' "$RTPCONF" | sed 's/^/    /'

echo ">>> 5/8 Firewall sets: Zadarma, test softphone, Vapi"
nftset() { python3 - "$1" "$2" <<'NFTPY_EOF'
import re, sys
# usage: python3 - <set_name> <comma separated elements>   (edits /etc/nftables.conf in place, idempotent)
name, elements = sys.argv[1], ", ".join(e.strip() for e in sys.argv[2].split(",") if e.strip())
p = "/etc/nftables.conf"
s = open(p).read()
flags = "; flags interval" if "/" in elements else ""
if ("set %s {" % name) not in s:
    s = s.replace("  chain input {",
        "  set %s {\n    type ipv4_addr%s\n    elements = { %s }\n  }\n\n  chain input {" % (name, flags, elements), 1)
else:
    s = re.sub(r"(set %s \{[^}]*elements = \{)[^}]*\}" % name, r"\1 %s }" % elements, s, count=1)
rule_u = "    ip saddr @%s udp dport 5060 accept" % name
rule_t = "    ip saddr @%s tcp dport 5060 accept" % name
if rule_u not in s:
    anchor = "    ip saddr @zadarma4 tcp dport 5060 accept"
    assert anchor in s, "anchor rule not found in nftables.conf"
    s = s.replace(anchor, anchor + "\n" + rule_u + "\n" + rule_t, 1)
open(p, "w").write(s)
print("    nft set %s = { %s }" % (name, elements))
NFTPY_EOF
}
nftset zadarma4 "$ZADARMA_NETS"
nftset siptest4 "$TEST_IP"
nftset vapi4 "$VAPI_IPS"
nft -c -f /etc/nftables.conf
systemctl restart nftables
SVC=$(systemctl list-unit-files --no-legend 'rtpengine*.service' | awk '/daemon/ {print $1; exit}')
SVC=${SVC:-rtpengine-daemon.service}
systemctl restart docker "$SVC" fail2ban   # the ruleset flush removes their rules

echo ">>> 6/8 Asterisk (Docker)"
cd "$LAB"
docker compose pull -q
docker compose up -d --force-recreate
sleep 8
AST_UID=$(docker exec asterisk stat -c %u /proc/1 2>/dev/null || echo 0)
AST_GID=$(docker exec asterisk stat -c %g /proc/1 2>/dev/null || echo 0)
chown "$AST_UID:$AST_GID" "$SECRETS" "$LAB/asterisk/sounds"
chmod 640 "$SECRETS"; chmod 770 "$LAB/asterisk/sounds"
docker compose restart asterisk >/dev/null
sleep 10

echo ">>> 7/8 Kamailio"
systemctl enable kamailio >/dev/null 2>&1
systemctl restart kamailio
sleep 20

echo ">>> 8/8 Checks"
A() { docker exec asterisk asterisk -rx "$1" 2>/dev/null; }
systemctl is-active --quiet kamailio && echo "    kamailio        : running" || { journalctl -u kamailio -n 40 --no-pager; exit 5; }
systemctl is-active --quiet "$SVC" && echo "    rtpengine       : running" || echo "    rtpengine       : NOT running"
kamcmd dispatcher.list 2>/dev/null | grep -E 'FLAGS' | sed 's/^ */    core (want AP)  : /' || true
echo "    sip.vapi.ai     : $(getent ahostsv4 sip.vapi.ai | awk '{print $1}' | sort -u | tr '\n' ' ')"
echo "    endpoints       :"; A "pjsip show endpoints" | grep -E '^ Endpoint: +[a-z]' | awk '{print "      " $2 "  " $3 " " $4}' || true
echo "    auths loaded    : $(A 'pjsip show auths' | grep -cE 'Auth: +(vapi-auth|agent1-auth)') of 2"
echo "    Jan in dialplan : $(A 'dialplan show jan@ffp-ai' | grep -c "VAPI_USER=${JAN_USER})")"
if docker exec asterisk sh -c 'touch /var/lib/asterisk/sounds/custom/.w && rm /var/lib/asterisk/sounds/custom/.w' 2>/dev/null; then
  echo "    prompts folder  : writable"; else echo "    prompts folder  : NOT writable"; fi
for s in zadarma4 siptest4 vapi4; do
  echo "    nft $s$(printf '%*s' $((9-${#s})) ''): $(nft list set inet filter $s 2>/dev/null | tr -d '\n' | sed -n 's/.*elements = { *\([^}]*\)}.*/\1/p')"
done

cat <<EOF

=== FitFoodPrep voice core ready ===
MicroSIP account (PC at ${TEST_IP}):  server/domain ${PUBLIC_IP}, user agent1, UDP
   password: $( [[ $NEW_AGENT_PW == yes ]] && echo "${AGENT1_PASSWORD}   <- new, note it down" || echo "(unchanged — sudo grep -A4 agent1-auth $SECRETS)" )
agent1 extensions: 600 echo | 100 IVR | 811 Lena | 812 Alexander | 813 Ola | 814 Jan | 700-704 record prompts
Prompts:  sudo python3 make-prompts.py
Watch:    sudo sngrep -d any port 5060 or port 5080   |   sudo journalctl -u kamailio -f
EOF
[[ -n "$BK" ]] && echo "Rollback: sudo tar -xzf $BK -C /opt && cd $LAB && docker compose up -d --force-recreate && sudo systemctl restart kamailio"
exit 0
