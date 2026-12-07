// Sense Remote: words of the video call (YH O11, H3, H4, O10 Sürüm 14; prototype P14
// "Görüntülü görüşme"). Turkish only (T2, #59). No screen sharing anywhere (#195).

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

  // Tiles (`.cv`).
  static const String me = 'Sen';
  static const String muted = 'sessiz';
  static const String minimize = 'En küçük boyuta indir';
  static const String expand = 'Genişlet';
  static const String hide = 'Gizle · görüşme sürer';
  static const String hideLocked = 'Kamera açıkken kutular gizlenemez: karşı taraf seni görüyor';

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
  static const String old = 'Sesli arama';
  static const String oldLine = 'Karşı taraf eski sürüm';

  // Strip under the large tile (`.strip`).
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
  static const String camsHeader = 'Kameralar · bu bilgisayara bağlı';
  static const String camOffItem = 'Kamerayı kapat';
  static const String defaultCam = 'Varsayılan kamera';

  // Chat popup during a video call (`.p14hint`).
  static const String hint = 'Kamera kutuları uzak ekranın üstünde · sürükleyerek taşı';
  static const String showTiles = 'Kutuları göster';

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
