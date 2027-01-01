// Sense Remote (Sürüm 12, #162, #164, #159): text of the connecting cards, the Sense dialog
// pattern that replaces RustDesk's stock boxes, window titles and the screenshot notice.
// Turkish only (YH T2, #59). Prototype: `cstSim` (#164), `.recnote`, stok kart çizimleri.

abstract final class SenseConnectStrings {
  // ---- #164 connecting cards ----
  static const String connectingTitle = 'Bağlanılıyor';
  static const String stepFind = 'Bilgisayar aranıyor';
  static const String stepLink = 'Bağlantı kuruluyor';
  static const String stepImage = 'Görüntü bekleniyor';

  /// The Host asks the person there to accept (stock `wait-remote-accept-nook`).
  static const String stepAccept = 'Karşı tarafın onayı bekleniyor';
  static const String cancel = 'İptal';

  /// The computer's name is not known yet (never the id, #162-8).
  static const String remoteFallback = 'Uzak bilgisayar';

  static const String busyTitle = 'Meşgul';
  static String busyBody(String name) => '$name şu an başka biri tarafından kullanılıyor.';
  static const String busyHint = 'Bir bilgisayara aynı anda tek kişi bağlanır';

  /// Sürüm 12: who (panel `busy_by`) and since when (Host) (prototype `cstSim` busy:
  /// "… şu an Elif K. tarafından kullanılıyor · 12 dk'dır"). Without either, [busyBody].
  static String busyBodyDetail(String name, {String? by, int? minutes}) {
    if (by == null && minutes == null) return busyBody(name);
    final who = by == null
        ? '$name şu an başka bir Sense çalışanı tarafından kullanılıyor'
        : '$name şu an $by tarafından kullanılıyor';
    return minutes == null ? '$who.' : '$who · ${busyFor(minutes)}';
  }

  static String busyFor(int minutes) =>
      minutes < 60 ? "${minutes < 1 ? 1 : minutes} dk'dır" : '${minutes ~/ 60} saattir';
  static const String later = 'Sonra dene';

  static const String offlineTitle = 'Çevrimdışı';
  static const String offlineBody = 'Bilgisayar kapalı ya da internete bağlı değil.';
  static const String notFoundBody = 'Bu kimlikte bir bilgisayar bulunamadı.';

  /// Sürüm 12: the panel's last heartbeat (prototype: "… · son görülme 14:20").
  static String offlineBodySeen(String when) => 'Bilgisayar kapalı ya da internete bağlı değil · son görülme $when';

  /// "14:20" today, "dün 14:20" yesterday, "27.11.2026 14:20" before.
  static String seenAt(DateTime t, DateTime now) {
    String two(int v) => v.toString().padLeft(2, '0');
    final clock = '${two(t.hour)}:${two(t.minute)}';
    final day = DateTime(t.year, t.month, t.day);
    final today = DateTime(now.year, now.month, now.day);
    if (day == today) return clock;
    if (day == DateTime(now.year, now.month, now.day - 1)) return 'dün $clock';
    return '${two(t.day)}.${two(t.month)}.${t.year} $clock';
  }

  static const String passwordTitle = 'Parola gerekiyor';
  static String passwordBody(String name) => '$name bağlantı için parola istiyor.';
  static const String passwordWrongTitle = 'Parola yanlış';
  static String passwordWrongBody(String name) => 'Girdiğin parola $name ile eşleşmedi.';
  static const String passwordWrongLine = 'Parola yanlış. Tekrar dene.';
  static const String passwordHint = 'Parola';

  /// K5: the stock "remember password" stays (off by default); the password never goes to the panel.
  static const String rememberPassword = 'Parolayı bu bilgisayarda hatırla';
  static const String rememberPasswordPhone = 'Parolayı bu telefonda hatırla';
  static const String connect = 'Bağlan';
  static const String giveUp = 'Vazgeç';

  static const String otpTitle = '2 adımlı kod';
  static const String otpBody = 'Kimlik doğrulama uygulamandaki 6 haneli kodu gir.';
  static const String otpWrongLine = 'Kod yanlış. Tekrar dene.';
  static const String otpHint = '000 000';
  static const String trustDevice = 'Bu bilgisayara güven';
  static const String verify = 'Doğrula';

  static const String deniedTitle = 'İzin reddedildi';
  static const String deniedBody = 'Karşı taraf bağlantıyı reddetti.';
  static const String noPermissionTitle = 'Yetkin yok';
  static const String noPermissionBody = 'Bu bilgisayara bu türde bağlanma yetkin yok. Panelden yetki iste.';
  // Sürüm 15 (#200, #201): the remote computer's own permission for this kind of window is off
  // (its panel policy; Host answer "No permission of …"). [permission] is the panel's label of
  // that permission, word for word (panel `policy/tr.ts`): Terminal, Tünel, Dosya aktarımı, Kamera.
  static String noPermissionPolicyBody(String name, String permission) =>
      '$name için "$permission" izni kapalı. Panelde bu bilgisayarın "$permission" iznini açtır.';
  static const String permTerminal = 'Terminal';
  static const String permTunnel = 'Tünel';
  static const String permFile = 'Dosya aktarımı';
  static const String permCamera = 'Kamera';
  // Sürüm 14 (GUV-Ç K-1, G2): `sense_refused {"neden": …}`. [local] = this Controller's own gate.
  static (String, String) refused(String code, {required bool local, required String name}) {
    if (local) {
      switch (code) {
        case 'signed_out':
          return ('Giriş gerekiyor', 'Bağlanmak için önce Sense hesabınla giriş yap.');
        case 'grants_expired':
          return ('Yetkilerin yenilenemedi',
              'Panel yetkinin süresi doldu ve yenilenemedi. İnternet bağlantını kontrol edip yeniden dene.');
        case 'grants_invalid':
          return ('Yetkiler okunamadı', 'Panel yetkin okunamadı. Çıkış yapıp Sense hesabınla yeniden gir.');
        case 'no_permission':
          return ('Bağlanma yetkin yok', 'Panelde bağlanma yetkin açık değil. Yöneticinden iste.');
        case 'not_controller':
          return ('Bu bilgisayar bağlanamaz', 'Bu bilgisayar yalnız gelen bağlantı için kurulmuş.');
        case 'no_role':
        case 'role_unreadable':
          return ('Bu bilgisayar kurulmamış', 'Bağlanmak için önce Sense Remote kurulumunu tamamla.');
      }
      return ('Bağlantı açılamadı', 'Bu bilgisayarın güvenlik kuralı bağlantıyı açmadı.');
    }
    switch (code) {
      case 'no_role':
      case 'role_unreadable':
        return ('Uzak bilgisayar kurulmamış', '$name Sense Remote ile kurulmamış; bağlantı kabul etmiyor.');
      case 'not_host':
        return ('Bağlantı almıyor', '$name yalnız giden bağlantı için kurulmuş.');
      case 'no_envelope':
        return ('Panel onayı bekleniyor', '$name panelden henüz yetki almadı; o gelene kadar bağlantı kabul etmez.');
      case 'envelope_unreadable':
        return ('Panel onayı okunamadı', '$name panel yetkisini okuyamadı. Biraz sonra yeniden dene.');
      case 'actor_missing':
        return ('Kimliğin doğrulanamadı',
            'Bağlantı isteğinde panel yetkin yoktu. Uygulamayı güncelleyip Sense hesabınla yeniden gir.');
      case 'actor_invalid':
        return ('Yetkin değişti',
            'Paneldeki yetkin değişti ya da süresi doldu. Yeniden dene; sürerse Sense hesabınla yeniden gir.');
      case 'actor_no_connect':
        return ('Bağlanma yetkin yok', 'Panelde bu bilgisayara bağlanma yetkin açık değil. Yöneticinden iste.');
    }
    return ('Bağlantı reddedildi', '$name bağlantıyı güvenlik kuralı nedeniyle reddetti.');
  }

  static String refusedCode(String code) => 'Kod: $code';
  static const String timeoutTitle = 'Zaman aşımı';
  static String timeoutBody(String name) => '$name zamanında yanıt vermedi.';
  static const String networkTitle = 'Ağ hatası';
  static const String networkBody = 'Bağlantı sunucusuna ulaşılamadı. İnternet bağlantını kontrol et.';
  static const String failedTitle = 'Bağlanılamadı';
  static const String failedBody = 'Bağlantı kurulurken yarıda kesildi.';

  // S21 (IA-1): errors that had no card (they opened under "Bağlanılıyor").
  static const String securityTitle = 'Güvenli bağlantı kurulamadı';

  /// The Turkish sentence of a core error, or null (then RustDesk's own text is shown).
  static String? errorBody(String text) {
    final t = text.toLowerCase();
    if (t.contains('try 1 minute later')) return 'Çok sayıda yanlış deneme yapıldı. Bir dakika sonra yeniden dene.';
    if (t.contains('too many wrong attempts')) {
      return 'Çok fazla yanlış deneme yapıldı. Uzak bilgisayar şimdilik bağlantı kabul etmiyor.';
    }
    if (t == 'no displays') return 'Uzak bilgisayarda açık ekran bulunamadı.';
    if (t == 'no cameras') return 'Uzak bilgisayarda kamera bulunamadı.';
    if (t.contains('turns on privacy mode')) {
      return 'Uzak bilgisayar başka bir bağlantıda hayalet modda. Biraz sonra yeniden dene.';
    }
    if (t.contains('no active console user')) {
      return 'Uzak bilgisayarda oturum açık değil. Önce ekranına bağlanıp oturum aç.';
    }
    if (t.contains('only in the installed version')) {
      return 'Bu bağlantı yalnız uygulamanın kurulu olduğu bilgisayarlarda çalışır.';
    }
    return null;
  }

  /// RustDesk retries some errors by itself; the card says when.
  static String retryIn(int seconds) => '$seconds sn sonra yeniden denenecek';
  static const String retry = 'Yeniden dene';
  static const String close = 'Kapat';

  /// What the window connects for (only the connecting card says it).
  static const String kindFile = 'Uzak dosyalar';
  static const String kindTerminal = 'Terminal';
  static const String kindTunnel = 'TCP tünel';
  static const String kindCamera = 'Kamera';

  // ---- Window titles (ST 16): Turkish, without the computer's id ----
  static const String windowRemote = 'Uzak masaüstü';
  static const String windowFiles = 'Uzak dosyalar';
  static const String windowCamera = 'Kamera';
  static const String windowTunnel = 'TCP tünel';
  static const String windowTerminal = 'Terminal';
  static String windowTitle(String what, String app) => '$what · $app';

  // ---- Stock boxes in the Sense dialog pattern (ST 6, 14, 17, 18) ----
  static const String ok = 'Tamam';
  static const String wait = 'Bekle';
  static const String uacTitle = 'Yönetici onayı bekleniyor';
  static const String uacBody =
      'Uzak bilgisayarda yönetici onayı (UAC) penceresi açık. Sahadaki kişi onaylayana kadar fare ve klavye çalışmayabilir.';
  static const String waitUacTitle = 'Onay bekleniyor';
  static const String waitUacBody = 'Uzak bilgisayarda yönetici onayı isteniyor. Sahadaki kişinin onaylaması bekleniyor.';
  static const String elevatedTitle = 'Yönetici penceresi önde';
  static const String elevatedBody =
      'Uzak bilgisayarda yönetici yetkisiyle çalışan bir pencere önde. Fare ve klavye o pencereye ulaşmayabilir.';
  static const String elevationTip = 'Yetki yükseltirsen bu pencerelere de erişebilirsin.';
  static const String requestElevation = 'Yetki yükselt';
  static const String elevationErrorTitle = 'Yetki yükseltilemedi';
  static const String elevationNoPermission = 'Bu bilgisayarda yetki yükseltme iznin yok.';
  static const String waitAcceptTitle = 'Onay bekleniyor';
  static const String waitAcceptBody = 'Karşı tarafın bağlantıyı kabul etmesi bekleniyor…';

  static const String closeTabsTitle = 'Bütün bağlantılar kapatılsın mı?';
  static String closeTabsBody(int n) => 'Bu pencerede $n bağlantı açık; hepsi kapanır.';
  static const String closeTabsAskAgain = 'Birden çok sekme kapanırken yine sor';
  static const String closeAll = 'Hepsini kapat';

  static const String relayTitle = 'Bağlantı koptu';
  static const String relayBody = 'Doğrudan bağlantı kurulamadı. Aktarma sunucusu üzerinden bağlanmayı deneyebilirsin.';
  static const String viaRelay = 'Aktarmayla bağlan';

  static const String privacyTitle = 'Hayalet mod açılamadı';
  static const String privacyMore = 'Ayrıntı';

  static const String sessionsTitle = 'Hangi Windows oturumuna bağlanılsın?';
  static const String sessionsBody = 'Uzak bilgisayarda birden çok Windows oturumu açık.';

  static const String printerTitle = 'Uzaktan yazdırma isteği';
  static const String printerBody = 'Uzak bilgisayar bu bilgisayarın yazıcısına bir belge göndermek istiyor.';
  static const String printerDefault = 'Varsayılan yazıcı';
  static const String printerSave = 'Seçimimi kaydet';
  static const String printerDontAsk = 'Bir daha sorma, gelen işi doğrudan yazdır';
  static const String print = 'Yazdır';

  // ---- #159 screenshot ----
  static const String screenshotSaved = 'Bu bilgisayara kaydedildi';
  static const String openFolder = 'Klasörü aç';
  static String screenshotFailed(String why) => 'Ekran görüntüsü kaydedilemedi · $why';
  static const String screenshotNoFolder = 'İndirilenler klasörü bulunamadı';
  static const String screenshotNoImage = 'görüntü alınamadı';
  static const String screenshotWriteFailed = 'dosya yazılamadı';
  static const String screenshotFallbackName = 'bilgisayar';
}
