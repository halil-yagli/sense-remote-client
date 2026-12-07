<#
.SYNOPSIS
  TS14 geri donus kuru calismasi (D13-1, TK14-4): v14 yayininin geri alinabilirligini olcer.

.DESCRIPTION
  Yalniz ekibin kendi Windows cihazinda. Musteri bilgisayarinda calistirilmaz. Surum numarasi
  kayit defterinden okunur (HKLM\SOFTWARE\SenseRemote\Version); `sense-remote.exe --version`
  RustDesk surumunu yazar, Sense surumunu degil.

  Asamalar:
    Etiket     Yayin kapisi: ROLLBACK_FLOOR >= 14 olmadan v14 etiketi atilamaz. Iki depodaki sabiti
               kaynaktan okur (ekip, ROLLBACK_FLOOR'u 14'e ceker; bkz. yayin-kaniti/14.md).
    Oncesi     Kurulu surum, servis, tepsi durumu kaydi (panelde 'Hemen' basmadan once).
    Sonrasi    -Beklenen N: panelden 'Hemen' sonrasi surumun N olmasini -Zaman sn icinde bekler,
               gecen sureyi olcer; servis calisiyor mu, tepsi sureci var mi (H6), kalinti var mi.
    EskiUzerine  TK14-4: -EskiExe ile verilen ESKI (v13) kurulum dosyasinin `--update` komutunu kurulu
               v14 uzerinde calistirir ve uzerine yazip yazmadigini bildirir. Yalniz -Onay ile.

  Cikti: konsol (Turkce) + smoke-out/geri-donus-<asama>-<saat>.json. Cikis kodu 0 gecti, 1 dustu,
  2 kullanim hatasi. Hicbir sey uydurulmaz: okunamayan deger "okunamadi" yazilir.

.PARAMETER Asama
  Etiket | Oncesi | Sonrasi | EskiUzerine
.PARAMETER IstemciDepo
  sense-remote-client kok klasoru (Etiket asamasi icin).
.PARAMETER PanelDepo
  sense-remote-panel kok klasoru (Etiket asamasi icin).
.PARAMETER Beklenen
  Sonrasi: beklenen Sense surum numarasi (ornek 14).
.PARAMETER Zaman
  Sonrasi: surumu bekleme suresi, sn (varsayilan 600).
.PARAMETER EskiExe
  EskiUzerine: eski surumun kurulum dosyasi.
.PARAMETER Onay
  EskiUzerine icin zorunlu: kurulu uygulamanin uzerine eski surum calistirilacagini onayladigini belirtir.
.PARAMETER OzDeneme
  Kayit defteri/servis gerektirmeyen saf islevlerin oz sinamasi.
#>
[CmdletBinding()]
param(
  [ValidateSet('Etiket', 'Oncesi', 'Sonrasi', 'EskiUzerine')][string]$Asama,
  [string]$IstemciDepo,
  [string]$PanelDepo,
  [int]$Beklenen = 0,
  [int]$Zaman = 600,
  [string]$EskiExe,
  [switch]$Onay,
  [switch]$OzDeneme,
  [string]$CiktiKlasoru
)

$ErrorActionPreference = 'Stop'
$Kok = Split-Path -Parent $MyInvocation.MyCommand.Path
if (-not $CiktiKlasoru) { $CiktiKlasoru = Join-Path $Kok '..\smoke\smoke-out' }
$KayitYolu = 'HKLM:\SOFTWARE\SenseRemote'
$ServisAdi = 'SenseRemote'

# Kaynak metninden ROLLBACK_FLOOR sabitini okur: Rust ("pub const ROLLBACK_FLOOR: u32 = 13;") ya da TS
# ("export const ROLLBACK_FLOOR = 13;"). Bulamazsa $null.
function Get-FloorFromText {
  param([string]$Metin)
  $m = [regex]::Match($Metin, 'ROLLBACK_FLOOR\b[^=]*=\s*(\d+)\s*;')
  if ($m.Success) { return [int]$m.Groups[1].Value }
  return $null
}

function Find-FloorSource {
  param([string]$Kok, [string[]]$Desen)
  if (-not $Kok -or -not (Test-Path -LiteralPath $Kok)) { return $null }
  foreach ($d in $Desen) {
    $f = Get-ChildItem -LiteralPath $Kok -Recurse -File -Filter $d -ErrorAction SilentlyContinue |
      Where-Object { $_.FullName -notmatch '\\(node_modules|target|\.git)\\' } |
      Where-Object { (Get-Content -LiteralPath $_.FullName -Raw -ErrorAction SilentlyContinue) -match 'ROLLBACK_FLOOR\b[^=]*=\s*\d+\s*;' } |
      Select-Object -First 1
    if ($f) { return $f.FullName }
  }
  return $null
}

# Etiket kapisi: iki taraf da en az $Gerekli olmali.
function Test-FloorGate {
  param($Degerler, [int]$Gerekli = 14)
  $sonuc = @()
  foreach ($ad in $Degerler.Keys) {
    $v = $Degerler[$ad]
    $sonuc += [pscustomobject]@{ Depo = $ad; Deger = $v; Gecti = ($null -ne $v -and $v -ge $Gerekli) }
  }
  return $sonuc
}

# "13" gibi duz sayi ya da "1.5.3 (13)" gibi metinden Sense surum numarasini cikarir.
function ConvertTo-SenseSurum {
  param($Ham)
  if ($null -eq $Ham) { return $null }
  $s = "$Ham".Trim()
  if ($s -match '^\d+$') { return [int]$s }
  $m = [regex]::Match($s, '(\d+)\s*\)?\s*$')
  if ($m.Success) { return [int]$m.Groups[1].Value }
  return $null
}

function Get-KurulumDurumu {
  $d = [ordered]@{ surum_ham = $null; surum = $null; servis = 'okunamadi'; tepsi = 'okunamadi'; kalinti = @() }
  try {
    $d.surum_ham = (Get-ItemProperty -Path $KayitYolu -Name Version -ErrorAction Stop).Version
    $d.surum = ConvertTo-SenseSurum $d.surum_ham
  } catch { }
  try {
    $s = Get-Service -Name $ServisAdi -ErrorAction Stop
    $d.servis = "$($s.Status)"
  } catch { $d.servis = 'yok' }
  try {
    $p = @(Get-Process -ErrorAction Stop | Where-Object { $_.ProcessName -match 'sense' })
    $d.tepsi = if ($p.Count -gt 0) { 'var' } else { 'yok' }
  } catch { }
  $d.kalinti = @(Get-ChildItem -Path $env:ProgramFiles -Directory -Filter '*Sense*' -ErrorAction SilentlyContinue |
      ForEach-Object { Get-ChildItem -LiteralPath $_.FullName -Filter '*.old' -Recurse -ErrorAction SilentlyContinue } |
      ForEach-Object { $_.FullName })
  return $d
}

function Write-Sonuc {
  param([string]$Ad, $Nesne)
  New-Item -ItemType Directory -Force -Path $CiktiKlasoru | Out-Null
  $yol = Join-Path $CiktiKlasoru ('geri-donus-{0}-{1}.json' -f $Ad, (Get-Date -Format 'yyyyMMdd-HHmmss'))
  $Nesne | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $yol -Encoding UTF8
  Write-Host "Kayit: $yol"
}

if ($OzDeneme) {
  $hata = 0
  function Assert-Esit($ad, $olan, $beklenen) {
    if ("$olan" -ne "$beklenen") { Write-Host "DUSTU  $ad  olan=$olan beklenen=$beklenen"; $script:hata++ }
    else { Write-Host "GECTI  $ad" }
  }
  Assert-Esit 'rust sabiti' (Get-FloorFromText 'pub const ROLLBACK_FLOOR: u32 = 13;') 13
  Assert-Esit 'ts sabiti' (Get-FloorFromText 'export const ROLLBACK_FLOOR = 14;') 14
  Assert-Esit 'sabit yok' ($null -eq (Get-FloorFromText 'const X = 1;')) $true
  $g = Test-FloorGate @{ istemci = 13; panel = 14 } 14
  Assert-Esit 'kapi: 13 gecmez' (($g | Where-Object Depo -eq 'istemci').Gecti) $false
  Assert-Esit 'kapi: 14 gecer' (($g | Where-Object Depo -eq 'panel').Gecti) $true
  $g2 = Test-FloorGate @{ istemci = $null; panel = 14 } 14
  Assert-Esit 'kapi: okunamayan gecmez' (($g2 | Where-Object Depo -eq 'istemci').Gecti) $false
  Assert-Esit 'surum duz' (ConvertTo-SenseSurum '14') 14
  Assert-Esit 'surum parantezli' (ConvertTo-SenseSurum '1.5.3 (13)') 13
  Assert-Esit 'surum bos' ($null -eq (ConvertTo-SenseSurum $null)) $true
  Assert-Esit 'surum anlamsiz' ($null -eq (ConvertTo-SenseSurum 'abc')) $true
  if ($hata -gt 0) { Write-Host "OZ DENEME DUSTU ($hata)"; exit 1 }
  Write-Host 'OZ DENEME GECTI'
  exit 0
}

if (-not $Asama) { Write-Host 'Kullanim: -Asama Etiket|Oncesi|Sonrasi|EskiUzerine | -OzDeneme'; exit 2 }

switch ($Asama) {
  'Etiket' {
    $i = Find-FloorSource $IstemciDepo @('*.rs')
    $p = Find-FloorSource $PanelDepo @('release.ts')
    $deger = @{
      istemci = if ($i) { Get-FloorFromText (Get-Content -LiteralPath $i -Raw) } else { $null }
      panel   = if ($p) { Get-FloorFromText (Get-Content -LiteralPath $p -Raw) } else { $null }
    }
    $g = Test-FloorGate $deger 14
    foreach ($r in $g) { Write-Host ('{0,-8} ROLLBACK_FLOOR = {1}  {2}' -f $r.Depo, $(if ($null -eq $r.Deger) { 'okunamadi' } else { $r.Deger }), $(if ($r.Gecti) { 'GECTI' } else { 'DUSTU (v14 etiketi atilamaz)' })) }
    Write-Sonuc 'etiket' @{ asama = 'Etiket'; kaynaklar = @{ istemci = $i; panel = $p }; kapi = $g }
    if (@($g | Where-Object { -not $_.Gecti }).Count -gt 0) { exit 1 }
    exit 0
  }
  'Oncesi' {
    $d = Get-KurulumDurumu
    Write-Host ("Kurulu Sense surumu: {0}  servis: {1}  tepsi: {2}" -f $(if ($null -eq $d.surum) { 'okunamadi' } else { $d.surum }), $d.servis, $d.tepsi)
    Write-Sonuc 'oncesi' @{ asama = 'Oncesi'; zaman = (Get-Date).ToString('o'); durum = $d }
    Write-Host 'Simdi panelde Surumler > Hemen ile guncellemeyi baslat, sonra -Asama Sonrasi calistir.'
    exit 0
  }
  'Sonrasi' {
    if ($Beklenen -lt 1) { Write-Host '-Beklenen gerekli.'; exit 2 }
    $t0 = Get-Date
    $d = $null
    while (((Get-Date) - $t0).TotalSeconds -lt $Zaman) {
      $d = Get-KurulumDurumu
      if ($d.surum -eq $Beklenen -and $d.servis -eq 'Running') { break }
      Start-Sleep -Seconds 5
    }
    $gecen = [math]::Round(((Get-Date) - $t0).TotalSeconds, 1)
    $surumTamam = ($d.surum -eq $Beklenen)
    $servisTamam = ($d.servis -eq 'Running')
    $tepsiTamam = ($d.tepsi -eq 'var')
    $kalintiTemiz = (@($d.kalinti).Count -eq 0)
    Write-Host ("Surum {0} (beklenen {1}): {2}" -f $d.surum, $Beklenen, $(if ($surumTamam) { 'GECTI' } else { 'DUSTU' }))
    Write-Host ("Servis {0}: {1}" -f $d.servis, $(if ($servisTamam) { 'GECTI' } else { 'DUSTU' }))
    Write-Host ("Tepsi {0} (H6): {1}" -f $d.tepsi, $(if ($tepsiTamam) { 'GECTI' } else { 'DUSTU' }))
    Write-Host ("Kalinti {0}: {1}" -f @($d.kalinti).Count, $(if ($kalintiTemiz) { 'GECTI' } else { 'DUSTU' }))
    Write-Host ("Olculen sure: {0} sn (guncelleme baslangici ile bu betigin baslangici arasindaki sure DAHIL DEGIL; panel 'Hemen' aninin saatini kayda ekle)" -f $gecen)
    $ok = $surumTamam -and $servisTamam -and $tepsiTamam -and $kalintiTemiz
    Write-Sonuc 'sonrasi' @{ asama = 'Sonrasi'; beklenen = $Beklenen; bekleme_sn = $gecen; durum = $d; gecti = $ok }
    if ($ok) { exit 0 } else { exit 1 }
  }
  'EskiUzerine' {
    if (-not $EskiExe -or -not (Test-Path -LiteralPath $EskiExe)) { Write-Host '-EskiExe bulunamadi.'; exit 2 }
    if (-not $Onay) {
      Write-Host 'TK14-4 kurulu uygulamanin uzerine ESKI surumu calistirir. Bilerek yapiyorsan -Onay ekle (yalniz ekip cihazi).'
      exit 2
    }
    $once = Get-KurulumDurumu
    Write-Host ("Oncesi: surum {0}" -f $once.surum)
    $p = Start-Process -FilePath $EskiExe -ArgumentList '--update' -Wait -PassThru
    Start-Sleep -Seconds 20
    $sonra = Get-KurulumDurumu
    $uzerineYazdi = ($null -ne $once.surum -and $null -ne $sonra.surum -and $sonra.surum -lt $once.surum)
    Write-Host ("Eski kurucu cikis kodu {0}. Sonrasi: surum {1}." -f $p.ExitCode, $sonra.surum)
    Write-Host $(if ($uzerineYazdi) { 'SONUC: eski surum v14 uzerine YAZDI (geri alma yolu acik; yayin notuna yaz).' } else { 'SONUC: surum dusmedi (eski kurucu uzerine yazmadi ya da reddetti).' })
    Write-Sonuc 'eski-uzerine' @{ asama = 'EskiUzerine'; oncesi = $once; sonrasi = $sonra; cikis_kodu = $p.ExitCode; uzerine_yazdi = $uzerineYazdi }
    exit 0
  }
}
