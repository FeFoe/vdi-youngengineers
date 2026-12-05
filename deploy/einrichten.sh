#!/usr/bin/env bash
# Richtet die Website auf einer frischen Debian-VM/LXC ein (idempotent, erneut ausführbar).
#
#   sudo ./einrichten.sh --vorschau PASSWORT   # nicht indexiert, Passwortschutz (Benutzer: vdi)
#   sudo ./einrichten.sh --oeffentlich         # öffentlich, aber nicht indexiert (kein Passwort)
#   sudo ./einrichten.sh --live                # öffentlich, Suchmaschinen erlaubt
#
# Umgebung (optional):
#   YE_DOMAINS="vdiye.foerster.engineer, young-engineers.vdi-hh.de"   Domains für Caddy
#   YE_BASEURL="https://vdiye.foerster.engineer/"                     Basis-URL der Website
#   YE_REPO_URL="https://github.com/FeFoe/vdi-youngengineers.git"
set -euo pipefail

MODUS="${1:-}"
PASSWORT="${2:-}"
case "$MODUS" in
  --vorschau) [ -n "$PASSWORT" ] || { echo "Passwort fehlt: --vorschau PASSWORT" >&2; exit 1; } ;;
  --oeffentlich|--live) ;;
  *) echo "Aufruf: $0 --vorschau PASSWORT | --oeffentlich | --live" >&2; exit 1 ;;
esac

REPO_URL="${YE_REPO_URL:-https://github.com/FeFoe/vdi-youngengineers.git}"
DOMAINS="${YE_DOMAINS:-vdiye.foerster.engineer}"
BASEURL="${YE_BASEURL:-https://vdiye.foerster.engineer/}"
BASIS=/srv/ye-website

echo "== Pakete"
apt-get update -qq
apt-get install -y -qq git python3 caddy curl ca-certificates >/dev/null

# Hugo extended immer in der neuesten Version (nie festnageln); Prüfsumme aus dem Release verifizieren
HUGO_VERSION=$(curl -fsSLI -o /dev/null -w '%{url_effective}' https://github.com/gohugoio/hugo/releases/latest | sed -E 's#.*/tag/v##')
[[ "$HUGO_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "Neueste Hugo-Version nicht ermittelbar: '$HUGO_VERSION'" >&2; exit 1; }
if ! hugo version 2>/dev/null | grep -q "v${HUGO_VERSION}-"; then
  echo "== Hugo ${HUGO_VERSION}"
  ARCH=$(dpkg --print-architecture)
  DATEI="hugo_extended_${HUGO_VERSION}_linux-${ARCH}.deb"
  URL="https://github.com/gohugoio/hugo/releases/download/v${HUGO_VERSION}"
  TMP=$(mktemp -d)
  curl -fsSLo "$TMP/$DATEI" "$URL/$DATEI"
  curl -fsSLo "$TMP/checksums.txt" "$URL/hugo_${HUGO_VERSION}_checksums.txt"
  (cd "$TMP" && grep " ${DATEI}\$" checksums.txt | sha256sum -c --quiet -)
  apt-get install -y -qq "$TMP/$DATEI" >/dev/null
  rm -rf "$TMP"
fi

echo "== Benutzer und Repository"
id ye-website >/dev/null 2>&1 || adduser --system --group --home "$BASIS" ye-website
install -d -o ye-website -g ye-website "$BASIS"
if [ ! -d "$BASIS/repo/.git" ]; then
  runuser -u ye-website -- git clone -q "$REPO_URL" "$BASIS/repo"
fi
chmod +x "$BASIS/repo/deploy/aktualisieren.sh"
if [ ! -f "$BASIS/repo/data/kontakt_whatsapp.yaml" ]; then
  runuser -u ye-website -- cp "$BASIS/repo/data/kontakt_whatsapp.beispiel.yaml" "$BASIS/repo/data/kontakt_whatsapp.yaml"
  echo "!! Bitte WhatsApp-Nummer und Community-Link eintragen: $BASIS/repo/data/kontakt_whatsapp.yaml"
fi

echo "== Umgebung (/etc/default/ye-website)"
# HUGO_VORSCHAU=1: robots.txt verbietet alles, noindex im Meta-Tag (Vorschau und öffentlich ohne Index)
VORSCHAU=0; [ "$MODUS" != "--live" ] && VORSCHAU=1
cat > /etc/default/ye-website <<EOF
HUGO_BASEURL=$BASEURL
HUGO_VORSCHAU=$VORSCHAU
EOF

echo "== systemd"
cp "$BASIS/repo/deploy/systemd/"ye-* /etc/systemd/system/
systemctl daemon-reload
systemctl enable --now ye-website.timer ye-termine.timer >/dev/null

echo "== Caddy"
mkdir -p /etc/systemd/system/caddy.service.d
cat > /etc/systemd/system/caddy.service.d/ye-domains.conf <<EOF
[Service]
Environment="YE_DOMAINS=$DOMAINS"
EOF
case "$MODUS" in
  --vorschau)
    HASH=$(caddy hash-password --plaintext "$PASSWORT")
    cat > /etc/caddy/ye-zugang.caddy <<EOF
basicauth {
	vdi $HASH
}
header X-Robots-Tag "noindex, nofollow"
EOF
    ;;
  --oeffentlich)
    echo 'header X-Robots-Tag "noindex, nofollow"' > /etc/caddy/ye-zugang.caddy ;;
  --live)
    : > /etc/caddy/ye-zugang.caddy ;;
esac
cp "$BASIS/repo/deploy/Caddyfile" /etc/caddy/Caddyfile
systemctl daemon-reload
caddy validate --config /etc/caddy/Caddyfile --adapter caddyfile >/dev/null
systemctl restart caddy

echo "== Erster Build (mit Terminen)"
systemctl start ye-termine.service
systemctl --no-pager --lines=5 status ye-termine.service || true

echo "Fertig. Modus: $MODUS · Domains: $DOMAINS"
[ "$MODUS" = "--vorschau" ] && echo "Zugang: Benutzer „vdi“, Passwort wie angegeben."
