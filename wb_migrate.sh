#!/bin/sh
#
# Migra una wallbox dal vecchio flusso Python (wallbox_smart) al client C.
# Gira sulla wallbox, come root. Accanto a questo file servono wb_provision.sh
# e la cartella www (da onion-wifi-page/www).
#
# Non fa login e non chiama assign-serial: tiene il seriale che la wallbox ha gia.

set -u
cd "$(dirname "$0")" || exit 1

OLD_DIR=/root/wallbox_smart
SERIAL_FILE=/root/serial_number.txt
RELEASE=https://github.com/Emotion-SRL/c_wallbox/releases/download/prod/release

fail() { echo "ERRORE: $*"; exit 1; }

### 1. CONTROLLI (non cambiano niente)
[ -f wb_provision.sh ] && [ -f www/wifi/index.html ] || fail "file di installazione mancanti"
SERIAL=$(cat "$SERIAL_FILE" 2>/dev/null || cat "$OLD_DIR/serial_number.txt" 2>/dev/null)
SERIAL=$(echo "$SERIAL" | tr -d ' \r\n')
[ -n "$SERIAL" ] || fail "seriale non trovato"
echo "Seriale: $SERIAL"
curl -fsSL "$RELEASE" -o /tmp/ws_client.check || fail "il nuovo client non si scarica (internet?)"
rm -f /tmp/ws_client.check

### 2. SERIALE IN /root
printf '%s' "$SERIAL" > "$SERIAL_FILE"

### 3. VECCHIO FLUSSO: avvio, cron, processi
crontab -l 2>/dev/null | grep -v reboot_with_git_pull | crontab -
sed -i '/start_onion.sh/d' /etc/rc.local
for p in $(ps w | grep -E '[s]tart_onion.sh|[o]nion_G.py|[w]s_client' | awk '{print $1}'); do
    kill "$p" 2>/dev/null
done

### 4. SPAZIO: repo vecchia, Python e git
rm -rf "$OLD_DIR" /root/primo_script.sh /tmp/wbtest
# tre giri: opkg non toglie un pacchetto finche un altro ne dipende
for i in 1 2 3; do
    PKGS=$(opkg list-installed | awk '{print $1}' | grep -E '^(python|git$|git-)')
    [ -n "$PKGS" ] && opkg remove $PKGS
done
# moduli installati con pip: opkg non li conosce
rm -rf /usr/lib/python3*
df -h /overlay

### 5. CLIENT C: wb_provision.sh senza domanda azienda, login e assign-serial
tr -d '\r' < wb_provision.sh |
    awk '/^### 1\. COMPANY|^### 4\. SERIAL/ {skip=1} /^### 2\. CURL|^### 5a\./ {skip=0} !skip' > provision_run.sh
sh provision_run.sh || fail "installazione del client non riuscita"
# wb_provision.sh esce con 0 anche se il download fallisce
[ -x /root/ws_client ] || fail "client non scaricato, vedi /root/update.log"

### 6. PAGINA WIFI
[ -f /root/index.html.onionos ] || cp /www/index.html /root/index.html.onionos
mkdir -p /www/wifi /www/cgi-bin
tr -d '\r' < www/wifi/index.html > /www/wifi/index.html
tr -d '\r' < www/index.html > /www/index.html
tr -d '\r' < www/cgi-bin/wifi-setup > /www/cgi-bin/wifi-setup
chmod 755 /www/cgi-bin/wifi-setup

### 7. SERVIZI NON USATI: terminale web e broker MQTT
for s in shellinabox mosquitto; do
    if [ -x /etc/init.d/$s ]; then
        /etc/init.d/$s stop
        /etc/init.d/$s disable
    fi
done

echo "MIGRAZIONE FINITA, seriale $SERIAL"
