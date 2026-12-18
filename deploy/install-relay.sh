#!/usr/bin/env bash
# Install livescope's relay (relay/relay.py) on coding: the small fetcher livescope's Cloudflare Worker uses for the
# feeds that refuse Cloudflare's addresses (adsb.lol, adsb.fi, OpenSky's login). Run on coding:
#
#   sudo bash deploy/install-relay.sh
#
# - It listens on 127.0.0.1:8804 only. The Worker reaches it through Workers VPC, over a tunnel of its own
#   (livescope-relay, made by `scope-cf relay`, run here as livescope-relay-tunnel.service). That tunnel has no public
#   hostname and no routes; nothing on the internet can address the relay.
# - The tunnel's token is asked for on the first run (paste it; it isn't echoed) and kept root-only in agent-secrets.
#   On the Mac: sudo cat /etc/agent-secrets/projects/livescope/relay-tunnel.secret | pbcopy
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

TUNNELFILE=$SECRETS/relay-tunnel.secret
CLOUDFLARED="$(command -v cloudflared || true)"
[[ -x "$CLOUDFLARED" ]] || { echo "cloudflared isn't installed." >&2; exit 1; }
if [[ ! -s "$TUNNELFILE" ]]; then
  read -rsp "Paste the livescope-relay tunnel token (from: sudo cat $TUNNELFILE | pbcopy, on the Mac): " token; echo
  [[ "$token" =~ ^[A-Za-z0-9_=+/.-]{32,4096}$ ]] || { echo "That doesn't look like a tunnel token." >&2; exit 1; }
  install -d -m 0700 "$SECRETS"
  ( umask 077; printf '%s\n' "$token" > "$TUNNELFILE" )
  unset token
fi
chmod 0600 "$TUNNELFILE"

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

# The relay's own tunnel: cloudflared as a throwaway user that can reach only the relay's port on this machine
# (and Cloudflare), nothing on the private network, the tailnet or the metadata service.
cat > /etc/systemd/system/livescope-relay-tunnel.service <<UNIT
[Unit]
Description=livescope relay's Cloudflare Tunnel (Workers VPC to 127.0.0.1:$PORT only)
After=network-online.target livescope-relay.service
Wants=network-online.target

[Service]
Type=simple
DynamicUser=true
LoadCredential=tunnel-token:$TUNNELFILE
ExecStart=$CLOUDFLARED --no-autoupdate tunnel --protocol quic --metrics 127.0.0.1:20249 run --token-file \${CREDENTIALS_DIRECTORY}/tunnel-token
Restart=always
RestartSec=5
UMask=0077
ProtectHome=true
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
RestrictAddressFamilies=AF_UNIX AF_INET AF_INET6 AF_NETLINK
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
MemoryMax=128M
TasksMax=64

[Install]
WantedBy=multi-user.target
UNIT
chmod 0644 /etc/systemd/system/livescope-relay-tunnel.service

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
systemctl enable livescope-relay-tunnel.service >/dev/null
systemctl restart livescope-relay-tunnel.service
mkdir -p /var/lib/livescope-relay-update
git -c safe.directory='*' -C "$SITE" rev-parse HEAD:relay > /var/lib/livescope-relay-update/rev
for _ in $(seq 1 15); do
  code="$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:$PORT/" || true)"
  if [[ "$code" == 404 ]]; then
    echo "livescope relay is up on 127.0.0.1:$PORT (and refuses requests without the key)"
    for _ in $(seq 1 20); do
      if journalctl -u livescope-relay-tunnel --since "-2min" -o cat 2>/dev/null | grep -q "Registered tunnel connection"; then
        echo "its tunnel (livescope-relay) is connected"
        echo "Next: copy the key into the Worker's RELAY_KEY secret:  sudo cat $KEYFILE"
        exit 0
      fi
      sleep 1
    done
    echo "the relay's tunnel didn't connect; see: journalctl -u livescope-relay-tunnel -n 50" >&2
    exit 1
  fi
  sleep 1
done
echo "the relay did not answer; see: journalctl -u livescope-relay -n 50" >&2
exit 1
