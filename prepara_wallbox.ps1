param(
    [string]$Ip,                        # salta la ricerca e usa questo indirizzo
    [string]$Wifi = 'EmotionWiFi',      # rete a cui collegare la wallbox
    [string]$ApPassword = '12345678'    # password di fabbrica dell'access point Omega-XXXX
)

# Prepara una wallbox dal PC, nuova o vecchia: la trova (o la mette in WiFi), installa
# client, pagina WiFi e watchdog, riavvia, fa i controlli e dice OK o KO.
# Uso: powershell -ExecutionPolicy Bypass -File prepara_wallbox.ps1

$repo = $PSScriptRoot
$ProgressPreference = 'SilentlyContinue'    # niente barre di avanzamento nel terminale
$OutputEncoding = New-Object Text.UTF8Encoding($false)
# gli indirizzi si riusano da una wallbox all'altra: le chiavi host non vanno ricordate
$opt = @('-o', 'HostKeyAlgorithms=+ssh-rsa', '-o', 'PubkeyAcceptedAlgorithms=+ssh-rsa',
         '-o', 'UserKnownHostsFile=NUL', '-o', 'StrictHostKeyChecking=no',
         '-o', 'LogLevel=ERROR', '-o', 'ConnectTimeout=10')

function Stop-Wallbox($msg) { Write-Host "`nKO: $msg" -ForegroundColor Red; exit 1 }

function Read-Secret($prompt) {
    $s = Read-Host $prompt -AsSecureString
    (New-Object Net.NetworkCredential('', $s)).Password
}

# Omega (MAC Onion, SSH aperto) sulle reti del PC: hashtable MAC -> IP
function Find-Omega {
    $found = @{}
    $nets = Get-NetIPConfiguration | Where-Object { $_.IPv4DefaultGateway }
    foreach ($net in $nets) {
        $base = $net.IPv4Address[0].IPAddress -replace '\.\d+$', ''
        $pings = 1..254 | ForEach-Object { (New-Object Net.NetworkInformation.Ping).SendPingAsync("$base.$_", 800) }
        try { [void][Threading.Tasks.Task]::WaitAll($pings) } catch {}
        $near = Get-NetNeighbor -AddressFamily IPv4 |
            Where-Object { $_.IPAddress -like "$base.*" -and $_.LinkLayerAddress -match '^(88-1E-59|40-A3-6B)' }
        foreach ($n in $near) {
            $tcp = New-Object Net.Sockets.TcpClient
            try { if ($tcp.ConnectAsync($n.IPAddress, 22).Wait(1000)) { $found[$n.LinkLayerAddress] = $n.IPAddress } } catch {}
            $tcp.Close()
        }
    }
    $found
}

# aspetta una Omega che prima non c'era
function Wait-NewOmega($before, $seconds) {
    $end = (Get-Date).AddSeconds($seconds)
    while ((Get-Date) -lt $end) {
        $now = Find-Omega
        $new = @($now.Keys | Where-Object { -not $before.ContainsKey($_) })
        if ($new.Count -eq 1) { return $now[$new[0]] }
        if ($new.Count -gt 1) { Stop-Wallbox "sono comparse piu Omega insieme, alimentane una alla volta" }
        Start-Sleep -Seconds 10
    }
}

function Add-Key($box) {
    ssh @opt -o BatchMode=yes $box 'true' 2>$null
    if ($LASTEXITCODE -eq 0) { return }
    Write-Host "Inserisci la password di root della wallbox."
    ssh @opt $box "f=/etc/dropbear/authorized_keys; grep -qF '$blob' `$f 2>/dev/null || { echo; echo 'ssh-rsa $blob wallbox-admin'; } >> `$f; chmod 600 `$f"
    if ($LASTEXITCODE -ne 0) { Stop-Wallbox "accesso non riuscito" }
}

# collega il PC all'access point dell'Omega, le imposta la rete e torna indietro
function Set-OmegaWifi {
    $seen = netsh wlan show networks | Select-String 'SSID \d+ : (Omega-\w+)' | ForEach-Object { $_.Matches[0].Groups[1].Value }
    $aps = @($seen | Sort-Object -Unique)
    if ($aps.Count -eq 0) { Stop-Wallbox "nessuna Omega in rete e nessun access point Omega-XXXX visibile" }
    $ap = $aps[0]
    if ($aps.Count -gt 1) {
        $ap = Read-Host "Access point visibili: $($aps -join ', '). Quale?"
        if ($aps -notcontains $ap) { Stop-Wallbox "nome non valido" }
    }
    $pass = Read-Secret "Password della WiFi $Wifi"
    $home0 = netsh wlan show interfaces | Select-String '^\s+SSID\s+: (.+)$' | ForEach-Object { $_.Matches[0].Groups[1].Value.Trim() }

    $xml = "$env:TEMP\omega_ap.xml"
    $key = [Security.SecurityElement]::Escape($ApPassword)
    Set-Content $xml -Encoding ASCII -Value "<?xml version=`"1.0`"?><WLANProfile xmlns=`"http://www.microsoft.com/networking/WLAN/profile/v1`"><name>$ap</name><SSIDConfig><SSID><name>$ap</name></SSID></SSIDConfig><connectionType>ESS</connectionType><connectionMode>manual</connectionMode><MSM><security><authEncryption><authentication>WPA2PSK</authentication><encryption>AES</encryption><useOneX>false</useOneX></authEncryption><sharedKey><keyType>passPhrase</keyType><protected>false</protected><keyMaterial>$key</keyMaterial></sharedKey></security></MSM></WLANProfile>"
    try {
        netsh wlan add profile filename="$xml" | Out-Null
        netsh wlan connect name="$ap" | Out-Null
        $up = $false
        foreach ($i in 1..20) {
            Start-Sleep -Seconds 3
            if (Test-Connection 192.168.3.1 -Count 1 -Quiet) { $up = $true; break }
        }
        if (-not $up) { Stop-Wallbox "non riesco a collegarmi a $ap (password dell'access point?)" }
        $box = 'root@192.168.3.1'
        Add-Key $box
        $b64 = { param($t) [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($t)) }
        $s = & $b64 $Wifi; $p = & $b64 $pass; $e = & $b64 'psk2'; $top = & $b64 'top'
        ssh @opt $box "wifisetup -j -b64 add -ssid $s -encr $e -password $p >/dev/null && wifisetup -j -b64 priority -ssid $s -move $top >/dev/null && { (sleep 3; wifi reload) >/dev/null 2>&1 </dev/null & }"
        if ($LASTEXITCODE -ne 0) { Stop-Wallbox "configurazione WiFi non riuscita" }
    } finally {
        Remove-Item $xml -ErrorAction SilentlyContinue
        netsh wlan delete profile name="$ap" | Out-Null
        if ($home0) { netsh wlan connect name="$home0" | Out-Null; Start-Sleep -Seconds 10 }
    }
}

# 0. chiave SSH del PC
$pub = "$HOME\.ssh\id_rsa.pub"
if (-not (Test-Path $pub)) { Stop-Wallbox "manca $pub (crealo con: ssh-keygen -t rsa)" }
$blob = (Get-Content $pub -Raw).Trim().Split(' ')[1]

# 1. trovare la wallbox
if (-not $Ip) {
    Write-Host "Cerco le Omega gia in rete..."
    $before = Find-Omega
    Read-Host "Stacca la wallbox da preparare (se e accesa), poi premi Invio" | Out-Null
    $before = Find-Omega
    Read-Host "Ora alimentala e premi Invio" | Out-Null
    Write-Host "Aspetto che compaia in rete (max 3 minuti)..."
    $Ip = Wait-NewOmega $before 180
    if (-not $Ip) {
        Write-Host "Non e comparsa: provo dal suo access point."
        Set-OmegaWifi
        $Ip = Wait-NewOmega $before 120
        if (-not $Ip) { Stop-Wallbox "configurata la WiFi, ma non compare in rete (password di $Wifi?)" }
    }
}
Write-Host "Wallbox: $Ip"
$box = "root@$Ip"
Add-Key $box

# 2. wallbox senza seriale: servono azienda e credenziali per farselo assegnare
$company = 'emotion'    # con il seriale gia presente non viene usata
ssh @opt $box 'test -s /root/serial_number.txt || test -s /root/wallbox_smart/serial_number.txt'
if ($LASTEXITCODE -ne 0) {
    Write-Host "Wallbox nuova: serve l'account di emotion-projects.eu."
    if ((Read-Host "La wallbox e di Barton? (y/n)") -eq 'y') { $company = 'barton' }
    $user = Read-Host "Username"
    $pass = Read-Secret "Password"
    "$user`n$pass`n" | ssh @opt $box "tr -d '\r' > /root/credentials.txt; chmod 600 /root/credentials.txt"
    if ($LASTEXITCODE -ne 0) { Stop-Wallbox "credenziali non copiate" }
}

# 3. installazione
ssh @opt $box 'rm -rf /tmp/wbm; mkdir /tmp/wbm'
scp -O -r -q @opt "$repo\wb_migrate.sh" "$repo\wb_provision.sh" "$repo\onion-wifi-page\www" "${box}:/tmp/wbm/"
if ($LASTEXITCODE -ne 0) { Stop-Wallbox "copia dei file non riuscita" }
ssh @opt $box "sed -i 's/\r`$//' /tmp/wbm/wb_migrate.sh && sh /tmp/wbm/wb_migrate.sh $company </dev/null 2>&1"
if ($LASTEXITCODE -ne 0) { Stop-Wallbox "installazione interrotta, leggi i messaggi sopra" }

# 4. riavvio e test. Oltre i 5 minuti il watchdog e attivo: il client deve essere uno solo
Write-Host "`nRiavvio la wallbox, test tra 6 minuti..."
ssh @opt $box 'reboot'
Start-Sleep -Seconds 390
$report = @(Get-Content "$repo\wb_check.sh" | ssh @opt -o BatchMode=yes $box "tr -d '\r' | sh")
if ($LASTEXITCODE -ne 0 -or -not $report) { Stop-Wallbox "la wallbox non risponde dopo il riavvio" }
try { $web = (Invoke-WebRequest "http://$Ip/wifi/" -UseBasicParsing -TimeoutSec 10).StatusCode } catch { $web = 0 }
$report += if ($web -eq 200) { 'OK pagina WiFi vista dal PC' } else { 'KO pagina WiFi vista dal PC' }

$serial = ($report | Where-Object { $_ -like 'SERIALE *' }) -replace '^SERIALE ', ''
$failed = @($report | Where-Object { $_ -like 'KO *' })
$report | ForEach-Object { Write-Host $_ -ForegroundColor $(if ($_ -like 'KO *') { 'Red' } else { 'Gray' }) }

# 5. esito; la chiave SSH si toglie solo se e tutto a posto
if ($failed.Count -eq 0) {
    ssh @opt -o BatchMode=yes $box "f=/etc/dropbear/authorized_keys; grep -vF '$blob' `$f > /tmp/keys; cat /tmp/keys > `$f; rm /tmp/keys; ! grep -qF '$blob' `$f"
    if ($LASTEXITCODE -ne 0) { $failed = @('KO chiave SSH non rimossa') }
}
$esito = if ($failed.Count -eq 0) { 'OK' } else { 'KO' }
[pscustomobject]@{ data = Get-Date -Format 's'; ip = $Ip; seriale = $serial; esito = $esito; errori = ($failed -join '; ') } |
    Export-Csv "$repo\esiti_wallbox.csv" -Append -NoTypeInformation

if ($esito -ne 'OK') { Stop-Wallbox "$serial non superata; la chiave SSH resta per poter intervenire" }
Write-Host "`nOK: $serial pronta. Controlla nel pannello che risulti online." -ForegroundColor Green
