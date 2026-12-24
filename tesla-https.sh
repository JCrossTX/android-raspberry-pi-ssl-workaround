#!/data/data/com.termux/files/usr/bin/bash
# Tesla Android: your own certificate, renewed by itself.
#
# Tesla Android's built-in certificate (device.teslaandroid.com) ran out on 11 December 2026. The car's browser only hands
# out its location on a page with a valid certificate, so Tesla Android stopped getting the car's position.
# This gives the Pi a certificate for a free duckdns.org name of your own and serves Tesla Android's page with it on port 8443.
# It runs in Termux on the Pi, without root, and changes nothing in Tesla Android, so Tesla Android updates don't undo it.
#
#   bash tesla-https.sh            set it up (run it again any time: it repairs or changes the name)
#   bash tesla-https.sh --remove   take it all away again
# Saved or copied on Windows, every line ends in an extra character that bash calls a syntax error: take those out and start again.
c=$(printf '\r'); if grep -q "$c\$" "$0" 2>/dev/null; then f=$(mktemp) && sed "1s/^\xef\xbb\xbf//; s/$c*\$//" "$0" > "$f" && FIXED=$f exec bash "$f" "$@"; fi #
[ -n "${FIXED:-}" ] && rm -f "$FIXED" #
set -u
ADDR=104.248.101.213            # the address Tesla Android's hotspot answers itself, on every port
PORT=8443                       # an app without root can't use 443
D=$HOME/.tesla-https; BOOT=$HOME/.termux/boot/tesla-https
say(){ printf '%s\n' "$*"; }
die(){ printf 'STOPPED: %s\n' "$*" >&2; exit 1; }
# a number left in a file can belong to another program after a restart: look at what is running under it
runs(){ [ -s "$1" ] && tr '\0' ' ' 2>/dev/null < "/proc/$(cat "$1")/cmdline" | grep -q "$2"; }
stop_old(){
  runs "$D/run.pid" tesla-https/run && kill "$(cat "$D/run.pid")" 2>/dev/null
  runs "$D/nginx.pid" nginx && kill "$(cat "$D/nginx.pid")" 2>/dev/null
  rm -f "$D/run.pid"; sleep 1
}
[ -n "${PREFIX:-}" ] && [ -d "$PREFIX/etc/apt" ] || die "run this in Termux, on the Raspberry Pi."
if [ "${1:-}" = --remove ]; then
  stop_old; rm -rf "$D" "$BOOT"; say "Removed. Tesla Android itself was never changed."; exit 0
fi

command -v curl >/dev/null || die "curl is missing: run  pkg install curl"
curl -fsS -m 10 -o /dev/null -H 'Host: device.teslaandroid.com' http://127.0.0.1/ 2>/dev/null ||
  die "Tesla Android's page isn't running on this device. Run this on the Pi itself, once Tesla Android is fully up."

NAME=; TOKEN=
mkdir -p "$D" && chmod 700 "$D"
[ -r "$D/settings" ] && . "$D/settings"
say "Your name at duckdns.org (only the part before .duckdns.org)${NAME:+, or Enter for $NAME}:"
read -r n; n=$(printf %s "$n" | tr 'A-Z' 'a-z' | sed 's#^[ ]*##; s#[ ]*$##; s#^https\{0,1\}://##; s#[:/].*$##; s#\.duckdns\.org$##'); NAME=${n:-$NAME}
case $NAME in ''|*[!a-z0-9-]*) die "that isn't a duckdns.org name: letters, digits and - only.";; esac
say "Your token from the top of the duckdns.org page${TOKEN:+, or Enter to keep the one you gave before}:"
read -r t; t=$(printf %s "$t" | tr -d ' \t\r'); TOKEN=${t:-$TOKEN}
case $TOKEN in ''|*[!A-Za-z0-9-]*) die "that isn't a duckdns.org token.";; esac
HOST=$NAME.duckdns.org
(umask 077; printf 'NAME=%s\nTOKEN=%s\nHOST=%s\n' "$NAME" "$TOKEN" "$HOST" > "$D/settings")

need=; command -v nginx >/dev/null || need="$need nginx"; command -v lego >/dev/null || need="$need lego"
if [ -n "$need" ]; then
  say "Bringing Termux up to date and installing$need (a few minutes) ..."
  # no questions in the middle: settings files you changed yourself are kept
  q="-y -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold"
  { pkg upgrade $q && pkg install $q $need; } > "$D/install.log" 2>&1 < /dev/null || { tail -n 5 "$D/install.log" >&2; die "couldn't install$need. Run this again; everything is in $D/install.log"; }
fi

# points the name at the Pi, then gets the certificate or renews it when it is due (does nothing when it isn't)
cat > "$D/renew" <<END
#!$PREFIX/bin/sh
. $D/settings
a=\$(printf 'url = "https://www.duckdns.org/update?domains=%s&token=%s&ip=$ADDR"\n' "\$NAME" "\$TOKEN" | curl -fsS -m 60 -K -) || exit 2
[ "\$a" = OK ] || { echo "duckdns.org refused the name or the token"; exit 3; }
export DUCKDNS_TOKEN=\$TOKEN DUCKDNS_PROPAGATION_TIMEOUT=\${DUCKDNS_PROPAGATION_TIMEOUT:-120}
get(){ lego run --accept-tos --no-random-sleep --path $D/lego --key-type EC256 --dns duckdns -d "\$HOST" --deploy-hook $D/reload --ipv4only "\$@"; }
# first looks whether the record is visible (IPv4 only: a Pi without IPv6 can't ask the others); if this network
# doesn't let it look, waits long enough instead
get --dns.propagation.disable-ans || get --dns.propagation.wait \${WAIT:-90s}
END
cat > "$D/reload" <<END
#!$PREFIX/bin/sh
grep -q nginx "/proc/\$(cat $D/nginx.pid)/cmdline" 2>/dev/null && kill -HUP "\$(cat $D/nginx.pid)"
exit 0
END
# keeps the page up and the certificate fresh for as long as the Pi is on
cat > "$D/run" <<END
#!$PREFIX/bin/sh
echo \$\$ > $D/run.pid
command -v termux-wake-lock >/dev/null && termux-wake-lock 2>/dev/null
wait=0
while :; do
  if ! grep -q nginx "/proc/\$(cat $D/nginx.pid 2>/dev/null)/cmdline" 2>/dev/null; then nginx -p $D/ -c $D/nginx.conf 2>> $D/nginx.log; fi
  if [ \$wait -le 0 ]; then
    if $D/renew > $D/renew.log 2>&1; then wait=720; else wait=15; fi   # 12 hours; 15 minutes while there's no internet
  fi
  sleep 60; wait=\$((wait-1))
done
END
chmod 700 "$D/renew" "$D/reload" "$D/run"
cat > "$D/nginx.conf" <<END
worker_processes 2;
pid $D/nginx.pid;
error_log $D/nginx.log crit;
events { worker_connections 256; }
http {
  access_log off;
  client_body_temp_path $D/tmp/b; proxy_temp_path $D/tmp/p; fastcgi_temp_path $D/tmp/f; uwsgi_temp_path $D/tmp/u; scgi_temp_path $D/tmp/s;
  map \$http_upgrade \$conn { default upgrade; '' close; }
  server {
    listen $PORT ssl;
    server_name $HOST;
    ssl_certificate     $D/lego/certificates/$HOST.crt;
    ssl_certificate_key $D/lego/certificates/$HOST.key;
    ssl_protocols TLSv1.2 TLSv1.3;
    ssl_session_cache shared:s:1m;
    proxy_http_version 1.1;
    proxy_set_header Host device.teslaandroid.com;
    proxy_set_header Upgrade \$http_upgrade;
    proxy_set_header Connection \$conn;
    proxy_set_header Accept-Encoding "";
    proxy_read_timeout 1d; proxy_send_timeout 1d;
    proxy_buffering off;
    tcp_nodelay on;
    location / {
      proxy_pass http://127.0.0.1:80;
      # Tesla Android's page asks for its live data on port 443 of whatever name it was opened with: keep it on this port
      sub_filter_types text/javascript application/javascript;
      sub_filter_once off;
      sub_filter 'window.location.hostname' 'window.location.host';
      sub_filter '://device.teslaandroid.com/sockets/' '://$HOST:$PORT/sockets/';
      sub_filter '://device.teslaandroid.com/api' '://$HOST:$PORT/api';
    }
    location /sockets/ { proxy_pass http://127.0.0.1:80; }
    location /stream   { proxy_pass http://127.0.0.1:80; }
  }
}
END
mkdir -p "$D/tmp"
stop_old
say "Getting the certificate for $HOST (up to 5 minutes) ..."
"$D/renew" > "$D/renew.log" 2>&1; r=$?
case $r in
  0) ;;
  2) tail -n 3 "$D/renew.log" >&2; die "duckdns.org can't be reached. Check the Pi's internet, then run this again.";;
  3) die "duckdns.org doesn't accept this name with this token. Copy both from the duckdns.org page, then run this again.";;
  *) tail -n 5 "$D/renew.log" >&2; die "no certificate, though the name and the token are right. Run this again in a few minutes. Everything is in $D/renew.log";;
esac
nginx -p "$D/" -c "$D/nginx.conf" -t 2> "$D/nginx.log" || { cat "$D/nginx.log" >&2; die "the web server doesn't accept its settings."; }

mkdir -p "$HOME/.termux/boot"
printf '#!%s/bin/sh\nexec %s/run\n' "$PREFIX" "$D" > "$BOOT"; chmod 700 "$BOOT"
nohup setsid "$D/run" > /dev/null 2>&1 < /dev/null &
ok=; for _ in 1 2 3 4 5 6 7 8 9 10; do sleep 1; curl -fsS -m 5 --noproxy '*' --resolve "$HOST:$PORT:127.0.0.1" "https://$HOST:$PORT/" 2>"$D/check.log" | grep -qi flutter && { ok=1; break; }; done
[ -n "$ok" ] || { cat "$D/check.log" >&2; die "the page doesn't answer on https://$HOST:$PORT/"; }
say ""
say "WORKING, checked just now: https://$HOST:$PORT"
say "Open that address in the car's browser, in place of device.teslaandroid.com, and allow location when it asks."
say "It starts with the Pi if the Termux:Boot app is installed and has been opened once."