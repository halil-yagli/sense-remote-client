// Sense Remote: texts of the iPhone app (Controller only, #198; prototype block IPHONE).
// Turkish only (YH T2, #59). Texts shared with the desktop app stay in their own files
// (connect.dart, controller.dart, layer_strings.dart).

abstract final class SenseMobileStrings {
  // ---- Sign-in ----
  static const String brandBold = 'Sense';
  static const String brandThin = ' Remote';
  static const String loginLead = 'Sahadaki bilgisayarlara bağlan.';
  static const String login = 'Şirket hesabıyla giriş yap';
  static const String loginNote = 'Yalnız Sense Department çalışanları giriş yapabilir.';
  static const String loginOpening = 'Giriş sayfası açılıyor…';
  // The person confirms their own sign-in in the browser; no one else approves the phone (#48).
  static const String codeTitle = 'Tarayıcıda onayla';
  static const String codeHint = 'Bu kod tarayıcıda görünenle aynı olmalı.';
  static const String codeAfter = 'Onaylayınca liste kendiliğinden açılır.';
  static const String openAgain = 'Giriş sayfasını aç';
  static const String cancelLogin = 'Girişi iptal et';
  static const String giveUp = 'Vazgeç';

  // ---- Tabs ----
  static const String computers = 'Bilgisayarlar';
  static const String settings = 'Ayarlar';

  // ---- Computers ----
  static String onlineOf(int online, int total) => '$online / $total çevrimiçi';
  static String onlineCount(int n) => '$n çevrimiçi';
  static const String loading = 'Liste alınıyor…';
  static const String lastKnown = 'Son bilinen liste';
  static const String searchHint = 'Bilgisayar, proje, yer';
  static const String clear = 'Temizle';
  static String filterAll(int n) => 'Tümü $n';
  static String filterOnline(int n) => 'Çevrimiçi $n';
  static String filterAttention(int n) => 'Dikkat isteyen $n';
  static String busyBy(String who) => 'Meşgul · $who bağlı';
  static const String busy = 'Meşgul';
  static const String off = 'Kapalı';
  static String offSeen(String ago) => 'Kapalı · son görülme $ago';
  static const String errorTitle = 'Panele ulaşılamıyor';
  static const String errorText = 'İnternet bağlantını denetle, sonra yeniden dene.';
  static const String retry = 'Yeniden dene';
  static const String noMatchTitle = 'Eşleşen bilgisayar yok';
  static const String noMatchText = 'Aramayı ya da süzgeci değiştir.';
  static const String emptyTitle = 'Listende bilgisayar yok';
  static const String emptyText = 'Sana proje atanınca liste kendiliğinden dolar.';
  static const String grantsMissing = 'Yetkilerin panelden alınamadı. Bağlanma şimdilik kapalı.';

  // ---- Computer sheet ----
  static String screens(int n) => '$n ekran';
  static const String offTitle = 'Bilgisayar kapalı';
  static String offText(String ago) => 'Son görülme $ago.';
  static const String offTextUnknown = 'Son görülme zamanı bilinmiyor.';
  static String busyText(String who) => '$who bağlı. Bir bilgisayara aynı anda tek kişi bağlanır.';
  static const String busyTextUnknown = 'Başka biri bağlı. Bir bilgisayara aynı anda tek kişi bağlanır.';
  static const String attention = 'Dikkat gerekiyor';
  static const String healthy = 'Sağlıklı';
  static const String noData = 'Sağlık verisi yok';
  static const String noDataText = 'Bu bilgisayardan henüz sağlık verisi gelmedi.';
  static String lastData(String ago) => 'Son veri $ago';
  static const String ghostStart = 'Hayalet modla başla';
  static const String ghostSub = 'Sahadaki ekranlarda bakım perdesi';
  static const String connect = 'Bağlan';
  static const String tryAnyway = 'Yine de dene';
  static const String gone = 'Bu bilgisayar artık listende yok.';
  static const String noRight = 'Bağlanma yetkin panelde kapalı.';

  // ---- Remote session ----
  static const String end = 'Bitir';
  static String stats(String? fps, String? ms) => [if (fps != null) '$fps fps', if (ms != null) '$ms ms'].join(' · ');
  static const String statsNone = 'Bağlantı ölçülüyor';
  static const String weak = 'Bağlantı zayıf';
  static String screen(int n) => 'Ekran $n';
  static const String pad = 'Dokunma yüzeyi';
  static const List<String> padHelp = [
    'Sürükle: imleci taşı · Dokun: tıkla',
    'İki parmak: görüntüyü kaydır, yakınlaştır',
    'Üç parmak: sayfayı kaydır',
  ];
  static const String direct = 'Doğrudan dokunma açık';
  static const List<String> directHelp = [
    'Uzak ekranda dokunduğun yere tıklanır.',
    'Basılı tut: sağ tık',
  ];
  static const String leftClick = 'Sol tık';
  static const String rightClick = 'Sağ tık';
  static const String screensAction = 'Ekranlar';
  static const String keyboard = 'Klavye';
  static const String chat = 'Sohbet';
  static const String hideBar = 'Gizle';
  static const String openBar = 'İşlemleri aç';
  static const String close = 'Kapat';
  static const String keyboardHint = 'Yazdıkların karşı bilgisayara gider.';
  static const String viewOnly = 'Bu bağlantıda fare ve klavye izni yok.';
  static const String viewOnlyChosen = 'Yalnız izle açık. Fare ve klavye gitmez.';

  // ---- Key row ----
  static const String keyCtrl = 'Ctrl';
  static const String keyAlt = 'Alt';
  static const String keyShift = 'Shift';
  static const String keyWin = 'Win';
  static const String keyCmd = 'Cmd';
  static const String keyEsc = 'Esc';
  static const String keyTab = 'Tab';
  static const String keyCtrlAltDel = 'Ctrl+Alt+Del';
  static const String keyLeft = 'Sol ok';
  static const String keyUp = 'Yukarı ok';
  static const String keyRight = 'Sağ ok';
  static const String keyDown = 'Aşağı ok';

  // ---- Screens sheet ----
  static String screensSub(int n) => '$n ekran, sahadaki dizilimle';
  static const String open = 'Açık';
  static const String primary = 'Ana ekran';
  static const String screensLocked = 'Hayalet mod açıkken ekran değiştirilemez. Önce hayalet modu kapat.';

  // ---- Chat sheet ----
  static String chatWith(String name) => '$name · sahadaki kişi';
  static const String me = 'Sen';
  static const String them = 'Sahadaki kişi';
  static const String chatEmpty = 'Henüz mesaj yok.';
  static const String actionFailed = 'İşlem yapılamadı. Yeniden dene.';
  static const String chatGone = 'Bağlantı bitince sohbet silinir.';
  static const String chatHint = 'Mesaj yaz';
  static const String send = 'Gönder';
  // The app has no file viewer, and iOS shows its folder to no other app.
  static const String fileArrived = 'Dosya geldi. Bu sürümde telefonda açılamaz.';
  static const String fileFailed = 'Dosya telefona alınamadı. Bu sürümde telefonda dosya açılamaz.';

  // ---- View and actions sheets ----
  static const String ghost = 'Hayalet mod';
  static const String ghostViewOnly = 'Yalnız izle açıkken hayalet mod açılamaz.';
  static const String touch = 'Dokunma';
  static const String touchDirect = 'Doğrudan';

  // ---- Connection sheet ----
  static const String link = 'Bağlantı';
  static const String linkGood = 'Bağlantı iyi';
  static const String linkDirect = 'Doğrudan yol';
  static const String linkRelay = 'Aktarma yolu';
  static const String path = 'Yol';
  static const String latency = 'Gecikme';
  static const String rate = 'Kare hızı';
  static const String unknown = '—';

  // ---- Reconnecting ----
  static const String reconnectTitle = 'Yeniden bağlanılıyor';
  static const String reconnectAfterBackground =
      'iPhone, uygulama arkadayken bağlantıyı durdurdu. Kaldığın ekrandan devam edeceksin.';
  static const String reconnectText = 'Bağlantı kesildi. Kaldığın ekrandan devam edeceksin.';
  static const String backToList = 'Listeye dön';
  static String backHome(int s) => '$s sn sonra listeye dönülüyor';

  // ---- Settings ----
  static const String account = 'Hesap';
  static const String remote = 'Uzak oturum';
  static const String about = 'Hakkında';
  static const String version = 'Sürüm';
  static const String licenses = 'Açık kaynak lisansları';
  static const String source = 'Kaynak kodu';
  static const String openLink = 'Aç';
  static const String linkFailed = 'Sayfa açılamadı.';
  static const String signOut = 'Çıkış yap';
  static const String signOutQuestion = 'Çıkış yapılsın mı?';
}
