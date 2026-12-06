# Sense Remote (Q4, Yol haritasi v3): cihaz duman testi. Slayer'da (Windows) elle ya da master
# derlemesinden sonra calistirilir; "bazen" olan hatalar (siyah acilis, siyah ilk ekran) tek
# denemede kacmasin diye 10 SOGUK baglanti dongusu yapar. Her dongu:
#   1. uygulamayi kapat (sogukluk) -> ac ve hedefe bagla (--connect)
#   2. kayittan `ui/first_image` (ilk kare cizildi) olayini bekle; sure <= IlkKareHedefMs
#   3. ekran degistir
#   4. Goruntu / Klavye / Eylemler listelerini ac-kapat
#   5. Bitir
# Cikti: <OutDir>/cihaz-dumani.json (donguler, adimlar, sureler) + kisa Turkce ozet (ekran ve
# <OutDir>/ozet.txt). Bir dongu bile kalirsa cikis kodu 1 (yayin yok); kullanim hatasi 2.
#
# GIZLILIK: Hedef ve parola YALNIZ arguman / ortam degiskeniyle verilir; betikte ve depoda ID,
# parola, e-posta yok. Ciktida hedef maskelenir (yalniz son 2 hane). Parola hicbir yere yazilmaz.
# Parola komut satirina `--password` olarak verilir (uygulamanin kendi arayuzu); bu yuzden betigi
# yalniz ekibin kendi cihazinda (Slayer) calistirin. Musteri bilgisayarina baglanmaz.
#
# Kullanim:
#   powershell -File tools/smoke/cihaz-dumani.ps1 -Exe "C:\Program Files\Sense Remote\SenseRemote.exe" `
#       -Hedef <ID> -ParolaOrtam SENSE_SMOKE_PASSWORD -CihazEtiketi Slayer
#   powershell -File tools/smoke/cihaz-dumani.ps1 -OzDeneme     # ag/uygulama gerektirmez: betik mantigi
#
# DIKKAT: Sogukluk icin calisan Sense Remote arayuz sureclerini kapatir (--server / --service /
# --cm sureclerine dokunmaz). Yalniz Slayer gibi ekip cihazinda calistirin.
param(
  [string]$Exe = '',
  [string]$Hedef = '',
  [string]$Parola = '',                          # tercihen -ParolaOrtam kullanin
  [string]$ParolaOrtam = '',                     # parolanin okunacagi ortam degiskeninin ADI
  [int]$Dongu = 10,
  [int]$IlkKareHedefMs = 1500,                   # S16: ilk kare <= 1,5 sn
  [int]$BaglanmaZamanAsimiSn = 20,
  [string]$KayitKlasoru = '',                    # varsayilan: %APPDATA%\SenseRemote\log\sense-events
  [string]$OutDir = 'smoke-out',
  [string]$CihazEtiketi = '',                    # ornek: Slayer (ciktiya yazilir; kimlik degil)
  [string]$EkranAdi = 'Ekran 2',                 # ekran degistirirken secilecek ogenin adi
  [string[]]$Listeler = @('Görüntü', 'Klavye', 'Eylemler'),
  [string]$BitirAdi = 'Bitir',
  [string]$EkranlarAdi = 'Ekranlar',
  [switch]$OzDeneme
)
$ErrorActionPreference = 'Stop'

# ---------------------------------------------------------------------------------------------
# Saf islevler (ag ve uygulama gerektirmez; -OzDeneme bunlari dener)
# ---------------------------------------------------------------------------------------------

function Get-UnixMs { [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds() }

function Read-OlayDosyasi([string]$Yol) {
  # Uygulama dosyayi yazarken de okunabilsin: paylasimli acilir. Bozuk satir atlanir.
  $sonuc = New-Object System.Collections.ArrayList
  if (-not (Test-Path -LiteralPath $Yol)) { return ,$sonuc }
  $fs = $null
  try {
    $fs = New-Object System.IO.FileStream($Yol, 'Open', 'Read', 'ReadWrite,Delete')
    $sr = New-Object System.IO.StreamReader($fs, [Text.Encoding]::UTF8)
    while (($satir = $sr.ReadLine()) -ne $null) {
      if ($satir.Length -lt 2) { continue }
      try { [void]$sonuc.Add(($satir | ConvertFrom-Json)) } catch { }
    }
  } catch { } finally { if ($fs) { $fs.Dispose() } }
  return ,$sonuc
}

function Read-Olaylar([string]$Klasor, [long]$Sonra) {
  # Klasordeki butun *.jsonl dosyalarindan t >= $Sonra olan olaylar, zamana gore sirali.
  $tum = New-Object System.Collections.ArrayList
  if (-not (Test-Path -LiteralPath $Klasor)) { return ,$tum }
  foreach ($d in Get-ChildItem -LiteralPath $Klasor -Filter '*.jsonl' -File) {
    foreach ($o in (Read-OlayDosyasi $d.FullName)) {
      if ($o.t -ge $Sonra) { [void]$tum.Add($o) }
    }
  }
  return ,@($tum | Sort-Object { [long]$_.t })
}

function Find-IlkKare($Olaylar) {
  # `ui/first_image` (kategori ui, olay first_image; Insa plani v2 §4.3). Ilk olan.
  foreach ($o in $Olaylar) { if ($o.c -eq 'ui' -and $o.k -eq 'first_image') { return $o } }
  return $null
}

function Get-IlkKareSuresi($Olaylar, [long]$Baslat) {
  # toplam_ms: surec baslatmadan ilk kareye. ilk_kare_ms: ayni oturumun (s) ilk olayindan ilk
  # kareye (baglanma baslangici); oturum numarasi yoksa toplam_ms'e dusulur.
  $ilk = Find-IlkKare $Olaylar
  if ($null -eq $ilk) { return $null }
  $toplam = [long]$ilk.t - $Baslat
  $oturum = [string]$ilk.s
  $ilkKare = $toplam
  if ($oturum -and $oturum -ne 'yok') {
    $oturumOlaylari = @($Olaylar | Where-Object { [string]$_.s -eq $oturum -and [long]$_.t -le [long]$ilk.t })
    if ($oturumOlaylari.Count -gt 0) {
      $ilkKare = [long]$ilk.t - [long]($oturumOlaylari | Select-Object -First 1).t
    }
  }
  return [pscustomobject]@{ toplam_ms = $toplam; ilk_kare_ms = $ilkKare; oturum = $oturum }
}

function Mask-Hedef([string]$H) {
  if ([string]::IsNullOrEmpty($H)) { return '' }
  if ($H.Length -le 2) { return '**' }
  return ('*' * ($H.Length - 2)) + $H.Substring($H.Length - 2)
}

function New-Adim([string]$Ad, [bool]$Tamam, [long]$Ms, [string]$Not) {
  [pscustomobject]@{ ad = $Ad; tamam = $Tamam; ms = $Ms; not = $Not }
}

function Test-DonguTamam($Adimlar) {
  foreach ($a in $Adimlar) { if (-not $a.tamam) { return $false } }
  return $true
}

function Get-DonguOzeti($Donguler, [int]$Hedef) {
  $gecen = @($Donguler | Where-Object { $_.tamam }).Count
  $sureler = @($Donguler | Where-Object { $null -ne $_.ilk_kare_ms } | ForEach-Object { [long]$_.ilk_kare_ms })
  $ozet = [ordered]@{ toplam = @($Donguler).Count; gecen = $gecen; kalan = (@($Donguler).Count - $gecen) }
  if ($sureler.Count -gt 0) {
    $sirali = $sureler | Sort-Object
    $ozet.ilk_kare_ms_en_az = [long]$sirali[0]
    $ozet.ilk_kare_ms_en_cok = [long]$sirali[-1]
    $ozet.ilk_kare_ms_ortalama = [long]([Math]::Round(($sureler | Measure-Object -Average).Average))
    $ozet.hedef_asan = @($sureler | Where-Object { $_ -gt $Hedef }).Count
  }
  return [pscustomobject]$ozet
}

function Format-TurkceOzet($Donguler, $Ozet, [int]$Hedef, [string]$Etiket) {
  $s = New-Object System.Collections.ArrayList
  $baslik = 'Cihaz duman testi'
  if ($Etiket) { $baslik += " ($Etiket)" }
  [void]$s.Add($baslik + ': ' + $Ozet.gecen + '/' + $Ozet.toplam + ' dongu gecti.')
  if ($null -ne $Ozet.PSObject.Properties['ilk_kare_ms_ortalama']) {
    [void]$s.Add("Ilk kare (ms): en az $($Ozet.ilk_kare_ms_en_az), ortalama $($Ozet.ilk_kare_ms_ortalama), en cok $($Ozet.ilk_kare_ms_en_cok); hedef <= $Hedef ms, asan: $($Ozet.hedef_asan).")
  } else {
    [void]$s.Add('Ilk kare hic gorulmedi (ui/first_image olayi yok).')
  }
  foreach ($d in $Donguler) {
    $durum = 'GECTI'
    if (-not $d.tamam) { $durum = 'KALDI' }
    $satir = "  Dongu $($d.no): $durum"
    if ($null -ne $d.ilk_kare_ms) { $satir += " · ilk kare $($d.ilk_kare_ms) ms" }
    if (-not $d.tamam) {
      $kalan = @($d.adimlar | Where-Object { -not $_.tamam } | ForEach-Object { "$($_.ad): $($_.not)" })
      $satir += ' · ' + ($kalan -join '; ')
    }
    [void]$s.Add($satir)
  }
  if ($Ozet.kalan -gt 0) { [void]$s.Add('SONUC: KALDI. Bir dongu bile kalirsa yayin yok.') } else { [void]$s.Add('SONUC: GECTI.') }
  return ($s -join "`r`n")
}

# ---------------------------------------------------------------------------------------------
# Kendi kendine deneme: -OzDeneme
# ---------------------------------------------------------------------------------------------
if ($OzDeneme) {
  $hata = 0
  function Assert-Esit($Ad, $Gelen, $Beklenen) {
    if ("$Gelen" -ne "$Beklenen") { Write-Host "BASARISIZ: $Ad (gelen '$Gelen', beklenen '$Beklenen')"; $script:hata++ }
    else { Write-Host "gecti: $Ad" }
  }
  $gecici = Join-Path ([IO.Path]::GetTempPath()) ('sense-smoke-' + [Guid]::NewGuid().ToString('N'))
  New-Item -ItemType Directory -Path $gecici | Out-Null
  try {
    $t0 = 1000000
    $satirlar = @(
      '{"t":999000,"c":"ui","k":"first_image","p":"client","s":"eski"}',
      '{"t":1000100,"c":"conn","k":"path","p":"client","s":"S1"}',
      'bozuk satir {',
      '{"t":1000900,"c":"video","k":"first_frame","p":"client","s":"S1"}',
      '{"t":1001300,"c":"ui","k":"first_image","p":"client","s":"S1"}',
      '{"t":1002000,"c":"ui","k":"first_image","p":"client","s":"S1"}'
    )
    Set-Content -LiteralPath (Join-Path $gecici 'client.jsonl') -Value $satirlar -Encoding UTF8
    $ol = Read-Olaylar $gecici $t0
    Assert-Esit 'eski olay (t < baslangic) elenir' @($ol).Count 4
    $sure = Get-IlkKareSuresi $ol $t0
    Assert-Esit 'toplam_ms' $sure.toplam_ms 1300
    Assert-Esit 'ilk_kare_ms oturumun ilk olayindan' $sure.ilk_kare_ms 1200
    Assert-Esit 'ilk kare yoksa null' ($null -eq (Get-IlkKareSuresi @() $t0)) 'True'
    Assert-Esit 'hedef maskelenir' (Mask-Hedef '123456789') '*******89'
    Assert-Esit 'bos hedef' (Mask-Hedef '') ''
    $d1 = [pscustomobject]@{ no = 1; tamam = $true; ilk_kare_ms = 900; adimlar = @() }
    $d2 = [pscustomobject]@{ no = 2; tamam = $false; ilk_kare_ms = 1700; adimlar = @((New-Adim 'ilk_kare' $false 1700 'hedef asildi')) }
    $oz = Get-DonguOzeti @($d1, $d2) 1500
    Assert-Esit 'gecen' $oz.gecen 1
    Assert-Esit 'kalan' $oz.kalan 1
    Assert-Esit 'hedef asan' $oz.hedef_asan 1
    Assert-Esit 'adim tamam' (Test-DonguTamam @((New-Adim 'a' $true 1 ''), (New-Adim 'b' $false 1 'x'))) 'False'
    $metin = Format-TurkceOzet @($d1, $d2) $oz 1500 'Deneme'
    Assert-Esit 'ozet KALDI der' ($metin -match 'SONUC: KALDI') 'True'
    Assert-Esit 'ozet kalan adimi yazar' ($metin -match 'hedef asildi') 'True'
  } finally { Remove-Item -LiteralPath $gecici -Recurse -Force -ErrorAction SilentlyContinue }
  if ($hata -gt 0) { Write-Host "$hata deneme basarisiz."; exit 1 }
  Write-Host 'Betik mantigi denemesi gecti.'
  exit 0
}

# ---------------------------------------------------------------------------------------------
# Gercek kosu
# ---------------------------------------------------------------------------------------------
if (-not $Exe -or -not (Test-Path -LiteralPath $Exe)) { Write-Host 'Hata: -Exe verilmedi ya da bulunamadi.'; exit 2 }
if (-not $Hedef) { Write-Host 'Hata: -Hedef (baglanilacak kimlik) verilmedi.'; exit 2 }
if ($ParolaOrtam) { $Parola = [Environment]::GetEnvironmentVariable($ParolaOrtam) }
if ($Dongu -lt 1) { Write-Host 'Hata: -Dongu en az 1 olmali.'; exit 2 }
if (-not $KayitKlasoru) { $KayitKlasoru = Join-Path $env:APPDATA 'SenseRemote\log\sense-events' }

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName UIAutomationClient
Add-Type -AssemblyName UIAutomationTypes
Add-Type -TypeDefinition @'
using System; using System.Runtime.InteropServices;
public static class SmokeMouse {
  [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
  [DllImport("user32.dll")] public static extern void mouse_event(uint f, uint dx, uint dy, uint d, UIntPtr e);
  public static void Click(int x, int y) { SetCursorPos(x, y); mouse_event(2, 0, 0, 0, UIntPtr.Zero); mouse_event(4, 0, 0, 0, UIntPtr.Zero); }
}
'@

function Stop-UygulamaArayuzu {
  # Soguk baslangic: arayuz surecleri kapatilir; --server / --service / --cm dokunulmaz.
  $ad = [IO.Path]::GetFileNameWithoutExtension($Exe)
  $adaylar = Get-CimInstance Win32_Process -Filter "Name='$ad.exe'" -ErrorAction SilentlyContinue
  foreach ($p in $adaylar) {
    $k = [string]$p.CommandLine
    if ($k -match '--server|--service|--cm') { continue }
    Stop-Process -Id $p.ProcessId -Force -ErrorAction SilentlyContinue
  }
  Start-Sleep -Milliseconds 1500
}

function Find-Oge([string]$Isim, [int]$ZamanAsimiMs = 4000) {
  $kok = [System.Windows.Automation.AutomationElement]::RootElement
  $kosul = New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::NameProperty, $Isim)
  $bitis = [Environment]::TickCount + $ZamanAsimiMs
  do {
    $e = $kok.FindFirst([System.Windows.Automation.TreeScope]::Descendants, $kosul)
    if ($e) { return $e }
    Start-Sleep -Milliseconds 200
  } while ([Environment]::TickCount -lt $bitis)
  return $null
}

function Click-Oge([string]$Isim) {
  $e = Find-Oge $Isim
  if (-not $e) { return $false }
  try {
    $inv = $e.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern)
    $inv.Invoke(); return $true
  } catch {
    $r = $e.Current.BoundingRectangle
    if ($r.IsEmpty) { return $false }
    [SmokeMouse]::Click([int]($r.X + $r.Width / 2), [int]($r.Y + $r.Height / 2)); return $true
  }
}

function Invoke-Adim([string]$Ad, [scriptblock]$Is) {
  $sw = [Diagnostics.Stopwatch]::StartNew()
  try {
    $sonuc = & $Is
    $sw.Stop()
    if ($sonuc -eq $true) { return New-Adim $Ad $true $sw.ElapsedMilliseconds '' }
    return New-Adim $Ad $false $sw.ElapsedMilliseconds ([string]$sonuc)
  } catch {
    $sw.Stop()
    return New-Adim $Ad $false $sw.ElapsedMilliseconds $_.Exception.Message
  }
}

New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$donguler = New-Object System.Collections.ArrayList
$baslangicIso = (Get-Date).ToString('s')

for ($n = 1; $n -le $Dongu; $n++) {
  $adimlar = New-Object System.Collections.ArrayList
  $sure = $null

  Stop-UygulamaArayuzu
  $t0 = Get-UnixMs
  $adimAc = Invoke-Adim 'ac_ve_baglan' {
    $argumanlar = @('--connect', $Hedef)
    if ($Parola) { $argumanlar += @('--password', $Parola) }
    Start-Process -FilePath $Exe -ArgumentList $argumanlar | Out-Null
    return $true
  }
  [void]$adimlar.Add($adimAc)

  # Ilk kare: kayittan ui/first_image.
  $adimKare = Invoke-Adim 'ilk_kare' {
    $son = [Environment]::TickCount + ($BaglanmaZamanAsimiSn * 1000)
    do {
      $ol = Read-Olaylar $KayitKlasoru $t0
      $script:sure = Get-IlkKareSuresi $ol $t0
      if ($script:sure) { break }
      Start-Sleep -Milliseconds 100
    } while ([Environment]::TickCount -lt $son)
    if (-not $script:sure) { return "ui/first_image $BaglanmaZamanAsimiSn sn icinde gelmedi" }
    if ($script:sure.ilk_kare_ms -gt $IlkKareHedefMs) { return "ilk kare $($script:sure.ilk_kare_ms) ms > hedef $IlkKareHedefMs ms" }
    return $true
  }
  [void]$adimlar.Add($adimKare)

  if ($adimKare.tamam -or $script:sure) {
    [void]$adimlar.Add((Invoke-Adim 'ekran_degistir' {
      if (-not (Click-Oge $EkranlarAdi)) { return "'$EkranlarAdi' dugmesi bulunamadi" }
      Start-Sleep -Milliseconds 400
      if (-not (Click-Oge $EkranAdi)) { return "'$EkranAdi' ogesi bulunamadi" }
      Start-Sleep -Milliseconds 1200
      return $true
    }))
    [void]$adimlar.Add((Invoke-Adim 'listeler_ac_kapat' {
      foreach ($l in $Listeler) {
        if (-not (Click-Oge $l)) { return "'$l' listesi acilamadi" }
        Start-Sleep -Milliseconds 400
        [System.Windows.Forms.SendKeys]::SendWait('{ESC}')
        Start-Sleep -Milliseconds 300
      }
      return $true
    }))
    [void]$adimlar.Add((Invoke-Adim 'bitir' {
      if (-not (Click-Oge $BitirAdi)) { return "'$BitirAdi' dugmesi bulunamadi" }
      Start-Sleep -Milliseconds 1500
      return $true
    }))
  } else {
    [void]$adimlar.Add((New-Adim 'ekran_degistir' $false 0 'ilk kare olmadigi icin denenmedi'))
    [void]$adimlar.Add((New-Adim 'listeler_ac_kapat' $false 0 'ilk kare olmadigi icin denenmedi'))
    [void]$adimlar.Add((New-Adim 'bitir' $false 0 'ilk kare olmadigi icin denenmedi'))
  }

  $ilkKareMs = $null; $toplamMs = $null
  if ($script:sure) { $ilkKareMs = [long]$script:sure.ilk_kare_ms; $toplamMs = [long]$script:sure.toplam_ms }
  [void]$donguler.Add([pscustomobject]@{
    no = $n; tamam = (Test-DonguTamam $adimlar); ilk_kare_ms = $ilkKareMs; toplam_ms = $toplamMs; adimlar = @($adimlar)
  })
  $script:sure = $null
  Write-Host ("Dongu {0}/{1}: {2}" -f $n, $Dongu, $(if ($donguler[-1].tamam) { 'gecti' } else { 'KALDI' }))
}

Stop-UygulamaArayuzu
$ozet = Get-DonguOzeti @($donguler) $IlkKareHedefMs
$rapor = [pscustomobject]@{
  surum = 1
  baslangic = $baslangicIso
  cihaz = $CihazEtiketi
  hedef = (Mask-Hedef $Hedef)
  ilk_kare_hedef_ms = $IlkKareHedefMs
  ozet = $ozet
  donguler = @($donguler)
}
$rapor | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath (Join-Path $OutDir 'cihaz-dumani.json') -Encoding UTF8
$metin = Format-TurkceOzet @($donguler) $ozet $IlkKareHedefMs $CihazEtiketi
$metin | Set-Content -LiteralPath (Join-Path $OutDir 'ozet.txt') -Encoding UTF8
Write-Host $metin
if ($ozet.kalan -gt 0) { exit 1 }
exit 0
