// Sense Remote: words of the video call (YH O11, H3, H4, O10 Sürüm 14; prototype P14
// "Görüntülü görüşme"; Sürüm 15 #196 `#kamera-sohbet` A: the pictures in the chat). Turkish only (T2, #59). No screen sharing anywhere (#195).

abstract final class SenseCallStrings {
  // Ring card (`.p14ring`): who calls whom.
  static const String video = 'görüntülü';
  static const String voice = 'sesli';
  static String calling(String who) => '$who aranıyor…';
  static String callingLine(String kind, int seconds) => '$kind arama · cevap bekleniyor · $seconds sn';
  static String incoming(String who, String kind) => '$who $kind arıyor';
  static String incomingLine({required bool video, required int seconds}) =>
      '${video ? 'Kabul edersen kamera ve mikrofon açılır' : 'Karşı taraf kamera kullanamıyor · yalnız ses'} · $seconds sn';
  static const String cancel = 'İptal';
  static const String accept = 'Kabul et';
  static const String reject = 'Reddet';
  static const String noAnswer = 'Cevap yok';
  static String noAnswerLine(String who) => '$who 30 sn içinde cevap vermedi · sohbete tek satır düştü';
  static const String declined = 'Arama reddedildi';
  static String declinedLine(String who) => '$who aramayı kabul etmedi';
  static const String close = 'Kapat';
  static const String again = 'Tekrar ara';

  // Lines the chat keeps (V3; deleted with the chat at the end, #56).
  static String noteNoAnswer(String clock) => 'Cevap yok · $clock';
  static String noteMissed(String clock) => 'Cevapsız arama · $clock';
  static String noteEnded(String mmss) => 'Görüşme bitti · $mmss';

  // The stage in the chat (`.ks-stage`, `.ks-self`).
  static const String me = 'Sen';
  static const String muted = 'sessiz';
  static const String selfLocked = 'Kameran açıkken bu görüntü gizlenemez';
  static const String widen = 'Görüntüyü büyüt';
  static const String narrow = 'Görüntüyü küçült';

  // Header of the chat during a call (`.ks-live`).
  static const String ringingIn = 'Gelen arama';

  // Call card at the icon (`.ks-mini`): the chat made small during a video call.
  static const String miniCard = 'Görüşme kartı';
  static const String openChat = 'Sohbeti aç';

  // `.ks-warnline`: this side's camera has no permission.
  static const String deniedWarn = 'Kameran açılamadı: sistem ayarlarında kamera izni kapalı';
  static const String openSettings = 'Ayarları aç';

  // What a tile shows instead of a picture (G-B4).
  static const String camOff = 'Kamera kapalı';
  static const String noCam = 'Kamera yok';
  static const String noCamLine = 'Bu bilgisayarda kamera bulunamadı';
  static const String denied = 'Kamera izni yok';
  static const String deniedLine = 'Sistem ayarlarından kamera iznini ver';
  static const String busy = 'Kamera kullanımda';
  static const String busyLine = 'Başka bir uygulama kamerayı kullanıyor';
  static const String blocked = 'Kamera yetkisi kapalı';
  static const String blockedLine = 'Panelden açılır';
  static const String paused = 'Bağlantı için durduruldu';
  static const String pausedLine = 'Bağlantı zayıf · görüntü bekliyor';
  // Sürüm 16 (#205): this side's own camera is held for the link (`me: paused`): it stays
  // open but nothing is sent.
  static const String pausedOwnLine = 'Bağlantı zayıf · görüntün gönderilmiyor';
  static const String old = 'Sesli arama';
  static const String oldLine = 'Karşı taraf eski sürüm';

  // Button row under the stage (`.ks-ctl`).
  static const String micOn = 'Mikrofonu kapat';
  static const String micOffTip = 'Mikrofonu aç';
  static const String micMenu = 'Mikrofon ve ses çıkışı seç';
  static const String camOnTip = 'Kamerayı kapat';
  static const String camOffTip = 'Kamerayı aç';
  static const String camMenu = 'Kamera seç';
  static const String stDenied = 'izin yok';
  static const String stBlocked = 'yetki yok';
  static const String stBusy = 'kullanımda';
  static const String stVoiceOnly = 'yalnız sesli';
  static const String end = 'Bitir';
  static const String endCall = 'Aramayı bitir';
  static const String camsHeader = 'Kameralar · bu bilgisayara bağlı';
  static const String camOffItem = 'Kamerayı kapat';
  static const String defaultCam = 'Varsayılan kamera';

  // Host (G-D2): gizlenemeyen gösterge.
  static const String camOnHost = 'Kameran açık';
  static const String camOffHost = 'Kameran kapalı';
  static const String seesYou = 'Sense Department seni görüyor';
  static const String micAlsoOn = 'mikrofon açık';
  static const String notSeen = 'Karşı taraf kameranı görmüyor';
  static const String blockedHost = 'Panelde kamera yetkisi kapalı · kameran gönderilmez';
  static const String turnOff = 'Kamerayı kapat';

  // Hayalet mod (G-C3): the Host does not see the Controller, sound goes on.
  static const String ghostPeer = 'Hayalet mod açık';
  static const String ghostPeerLine = 'Görüntü gösterilmez · ses sürer';

  // "Kamerayı görüntüle" while a video call runs (G-C2).
  static const String viewCameraInCall = 'Görüntülü arama sürüyor';

  // System notification of an incoming call (G-A4, O10 düzeni).
  static String noticeTitle(String computer) => '$computer · arama';
}
