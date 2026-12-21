# Sense Remote: ilk kurulum dumani (Windows). Paketlenmis SenseRemote-Kurulum-<n>.exe'yi, Sense
# Remote'un HIC kurulmadigi bilgisayarda acar ve normal kurulum sihirbazinin acildigini dogrular.
# Sebep: Surum 14-19'da temiz bilgisayarda "guncelleme" ekrani aciliyordu; acilis dumani once rol
# yazdigi ve kurulum dosyasini hic acmadigi icin bunu gormuyordu.
#
# Ekran goruntuden degil, kurulum sayfasinin kendi bildiriminden okunur:
#   sense-events/<surec>.jsonl  {"c":"ui","k":"install_route","route":"wizard|upgrade|current"}
# Bildirim gelmezse sonuc BASARISIZDIR (uyariyla gecilmez).
#
# Iki durum: (1) temiz bilgisayar -> wizard; (2) HKLM'de rol var -> upgrade. Ikincisi, bildirimin
# gercekten bilgisayarin durumuna gore degistigini gosterir (hep "wizard" yazan bir hata gecemez).
# DIKKAT: HKLM'ye yazar, SenseRemote sureclerini ve kullanici verisini siler; yalniz CI kosucusunda.
# Kullanim: powershell -File tools/smoke/ilk-kurulum-dumani.ps1 -Kurulum out\SenseRemote-Kurulum-1.exe
#           pwsh -File tools/smoke/ilk-kurulum-dumani.ps1 -OzDeneme      # uygulama gerekmez
param(
  [string]$Kurulum = '',
  [string]$OutDir = 'smoke-out/ilk-kurulum',
  [int]$BeklemeSn = 120,
  [switch]$OzDeneme
)
$ErrorActionPreference = 'Stop'

# Klasordeki olay dosyalarindan bildirilen ekranlar. Bozuk ya da yarim satir atlanir.
function Oku-Rotalar([string]$klasor) {
  if (-not (Test-Path $klasor)) { return }
  foreach ($f in Get-ChildItem -Path $klasor -Filter '*.jsonl' -File) {
    foreach ($satir in @(Get-Content -Path $f.FullName -Encoding UTF8 -ErrorAction SilentlyContinue)) {
      if ($satir -notmatch 'install_route') { continue }
      try { $o = $satir | ConvertFrom-Json } catch { continue }
      if ($o.c -eq 'ui' -and $o.k -eq 'install_route' -and $o.route) { [string]$o.route }
    }
  }
}

# '' = beklenen ekran bildirildi; yoksa hata metni.
function Karar([string[]]$rotalar, [string]$beklenen) {
  if (-not $rotalar -or $rotalar.Count -eq 0) { return "kurulum ekrani bildirimi gelmedi (beklenen '$beklenen')" }
  $baska = @($rotalar | Where-Object { $_ -cne $beklenen })
  if ($baska.Count -gt 0) { return "beklenen ekran '$beklenen', acilan '$($baska -join ', ')'" }
  return ''
}

if ($OzDeneme) {
  $d = Join-Path ([IO.Path]::GetTempPath()) ("ilk-kurulum-" + [guid]::NewGuid().ToString('N'))
  New-Item -ItemType Directory -Path $d | Out-Null
  $bas = '{"t":1,"c":"ui","k":"install_route","p":"install","s":"yok","route":"'
  $hata = 0
  $durumlar = @(
    @{ ad = 'sihirbaz'; satir = @('{"c":"ui","k":"screen","name":"x"}', ($bas + 'wizard"}')); gecer = $true },
    @{ ad = 'guncelleme ekrani'; satir = @($bas + 'upgrade"}'); gecer = $false },
    @{ ad = 'bildirim yok'; satir = @('{"c":"ui","k":"screen","name":"install_route"}'); gecer = $false },
    @{ ad = 'yarim satir'; satir = @($bas + 'wiz'); gecer = $false },
    @{ ad = 'iki farkli bildirim'; satir = @(($bas + 'wizard"}'), ($bas + 'upgrade"}')); gecer = $false }
  )
  foreach ($x in $durumlar) {
    $x.satir | Set-Content -Encoding utf8 (Join-Path $d 'install.jsonl')
    $k = Karar @(Oku-Rotalar $d) 'wizard'
    if (($k -eq '') -eq $x.gecer) { Write-Host "ok   $($x.ad)" } else { Write-Host "HATA $($x.ad): '$k'"; $hata = 1 }
  }
  if ((Karar @(Oku-Rotalar (Join-Path $d 'yok')) 'wizard') -eq '') { Write-Host 'HATA klasor yok'; $hata = 1 } else { Write-Host 'ok   klasor yok' }
  Remove-Item -Recurse -Force $d
  exit $hata
}

if ($env:GITHUB_ACTIONS -ne 'true') { throw 'Yalniz CI kosucusunda calisir (kayit ve kullanici verisi silinir)' }
$exe = (Resolve-Path $Kurulum).Path
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$log = New-Object System.Collections.Generic.List[string]
function Yaz([string]$m) { Write-Host $m; $log.Add($m) }

$kayit = 'HKLM:\SOFTWARE\SenseRemote'
$veri = Join-Path $env:APPDATA 'SenseRemote'
$olaylar = Join-Path $veri 'log\sense-events'
$paket = [IO.Path]::GetFileNameWithoutExtension($exe)

function Kapat {
  Get-Process -Name 'SenseRemote', $paket -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
  for ($i = 0; $i -lt 20 -and (Get-Process -Name 'SenseRemote', $paket -ErrorAction SilentlyContinue); $i++) { Start-Sleep -Milliseconds 500 }
}

function Ekran-Goruntusu([string]$dosya) {
  try {
    Add-Type -AssemblyName System.Drawing, System.Windows.Forms
    $b = [System.Windows.Forms.SystemInformation]::VirtualScreen
    $bmp = New-Object System.Drawing.Bitmap($b.Width, $b.Height)
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.CopyFromScreen($b.Left, $b.Top, 0, 0, $bmp.Size)
    $g.Dispose(); $bmp.Save($dosya); $bmp.Dispose()
  } catch { Yaz "Ekran goruntusu alinamadi: $($_.Exception.Message)" }
}

function Dene([string]$ad, [string]$beklenen) {
  Kapat
  if (Test-Path $veri) { Remove-Item -Recurse -Force $veri }
  Yaz "== ${ad}: beklenen '$beklenen'"
  $bas = Get-Date
  Start-Process -FilePath $exe -WorkingDirectory (Split-Path $exe) | Out-Null
  $rotalar = @()
  while (((Get-Date) - $bas).TotalSeconds -lt $BeklemeSn) {
    $rotalar = @(Oku-Rotalar $olaylar)
    if ($rotalar.Count -gt 0) { break }
    Start-Sleep -Seconds 1
  }
  Yaz ("Bildirilen: {0} ({1:N0} sn)" -f $(if ($rotalar.Count) { $rotalar -join ', ' } else { 'yok' }), ((Get-Date) - $bas).TotalSeconds)
  Start-Sleep -Seconds 2
  $sonuc = Karar @(Oku-Rotalar $olaylar) $beklenen
  if (-not $sonuc -and -not (Get-Process -Name 'SenseRemote' -ErrorAction SilentlyContinue)) {
    $sonuc = 'ekran acildiktan sonra uygulama kapandi'
  }
  Ekran-Goruntusu (Join-Path (Resolve-Path $OutDir).Path "$ad.png")
  $surecler = @(Get-CimInstance Win32_Process -Filter "Name='SenseRemote.exe'" | ForEach-Object { $_.CommandLine })
  Yaz ("Surecler: " + ($surecler -join ' ; '))
  Kapat
  $kaynak = Join-Path $veri 'log'
  if (Test-Path $kaynak) { Copy-Item -Recurse -Force $kaynak (Join-Path $OutDir "$ad-log") }
  if ($sonuc) { return "${ad}: $sonuc" }
}

# On kosul: bu kosucuda Sense Remote izi olmamali; yoksa deneme "ilk kurulum" sayilmaz.
$iz = @()
if (Test-Path $kayit) { $iz += 'HKLM kaydi' }
if (Get-Service -Name 'SenseRemote' -ErrorAction SilentlyContinue) { $iz += 'servis' }
if (Test-Path (Join-Path $env:ProgramFiles 'SenseRemote')) { $iz += 'program klasoru' }

$hatalar = @()
if ($iz.Count -gt 0) {
  $hatalar += "kosucu temiz degil: $($iz -join ', ')"
} else {
  try {
    $hatalar += @(Dene 'temiz' 'wizard')
    New-Item -Path $kayit -Force | Out-Null
    New-ItemProperty -Path $kayit -Name Role -Value 'both' -PropertyType String -Force | Out-Null
    $hatalar += @(Dene 'rol-kurulu' 'upgrade')
  } finally {
    Kapat
    # Sonraki adimlar temiz kosucuyla baslar.
    if (Test-Path $kayit) { Remove-Item -Path $kayit -Recurse -Force }
    if (Test-Path $veri) { Remove-Item -Path $veri -Recurse -Force -ErrorAction SilentlyContinue }
  }
}
$hatalar = @($hatalar | Where-Object { $_ })
if ($hatalar.Count) { Yaz ("BASARISIZ: " + ($hatalar -join ' | ')) } else { Yaz 'BASARILI: ilk kurulumda sihirbaz, rol varken guncelleme ekrani acildi' }
$log | Set-Content -Encoding utf8 (Join-Path $OutDir 'ozet.txt')
if ($hatalar.Count) {
  Write-Output "::error title=Ilk kurulum dumani::$($hatalar -join ' | ')"
  exit 1
}
