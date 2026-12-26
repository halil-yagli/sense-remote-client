# Sense Remote (Surum 22): gercek KURULUM DOSYASIYLA kurulum, guncelleme ve geri donus (Windows).
# Sebep: kopya denetimi (--sense-finish-copy) ve bekci yalniz birim testleriyle sinaniyordu.
#
#   1 temiz kurulum     sessiz kurulum; denetim calisti, butun dosyalar yerinde, servis calisiyor
#   2 eksik paket       paketten bir dosya alinir; kurulum tamamlanmis SAYILMAZ (servis yok)
#   3 eksik guncelleme  eski surumun ustune eksik paket; durum "unhealthy", ESKI surumun bekcisi
#                       eski kurulumu birebir geri koyar
#   4 guncelleme        eski surum -> bu surum; bu surumun oz denetimi "installed" yazar
#   5 geri donus        bu surum -> eski surum (kurulum dosyasiyla); eski surum "installed" yazar
#
# Guncelleyicinin panel emri gerektiren adimlari (indirme, imza) burada yok. Onun kurulumdan hemen
# once yaptigi hazirlik ayni bicimde yapilir (apply_win.rs `prepare`): korumali klasor, eski
# kurulumun kopyasi (robocopy), bekci gorevi (XML dogrudan apply_win.rs'ten okunur) ve HKLM durum
# kaydi. Sonra kurulum dosyasi, guncelleyicinin yaptigi gibi `--update` ile baslatilir. Fark:
# guncelleyici onu SYSTEM olarak baslatir, burada yonetici olarak baslar. Bekci SYSTEM calisir.
#
# AG: servis gercek sunucuya kayit olmasin, panele bilgisayar dusmesin diye ID, aktarma ve panel
# adresleri ile programin kendisi ilk kurulumdan ONCE giden yonde engellenir ve engel denenir;
# engel tutmazsa hicbir sey kurulmaz. Engel is bitene kadar kalir (kosucu atilir).
#
# DIKKAT: program, servis, kayit ve kullanici verisi siler; yalniz CI kosucusunda.
# Ciktiya bilgisayar kimligi ve anahtar yazilmaz.
# Kullanim: powershell -File tools/smoke/kurulum-yolu-dumani.ps1 -Kurulum out\SenseRemote-Kurulum-1.exe `
#               -Surum 1 -EskiSurum 21 -EskiSha256 <ozet>
#           powershell -File tools/smoke/kurulum-yolu-dumani.ps1 -YalnizIndir -EskiSurum 21 -EskiSha256 <ozet>
#               # derlemeden once: eski kurulum dosyasini alir, sonraki calistirma onu kullanir
#           pwsh -File tools/smoke/kurulum-yolu-dumani.ps1 -OzDeneme      # uygulama gerekmez
param(
  [string]$Kurulum = '',
  [int]$Surum = 0,
  [int]$EskiSurum = 0,
  [string]$EskiSha256 = '',
  [string]$OutDir = 'smoke-out/kurulum-yolu',
  [switch]$YalnizIndir,
  [switch]$OzDeneme
)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$kok = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path

# --- Saf bolum (OzDeneme) -------------------------------------------------------------------

# sense-package.lst -> @{ 'yol' = 'md5' }
function Oku-Liste([string]$metin) {
  $liste = @{}
  foreach ($satir in ($metin -split "`r?`n")) {
    if (-not $satir) { continue }
    if ($satir -notmatch '^([0-9a-fA-F]{32}) (.+)$') { throw 'paket listesi bozuk' }
    $liste[$Matches[2]] = $Matches[1].ToLowerInvariant()
  }
  if ($liste.Count -eq 0) { throw 'paket listesi bos' }
  return $liste
}

# Listedeki bir dosyanin ozetini baska bir ozet yapar; oteki satirlar aynen kalir.
function Ozet-Degistir([string]$metin, [string]$yol) {
  $desen = '(?m)^[0-9a-fA-F]{32}(?= ' + [regex]::Escape($yol) + '\r?$)'
  if ([regex]::Matches($metin, $desen).Count -ne 1) { throw "$yol listede bir kez gecmeli" }
  return [regex]::Replace($metin, $desen, ('0' * 32))
}

# Servisin ayar dosyasindaki acik anahtar (32 bayt). Ayar: key_pair = [[gizli 64], [acik 32]].
function Acik-Anahtar([string]$toml) {
  $m = [regex]::Match($toml, '(?ms)^key_pair\s*=\s*(\[.*?)(?=^[A-Za-z_]+\s*=|^\[[A-Za-z_]|\z)')
  if (-not $m.Success) { return $null }
  $sayilar = @([regex]::Matches($m.Groups[1].Value, '\d+') | ForEach-Object { [int]$_.Value })
  if ($sayilar.Count -ne 96) { return $null }
  return , [byte[]]($sayilar[64..95])
}

function Ozet-Hex([byte[]]$veri) {
  $sha = [Security.Cryptography.SHA256]::Create()
  try { return (($sha.ComputeHash($veri) | ForEach-Object { $_.ToString('x2') }) -join '') } finally { $sha.Dispose() }
}

# Bekci gorevinin XML'i, kaynaktan (guncelleyicinin yazdiginin aynisi).
function Bekci-Xml([string]$kaynak, [string]$exe) {
  $m = [regex]::Match($kaynak, '(?s)r#"(<\?xml version="1\.0" encoding="UTF-16"\?>.*?</Task>\s*)"#')
  if (-not $m.Success -or -not $m.Groups[1].Value.Contains('{exe}')) { throw 'bekci XML sablonu apply_win.rs icinde bulunamadi' }
  $xml = $m.Groups[1].Value.Replace('{exe}', [Security.SecurityElement]::Escape($exe)).Replace('{ARG_GUARD}', '--sense-update-guard')
  if ($xml -match '\{[A-Za-z_]') { throw 'bekci XML sablonunda bilinmeyen alan var' }
  return $xml
}

# Kaynaktaki varsayilan adres (repo degiskeni bosken derlemenin kullandigi).
function Varsayilan([string]$kaynak, [string]$desen) {
  $m = [regex]::Match($kaynak, $desen)
  if (-not $m.Success) { throw "varsayilan adres kaynakta bulunamadi: $desen" }
  return $m.Groups[1].Value
}

# Gunluk satiri: kimlik, anahtar, ozet gorunmez.
function Maskele([string]$satir) {
  return ($satir -replace '[A-Za-z0-9_+/=-]{24,}', '***' -replace '\d{6,}', '***')
}

if ($OzDeneme) {
  $hata = 0
  function Bak([string]$ad, [bool]$tamam) {
    if ($tamam) { Write-Host "ok   $ad" } else { Write-Host "HATA $ad"; $script:hata = 1 }
  }
  $l = Oku-Liste "$('a' * 32) SenseRemote.exe`n$('B' * 32) data/x y.bin`n"
  Bak 'liste' ($l.Count -eq 2 -and $l['data/x y.bin'] -ceq ('b' * 32))
  $d = Oku-Liste (Ozet-Degistir "$('a' * 32) SenseRemote.exe`n$('b' * 32) data/app.so`n$('c' * 32) data/app.so.x`n" 'data/app.so')
  Bak 'ozet degistirme' ($d['data/app.so'] -ceq ('0' * 32) -and $d['SenseRemote.exe'] -ceq ('a' * 32) -and $d['data/app.so.x'] -ceq ('c' * 32))
  foreach ($bozuk in @('', "kisa x`n")) {
    $atti = $false; try { Oku-Liste $bozuk | Out-Null } catch { $atti = $true }
    Bak 'bozuk liste reddedilir' $atti
  }
  $gizli = (1..64) -join ",`n    "; $acik = (100..131) -join ",`n    "
  $toml = "enc_id = 'x123'`nkey_pair = [`n    [`n    $gizli,`n],`n    [`n    $acik,`n],`n]`nkey_confirmed = true`n`n[keys_confirmed]`nrs = true`n"
  $a = Acik-Anahtar $toml
  Bak 'acik anahtar' ($a.Length -eq 32 -and $a[0] -eq 100 -and $a[31] -eq 131)
  $a = Acik-Anahtar ("key_pair = [[$((1..64) -join ', ')], [$((100..131) -join ', ')]]`n")
  Bak 'acik anahtar, tek satir' ($a.Length -eq 32 -and $a[0] -eq 100)
  Bak 'anahtar yok' ($null -eq (Acik-Anahtar "key_pair = [[], []]`n"))
  Bak 'ozet' ((Ozet-Hex ([byte[]]@())) -eq 'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855')
  $xml = Bekci-Xml (Get-Content -Raw -Encoding UTF8 (Join-Path $kok 'src/sense/update/apply_win.rs')) 'C:\a & b\SenseRemote.exe'
  $gorev = [xml]($xml -replace 'encoding="UTF-16"', '')
  Bak 'bekci XML' ($gorev.Task.Actions.Exec.Command -eq 'C:\a & b\SenseRemote.exe' -and $gorev.Task.Actions.Exec.Arguments -eq '--sense-update-guard')
  $sunucu = Get-Content -Raw -Encoding UTF8 (Join-Path $kok 'src/sense/server.rs')
  $sense = Get-Content -Raw -Encoding UTF8 (Join-Path $kok 'src/sense.rs')
  Bak 'varsayilan ID sunucusu' ((Varsayilan $sunucu 'option_env!\("SENSE_RENDEZVOUS_SERVER"\),\s*"([^"]+)"') -match '\.')
  Bak 'varsayilan panel' ((Varsayilan $sense 'option_env!\("SENSE_API_SERVER"\)[^"]*"(https://[^"]+)"') -match '^https://')
  $m = Maskele "id=123456789 pk $('Ab1_' * 11) yeniden=3"
  Bak 'maske' ($m -ceq 'id=*** pk *** yeniden=3')
  exit $hata
}

# --- Kosucu ---------------------------------------------------------------------------------

if ($env:GITHUB_ACTIONS -ne 'true') { throw 'Yalniz CI kosucusunda calisir (program, servis ve kayit silinir)' }
if ($EskiSurum -lt 1) { throw 'EskiSurum gerekli' }
if ($EskiSha256 -notmatch '^[0-9a-f]{64}$') { throw 'EskiSha256 64 hex olmali' }
$log = New-Object System.Collections.Generic.List[string]
function Yaz([string]$m) { Write-Host $m; $log.Add($m) }

# Onceden indirilmis (onbellekteki) dosya ozeti tutuyorsa kullanilir; ozet her durumda denetlenir.
function Eski-Kurulumu-Al([string]$panel) {
  $hedef = Join-Path $env:RUNNER_TEMP "eski\SenseRemote-Kurulum-$EskiSurum.exe"
  New-Item -ItemType Directory -Force -Path (Split-Path $hedef) | Out-Null
  if ((Test-Path $hedef) -and (Get-FileHash -Algorithm SHA256 $hedef).Hash -eq $EskiSha256) {
    Yaz "Surum $EskiSurum hazir, SHA-256 dogrulandi"
    return $hedef
  }
  [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
  for ($i = 1; ; $i++) {
    try { Invoke-WebRequest -UseBasicParsing -TimeoutSec 180 -Uri "$panel/indir/SenseRemote-Kurulum-$EskiSurum.exe" -OutFile $hedef; break }
    catch { if ($i -ge 4) { throw "eski kurulum dosyasi indirilemedi: $($_.Exception.Message)" }; Start-Sleep -Seconds 15 }
  }
  $ozet = (Get-FileHash -Algorithm SHA256 $hedef).Hash.ToLowerInvariant()
  if ($ozet -ne $EskiSha256) { throw "eski kurulum dosyasinin ozeti tutmuyor: $ozet" }
  Yaz "Surum $EskiSurum indirildi, SHA-256 dogrulandi"
  return $hedef
}

$panel = Varsayilan (Get-Content -Raw -Encoding UTF8 (Join-Path $kok 'src/sense.rs')) 'option_env!\("SENSE_API_SERVER"\)[^"]*"(https://[^"]+)"'
if ($YalnizIndir) { Eski-Kurulumu-Al $panel | Out-Null; exit 0 }

if ($Surum -lt 1 -or $EskiSurum -eq $Surum) { throw 'Surum gerekli, EskiSurum ile ayni olamaz' }
$yeniExe = (Resolve-Path $Kurulum).Path
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null

$program = Join-Path $env:ProgramFiles 'SenseRemote'
$programExe = Join-Path $program 'SenseRemote.exe'
$paket = Join-Path $env:LOCALAPPDATA 'senseremote'            # kurulum dosyasinin acildigi yer
$paketExe = Join-Path $paket 'SenseRemote.exe'
$korumali = Join-Path $env:ProgramData 'SenseRemote'
$guncelleme = Join-Path $korumali 'update'
$onceki = Join-Path $guncelleme 'prev'
$veri = Join-Path $env:APPDATA 'SenseRemote'
$servisVeri = Join-Path $env:WINDIR 'ServiceProfiles\LocalService\AppData\Roaming\SenseRemote'
$kayit = 'HKLM:\SOFTWARE\SenseRemote'
$durumKayit = "$kayit\Update"
$kaldirKayit = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\SenseRemote'
$gorevAdi = 'SenseRemoteUpdateGuard'
$denenen = 'data/app.so'   # her derlemede farkli; komut satiri adimlari icin gerekmez

function Sessiz([string]$komut) { cmd.exe /d /c "$komut >nul 2>&1"; return $LASTEXITCODE }

function Bekle([string]$ne, [int]$sn, [scriptblock]$kosul) {
  $bas = Get-Date
  while (((Get-Date) - $bas).TotalSeconds -lt $sn) {
    if (& $kosul) { Yaz ("  {0}: {1:N0} sn" -f $ne, ((Get-Date) - $bas).TotalSeconds); return }
    Start-Sleep -Seconds 1
  }
  throw "$ne ($sn sn icinde olmadi)"
}

# Cagiran @() ile sarar: Windows PowerShell 5.1'de tek CimInstance'in .Count degeri bostur.
function Surecler([string]$arg) {
  return @(Get-CimInstance Win32_Process -Filter "Name='SenseRemote.exe'" | Where-Object { $_.CommandLine -and $_.CommandLine.Contains($arg) })
}

function Deger([string]$yol, [string]$ad) {
  $o = Get-ItemProperty -Path $yol -Name $ad -ErrorAction SilentlyContinue
  if ($o) { return [string]$o.$ad }
  return ''
}

function Servis-Calisiyor {
  $s = Get-Service -Name 'SenseRemote' -ErrorAction SilentlyContinue
  return ($s -and $s.Status -eq 'Running' -and @(Surecler '--server').Count -gt 0)
}

function Gorev-Var { return ((Sessiz "schtasks /Query /TN $gorevAdi") -eq 0) }

# Kapanmakta olan bir surec dosyayi bir an daha tutabilir.
function Sil([string]$yol) {
  for ($i = 0; $i -lt 10 -and (Test-Path -LiteralPath $yol); $i++) {
    Remove-Item -LiteralPath $yol -Recurse -Force -ErrorAction SilentlyContinue
    if (Test-Path -LiteralPath $yol) { Start-Sleep -Seconds 1 }
  }
  if (Test-Path -LiteralPath $yol) { throw "silinemedi: $yol" }
}

function Temizle {
  Sessiz "schtasks /Delete /TN $gorevAdi /F" | Out-Null
  Sessiz 'sc.exe stop SenseRemote' | Out-Null
  for ($i = 0; $i -lt 30; $i++) {
    Get-Process -Name 'SenseRemote', 'RuntimeBroker_rustdesk' -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
    if (-not (Get-Process -Name 'SenseRemote' -ErrorAction SilentlyContinue)) { break }
    Start-Sleep -Milliseconds 500
  }
  Sessiz 'sc.exe delete SenseRemote' | Out-Null
  foreach ($yol in @($program, $paket, $korumali, $veri, $servisVeri, $kayit, $kaldirKayit)) { Sil $yol }
  Bekle 'servis kaydi silindi' 30 { -not (Get-Service -Name 'SenseRemote' -ErrorAction SilentlyContinue) }
}

function Rol-Yaz {
  # Sessiz kurulum yalniz rolu olan bilgisayarda calisir; rolu normalde sihirbaz yazar.
  New-Item -Path $kayit -Force | Out-Null
  New-ItemProperty -Path $kayit -Name Role -Value 'both' -PropertyType String -Force | Out-Null
}

# Baslatir ve o argumanli surec kalmayana dek bekler (kurulum dosyasi asil programi baslatip cikar).
function Calistir([string]$exe, [string]$arg, [int]$sn = 240) {
  Yaz "  > $(Split-Path -Leaf $exe) $arg"
  $p = Start-Process -FilePath $exe -ArgumentList $arg -WorkingDirectory (Split-Path $exe) -PassThru
  Bekle "$arg bitti" $sn { $p.HasExited -and @(Surecler $arg).Count -eq 0 }
}

# Kurulum dosyasini yalniz acar (surum yazip cikar), sonra paketten bir dosya alir.
function Eksik-Paket {
  Calistir $yeniExe '--version' 120
  $liste = Oku-Liste (Get-Content -Raw -Encoding UTF8 (Join-Path $paket 'sense-package.lst'))
  if (-not $liste.ContainsKey($denenen)) { throw "$denenen pakette yok; denenen dosya guncellenmeli" }
  $kurulu = Join-Path $program $denenen
  if ((Test-Path $kurulu) -and (Get-FileHash -Algorithm MD5 $kurulu).Hash -eq $liste[$denenen]) {
    # Arayuz kodu degismediyse dosya iki surumde aynidir. Listede ozeti degistirilir: program,
    # paketin bu dosyanin YENI halini tasimasi gerektigini ve dosyanin gelmedigini gorur.
    $listeYolu = Join-Path $paket 'sense-package.lst'
    $metin = Get-Content -Raw -Encoding UTF8 $listeYolu
    [IO.File]::WriteAllText($listeYolu, (Ozet-Degistir $metin $denenen))
    Yaz "  $denenen iki surumde ayni; listedeki ozeti degistirildi"
  }
  Remove-Item -LiteralPath (Join-Path $paket $denenen) -Force
}

function Dosyalar-Tam {
  $liste = Oku-Liste (Get-Content -Raw -Encoding UTF8 (Join-Path $paket 'sense-package.lst'))
  $eksik = @($liste.Keys | Where-Object {
      $yol = Join-Path $program $_
      -not (Test-Path -LiteralPath $yol) -or (Get-FileHash -Algorithm MD5 -LiteralPath $yol).Hash -ne $liste[$_]
    })
  if ($eksik.Count) { throw "$($eksik.Count) dosya eksik ya da farkli: $(($eksik | Select-Object -First 5) -join ', ')" }
  Yaz "  $($liste.Count) dosyanin hepsi yerinde"
}

function Kurulu-Ozetler {
  $o = @{}
  foreach ($f in Get-ChildItem -LiteralPath $program -Recurse -File) {
    if ($f.Name -eq 'RuntimeBroker_rustdesk.exe' -or $f.Extension -eq '.lnk') { continue }
    $o[$f.FullName.Substring($program.Length + 1)] = (Get-FileHash -Algorithm SHA256 -LiteralPath $f.FullName).Hash
  }
  if ($o.Count -lt 5) { throw 'kurulu dosyalar okunamadi' }
  return $o
}

# $birebir: fazladan dosya da olmamali (bekcinin geri koymasi); yoksa yalniz bu dosyalar aranir.
function Eski-Dosyalar([hashtable]$once, [bool]$birebir) {
  $simdi = Kurulu-Ozetler
  # meta.toml: kurulum dosyasinin notu; paket klasoru yokken 0, varken paketin zaman damgasi yazilir.
  $fark = @($once.Keys | Where-Object { $simdi[$_] -ne $once[$_] -and ($birebir -or $_ -ne 'meta.toml') })
  if ($birebir) { $fark += @($simdi.Keys | Where-Object { -not $once.ContainsKey($_) }) }
  if ($fark.Count) { throw "eski surumun dosyalari geri gelmedi ($($fark.Count)): $(($fark | Select-Object -First 5) -join ', ')" }
  Yaz "  eski surumun $($once.Count) dosyasi yerinde"
}

function Gunluk-Var([string]$ad, [string]$desen) {
  $dir = Join-Path $veri "log\$ad"
  if (-not (Test-Path $dir)) { return $false }
  return [bool](Get-ChildItem $dir -Recurse -File | Select-String -SimpleMatch $desen -List)
}

# apply_win.rs `prepare`: kopya, bekci, sonra durum. Doner: StartedAt.
function Hazirla([int]$hedef, [int]$simdiki, [string]$emir) {
  if (-not (Test-Path $korumali)) {
    $guvenlik = New-Object System.Security.AccessControl.DirectorySecurity
    $guvenlik.SetSecurityDescriptorSddlForm('O:BAD:P(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)')
    [IO.Directory]::CreateDirectory($korumali, $guvenlik) | Out-Null
  }
  New-Item -ItemType Directory -Force -Path $guncelleme | Out-Null
  Sil $onceki
  if ((Sessiz "robocopy `"$program`" `"$onceki`" /MIR /XJ /R:5 /W:2 /NP /NFL /NDL") -gt 7) { throw 'eski kurulum kopyalanamadi' }

  $xml = Bekci-Xml (Get-Content -Raw -Encoding UTF8 (Join-Path $kok 'src/sense/update/apply_win.rs')) (Join-Path $onceki 'SenseRemote.exe')
  $dosya = Join-Path $guncelleme 'guard-ci.xml'
  [IO.File]::WriteAllText($dosya, $xml, [Text.Encoding]::Unicode)
  $kod = Sessiz "schtasks /Create /TN $gorevAdi /XML `"$dosya`" /F"
  Remove-Item -LiteralPath $dosya -Force
  if ($kod -ne 0) { throw 'bekci gorevi kaydedilemedi' }

  # Servisin kimligi: yeni surumun oz denetimi bunlarla karsilastirir.
  $anahtar = Acik-Anahtar (Get-Content -Raw -Encoding UTF8 (Join-Path $servisVeri 'config\SenseRemote.toml'))
  if (-not $anahtar) { throw 'servisin acik anahtari okunamadi' }
  $yayimlanan = Deger $kayit 'Device'
  if ($yayimlanan) { $kimlik = [string]($yayimlanan | ConvertFrom-Json).id }
  else {
    $gecici = Join-Path $env:RUNNER_TEMP 'sense-id.txt'
    $p = Start-Process -FilePath $programExe -ArgumentList '--get-id' -RedirectStandardOutput $gecici -PassThru
    if (-not $p.WaitForExit(60000)) { $p.Kill(); throw 'kimlik sorusu yanitlanmadi' }
    $kimlik = ([string](Get-Content -Raw $gecici)).Trim()
    Remove-Item $gecici -Force
  }
  if ($kimlik -notmatch '^[0-9A-Za-z_-]{1,64}$') { throw 'servisin kimligi okunamadi' }

  $basladi = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
  if (-not (Test-Path $durumKayit)) { New-Item -Path $durumKayit -Force | Out-Null }
  foreach ($ad in 'LastError', 'HealthyAt') { Remove-ItemProperty -Path $durumKayit -Name $ad -ErrorAction SilentlyContinue }
  # `State` en son (store_win.rs VALUE_NAMES).
  $degerler = [ordered]@{
    Target = $hedef; From = $simdiki; FromId = $kimlik; FromKeyHash = (Ozet-Hex $anahtar)
    Oid = $emir; Source = 'panel'; Attempts = 1; StartedAt = $basladi; State = 'installing'
  }
  foreach ($ad in $degerler.Keys) {
    New-ItemProperty -Path $durumKayit -Name $ad -Value ([string]$degerler[$ad]) -PropertyType String -Force | Out-Null
  }
  return $basladi
}

function Durum-Bekle([string]$beklenen, [int]$sn) {
  Bekle "durum '$beklenen'" $sn { (Deger $durumKayit 'State') -eq $beklenen }
}

function Sonuc-Bak([int]$surum) {
  if ((Deger $kayit 'Version') -ne [string]$surum) { throw "kayitli surum '$(Deger $kayit 'Version')', beklenen $surum" }
  Bekle 'servis calisiyor' 120 { Servis-Calisiyor }
  Bekle 'bekci gorevi kalkti' 180 { -not (Gorev-Var) }
}

# --- Ag engeli ------------------------------------------------------------------------------

function Baglanir([string]$ip, [int]$kapi) {
  $adres = [Net.IPAddress]::Parse($ip)
  $c = New-Object Net.Sockets.TcpClient($adres.AddressFamily)
  try { return ($c.ConnectAsync($adres, $kapi).Wait(5000) -and $c.Connected) } catch { return $false } finally { $c.Close() }
}

function Agi-Kapat([string]$panel, [string]$eskiExe) {
  $sunucuKaynak = Get-Content -Raw -Encoding UTF8 (Join-Path $kok 'src/sense/server.rs')
  $id = $env:SENSE_RENDEZVOUS_SERVER
  if (-not $id) { $id = Varsayilan $sunucuKaynak 'option_env!\("SENSE_RENDEZVOUS_SERVER"\),\s*"([^"]+)"' }
  $aktarma = $env:SENSE_RELAY_SERVER
  if (-not $aktarma) { $aktarma = $id }
  $hedefler = @(
    @{ ad = ([Uri]$panel).Host; kapi = 443 },
    @{ ad = ($id -split ':')[0]; kapi = 21116 },
    @{ ad = ($aktarma -split ':')[0]; kapi = 21117 }
  )
  $denenecek = @()
  foreach ($h in $hedefler) {
    foreach ($ip in [Net.Dns]::GetHostAddresses($h.ad)) { $denenecek += @{ ip = $ip.IPAddressToString; kapi = $h.kapi } }
  }
  $adresler = @($denenecek | ForEach-Object { $_.ip } | Sort-Object -Unique)
  if (-not $adresler.Count) { throw 'sunucu adresleri cozulemedi, ag engeli kurulamaz' }
  # Engelin tuttugu ancak once yanit veren bir adresle gorulur (site bazi kosuculara yanit vermiyor).
  if (-not @($denenecek | Where-Object { Baglanir $_.ip $_.kapi }).Count) { throw 'sunucular engelden once de yanit vermiyor; engel denenemez' }

  Set-NetFirewallProfile -All -Enabled True
  New-NetFirewallRule -DisplayName 'CI engel: sunucular' -Direction Outbound -Action Block -Profile Any -RemoteAddress $adresler | Out-Null
  foreach ($exe in @($programExe, $paketExe, (Join-Path $onceki 'SenseRemote.exe'), $yeniExe, $eskiExe)) {
    New-NetFirewallRule -DisplayName 'CI engel: program' -Direction Outbound -Action Block -Profile Any -Program $exe | Out-Null
  }
  $satirlar = @($hedefler | ForEach-Object { "127.0.0.1 $($_.ad)" } | Sort-Object -Unique)
  Add-Content -Encoding ascii -Path (Join-Path $env:WINDIR 'System32\drivers\etc\hosts') -Value (@('') + $satirlar)
  Sessiz 'ipconfig /flushdns' | Out-Null

  foreach ($d in $denenecek) { if (Baglanir $d.ip $d.kapi) { throw 'ag engeli tutmadi, hicbir sey kurulmadi' } }
  foreach ($h in $hedefler) {
    if ($h.ad -match '^[\d.]+$') { continue }   # ad degil adres: yukaridaki engel yeter
    if (@([Net.Dns]::GetHostAddresses($h.ad) | Where-Object { -not [Net.IPAddress]::IsLoopback($_) }).Count) { throw 'ad engeli tutmadi, hicbir sey kurulmadi' }
  }
  Yaz "Ag engeli denendi: $($adresler.Count) sunucu adresi ve program giden yonde kapali"
}

# --- Denemeler ------------------------------------------------------------------------------

function Temiz-Kurulum {
  Temizle; Rol-Yaz
  Calistir $yeniExe '--silent-install'
  if (-not (Gunluk-Var 'sense-finish-copy' 'kopya tamam')) { throw 'kopya denetimi calismadi' }
  Dosyalar-Tam
  if ((Deger $kaldirKayit 'DisplayVersion') -ne [string]$Surum) { throw 'Yuklu uygulamalar kaydi yanlis' }
  Bekle 'servis calisiyor' 120 { Servis-Calisiyor }
}

function Eksik-Kurulum {
  Temizle; Eksik-Paket; Rol-Yaz
  Calistir $paketExe '--silent-install'
  if (-not (Gunluk-Var 'sense-finish-copy' 'kopya eksik')) { throw 'eksik dosya fark edilmedi' }
  if (Get-Service -Name 'SenseRemote' -ErrorAction SilentlyContinue) { throw 'eksik kurulumda servis olusturuldu' }
  if (Test-Path $kaldirKayit) { throw 'eksik kurulum yuklu uygulama olarak kaydedildi' }
}

function Eski-Kur([string]$eskiExe) {
  Temizle; Rol-Yaz
  Calistir $eskiExe '--silent-install'
  # Surumu de sihirbaz yazar.
  New-ItemProperty -Path $kayit -Name Version -Value ([string]$EskiSurum) -PropertyType String -Force | Out-Null
  if ((Deger $kaldirKayit 'DisplayVersion') -ne [string]$EskiSurum) { throw "Surum $EskiSurum kurulmadi" }
  Bekle 'servis calisiyor' 120 { Servis-Calisiyor }
  Bekle 'servisin anahtari var' 60 {
    $f = Join-Path $servisVeri 'config\SenseRemote.toml'
    (Test-Path $f) -and (Acik-Anahtar (Get-Content -Raw -Encoding UTF8 $f))
  }
}

function Eksik-Guncelleme([hashtable]$eskiDosyalar) {
  Eksik-Paket
  Hazirla $Surum $EskiSurum 'upd_0123456789abcdef' | Out-Null
  Calistir $paketExe '--update'
  if (-not (Gunluk-Var 'sense-finish-copy' 'kopya eksik')) { throw 'eksik dosya fark edilmedi' }
  Durum-Bekle 'rolled_back' 240
  if ((Deger $durumKayit 'LastError') -ne 'install_failed') { throw "neden '$(Deger $durumKayit 'LastError')', beklenen install_failed" }
  Eski-Dosyalar $eskiDosyalar $true
  Sonuc-Bak $EskiSurum
}

function Guncelleme {
  $basladi = Hazirla $Surum $EskiSurum 'upd_0123456789abcdeg'
  $once = Deger $durumKayit 'FromKeyHash'
  Calistir $yeniExe '--update'
  Durum-Bekle 'installed' 240
  if ((Deger $durumKayit 'CopiedFor') -ne [string]$basladi) { throw 'kopya denetimi bu guncelleme icin yazilmadi' }
  Dosyalar-Tam
  Sonuc-Bak $Surum
  # Servis kimligini guncelleme bitince yayimlar: ayni anahtar.
  Bekle 'kimlik yayimlandi' 60 { Deger $kayit 'Device' }
  $pk = ((Deger $kayit 'Device') | ConvertFrom-Json).pk.Replace('-', '+').Replace('_', '/')
  $pk = $pk.PadRight([int][Math]::Ceiling($pk.Length / 4) * 4, '=')
  if ((Ozet-Hex ([Convert]::FromBase64String($pk))) -ne $once) { throw 'bilgisayarin anahtari degisti' }
}

function Geri-Donus([string]$eskiExe, [hashtable]$eskiDosyalar) {
  Hazirla $EskiSurum $Surum 'rbk_VGVzdFJvbGxiYWNrMDAwMQ' | Out-Null
  Calistir $eskiExe '--update'
  Durum-Bekle 'installed' 240
  Eski-Dosyalar $eskiDosyalar $false
  Sonuc-Bak $EskiSurum
}

function Ayrinti {
  Yaz "  durum=$(Deger $durumKayit 'State') hedef=$(Deger $durumKayit 'Target') hata=$(Deger $durumKayit 'LastError') surum=$(Deger $kayit 'Version')"
  $servis = Get-Service -Name 'SenseRemote' -ErrorAction SilentlyContinue
  Yaz "  servis=$(if ($servis) { $servis.Status } else { 'yok' }) surec=$(@(Get-Process -Name 'SenseRemote' -ErrorAction SilentlyContinue).Count) bekci=$(Gorev-Var)"
  foreach ($dir in @((Join-Path $veri 'log'), (Join-Path $servisVeri 'log'))) {
    if (-not (Test-Path $dir)) { continue }
    Get-ChildItem $dir -Recurse -File -Filter '*.log' | Sort-Object LastWriteTime | ForEach-Object {
      $ad = $_.Directory.Name
      Select-String -LiteralPath $_.FullName -Pattern '\[sense-update\]|Sense Remote: .*(update|install|roll|store)|Failed with error|elevated exit code' |
        Select-Object -Last 15 | ForEach-Object { Yaz (Maskele "    [$ad] $($_.Line)") }
    }
  }
}

$hatalar = New-Object System.Collections.Generic.List[string]
function Dene([string]$ad, [scriptblock]$is) {
  Yaz "== $ad"
  $bas = Get-Date
  try { & $is; Yaz ("   TAMAM ({0:N0} sn)" -f ((Get-Date) - $bas).TotalSeconds); return }
  catch { $hatalar.Add("${ad}: $($_.Exception.Message)"); Yaz "   KALDI: $($_.Exception.Message)" }
  try { Ayrinti } catch { Yaz "   ayrinti okunamadi: $($_.Exception.Message)" }
}

try {
  $eskiExe = Eski-Kurulumu-Al $panel
  Agi-Kapat $panel $eskiExe
  Dene '1 temiz kurulum' { Temiz-Kurulum }
  Dene '2 eksik paketle kurulum' { Eksik-Kurulum }
  # Bundan sonrasi zincir: biri kalirsa sonrakinin baslangici yok.
  Dene "3a Surum $EskiSurum kurulumu" { Eski-Kur $eskiExe; $script:eskiDosyalar = Kurulu-Ozetler }
  if ($eskiDosyalar) {
    $n = $hatalar.Count
    Dene "3 eksik paketle guncelleme ($EskiSurum -> $Surum)" { Eksik-Guncelleme $eskiDosyalar }
    if ($hatalar.Count -gt $n) { Dene "3b Surum $EskiSurum yeniden" { Eski-Kur $eskiExe } }
    $n = $hatalar.Count
    Dene "4 guncelleme ($EskiSurum -> $Surum)" { Guncelleme }
    if ($hatalar.Count -eq $n) { Dene "5 geri donus ($Surum -> $EskiSurum)" { Geri-Donus $eskiExe $eskiDosyalar } }
    else { Yaz '== 5 geri donus: ATLANDI (4 kaldi)' }
  }
} catch {
  $hatalar.Add($_.Exception.Message)
} finally {
  # Ag engeli kaldirilmaz; program ise kalmaz.
  try { Temizle } catch { Yaz "Son temizlik: $($_.Exception.Message)" }
}
if ($hatalar.Count) { Yaz "BASARISIZ: $($hatalar -join ' | ')" } else { Yaz 'BASARILI' }
$log | Set-Content -Encoding utf8 (Join-Path $OutDir 'ozet.txt')
if ($hatalar.Count) {
  Write-Output "::error title=Kurulum yolu dumani::$($hatalar -join ' | ')"
  exit 1
}
exit 0
