# Sense Remote (R2, Yol haritasi v3): kaynak olcum betigi, Windows. Bir FAZ'i (bosta ya da oturum)
# -Dakika boyunca olcer; 30 dk bosta + 30 dk oturum icin iki kez calistirilir. Tam plan:
#   Calisma/test/yayin-kaniti/ sablonundaki "Kaynak olcumu (R2)" tablosu.
# Olcum: CPU ort./tepe, RAM bas/son, ag (istek, yeni TCP baglanti, bayt), disk yazma, alt surec.
# Locale'den bagimsiz: Turkce Windows'ta da calissin diye bilesen sayaclari (Get-Counter yollari)
# degil CIM Win32_PerfFormattedData_* siniflari kullanilir.
#
# Kullanim (30 dk bosta, sonra oturum acip 30 dk):
#   powershell -File tools/olcum/olcum.ps1 -Senaryo S1 -Faz bosta   -Dakika 30 -Cihaz Slayer
#   powershell -File tools/olcum/olcum.ps1 -Senaryo S4 -Faz oturum  -Dakika 30 -Cihaz Slayer
#   powershell -File tools/olcum/olcum.ps1 -Tablo olcum-out\*.json            # markdown tablo
#   powershell -File tools/olcum/olcum.ps1 -OzDeneme                            # mantik denemesi
#
# Kisaltilmis olcum (her yayinda): S1 ve S3, -Dakika 10. Olculemeyen hucre "olculmedi" yazilir;
# tahmin yazilmaz. Betik hicbir sey kurmaz, hicbir ayari degistirmez, yalniz okur.
# Bilinen sinirlar (cikti 'sinirlar' alaninda): alt surec ve TCP baglanti SAYIMI -Ornek saniyelik
# yoklamadir, cok kisa omurlu olanlar kacabilir; kesin sayim icin Process Monitor / Wireshark.
# Disk yazma: surecin IO Write Bytes (dosya + ag + aygit) ust sinirdir; log klasoru ayri olculur.
param(
  [string]$Senaryo = 'S1',                                   # S1..S5 ya da serbest ad
  [ValidateSet('bosta', 'oturum')][string]$Faz = 'bosta',
  [int]$Dakika = 30,
  [int]$Ornek = 5,                                           # ornekleme araligi (sn)
  [string]$Cihaz = '',                                       # Slayer, Sedat-4090, zayif-win ...
  [string]$ProcessAdi = 'SenseRemote',                       # .exe'siz
  [string]$LogKlasoru = '',                                  # varsayilan %APPDATA%\SenseRemote\log
  [string]$OutDir = 'olcum-out',
  [double]$TepeEsik = 5.0,                                   # CPU tepe sayimi esigi (%)
  [string[]]$Tablo = @(),                                    # JSON dosyalarindan markdown tablo
  [switch]$OzDeneme
)
$ErrorActionPreference = 'Stop'

# ---------------------------------------------------------------------------------------------
# Saf islevler
# ---------------------------------------------------------------------------------------------
function Get-Ozet([double[]]$Deger) {
  if ($Deger.Count -eq 0) { return $null }
  $m = $Deger | Measure-Object -Average -Maximum -Minimum
  return [pscustomobject]@{ ort = [Math]::Round($m.Average, 3); tepe = [Math]::Round($m.Maximum, 3); en_az = [Math]::Round($m.Minimum, 3); n = $Deger.Count }
}

function Get-TepeSayisi([double[]]$Cpu, [double]$Esik) {
  # Esigi asan ARDISIK ornek serisi = bir tepe.
  $say = 0; $icinde = $false
  foreach ($c in $Cpu) {
    if ($c -gt $Esik) { if (-not $icinde) { $say++; $icinde = $true } } else { $icinde = $false }
  }
  return $say
}

function Format-Hucre($Deger, [string]$Birim = '') {
  if ($null -eq $Deger -or "$Deger" -eq '') { return 'olculmedi' }
  return ("$Deger" + $Birim).Trim()
}

function Format-TabloSatiri($R) {
  # Sutunlar: senaryo | faz | cihaz | CPU ort/tepe | RAM bas/son | istek/dk | KB/dk | TLS/dk | alt surec | disk KB/dk | uyanma/sn
  $c = $R.olcum
  $cpu = (Format-Hucre $c.cpu_ort_yuzde) + ' / ' + (Format-Hucre $c.cpu_tepe_yuzde)
  $ram = (Format-Hucre $c.ram_bas_mb) + ' / ' + (Format-Hucre $c.ram_son_mb) + ' MB'
  $cells = @($R.senaryo, $R.faz, $R.cihaz, $cpu, $ram,
    (Format-Hucre $c.istek_dk), (Format-Hucre $c.ag_kb_dk), (Format-Hucre $c.tls_dk),
    (Format-Hucre $c.alt_surec_toplam), (Format-Hucre $c.disk_yazma_kb_dk), (Format-Hucre $c.uyanma_sn))
  return '| ' + ($cells -join ' | ') + ' |'
}

function Format-Tablo($Raporlar) {
  $s = New-Object System.Collections.ArrayList
  [void]$s.Add('| Senaryo | Faz | Cihaz | CPU ort. / tepe (%) | RAM baş / son | İstek/dk | Ağ KB/dk | Yeni TCP/dk | Alt süreç | Disk yazma KB/dk | Uyanma/sn |')
  [void]$s.Add('| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |')
  foreach ($r in $Raporlar) { [void]$s.Add((Format-TabloSatiri $r)) }
  return ($s -join "`r`n")
}

function Get-HbSayisi([string]$Klasor, [long]$Baslat) {
  # Kayit dosyalarindan hb/sent sayisi ($Baslat unix ms sonrasi); dosya/klasor yoksa $null.
  $ek = Join-Path $Klasor 'sense-events'
  if (-not (Test-Path -LiteralPath $ek)) { return $null }
  $say = 0
  foreach ($d in Get-ChildItem -LiteralPath $ek -Filter '*.jsonl' -File) {
    $fs = $null
    try {
      $fs = New-Object System.IO.FileStream($d.FullName, 'Open', 'Read', 'ReadWrite,Delete')
      $sr = New-Object System.IO.StreamReader($fs, [Text.Encoding]::UTF8)
      while (($l = $sr.ReadLine()) -ne $null) {
        if ($l -notmatch '"c":"hb"') { continue }
        try { $o = $l | ConvertFrom-Json } catch { continue }
        if ($o.c -eq 'hb' -and $o.k -eq 'sent' -and [long]$o.t -ge $Baslat) { $say++ }
      }
    } catch { } finally { if ($fs) { $fs.Dispose() } }
  }
  return $say
}

function Get-KlasorKb([string]$Yol) {
  if (-not (Test-Path -LiteralPath $Yol)) { return $null }
  $t = (Get-ChildItem -LiteralPath $Yol -Recurse -File -ErrorAction SilentlyContinue | Measure-Object -Property Length -Sum).Sum
  if ($null -eq $t) { return 0 }
  return [Math]::Round($t / 1024.0, 1)
}

# ---------------------------------------------------------------------------------------------
if ($OzDeneme) {
  $hata = 0
  function Assert-Esit($Ad, $Gelen, $Beklenen) {
    if ("$Gelen" -ne "$Beklenen") { Write-Host "BASARISIZ: $Ad (gelen '$Gelen', beklenen '$Beklenen')"; $script:hata++ } else { Write-Host "gecti: $Ad" }
  }
  $o = Get-Ozet @(1.0, 3.0, 2.0)
  Assert-Esit 'ort' $o.ort 2
  Assert-Esit 'tepe' $o.tepe 3
  Assert-Esit 'bos ozet null' ($null -eq (Get-Ozet @())) 'True'
  Assert-Esit 'tepe sayisi (2 seri)' (Get-TepeSayisi @(0.1, 6, 7, 0.2, 9, 0.1) 5) 2
  Assert-Esit 'bos hucre olculmedi' (Format-Hucre $null) 'olculmedi'
  Assert-Esit 'birimli hucre' (Format-Hucre 12.5 ' MB') '12.5 MB'
  $r = [pscustomobject]@{ senaryo = 'S1'; faz = 'bosta'; cihaz = 'Deneme'
    olcum = [pscustomobject]@{ cpu_ort_yuzde = 0.12; cpu_tepe_yuzde = 3.1; ram_bas_mb = 60; ram_son_mb = 62; istek_dk = $null; ag_kb_dk = 4.2; tls_dk = 0.1; alt_surec_toplam = 0; disk_yazma_kb_dk = 8; uyanma_sn = $null } }
  $satir = Format-TabloSatiri $r
  Assert-Esit 'satir olculmedi hucresi' ($satir -match 'olculmedi') 'True'
  Assert-Esit 'satir cpu' ($satir -match '0.12 / 3.1') 'True'
  if ($hata -gt 0) { Write-Host "$hata deneme basarisiz."; exit 1 }
  Write-Host 'Betik mantigi denemesi gecti.'; exit 0
}

if ($Tablo.Count -gt 0) {
  $rap = @()
  foreach ($p in $Tablo) { foreach ($f in (Get-ChildItem -Path $p -File -ErrorAction SilentlyContinue)) { $rap += (Get-Content -LiteralPath $f.FullName -Raw -Encoding UTF8 | ConvertFrom-Json) } }
  if ($rap.Count -eq 0) { Write-Host 'Hata: JSON bulunamadi.'; exit 2 }
  Write-Host (Format-Tablo $rap); exit 0
}

if ($Dakika -lt 1 -or $Ornek -lt 1) { Write-Host 'Hata: -Dakika ve -Ornek en az 1 olmali.'; exit 2 }
if (-not $LogKlasoru) { $LogKlasoru = Join-Path $env:APPDATA 'SenseRemote\log' }
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null

$cekirdek = [Environment]::ProcessorCount
$baslatMs = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
$baslatIso = (Get-Date).ToString('s')
$bitis = (Get-Date).AddMinutes($Dakika)
$cpu = New-Object System.Collections.Generic.List[double]
$ram = New-Object System.Collections.Generic.List[double]
$nic = New-Object System.Collections.Generic.List[double]
$ioYaz = New-Object System.Collections.Generic.List[double]
$gorulenPid = @{}
$altSurec = @{}
$baglanti = @{}
$logBas = Get-KlasorKb $LogKlasoru
$surecYok = 0
$ornekSayisi = 0

Write-Host "Olcum basladi: $Senaryo/$Faz, $Dakika dk, surec '$ProcessAdi', cihaz '$Cihaz'. Bitis ~ $($bitis.ToString('HH:mm'))."
while ((Get-Date) -lt $bitis) {
  $turBasi = Get-Date
  $s = @(Get-CimInstance Win32_PerfFormattedData_PerfProc_Process -Filter "Name LIKE '$ProcessAdi%'" -ErrorAction SilentlyContinue)
  if ($s.Count -eq 0) {
    $surecYok++
  } else {
    $cpuT = 0.0; $ramT = 0.0; $ioT = 0.0
    foreach ($p in $s) {
      $cpuT += [double]$p.PercentProcessorTime
      $ramT += [double]$p.WorkingSetPrivate
      $ioT += [double]$p.IOWriteBytesPersec
      $gorulenPid[[int]$p.IDProcess] = $true
    }
    # Ilk ornek formatli sayaclarin isinma turudur; atilir.
    if ($ornekSayisi -gt 0) {
      $cpu.Add($cpuT / $cekirdek)
      $ioYaz.Add($ioT)
    }
    $ram.Add($ramT / 1MB)
    # Alt surec: izlenen sureclerin yeni cocuklari (yoklama).
    $pidler = @($gorulenPid.Keys)
    $cocuklar = @(Get-CimInstance Win32_Process -ErrorAction SilentlyContinue | Where-Object { $pidler -contains [int]$_.ParentProcessId })
    foreach ($c in $cocuklar) { $altSurec["$($c.ProcessId)@$($c.CreationDate.Ticks)"] = $true }
    # Yeni TCP baglantisi (yoklama).
    foreach ($tc in @(Get-NetTCPConnection -ErrorAction SilentlyContinue | Where-Object { $pidler -contains [int]$_.OwningProcess -and $_.RemoteAddress -notin @('127.0.0.1', '::1', '0.0.0.0', '::') })) {
      $baglanti["$($tc.LocalAddress):$($tc.LocalPort)>$($tc.RemoteAddress):$($tc.RemotePort)"] = $true
    }
  }
  $n = @(Get-CimInstance Win32_PerfFormattedData_Tcpip_NetworkInterface -ErrorAction SilentlyContinue)
  if ($n.Count -gt 0 -and $ornekSayisi -gt 0) { $nic.Add([double]($n | Measure-Object -Property BytesTotalPersec -Sum).Sum) }
  $ornekSayisi++
  $kalan = $Ornek - ((Get-Date) - $turBasi).TotalSeconds
  if ($kalan -gt 0) { Start-Sleep -Milliseconds ([int]($kalan * 1000)) }
}

$sureDk = [Math]::Max(1.0, ((Get-Date) - [DateTime]::Parse($baslatIso)).TotalMinutes)
$hb = Get-HbSayisi $LogKlasoru $baslatMs
$logSon = Get-KlasorKb $LogKlasoru
$cpuO = Get-Ozet $cpu.ToArray()
$ramO = Get-Ozet $ram.ToArray()
$ioO = Get-Ozet $ioYaz.ToArray()
$nicO = Get-Ozet $nic.ToArray()

$olcum = [ordered]@{
  cpu_ort_yuzde = $(if ($cpuO) { $cpuO.ort } else { $null })
  cpu_tepe_yuzde = $(if ($cpuO) { $cpuO.tepe } else { $null })
  cpu_tepe_sayisi = $(if ($cpuO) { Get-TepeSayisi $cpu.ToArray() $TepeEsik } else { $null })
  ram_bas_mb = $(if ($ramO) { [Math]::Round($ram[0], 1) } else { $null })
  ram_son_mb = $(if ($ramO) { [Math]::Round($ram[$ram.Count - 1], 1) } else { $null })
  ram_en_cok_mb = $(if ($ramO) { $ramO.tepe } else { $null })
  # Boştaki Host da heartbeat gönderir: 0 = olay yok (eski sürüm / kayıt klasörü başka), ölçülmedi sayılır.
  istek_dk = $(if ($null -ne $hb -and $hb -gt 0) { [Math]::Round($hb / $sureDk, 2) } else { $null })
  ag_kb_dk = $(if ($nicO) { [Math]::Round($nicO.ort * 60 / 1024.0, 1) } else { $null })
  tls_dk = [Math]::Round($baglanti.Count / $sureDk, 2)
  alt_surec_toplam = $altSurec.Count
  disk_yazma_kb_dk = $(if ($ioO) { [Math]::Round($ioO.ort * 60 / 1024.0, 1) } else { $null })
  log_klasoru_kb_dk = $(if ($null -ne $logBas -and $null -ne $logSon) { [Math]::Round(($logSon - $logBas) / $sureDk, 1) } else { $null })
  uyanma_sn = $null
}
if ($surecYok -gt 0 -and $cpu.Count -eq 0) { $olcum.cpu_ort_yuzde = $null; $olcum.cpu_tepe_yuzde = $null }

$rapor = [pscustomobject]@{
  surum = 1
  senaryo = $Senaryo
  faz = $Faz
  cihaz = $Cihaz
  platform = 'windows'
  baslangic = $baslatIso
  sure_dk = [Math]::Round($sureDk, 1)
  ornek_sn = $Ornek
  ornek_sayisi = $cpu.Count
  surec = $ProcessAdi
  surec_yok_ornek = $surecYok
  cekirdek = $cekirdek
  olcum = [pscustomobject]$olcum
  sinirlar = @(
    'CPU: surec CPU yuzdesi tum cekirdeklerin toplamina oranlanmistir.',
    'istek_dk: kayittaki hb/sent olaylarindan (surumde olay yoksa 0 gorunur); diger HTTP istekleri sayilmaz.',
    'ag_kb_dk: SISTEMIN toplam ag trafigi (surece ozel degil, ust sinir); surece ozel bayt icin Wireshark / Kaynak Izleyicisi.',
    'tls_dk: yeni TCP baglanti sayisi (yoklama, kisa omurlu baglantilar kacabilir); kesin TLS sayimi Wireshark.',
    'alt_surec_toplam: yoklamayla; kisa omurlu cocuk surecler kacabilir; kesin sayim Process Monitor.',
    'disk_yazma_kb_dk: surecin IO Write Bytes degeri (dosya + ag + aygit), ust sinir; log_klasoru_kb_dk dosya buyumesi.',
    'uyanma_sn: Windows''ta bu betikle olculmez (olculmedi).'
  )
}
$dosya = Join-Path $OutDir ("olcum-{0}-{1}-{2}.json" -f $Senaryo, $Faz, $(if ($Cihaz) { $Cihaz } else { 'cihaz' }))
$rapor | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $dosya -Encoding UTF8
Write-Host (Format-Tablo @($rapor))
Write-Host "Yazildi: $dosya"
if ($surecYok -gt 0) { Write-Host "UYARI: '$ProcessAdi' sureci $surecYok orneklemde yoktu." }
exit 0
