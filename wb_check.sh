#!/bin/sh
# Test di una wallbox preparata, lanciato dal PC da prepara_wallbox.ps1 dopo il riavvio.
# Una riga per test: "OK nome" o "KO nome".

check() {
    name=$1; shift
    if eval "$*" >/dev/null 2>&1; then echo "OK $name"; else echo "KO $name"; fi
}

echo "SERIALE $(cat /root/serial_number.txt 2>/dev/null)"
check "seriale presente"         '[ -s /root/serial_number.txt ]'
check "un solo client"           '[ $(pidof ws_client | wc -w) -eq 1 ]'
check "collegato al server"      'netstat -tn | grep -q ":443 .*ESTABLISHED"'
check "memoria client sotto 20MB" '[ $(grep VmRSS /proc/$(pidof ws_client)/status | tr -dc 0-9) -lt 20000 ]'
check "avvio al boot"            'grep -q start_wallbox.sh /etc/rc.local && ! grep -q start_onion /etc/rc.local'
check "aggiornamento nel cron"   'crontab -l | grep -q update_wallbox.sh'
check "watchdog nel cron"        'crontab -l | grep -q watchdog.sh && grep -q "lt 300 " /root/watchdog.sh'
check "pagina WiFi"              'curl -fs http://127.0.0.1/wifi/'
check "vecchio client rimosso"   '[ ! -e /root/wallbox_smart ] && ! which python3'
check "servizi inutili spenti"   '! pidof mosquitto shellinaboxd'
