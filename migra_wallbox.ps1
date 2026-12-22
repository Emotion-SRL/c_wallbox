param([Parameter(Mandatory)][string]$Ip)

# Migra (o riallinea) una wallbox dal PC: chiave SSH, copia dei file, wb_migrate.sh,
# riavvio, controllo e rimozione della chiave. La password di root serve se la chiave non c'e.
# Uso: powershell -ExecutionPolicy Bypass -File migra_wallbox.ps1 -Ip 192.168.1.93

$repo = $PSScriptRoot
$opt = @('-o', 'HostKeyAlgorithms=+ssh-rsa', '-o', 'PubkeyAcceptedAlgorithms=+ssh-rsa',
         '-o', 'StrictHostKeyChecking=accept-new', '-o', 'ConnectTimeout=10')
$box = "root@$Ip"

function Stop-Migration($msg) { Write-Host "ERRORE: $msg" -ForegroundColor Red; exit 1 }

# 1. chiave SSH (tolta alla fine, se tutti i controlli passano)
$pub = "$HOME\.ssh\id_rsa.pub"
if (-not (Test-Path $pub)) { Stop-Migration "manca $pub (crealo con: ssh-keygen -t rsa)" }
$blob = (Get-Content $pub -Raw).Trim().Split(' ')[1]
ssh @opt -o BatchMode=yes $box 'true' 2>$null
if ($LASTEXITCODE -ne 0) {
    Write-Host "Aggiungo la chiave SSH: inserisci la password di root."
    ssh @opt $box "f=/etc/dropbear/authorized_keys; grep -qF '$blob' `$f 2>/dev/null || { echo; echo 'ssh-rsa $blob wallbox-admin'; } >> `$f; chmod 600 `$f"
    if ($LASTEXITCODE -ne 0) { Stop-Migration "accesso non riuscito" }
}

# 2. copia dei file
ssh @opt $box 'rm -rf /tmp/wbm; mkdir /tmp/wbm'
scp -O -r -q @opt "$repo\wb_migrate.sh" "$repo\wb_provision.sh" "$repo\onion-wifi-page\www" "${box}:/tmp/wbm/"
if ($LASTEXITCODE -ne 0) { Stop-Migration "copia dei file non riuscita" }

# 3. migrazione
ssh @opt $box "sed -i 's/\r`$//' /tmp/wbm/wb_migrate.sh && sh /tmp/wbm/wb_migrate.sh </dev/null 2>&1"
if ($LASTEXITCODE -ne 0) { Stop-Migration "migrazione interrotta, leggi i messaggi sopra" }

# 4. riavvio e controllo. Oltre i 5 minuti il watchdog e attivo: il client deve essere uno solo
Write-Host "Riavvio la wallbox, controllo tra 6 minuti..."
ssh @opt $box 'reboot'
Start-Sleep -Seconds 390
ssh @opt -o BatchMode=yes $box 'n=$(pidof ws_client | wc -w); echo seriale: $(cat /root/serial_number.txt); echo client in esecuzione: $n; netstat -tn | grep -q '':443 .*ESTABLISHED'' && echo server: collegato || { echo server: NON collegato; exit 1; }; [ $n -eq 1 ]'
if ($LASTEXITCODE -ne 0) { Stop-Migration "controllo non superato, la chiave SSH resta per poter intervenire" }

# 5. via la chiave SSH di questo PC
ssh @opt -o BatchMode=yes $box "f=/etc/dropbear/authorized_keys; grep -vF '$blob' `$f > /tmp/keys; cat /tmp/keys > `$f; rm /tmp/keys; ! grep -qF '$blob' `$f"
if ($LASTEXITCODE -ne 0) { Stop-Migration "chiave SSH non rimossa" }
Write-Host "FATTO: chiave SSH rimossa." -ForegroundColor Green
