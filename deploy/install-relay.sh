#!/usr/bin/env bash
# Install livescope's relay (relay/relay.py) on coding: the small fetcher livescope's Cloudflare Worker uses for the
# feeds that refuse Cloudflare's addresses (adsb.lol, adsb.fi, OpenSky's login). Run on coding:
#
#   sudo bash deploy/install-relay.sh
#
# - It listens on 127.0.0.1:8804 only. The Worker reaches it through Workers VPC (a binding over the existing
#   Cloudflare Tunnel), so it has no public hostname; nothing on the internet can address it.
# - It answers nothing without the shared key. The first run makes one (root-only, in agent-secrets); copy it into
#   the Worker's RELAY_KEY secret: sudo cat /etc/agent-secrets/projects/livescope/relay-key.secret
# - It runs as a throwaway user (DynamicUser) that sees only relay/ (read-only), can't write anywhere, can't reach
#   the droplet's private network, the tailnet or the metadata service, and has 64 MB of memory at most.
# - livescope-relay-update.timer pulls the livescope checkout every minute and restarts the relay when relay/ changed.
set -euo pipefail
command -v systemctl >/dev/null || { echo "Run this on coding (systemd)." >&2; exit 1; }
[[ $EUID -eq 0 ]] || { echo "Run with sudo: sudo bash $0" >&2; exit 1; }

AGENT_USER="${SUDO_USER:-kyle}"
SITE="$(cd "$(dirname "$0")/.." && pwd)"
PORT="${PORT:-8804}"
SECRETS=/etc/agent-secrets/projects/livescope
KEYFILE=$SECRETS/relay-key.secret

if [[ ! -s "$KEYFILE" ]]; then
  install -d -m 0700 "$SECRETS"
  ( umask 077; head -c 32 /dev/urandom | base64 | tr -d '/+=\n' > "$KEYFILE" )
  echo "made a new relay key in $KEYFILE"
fi
chmod 0600 "$KEYFILE"

cat > /etc/systemd/system/livescope-relay.service <<UNIT
[Unit]
Description=livescope relay (for livescope's Cloudflare Worker, through Workers VPC)
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
DynamicUser=true
LoadCredential=relay-key:$KEYFILE
ProtectHome=tmpfs
BindReadOnlyPaths=$SITE/relay
ExecStart=/usr/bin/python3 -I $SITE/relay/relay.py $PORT
Restart=on-failure
RestartSec=5
UMask=0077
NoNewPrivileges=true
PrivateTmp=true
PrivateDevices=true
ProtectSystem=strict
ProtectKernelTunables=true
ProtectKernelModules=true
ProtectKernelLogs=true
ProtectClock=true
ProtectControlGroups=true
InaccessiblePaths=/etc/agent-secrets
CapabilityBoundingSet=
AmbientCapabilities=
RestrictSUIDSGID=true
LockPersonality=true
MemoryDenyWriteExecute=true
RestrictAddressFamilies=AF_UNIX AF_INET AF_INET6
IPAddressDeny=169.254.0.0/16 fe80::/10 224.0.0.0/4 ff00::/8 10.0.0.0/8 172.16.0.0/12 192.168.0.0/16 100.64.0.0/10 fc00::/7
SystemCallArchitectures=native
SystemCallFilter=@system-service
SystemCallFilter=~@privileged @resources
SystemCallErrorNumber=EPERM
RestrictNamespaces=true
RestrictRealtime=true
ProtectHostname=true
ProtectProc=invisible
ProcSubset=pid
PrivateIPC=true
PrivateUsers=true
RemoveIPC=true
MemoryMax=64M
TasksMax=64

[Install]
WantedBy=multi-user.target
UNIT

UPDATER=/usr/local/lib/livescope-relay-update.sh
cat > "$UPDATER" <<SCRIPT
#!/usr/bin/env bash
set -uo pipefail
exec 9>/run/lock/scope-git.lock; flock -w 50 9 || true
runuser -u $AGENT_USER -- git -C "$SITE" fetch -q origin || true
runuser -u $AGENT_USER -- git -C "$SITE" merge --ff-only -q '@{u}' || echo "update failed in $SITE" >&2
exec 9>&-
now="\$(git -C $SITE rev-parse HEAD:relay)"
last="\$(cat /var/lib/livescope-relay-update/rev 2>/dev/null)"
if [[ "\$now" != "\$last" ]]; then
  systemctl restart livescope-relay.service && echo "\$now" > /var/lib/livescope-relay-update/rev && echo "relay deployed \$now"
fi
SCRIPT
chmod 0755 "$UPDATER"
cat > /etc/systemd/system/livescope-relay-update.service <<UNIT
[Unit]
Description=Pull livescope from GitHub and restart its relay when relay/ changes
After=network-online.target
Wants=network-online.target

[Service]
Type=oneshot
Environment=GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=safe.directory GIT_CONFIG_VALUE_0=*
StateDirectory=livescope-relay-update
ExecStart=$UPDATER
UNIT
cat > /etc/systemd/system/livescope-relay-update.timer <<UNIT
[Unit]
Description=Check for livescope relay updates every minute

[Timer]
OnBootSec=2min
OnUnitActiveSec=1min

[Install]
WantedBy=timers.target
UNIT
chmod 0644 /etc/systemd/system/livescope-relay.service /etc/systemd/system/livescope-relay-update.service /etc/systemd/system/livescope-relay-update.timer

systemctl daemon-reload
systemctl enable livescope-relay.service >/dev/null
systemctl enable --now livescope-relay-update.timer >/dev/null
systemctl restart livescope-relay.service
mkdir -p /var/lib/livescope-relay-update
git -c safe.directory='*' -C "$SITE" rev-parse HEAD:relay > /var/lib/livescope-relay-update/rev
for _ in $(seq 1 15); do
  code="$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:$PORT/" || true)"
  if [[ "$code" == 404 ]]; then
    echo "livescope relay is up on 127.0.0.1:$PORT (and refuses requests without the key)"
    echo "Next: copy the key into the Worker's RELAY_KEY secret:  sudo cat $KEYFILE"
    exit 0
  fi
  sleep 1
done
echo "the relay did not answer; see: journalctl -u livescope-relay -n 50" >&2
exit 1
