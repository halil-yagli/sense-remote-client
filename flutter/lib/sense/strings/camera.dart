// Sense Remote (Sürüm 14, KG, O22): text of the camera view. Turkish only (YH T2, #59).
// Prototype: "Kamerayı görüntüle" (`camRender`, `.cvw`, `.cchip`, `.cbar`, P14CS states).

abstract final class SenseCameraStrings {
  /// Chip at the top left of the picture: "Kamera görünümü · Sergi odası kamerası".
  static String viewChip(String camera) => 'Kamera görünümü · $camera';

  /// Prototype `.cbar small`.
  static const String hint = 'Karşı bilgisayarın kamerası · kamera yetkisi panelden açık';

  /// Y4 (prototype `noauth`): the same line when the permission is off.
  static const String hintNoAuth = 'Karşı bilgisayarın kamerası · kamera yetkisi panelden kapalı';
  static const String takePicture = 'Görüntü al';
  static const String takePictureTooltip = 'Kamera görüntüsünü İndirilenler klasörüne kaydet';
  static const String backToScreen = 'Ekrana dön';
  static const String backToScreenTooltip = 'Kamera görünümünü kapat, uzak ekrana dön';
  static const String retry = 'Yeniden dene';

  // ---- states over the picture (prototype P14CS) ----
  static const String noAuthTitle = 'Kamera yetkisi kapalı';
  static const String noAuthBody =
      'Bu bilgisayarda kamera yetkisi panelden kapalı. Panel › Bilgisayar ayrıntısı › Yetkiler › Kamera.';
  static const String noCameraTitle = 'Kamera bulunamadı';
  static const String noCameraBody = 'Bu bilgisayara bağlı kamera yok ya da sürücü kapalı.';
  static const String busyTitle = 'Kamera başka uygulamada';
  static const String busyBody =
      'Karşı bilgisayarda başka bir uygulama kamerayı kullanıyor. O kapanınca otomatik açılır.';

  /// GÖR-B `cam_denied`: the other computer's system permission (not in P14CS; title from P14M
  /// `perm`). Öneri uygulandı (Halil'in 2026-12-07 talimatıyla).
  static const String deniedTitle = 'Kamera izni yok';
  static const String deniedBody =
      'Karşı bilgisayarda kamera izni sistem ayarlarından kapalı. İzin o bilgisayarda verilince yeniden dene.';
}
