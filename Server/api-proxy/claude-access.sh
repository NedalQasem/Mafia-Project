#!/usr/bin/env bash
# Gives the Mafia Claude session a RESTRICTED way into the shared VPS: it can run only the fixed commands of /usr/local/bin/mafia-ctl
# (Mafia containers, /root/api-proxy, the api origin certificate). No shell, no other project (MENA Gaming site, Hala Poker), no other file.
#   install:  bash claude-access.sh "ssh-ed25519 AAAA... comment"      (as root; the argument is the PUBLIC key)
#   remove:   bash claude-access.sh --remove
# Read it before running it: the whole behaviour is in the two small scripts below.
set -euo pipefail
USER_NAME=mafia-claude

if [ "${1:-}" = "--remove" ]; then
  userdel -r "$USER_NAME" 2>/dev/null || true
  rm -f /etc/sudoers.d/mafia-claude /usr/local/bin/mafia-ctl /usr/local/bin/mafia-entry
  echo "removed: user, sudoers rule and scripts"; exit 0
fi

KEY="${1:-}"
[[ "$KEY" =~ ^ssh-ed25519\ AAAA[0-9A-Za-z+/=]+(\ [^\"\']*)?$ ]] || { echo "give the public key as one argument: \"ssh-ed25519 AAAA... comment\""; exit 1; }
[ "$(id -u)" = 0 ] || { echo "run as root"; exit 1; }

id "$USER_NAME" >/dev/null 2>&1 || useradd -m -s /bin/bash "$USER_NAME"
passwd -l "$USER_NAME" >/dev/null

# --- what the key may run: the entry hands the requested words to mafia-ctl through sudo, nothing else
cat > /usr/local/bin/mafia-entry <<'ENTRY'
#!/bin/bash
# forced command of the restricted key: no shell, no globbing; mafia-ctl decides what is allowed
set -f
exec sudo -n /usr/local/bin/mafia-ctl $SSH_ORIGINAL_COMMAND
ENTRY

cat > /usr/local/bin/mafia-ctl <<'CTL'
#!/bin/bash
# Mafia-only control of the shared VPS. Runs as root (through sudo) but does only the commands below, with arguments checked.
set -euo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
NAMES='^mafia-(rewards|roombot|livekit|api-proxy)$'
API_DIR=/root/api-proxy
SSL_DIR=/etc/ssl/mafia-api
HOSTNAME_API=api.mena-gaming.com

refuse() { echo "refused: $1" >&2; exit 2; }
name_ok() { [[ "${1:-}" =~ $NAMES ]] || refuse "only mafia-rewards, mafia-roombot, mafia-livekit, mafia-api-proxy"; }

cmd="${1:-help}"; [ $# -gt 0 ] && shift
case "$cmd" in
  help)
    echo "commands: status | logs NAME [N] | restart NAME | health | api-proxy-test | api-proxy-reload | api-proxy-up | put-nginx-conf (stdin) | origin-csr | origin-install (stdin) | origin-info" ;;
  status)
    docker ps -a --filter 'name=^mafia-' --format '{{.Names}}  {{.Status}}  {{.Ports}}'
    ss -ltn | grep -E ':2053 ' || true ;;
  logs)
    name_ok "${1:-}"; n="${2:-100}"; [[ "$n" =~ ^[0-9]{1,3}$ ]] || n=100
    docker logs --tail "$n" "$1" 2>&1 ;;
  restart)
    name_ok "${1:-}"; docker restart "$1" ;;
  health)
    curl -sk -m 8 --resolve "$HOSTNAME_API:2053:127.0.0.1" "https://$HOSTNAME_API:2053/health"; echo
    curl -sk -m 8 --resolve "$HOSTNAME_API:2053:127.0.0.1" "https://$HOSTNAME_API:2053/lk/"; echo ;;
  api-proxy-test)
    docker exec mafia-api-proxy nginx -t 2>&1 ;;
  api-proxy-reload)
    docker exec mafia-api-proxy nginx -t 2>&1 && docker exec mafia-api-proxy nginx -s reload && echo reloaded ;;
  api-proxy-up)
    cd "$API_DIR" && docker compose up -d 2>&1 ;;
  put-nginx-conf)
    f="$API_DIR/nginx.conf"; tmp="$(mktemp)"; head -c 20000 > "$tmp"
    [ -s "$tmp" ] || { rm -f "$tmp"; refuse "empty input"; }
    cp "$f" "$f.bak"; cat "$tmp" > "$f"; rm -f "$tmp"      # in place: the container mounts this very file
    if docker exec mafia-api-proxy nginx -t 2>&1 && docker exec mafia-api-proxy nginx -s reload; then echo "applied (backup: $f.bak)"
    else cat "$f.bak" > "$f"; docker exec mafia-api-proxy nginx -s reload || true; echo "test failed: old file restored" >&2; exit 1; fi ;;
  origin-csr)
    mkdir -p "$SSL_DIR"; chmod 700 "$SSL_DIR"
    if [ ! -f "$SSL_DIR/origin.key" ]; then
      openssl req -new -newkey rsa:2048 -nodes -keyout "$SSL_DIR/origin.key" -out "$SSL_DIR/origin.csr" -subj "/CN=$HOSTNAME_API" -addext "subjectAltName=DNS:$HOSTNAME_API" 2>/dev/null
      chmod 600 "$SSL_DIR/origin.key"
    fi
    cat "$SSL_DIR/origin.csr" ;;                              # the private key never leaves the server
  origin-install)
    [ -f "$SSL_DIR/origin.key" ] || refuse "run origin-csr first"
    tmp="$(mktemp)"; head -c 10000 > "$tmp"
    openssl x509 -in "$tmp" -noout >/dev/null 2>&1 || { rm -f "$tmp"; refuse "that is not a certificate"; }
    openssl x509 -in "$tmp" -noout -checkhost "$HOSTNAME_API" | grep -q 'does match' || { rm -f "$tmp"; refuse "the certificate is not for $HOSTNAME_API"; }
    a="$(openssl x509 -in "$tmp" -noout -pubkey | openssl sha256)"; b="$(openssl pkey -in "$SSL_DIR/origin.key" -pubout | openssl sha256)"
    [ "$a" = "$b" ] || { rm -f "$tmp"; refuse "the certificate does not belong to the key made here"; }
    install -m 644 "$tmp" "$SSL_DIR/origin.pem"; rm -f "$tmp"
    openssl x509 -in "$SSL_DIR/origin.pem" -noout -subject -issuer -enddate ;;
  origin-info)
    ls -l "$SSL_DIR" 2>&1 | sed 's/^/  /'
    [ -f "$SSL_DIR/origin.pem" ] && openssl x509 -in "$SSL_DIR/origin.pem" -noout -subject -enddate || true ;;
  *) refuse "unknown command '$cmd' (try: help)" ;;
esac
CTL

chmod 755 /usr/local/bin/mafia-entry /usr/local/bin/mafia-ctl
chown root:root /usr/local/bin/mafia-entry /usr/local/bin/mafia-ctl

# --- sudo: this one user, this one script, no password
echo "$USER_NAME ALL=(root) NOPASSWD: /usr/local/bin/mafia-ctl" > /etc/sudoers.d/mafia-claude
chmod 440 /etc/sudoers.d/mafia-claude
visudo -cf /etc/sudoers.d/mafia-claude >/dev/null || { rm -f /etc/sudoers.d/mafia-claude; echo "sudoers check failed: nothing installed"; exit 1; }

# --- the key: only that command, no pty, no forwarding
install -d -m 700 -o "$USER_NAME" -g "$USER_NAME" "/home/$USER_NAME/.ssh"
echo "restrict,command=\"/usr/local/bin/mafia-entry\" $KEY" > "/home/$USER_NAME/.ssh/authorized_keys"
chown "$USER_NAME:$USER_NAME" "/home/$USER_NAME/.ssh/authorized_keys"; chmod 600 "/home/$USER_NAME/.ssh/authorized_keys"
echo "installed. Test from your machine: ssh -i <private key> $USER_NAME@<server> help"
