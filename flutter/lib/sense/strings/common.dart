// Sense Remote: words shared by the component library and every screen (YH T2:
// Turkish only, #59). Screen-specific text lives in its own strings/<akış>.dart.

abstract final class SenseCommonStrings {
  /// App name (YH T2: always "Sense Remote").
  static const String appName = 'Sense Remote';

  // Popup header (T7, onaylı popup tasarımı).
  static const String close = 'Kapat';
  static const String minimize = 'Küçült';
  static const String expand = 'Aç';

  /// Sürüm 13 (#180): "×" of every card, popup and notice (prototype `.nx` title).
  static const String closeToLogo = 'Kapat (sol üstteki logoya küçülür) · Esc';

  /// Sürüm 13 (#180): the logo while a closed warning waits there (click opens it again).
  static const String reopenFromLogo = 'Kapatılan kartı yeniden aç';

  // In-place second step (T7).
  static const String cancel = 'Vazgeç';

  // Drop-down list (T7, #43).
  static const String choose = 'Seç';

  // Common buttons and states.
  static const String copy = 'Kopyala';
  static const String copied = 'Kopyalandı';
  static const String saved = 'Kaydedildi';
  static const String retry = 'Yeniden dene';
  static const String unreadable = 'okunamadı';

  /// Sürüm 14: the panel answered with a page or a server error instead of data (never the raw error).
  static const String panelUnreachable = 'Panele şu an ulaşılamıyor. Birazdan tekrar deneyin.';

  /// Locked switch / option (T7).
  static const String managedByPanel = 'Panelden yönetilir';

  // Splash (T8).
  static const String splashOpening = 'Sense Remote açılıyor';

  /// After an update: "Sürüm N kuruluyor · Sense Remote yeniden açılıyor".
  static String splashUpdating(int version) =>
      'Sürüm $version kuruluyor · Sense Remote yeniden açılıyor';

  /// After a role change (A2c, prototype `splash(...)`).
  static const String splashRoleChange =
      'Rol uygulanıyor · Sense Remote yeni rolle açılıyor';
}
