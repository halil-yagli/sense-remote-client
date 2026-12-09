// Sense Remote: texts of the Controller settings page (YH C3; prototype
// `setView2`). Turkish only (YH T2, #59). Category order and keys follow the
// TK9 §4 table (lib/sense/data/option_keys.dart).

abstract final class SenseSettingsStrings {
  // Page header.
  static const String title = 'Ayarlar';
  static const String live = 'değişiklik hemen uygulanır';

  /// "Controller · 14 ayar senin, 6 ayar panelden".
  static String overviewTitle(String role, int mine, int locked) =>
      '$role · $mine ayar senin, $locked ayar panelden';
  static const String overviewBody =
      'Kilitli ayarlar Sense panelinden imzalı gelir; burada görünür ama değişmez. '
      'Oturum içindeki seçimler (kalite, imleç, klavye) uzak oturumun üst çubuğunda; '
      'burada yalnız yeni bağlantıların başlangıcı.';

  // Categories.
  static const String catRole = 'Bu bilgisayarın rolü';
  static const String catConnections = 'Bağlantılar';
  static const String catNew = 'Yeni bağlantılar nasıl başlasın';

  // Sürüm 14 (E5): "macOS izinleri" (prototype `p14MacHTML`).
  static const String catMac = 'macOS izinleri';
  static const String catKeys = 'Kısayol tuşları';
  static String keysSummary(int n) => '$n tuş atanmış · hesabına kaydedilir';
  static const String keysNotAssigned = 'atanmadı';
  static const String keysAssign = 'Ata';
  static const String keysChange = 'Değiştir';
  static const String keysPress = 'Yeni tuş birleşimine bas… (Esc: vazgeç)';
  static const String keysPressChip = 'tuşlara bas…';
  static const String keysNeedModifier = 'En az Ctrl (Mac: Cmd) ya da Alt ile birlikte bas';
  static const String keysNotAllowed = 'Bu tuş atanamaz';
  static const String keysSaved = 'Kaydedildi · hesabına yazıldı';
  static const String keysNotSaved = 'Bu bilgisayara kaydedildi · hesaba yazılamadı';
  static const String keysReset = 'Varsayılana dön';
  static const String keysCancel = 'Vazgeç';
  static const String keysOther = 'başka bir işlem';
  static String keysConflict(String combo, String action) => '$combo tuşu “$action” için kullanılıyor.';
  static String keysForce(String action) => 'Yine de ata · “$action” boşalır';
  static String keysHint(bool mac) =>
      'Tuş birleşimi en az bir değiştirici (${mac ? 'Cmd' : 'Ctrl'} / ${mac ? 'Option' : 'Alt'}) içermeli. Aynı tuş iki işe atanamaz: çakışmada sorulur. “Sık kullanılanlar” kısayolları oturum listesinden atanır.';
  static const String keyFullscreen = 'Tam ekran';
  static const String keyPrevDisplay = 'Önceki ekran';
  static const String keyToolbar = 'Çubuğu gizle / göster';
  static const String keyClose = 'Bağlantıyı bitir';
  static const String keyGhost = 'Hayalet mod';
  static const String macMissing = 'eksik izin var';
  static const String macOptionalMissing = 'isteğe bağlı eksik';
  static const String macAllGranted = 'hepsi verildi';
  static const String macGranted = 'Verildi';
  static const String macNeeded = 'Gerekli';
  static const String macGive = 'İzni ver';
  static const String macScreen = 'Uzak ekranı görmek / göstermek için zorunlu';
  static const String macAccessibility = 'Klavye ve fareyi kullanmak için zorunlu';
  static const String macInput = 'Klavye kısayollarının bağlantıda doğru iletilmesi için (isteğe bağlı)';
  static const String macCamera = 'Görüntülü görüşme için (isteğe bağlı)';
  static const String macMicrophone = 'Görüntülü ve sesli görüşme için (isteğe bağlı)';
  static const String macCameraLabel = 'Kamera';
  static const String macMicrophoneLabel = 'Mikrofon';
  // Sürüm 15 (S15-2, #197; prototype `#mac-eski-izin`): a permission that System Settings shows on
  // but the app reads as missing (macOS kept it for the code before the update). The app cannot
  // tell that from "never given", so every line is true for both.
  static const String macFix = 'Düzelt';
  static const String macRecheck = 'Yeniden denetle';
  static const String macStill = 'Hâlâ eksik';
  static const String macStaleWhy = 'Ayarlarda açık görünüyor olabilir — güncellemeden sonra macOS izni yeniler.';
  static const String macStillWhy =
      'İzin hâlâ geçerli görünmüyor. Ayarlarda açık görünse de macOS yeni sürüme izin vermemiş olabilir.';
  static const String macFixed = 'Düzeldi · izin şimdi geçerli.';
  static const String macGuideTitle = '3 adımda yenile';
  static const String macGuideTitleAgain = 'Adımları sırayla yap';
  static const String macGuideOpen = '· Sistem Ayarları açık';
  static const String macGuideLabel = 'İzni yenileme adımları';

  /// The three steps; `**…**` is bold, `[…]` a key cap.
  static const String macStep1 = "Listede **Sense Remote**'u seç, listenin altındaki [−] ile kaldır.";
  static const String macStep2 = "[+] ile Uygulamalar'dan **Sense Remote**'u yeniden ekle; anahtar açık olsun.";
  static String macStep3(bool screen) =>
      "Sense Remote'u **kapatıp yeniden aç**. ${screen ? 'macOS Ekran kaydını yeni açılışta okur.' : 'Yeniden açılınca izin tekrar okunur.'}";
  static const String macReopen = "Sistem Ayarları'nı yeniden aç";
  static const String macGuideClose = 'Kapat';
  static const String macGuideTip =
      'Anahtarı yalnız kapatıp açmak da işe yarayabilir; en güvenilir yol kaldırıp yeniden eklemektir.';
  static const String macGuideTipAgain =
      "Adımlar tamamsa Sense Remote'u kapatıp açtıktan sonra bir kez daha denetle.";
  static const String macHint =
      'Eksik izin varsa soldaki Ayarlar satırında turuncu / kırmızı nokta görünür. İzinler Sistem Ayarları > Gizlilik ve Güvenlik içinde verilir.';
  static const String catIncoming = 'Gelen dosyalar ve kayıt';
  static const String catSecurity = 'Güvenlik';
  static const String catPerformance = 'Performans';
  static const String catNetwork = 'Ağ ve sunucu';
  static const String catUpdate = 'Güncelleme';

  // Bağlantılar.
  static const String openInTabs = 'Bağlantıları sekmede aç';
  static const String openInTabsHint = 'Kapalıysa her bilgisayar ayrı pencerede.';
  static const String confirmClosingTabs = 'Birden çok sekmeyi kapatmadan önce sor';
  static const String keepAwake = 'Bağlantı sürerken bu bilgisayarı uyanık tut';
  static const String syncClipboard = 'Sekmeler arasında panoyu eşitle';
  static const String askNote = 'Oturum bitince not sor';
  static const String askNoteHint =
      'Bağlantı bitince “ne yaptın?” diye sorulur; not panelin denetim kaydına yazılır.';
  static const String shortcuts = 'Uzak oturumda klavye kısayolları';
  static const String shortcutsHint = 'Ctrl+Alt+Shift+B çubuğu gizler / gösterir, Ctrl+Alt+Shift+Q bağlantıyı bitirir (Mac: Cmd+Option+Shift). Tüm liste oturumda Klavye › Kısayollar.';
  static const String passThrough = 'Kısayolları karşı tarafa ilet';
  static const String sumTabs = 'sekmede aç';
  static const String sumWindows = 'ayrı pencere';
  static const String sumAwake = 'uyanık tut';

  // Yeni bağlantılar.
  static const String viewStyle = 'Uzak ekranı göster';
  static const String viewFit = 'Sığdır';
  static const String viewOriginal = '1:1';
  static const String quality = 'Görüntü kalitesi';
  static const String qualityBest = 'İyi';
  static const String qualityBalanced = 'Dengeli';
  static const String qualityFast = 'Hızlı';
  static const String viewOnly = 'Yalnız izleyerek başla';

  /// Sürüm 14 (#2, 7b): the stock core reads this default only for a computer never connected
  /// before; the text says so instead of promising every connection.
  static const String viewOnlyHint =
      'Yalnız ilk kez bağlandığın bilgisayarlarda uygulanır. Daha önce bağlandığın bilgisayarlarda oturum menüsündeki son seçim geçerlidir.';
  static const String privacy = 'Hayalet modla başla';
  static const String privacyHint = 'Ziyaretçi saatinde bağlanırken.';

  /// U169: this switch follows the person's account (`view.ghost_start`), on every computer.
  static const String privacyAccount = 'Hesabına kayıtlı. Ziyaretçi saatinde bağlanırken.';
  static const String sumViewOnly = 'yalnız izleme';
  static const String sumPrivacy = 'Hayalet mod';

  // Gelen dosyalar ve kayıt.
  static const String incomingDir = 'Sohbetten gelen dosyalar';
  static const String incomingDirHint = 'Seçilen klasöre ulaşılamazsa İndirilenler’e kaydedilir.';
  static const String downloads = 'İndirilenler';
  static const String change = 'Değiştir';
  static const String autoRecord = 'Bağlantıları otomatik kaydet';
  static const String recordDir = 'Kayıt klasörü';

  /// FU-A5: Host role, locked; the value is the panel's `enable-record-session`.
  static const String recordIncoming = 'Gelen bağlantıları kaydet';

  /// #57: recordings never leave this computer.
  static const String recordDirHint = 'Kayıtlar yalnız bu bilgisayarda kalır; panele yüklenmez';
  static const String sumRecordOn = 'kayıt açık';
  static const String sumRecordOff = 'kayıt kapalı';

  // Güvenlik.
  static const String password = 'Kalıcı şifre';
  static const String passwordController = 'Bu bilgisayar yalnız bağlanır; kalıcı şifre gerekmez.';
  static const String acceptConn = 'Bağlantıyı kabul etme';
  static const String acceptConnHost = 'Şifreyle ya da sahadaki kişinin onayıyla';
  static const String acceptConnPassword = 'Yalnız şifreyle';
  static const String acceptConnClick = 'Yalnız sahadaki kişinin onayıyla';

  /// B10: read from the real `approve-mode` ('password', 'click', else both).
  static String acceptConnFor(String mode) => switch (mode) {
        'password' => acceptConnPassword,
        'click' => acceptConnClick,
        _ => acceptConnHost,
      };
  static const String acceptConnNone = 'Kabul etmez · yalnız bağlanır';
  static const String idleDisconnect = 'Hareketsiz bağlantıyı kes';
  static String idleMinutes(int m) => '$m dk sonra';
  static const String lanDiscovery = 'Yerel ağda keşfedilme';
  // Two different settings: this one accepts connections made to the computer's IP + port
  // (`direct-server`); "Ağ ve sunucu › Doğrudan bağlantı" is the relay-less path
  // (`force-always-relay`). The names and the hint keep them apart (golden review, C3).
  static const String directIp = 'IP adresiyle erişim';
  static const String directIpHint =
      'Bu bilgisayara IP ve portla gelen bağlantılar. Ağ ve sunucu’daki doğrudan bağlantıdan ayrıdır.';
  static String directIpPort(String port) => 'Açık · port $port';
  static const String login = 'Giriş';
  static const String loginValue = 'Sense Google hesabı + iki adımlı doğrulama';
  static const String sumSecurity = 'iki adımlı giriş · Sense hesabı';

  // Performans.
  static const String hwcodec = 'Donanım kod çözücüyü kullan';
  static const String hwcodecHint = 'Görüntüyü ekran kartıyla çözer; işlemci rahatlar.';
  static const String hostEncoder = 'Kodlayıcı tercihi';
  static const String directx = 'Ekranı DirectX ile yakala';
  static const String wallpaper = 'Bağlantıda duvar kâğıdını kaldır';
  static const String codecAuto = 'Otomatik';
  static String sumHwcodec(bool on) => 'donanım kod çözücü ${on ? 'açık' : 'kapalı'}';
  static const String sumPanel = 'panelden';

  // Ağ ve sunucu.
  static const String server = 'Bağlantı sunucusu';
  static const String serverSense = 'Sense sunucusu';
  static const String serverPublic = 'Genel sunucu';
  static const String serverHint = 'Genel sunucuya geri düşüş kapalı.';
  static const String panelAddress = 'Panel adresi';
  static const String panelSense = 'Sense paneli';
  static const String panelNone = 'Ayarlı değil';
  static const String proxy = 'Vekil sunucu';
  static const String proxyNone = 'Yok';
  static const String proxySet = 'Ayarlı';
  static const String direct = 'Doğrudan bağlantı (TCP · UDP · IPv6)';
  static const String directRelay = 'Kapalı · hep aktarmalı';
  /// B8: "Genel sunucu" while no Sense server is set.
  static String sumNetwork(bool direct, {bool publicServer = false}) =>
      '${publicServer ? serverPublic : serverSense} · doğrudan bağlantı ${direct ? 'açık' : 'kapalı'}';

  // Güncelleme.
  static const String autoUpdate = 'Otomatik güncelleme';
  static const String autoUpdateController = 'Açık · onayla kurulur';
  static const String autoUpdateHost = 'Açık · bağlantı yokken kurulur';
  static const String autoUpdateHint =
      'Sürümler panelden, imza ve SHA-256 doğrulamasıyla gelir. Yönetici “Hemen” derse onay beklenmeden de kurulur.';
  static const String sumUpdate = 'panelden · otomatik';

  // B9: a setting could not be written.
  static const String saveFailedTitle = 'Kaydedilemedi';
  static const String saveFailedBody = 'Ayar yazılamadı; eski değeri duruyor. Yeniden dene.';

  // Shared values.
  static const String on = 'Açık';
  static const String off = 'Kapalı';
}
