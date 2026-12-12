// Sense Remote: words of the remote session bar, the Sense island and the four
// lists (YH O1–O7, T9; prototype "ÜST ÇUBUK", "SENSE ADASI", "ÜST ÇUBUK LİSTELERİ").
// Turkish only (T2, #59). "RustDesk" never appears here.

abstract final class SenseSessionStrings {
  // ---- Connection card server line (Sürüm 11, #144) ----
  static const String serverNone = 'Sunucu: —';
  static const String serverDirect = 'doğrudan';
  static const String serverRelay = 'aktarma';
  static const String serverPathUnknown = 'yol ölçülüyor';

  /// Sürüm 14 (#186): the "Sunucu" row of the connection card: only the place
  /// (`Türkiye (İstanbul)`; the delay is in its own box), `—` without a name.
  static String serverValue(String? name) {
    final n = (name ?? '').trim();
    return n.isEmpty ? '—' : n;
  }

  /// Sürüm 14 (#184): the name in the bar of an extra screen window ("PC-2 · Ekran 2").
  static String extraScreenName(String name, int screen) => '$name · Ekran $screen';

  /// `Sunucu: Türkiye (İstanbul) · doğrudan · 4 ms`; an empty name gives `Sunucu: —`.
  static String serverLine(String? name, bool? direct, int? ms) {
    final n = (name ?? '').trim();
    if (n.isEmpty) return serverNone;
    final path = switch (direct) {
      true => serverDirect,
      false => serverRelay,
      null => serverPathUnknown,
    };
    return 'Sunucu: $n · $path · ${ms == null ? '—' : '$ms'} ms';
  }

  // ---- Bar (O1) ----
  static const String screens = 'Ekranlar';
  static const String display = 'Görüntü';
  static const String keyboard = 'Klavye ve fare';
  static const String keyboardShort = 'Klavye';
  static const String actions = 'Eylemler';
  static const String status = 'Bilgisayar durumu';
  static const String statusShort = 'Durum';
  static const String info = 'Ekran bilgisi';
  static const String infoShort = 'Ekran';
  static const String ghost = 'Hayalet mod';
  static const String ghostShort = 'Hayalet';
  static const String ghostOn = 'Hayalet mod açık';
  static const String ghostOnShort = 'Hayalet · açık';
  static const String fullscreen = 'Tam ekran';
  static const String fullscreenShort = 'Tam';
  static const String fullscreenExit = 'Tam ekrandan çık';
  static const String end = 'Bitir';
  static const String endTooltip = 'Bağlantıyı bitir';
  static const String ghostTooltip = 'Sahadaki ekranlarda "Bakım yapılıyor" perdesi';

  // Sürüm 14 (O1, #184 #185): window buttons of the session windows (prototype `.p14wc`).
  static const String winMinimize = 'Küçült';
  static const String winMaximize = 'Büyüt';
  static const String winRestore = 'Geri al';
  static const String winCloseMain = 'Bitir · bağlantıyı sonlandırır (oturum notu sorulur)';
  static const String winCloseExtra = 'Bu ekranı kapat · bağlantı sürer';

  // Status tags next to the lists (O1).
  static const String tagRecording = 'Kayıt';
  static const String tagViewOnly = 'Yalnız izle';
  static const String tagInputLocked = 'Giriş kilitli';

  // Connection line (O1, T6).
  static const String direct = 'Doğrudan';
  static const String relay = 'Aktarmalı';
  static const String wavy = 'Dalgalı';
  static const String noImage = 'Görüntü gelmiyor';
  static const String connecting = 'Bağlanıyor…';
  static const String linkDetail = 'Bağlantı ayrıntısı';
  static String fps(int v) => '$v fps';

  // Frame rate wording (karar #152): one place for the bar hint and the connection card.
  static String fpsHintMoving(int v, int? remoteHz) =>
      remoteHz == null ? 'Kare hızı şu an $v fps' : 'Kare hızı şu an $v fps (karşı ekran $remoteHz Hz)';
  static String fpsHintStill(int v) => 'Ekranda değişiklik yok. Son ölçülen kare hızı $v fps.';
  static String fpsHintStillUnmeasured(int v) =>
      'Ekranda değişiklik yok. Kare hızı henüz ölçülmedi; görüntü değişince en çok $v fps ile akar.';
  static String fpsHintStalling(int v, int? secs) =>
      secs == null || secs <= 0 ? 'Görüntü takılıyor: şu an $v fps geliyor' : "Görüntü takılıyor: son $secs sn'de $v fps geldi";
  static String frameLine(int v, {bool still = false, bool stalling = false, int? remoteHz}) =>
      'Kare hızı: ${frameValue(v, still: still, stalling: stalling, remoteHz: remoteHz)}';

  /// Sürüm 14 (#186): the value of the connection card's "Kare hızı" row.
  static String frameValue(int v, {bool still = false, bool stalling = false, int? remoteHz}) => [
        '$v fps',
        if (still) 'ekran durağan',
        if (stalling) 'takılıyor',
        if (remoteHz != null) 'karşı ekran $remoteHz Hz',
      ].join(' · ');
  static String ms(int v) => '$v ms';

  // Remote image scale (O1).
  static String scaleNote(int w, int h, int pct) => '$w×$h · %$pct ölçekte';
  /// Sürüm 14 (Y2): the bar line drops this tail first when the left side is too narrow.
  static const String scaleSuffix = ' ölçekte';
  static String scaleNoteShort(int pct) => '%$pct$scaleSuffix';

  /// Sürüm 12 (FO-B2): the bar line "59 fps · 19 ms · %31 ölçekte".
  static String barLineWithScale(String line, int pct) =>
      line.isEmpty ? scaleNoteShort(pct) : '$line · ${scaleNoteShort(pct)}';

  // ---- Island (O2) ----
  static const String islandHide = 'Gizle';
  static const String islandShow = 'Göster';
  static const String islandLabel = 'Çubuğu gizle / göster';

  // ---- Ghost mode notes (S9-b; core event `sense_privacy_note`) ----
  static const String ghostDisplay1 = 'Hayalet mod için önce Ekran 1’e geç';
  static const String ghostUnavailable = 'Hayalet mod bu bağlantıda kullanılamıyor';

  /// Sürüm 11 (B1): the reason is said, not only "kullanılamıyor".
  static const String ghostUnavailableViewOnly =
      'Yalnız izle açıkken hayalet mod açılamaz; Klavye ve fare › Yalnız izle’yi kapat';
  static const String ghostUnavailableRights = 'Hayalet mod yetkin panelde kapalı';

  /// Bar note: "Yalnız izleyerek başla" is on, so the automatic ghost mode did not start.
  static const String ghostSkippedViewOnly = 'Yalnız izleyerek başladığın için hayalet mod açılmadı';

  /// Sürüm 16 (#199): note of the core code `black_frames`. Says what is seen and gives no
  /// advice: the screen may really be dark (black exhibit, screen saver), and turning ghost
  /// mode off would show the work to the visitors.
  static const String ghostBlackFrames = 'Hayalet modda görüntü karanlık geliyor';
  static String ghostNote(String code) {
    switch (code) {
      case 'unsupported':
        return 'Hayalet mod bu bilgisayarda desteklenmiyor';
      case 'denied':
        return 'Hayalet mod reddedildi';
      case 'on_failed':
        return 'Hayalet mod açılamadı';
      case 'off_failed':
        return 'Hayalet mod kapatılamadı';
      case 'off_by_peer':
        return 'Hayalet mod sahadan kapatıldı';
      case 'off_unknown':
        return 'Hayalet mod kapandı';
      // Sürüm 14 (SB-R #172): the Host has ghost mode on for another connection.
      case 'on_by_other':
        return 'Hayalet mod başka bir bağlantıda açık';
      // Sürüm 16 (#199, #208): the Host saw plain black frames with ghost mode on
      // (`sense.ghost-note {code: black_frames}`); ghost mode stays on.
      case 'black_frames':
        return ghostBlackFrames;
    }
    return 'Hayalet mod durumu değişti';
  }

  // ---- Why a row is grey (Sürüm 11, B2/B15: the reason is always written) ----
  static const String whyViewOnly = 'Yalnız izle açıkken değişmez';
  static const String whyGhost = 'Hayalet mod açıkken kullanılamaz';
  static const String whyNoVirtual = 'sanal ekran yok';
  static const String whyVirtualMax = 'en çok sanal ekran açık';
  static const String whyNotTaken = 'henüz alınmadı';
  static const String whyCustomQuality = 'Özel kalite açıkken';
  static const String whyPanel = 'panelden yönetilir';
  /// Sürüm 14 (7a): "Uzak imleci göster" is locked by "Uzak imleci izle", not by the panel.
  static const String whyFollowCursor = 'Uzak imleci izle açıkken hep görünür';
  /// Sürüm 14 (O5, K190): without the control right "Yalnız izle" stays on.
  static const String whyNoControl = 'kontrol yetkin yok';
  static const String whyOldVersion = 'bu bilgisayarın sürümü desteklemiyor';
  static const String whyNotReady = 'bağlantı hazır olunca';
  static const String whyScreenshotBusy = 'bitince yeniden açılır';

  // ---- Lists, shared (O7) ----
  static const String frequent = 'Sık kullanılan';

  /// Sürüm 12 (#160): the fifth list (its words are in `strings/favorites.dart`).
  static const String favorites = 'Sık kullanılanlar';
  static const String noRights = 'Yetkin yok · panelden';
  static const String saved = 'Uygulandı';

  /// Sürüm 11 (B4): an action that only asks something of the other side says so; the
  /// result (a window, a refusal) shows where it happens.
  static const String toastRemoteFiles = 'Dosya aktarımı isteniyor';
  static const String toastTerminal = 'Terminal isteniyor';
  static const String toastTunnel = 'TCP tüneli isteniyor';
  static const String toastCamera = 'Kamera isteniyor';
  static const String toastElevation = 'Yönetici yetkisi istendi';
  static const String toastRestart = 'Yeniden başlatma isteği gönderildi';
  static const String toastScreenshot = 'Ekran görüntüsü isteniyor';

  static const String on = 'açık';
  static const String off = 'kapalı';
  static const String none = 'yok';
  static const String technical = 'teknik';

  // ---- Ekranlar (O3) ----
  static String screenN(int n) => 'Ekran $n';
  static const String primary = 'ana';
  static const String all = 'Tümü';
  static const String allSub = 'birlikte';
  static const String allScreens = 'Tüm ekranlar';
  static const String individualWindows = 'Her ekranı ayrı pencerede aç';
  static const String resolution = 'Uzak çözünürlük';
  static const String resolutionOriginal = 'Uzak bilgisayarın kendi çözünürlüğü';
  static const String resolutionFitLocal = 'Bu ekrana uydur';
  static const String multiMonitor = 'Çok monitör';
  static const String useAllMyDisplays = 'Tüm ekranlarımı kullan';

  /// Sürüm 10 (#116): the change could not be applied in this session.
  static const String appliesNextConnection = 'yeni bağlantıda geçerli';
  static const String singleScreen = 'tek ekran';
  static const String allMine = 'tüm ekranlarım';
  static const String virtualDisplay = 'Sanal ekran';
  static const String virtualAdd = 'Sanal ekran ekle';
  static const String virtualRemoveAll = 'Tüm sanal ekranları çıkar';
  static String virtualCount(int n) => '$n sanal ekran';
  static const String customResolution = 'Özel çözünürlük';
  static const String customResolutionHint = 'sanal ekran';
  static const String customResolutionWidth = 'Genişlik';
  static const String customResolutionHeight = 'Yükseklik';
  static const String customResolutionApply = 'Uygula';
  static String customResolutionRange(int min, int max) => 'Genişlik ve yükseklik $min–$max arası olmalı';

  /// Sürüm 12 (FO-A7/B7): the custom size is tried, then kept or taken back.
  static const String customResolutionTry = 'Dene';
  static String resolutionTrialQuestion(int w, int h) => 'Bu çözünürlük uygun mu? $w × $h';
  static String resolutionTrialLeft(int s) => '$s sn içinde onaylamazsan eski çözünürlüğe dönülür.';
  static const String resolutionUndo = 'Geri al';
  static const String resolutionKeep = 'Koru';
  static String resolutionKept(String size) => 'Çözünürlük korundu: $size';
  static const String resolutionReverted = 'Eski çözünürlüğe dönüldü';
  static String customResolutionNote(int min, int max) =>
      'Genişlik ve yükseklik $min–$max arası. Uzak ekran desteklemezse uygulanmaz.';

  // ---- Görüntü (O4) ----
  static const String size = 'Boyut';
  static const String fit = 'Sığdır';
  static const String original = '1:1';
  static const String quality = 'Kalite';
  static const String qualityBest = 'İyi';
  static const String qualityBalanced = 'Dengeli';
  static const String qualityLow = 'Hızlı';
  static const String refresh = 'Görüntüyü yenile';
  static const String scaleScroll = 'Ölçek ve kaydırma';
  static const String fitWindow = 'Pencereye sığdır';
  static const String originalSize = 'Gerçek boyut';
  static const String customScale = 'Özel ölçek';
  static const String scroll = 'Kaydırma';
  static const String scrollAuto = 'İmleçle';
  static const String scrollBar = 'Çubukla';
  static const String scrollEdge = 'Kenara gelince';
  static const String resetView = 'Görünümü sıfırla';
  static const String adjustWindow = 'Pencereyi uzak ekran boyutuna getir';
  static const String customQuality = 'Özel kalite';
  static const String qualityPct = 'Kalite';
  static const String frameRate = 'Kare hızı';
  static const String trueColor = 'Gerçek renk (4:4:4)';
  static const String codec = 'Kodek';
  static const String codecAuto = 'Otomatik';
  static const String audio = 'Ses';
  static const String mute = 'Uzak bilgisayarın sesini kapat';
  static const String remoteImage = 'Uzak ekran';
  static String scalePct(int pct) => '%$pct';
  /// Sürüm 12 (FO-B3): "Gelişmiş çizim", after Kodek and before Ses.
  static const String renderSection = 'Gelişmiş çizim';
  static const String textureRender = 'Doku (texture) ile çiz';
  static const String d3dRender = 'D3D ile çiz';
  static const String nextConnection = 'yeni bağlantıda';
  static const String d3dHint = 'Windows · yeni bağlantıda';
  static const String renderTexture = 'doku';
  static const String renderD3d = 'D3D';
  static const String renderDefault = 'varsayılan';

  /// Sürüm 12 (FO-A9): the drawing settings touch only this computer.
  static const String renderInfo = 'Bu ayarlar yalnız bu bilgisayarın çizimini etkiler';
  static const String renderInfoDetail = 'uzak bilgisayara dokunmaz';

  /// Sürüm 12 (#151): the Host's Sense card is shown in the image for this session.
  static const String hostChat = 'Karşı tarafın sohbet penceresini göster';
  static const String hostChatHint = 'Host’taki Sense kartı bu oturumda görüntüye girer';

  // ---- Klavye ve fare (O5) ----
  static const String keyboardMode = 'Klavye';
  static const String modeMap = 'Tuş eşleme';
  static const String modeTranslate = 'Çeviri';
  static const String modeLegacy = 'Eski klavye modu';
  static const String viewOnly = 'Yalnız izle';
  static const String viewOnlyHint = 'fare ve klavye gitmez · hayalet mod açılmaz';
  static const String swapCtrlCmd = 'Ctrl ile Cmd yer değiştirsin';
  static const String swapCtrlCmdHint = 'Mac';
  static const String keyboardSection = 'Klavye';
  static const String localKeyboard = 'Bu bilgisayarın klavyesi';
  static const String kbIso = 'ISO';
  static const String kbNotIso = 'ISO değil';
  static const String shortcuts = 'Kısayollar';
  static String shortcutsSummary(int n) => '$n kısayol · salt okunur';
  static const String shortcutsOff = 'kapalı · Ayarlar’dan açılır';
  static const String shortcutUnbound = 'atanmadı';
  static const String scFullscreen = 'Tam ekran';
  static const String scToolbar = 'Çubuğu gizle / göster';
  static const String scNextScreen = 'Sonraki ekran';
  static const String scCtrlAltDel = 'Ctrl+Alt+Del gönder';
  static const String scScreenshot = 'Ekran görüntüsü al';
  static const String scEnd = 'Bağlantıyı bitir';
  static const String mouse = 'Fare ve imleç';
  static const String mouseSummary = 'uzak imleç';
  static const String showRemoteCursor = 'Uzak imleci göster';
  static const String showMyCursor = 'Kendi imlecimi göster';
  static const String followRemoteCursor = 'Uzak imleci izle';
  static const String followRemoteWindow = 'Uzak pencere odağını izle';
  static const String zoomCursor = 'İmleci ölçekle';
  static const String relativeMouse = 'Göreli fare modu';
  static const String relativeMouseHint = '3B / oyun motoru';
  static const String reverseWheel = 'Fare tekerini ters çevir';
  static const String swapMouse = 'Sol ve sağ tuş yer değiştirsin';
  static const String trackpadSpeed = 'Trackpad hızı';

  // ---- Eylemler (O6) ----
  static const String ctrlAltDel = 'Ctrl + Alt + Del gönder';
  static const String screenshot = 'Ekran görüntüsü al';
  static const String screenshotBusy = 'Ekran görüntüsü alınıyor…';
  static const String screenshotAll = 'Tümü görünümünde alınamaz; tek ekrana geç';
  static const String lockScreen = 'Uzak ekranı kilitle';
  static const String restart = 'Uzak bilgisayarı yeniden başlat…';
  static const String restartConfirm = 'Uzak bilgisayar yeniden başlatılsın mı?';
  static const String restartGo = 'Yeniden başlat';

  /// Sürüm 12 (#158, FO-A10): the second lines of the in-place questions.
  static const String restartConfirmDetail = 'Bağlantı kopar, açılınca yeniden bağlanır.';
  static const String lockConfirm = 'Uzak ekran kilitlensin mi?';
  static const String lockConfirmDetail = 'Sahadaki kişi ekranı kendi şifresiyle açar.';
  static const String lockGo = 'Kilitle';
  static const String blockInput = 'Sahadaki fare ve klavyeyi kilitle';
  static const String record = 'Oturumu kaydet';

  /// Sürüm 12 (#156): the recordings are on this (Controller) computer; the folder opens here.
  static const String openRecordFolder = 'Kayıt klasörünü aç';
  static const String openRecordFolderHint = 'bu bilgisayarda';
  static const String recordFolderOpened = 'Kayıt klasörü açıldı';
  static const String clipboardFiles = 'Pano ve dosya';
  static const String clipboardOpen = 'pano açık';
  static const String clipboardOff = 'pano kapalı';
  static const String typeClipboard = 'Panodaki metni tuşlarla yaz';
  static const String fileCopyPaste = 'Dosya kopyala-yapıştır';
  static const String disableClipboard = 'Panoyu kapat';
  static const String remoteFiles = 'Uzak dosyalara göz at';
  static const String remoteFilesHint = 'sahada kimse yokken';
  static const String session = 'Oturum';
  static const String elevation = 'Yönetici yetkisi iste';
  static const String lockAfterEnd = 'Oturum bitince uzak ekranı kilitle';
  static const String note = 'Oturuma not ekle';
  static const String advanced = 'Gelişmiş';
  static const String advancedSummary = 'terminal, tünel…';
  static const String advancedSummaryCamera = 'terminal, tünel, kamera…';
  static const String terminal = 'Terminal aç';
  /// Sürüm 12 (FO-B4): prototype "Yönetici olarak terminal aç · Windows", red "dikkat".
  static const String terminalAdmin = 'Yönetici olarak terminal aç';
  static const String caution = 'dikkat';
  static const String terminalAdminHint = 'Windows';
  static const String camera = 'Kamerayı görüntüle';
  static const String cameraHint = 'ayrı pencere';
  static const String forceRelay = 'Bu bilgisayara hep aktarmayla bağlan';
  static const String forceRelayHint = 'sonraki bağlantıda';
  static const String forceRelayEverywhere = 'panelden açık';
  static const String tunnel = 'TCP tüneli';
  static const String fingerprint = 'Parmak izini kopyala';
  static const String fingerprintCopied = 'Parmak izi kopyalandı';
  static const String fingerprintNone = 'Parmak izi yok';
  static const String typed = 'Panodaki metin yazıldı';
  /// Sürüm 14 (7a, K188): nothing was typed, so no "yazıldı".
  static const String clipboardEmpty = 'Panoda metin yok';

  // ---- Kamera penceresi (O6 "Kamerayı görüntüle") ----
  static const String cameraWindow = 'Kamera';
  static String cameraN(int n) => 'Kamera $n';
  static const String cameraConnecting = 'Kamera bağlanıyor…';
  static const String cameraNone = 'Kamera bulunamadı';
  static String cameraCount(int n) => '$n kamera';
  /// Sürüm 14 (KG): the camera's rate in the size chip (prototype "1280×720 · 30 fps").
  static String cameraFps(int n) => '$n fps';
  static const String cameraEndTooltip = 'Kamera bağlantısını bitir';
}
