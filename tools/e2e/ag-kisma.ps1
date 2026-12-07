<#
.SYNOPSIS
  TS14 ag kisma (Windows): bant genisligini NetQoS ile sinirlar; gecikme/kayip icin Mac betigini gosterir.

.DESCRIPTION
  Yalniz ekibin kendi cihazinda, ekip testi icin. Musteri bilgisayarinda calistirilmaz.
  Windows'ta yerlesik olarak yalniz BANT GENISLIGI kisilir (New-NetQosPolicy, yonetici ister).
  Gecikme ve paket kaybi icin Windows'ta ucuncu taraf arac gerekir; onaysiz indirilmez. O olcumler
  tools/e2e/ag-kisma-mac.sh ile Mac'te (dummynet) ya da yonlendirici uzerinden yapilir.

  Profiller tools/e2e/kisma-profilleri.json icindedir (Rust testi ayni dosyadan beklenen kamera
  profilini hesaplar). Politika HER ZAMAN kaldirilir: sure dolunca, Ctrl+C'de ve -Kaldir ile.

.PARAMETER Profil
  kisma-profilleri.json'daki profil adi.
.PARAMETER Sure
  Politikanin en fazla kalacagi saniye (varsayilan 300).
.PARAMETER Kaldir
  Kalan politikayi kaldirir ve cikar.
.PARAMETER Liste
  Profilleri listeler ve cikar.
.PARAMETER OzDeneme
  Yonetici ve ag gerektirmeyen saf islevlerin oz sinamasi.

.EXAMPLE
  .\ag-kisma.ps1 -Liste
  .\ag-kisma.ps1 -Profil wifi-zayif -Sure 120
  .\ag-kisma.ps1 -Kaldir
#>
[CmdletBinding()]
param(
  [string]$Profil,
  [int]$Sure = 300,
  [switch]$Kaldir,
  [switch]$Liste,
  [switch]$OzDeneme,
  [string]$ProfilDosyasi
)

$ErrorActionPreference = 'Stop'
$Kok = Split-Path -Parent $MyInvocation.MyCommand.Path
if (-not $ProfilDosyasi) { $ProfilDosyasi = Join-Path $Kok 'kisma-profilleri.json' }
$PolitikaAdi = 'SenseRemote-TS14-Kisma'

function Read-KismaProfilleri {
  param([string]$Yol)
  if (-not (Test-Path -LiteralPath $Yol)) { throw "Profil dosyasi yok: $Yol" }
  $j = Get-Content -LiteralPath $Yol -Raw -Encoding UTF8 | ConvertFrom-Json
  if (-not $j.profiller) { throw 'Profil dosyasinda "profiller" yok.' }
  return @($j.profiller)
}

function Find-KismaProfil {
  param($Profiller, [string]$Ad)
  $p = @($Profiller | Where-Object { $_.ad -eq $Ad })
  if ($p.Count -ne 1) { return $null }
  return $p[0]
}

# Bant genisligi kbit/sn -> NetQoS ThrottleRateActionBitsPerSecond (bit/sn). 0 = sinir yok.
function ConvertTo-BitPerSn {
  param([int]$Kbit)
  if ($Kbit -lt 0) { throw 'Bant negatif olamaz.' }
  return [int64]$Kbit * 1000
}

# Windows'un yapamadigi kisma kalemleri icin kullaniciya gosterilecek not.
function Get-KismaNotu {
  param($P)
  $n = @()
  if ($P.rtt_ms -gt 20) {
    $n += ('Gecikme {0} ms Windows''ta yerlesik uygulanamaz: ag-kisma-mac.sh ile Mac''te ya da yonlendirici uzerinden uygula.' -f $P.rtt_ms)
  }
  if ($P.kayip_yuzde -gt 0) {
    $n += ('Paket kaybi %{0} Windows''ta yerlesik uygulanamaz: ag-kisma-mac.sh kullan.' -f $P.kayip_yuzde)
  }
  if ($P.aktarma) {
    $n += 'Aktarma (relay) profili: oturumu aktarma uzerinden kur; dogrudan baglantida bu profil gecersiz.'
  }
  return $n
}

function Remove-KismaPolitika {
  $var = Get-NetQosPolicy -Name $PolitikaAdi -ErrorAction SilentlyContinue
  if ($var) {
    Remove-NetQosPolicy -Name $PolitikaAdi -Confirm:$false
    Write-Host "Politika kaldirildi: $PolitikaAdi"
  } else {
    Write-Host 'Kaldirilacak politika yok.'
  }
}

function Test-Yonetici {
  $id = [Security.Principal.WindowsIdentity]::GetCurrent()
  return ([Security.Principal.WindowsPrincipal]$id).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

if ($OzDeneme) {
  $hata = 0
  function Assert-Esit($ad, $olan, $beklenen) {
    if ($olan -ne $beklenen) { Write-Host "DUSTU  $ad  olan=$olan beklenen=$beklenen"; $script:hata++ }
    else { Write-Host "GECTI  $ad" }
  }
  $t = Join-Path ([IO.Path]::GetTempPath()) ('kisma-' + [guid]::NewGuid().ToString('N') + '.json')
  try {
    Set-Content -LiteralPath $t -Encoding UTF8 -Value '{"profiller":[{"ad":"a","rtt_ms":5,"kayip_yuzde":0,"bant_kbit":0,"aktarma":false,"beklenen":"P1"},{"ad":"b","rtt_ms":200,"kayip_yuzde":1,"bant_kbit":4000,"aktarma":true,"beklenen":"P2"}]}'
    $ps = Read-KismaProfilleri $t
    Assert-Esit 'profil sayisi' $ps.Count 2
    Assert-Esit 'bulunur' ((Find-KismaProfil $ps 'b').bant_kbit) 4000
    Assert-Esit 'bulunmaz' ($null -eq (Find-KismaProfil $ps 'yok')) $true
    Assert-Esit 'bit/sn' (ConvertTo-BitPerSn 4000) 4000000
    Assert-Esit 'temiz profil not yok' ((Get-KismaNotu $ps[0]).Count) 0
    Assert-Esit 'zayif profil 3 not' ((Get-KismaNotu $ps[1]).Count) 3
    $gercek = Read-KismaProfilleri $ProfilDosyasi
    Assert-Esit 'gercek dosya >= 6 profil' ($gercek.Count -ge 6) $true
    $esik = Find-KismaProfil $gercek 'esik-turuncu'
    Assert-Esit 'esik-turuncu 150 ms' $esik.rtt_ms 150
  } finally { Remove-Item -LiteralPath $t -ErrorAction SilentlyContinue }
  if ($hata -gt 0) { Write-Host "OZ DENEME DUSTU ($hata)"; exit 1 }
  Write-Host 'OZ DENEME GECTI'
  exit 0
}

if ($Liste) {
  Read-KismaProfilleri $ProfilDosyasi | ForEach-Object {
    '{0,-14} rtt={1,4} ms  kayip=%{2}  bant={3} kbit  aktarma={4}  beklenen={5}' -f $_.ad, $_.rtt_ms, $_.kayip_yuzde, $_.bant_kbit, $_.aktarma, $_.beklenen
  }
  exit 0
}

if (-not (Test-Yonetici)) { Write-Host 'Yonetici olarak calistir (NetQoS yonetici ister).'; exit 2 }

if ($Kaldir) { Remove-KismaPolitika; exit 0 }

if (-not $Profil) { Write-Host 'Kullanim: -Profil <ad> | -Liste | -Kaldir | -OzDeneme'; exit 2 }
if ($Sure -lt 10 -or $Sure -gt 3600) { Write-Host 'Sure 10-3600 sn olmali.'; exit 2 }

$p = Find-KismaProfil (Read-KismaProfilleri $ProfilDosyasi) $Profil
if (-not $p) { Write-Host "Profil yok: $Profil (-Liste ile bak)"; exit 2 }

Remove-KismaPolitika
$kalan = Get-KismaNotu $p
foreach ($n in $kalan) { Write-Host "NOT: $n" }

if ($p.bant_kbit -le 0) {
  Write-Host 'Bu profilde bant siniri yok; Windows tarafinda uygulanacak bir sey yok.'
  exit 0
}

try {
  New-NetQosPolicy -Name $PolitikaAdi -Precedence 127 -IPProtocolMatchCondition Both `
    -ThrottleRateActionBitsPerSecond (ConvertTo-BitPerSn $p.bant_kbit) | Out-Null
  Write-Host ("Kisma basladi: {0} ({1} kbit/sn, en cok {2} sn). Beklenen kamera profili: {3}" -f $p.ad, $p.bant_kbit, $Sure, $p.beklenen)
  Write-Host 'Olcumu bu sure icinde al: uygulamanin gosterdigi gecikme + profil gecisi kayda gecer.'
  Start-Sleep -Seconds $Sure
} finally {
  Remove-KismaPolitika
}
exit 0
