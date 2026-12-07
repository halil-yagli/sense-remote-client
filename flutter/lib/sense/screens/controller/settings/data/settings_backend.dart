// Sense Remote: where the Controller settings (YH C3) read and write. Every
// row is a real core option (TK9 §4; #2, #66): the bridge below calls the
// same functions the stock settings page used, with the same stores and the
// same yes/no encoding, so a switch here changes the setting the core reads.
// Tests replace the whole backend with a fake and check key, store and value.
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';

import '../../../../../common.dart' show option2bool, bool2option, defaultOptionNo;
import '../../../../../models/platform_model.dart';
import '../../../../../common/widgets/keyboard_shortcuts/shortcut_constants.dart' show kShortcutLocalConfigKey;
import '../../../../../models/shortcut_model.dart';
import '../../../../data/option_keys.dart';
import '../../../session/data/account_view_prefs.dart';
import '../../sense_home_strings.dart' show SenseHomeRole, senseHomeRoleFrom;
import 'incoming.dart';

abstract class SenseSettingsBackend {
  /// Raw value of [key] in [store].
  String read(String key, SenseOptionStore store);
  Future<void> write(String key, SenseOptionStore store, String value);

  /// Yes/no value, decoded like the core does (`option2bool`; new-connection
  /// defaults are "Y" = on).
  bool readBool(String key, SenseOptionStore store);
  Future<void> writeBool(String key, SenseOptionStore store, bool value);

  /// Keyboard shortcuts live in one JSON (`keyboard-shortcuts`); ShortcutModel
  /// owns it.
  bool shortcutsEnabled();
  Future<void> setShortcutsEnabled(bool value);
  bool shortcutsPassThrough();
  Future<void> setShortcutsPassThrough(bool value);

  /// Folder the recordings go to (the core's answer, default included).
  String recordDir();

  /// Chat files folder (D3d1 bridge, see incoming.dart).
  SenseIncomingDirSource get incoming;

  /// System folder picker; null when cancelled.
  Future<String?> pickDirectory(String initial);

  /// "Panelden yönetilir" (D3e bridge through option_keys.dart).
  bool locked(String key) => senseOptionLocked(key);

  SenseHomeRole role();

  /// Called after a value was written (e.g. probe the hardware codec).
  void afterWrite(String key, String value) {}

  /// U169: the account's "Hayalet modla başla" (`view.ghost_start`, preference store of the
  /// core). `(supported, value)`: [supported] is false when nothing is kept for the account
  /// (signed out, old core); [value] is null when the account has not set it yet.
  Future<(bool, bool?)> ghostStartAccount() async => (false, null);

  /// Keeps the choice in the account; false when it could not be stored.
  Future<bool> setGhostStartAccount(bool value) async => false;

  /// Sürüm 14 (#2, 7b): the account's "Görüntü kalitesi" and "Uzak ekranı göster" (`view.quality`,
  /// `view.scale`); null when nothing is kept for the account (signed out, old core). A session
  /// applies these over the local defaults, so the settings read and write them too.
  Future<SenseAccountView?> accountView() async => null;

  /// Keeps the quality mode (`best` | `balanced` | `low`) in the account; false when not stored.
  Future<bool> setAccountQuality(String mode) async => false;

  /// Keeps the scaling (`adaptive` | `original`) in the account; false when not stored.
  Future<bool> setAccountScale(String viewStyle) async => false;

  /// The key bindings of this computer (Sürüm 14, #169).
  List<Map<String, dynamic>> bindings() => const [];

  /// Keeps the key bindings on this computer and in the account; false when the account
  /// could not store them (they still apply here).
  Future<bool> setBindings(List<Map<String, dynamic>> bindings) async => false;
}

class SenseSettingsBridge extends SenseSettingsBackend {
  SenseSettingsBridge({SenseIncomingDirSource? incoming})
      : incoming = incoming ?? SenseIncomingDirBridge();

  @override
  final SenseIncomingDirSource incoming;

  @override
  String read(String key, SenseOptionStore store) {
    switch (store) {
      case SenseOptionStore.main:
        return bind.mainGetOptionSync(key: key);
      case SenseOptionStore.local:
        return bind.mainGetLocalOption(key: key);
      case SenseOptionStore.userDefault:
        return bind.mainGetUserDefaultOption(key: key);
      case SenseOptionStore.sense:
      case SenseOptionStore.none:
        return '';
    }
  }

  @override
  Future<void> write(String key, SenseOptionStore store, String value) async {
    switch (store) {
      case SenseOptionStore.main:
        await bind.mainSetOption(key: key, value: value);
        break;
      case SenseOptionStore.local:
        await bind.mainSetLocalOption(key: key, value: value);
        break;
      case SenseOptionStore.userDefault:
        await bind.mainSetUserDefaultOption(key: key, value: value);
        break;
      case SenseOptionStore.sense:
      case SenseOptionStore.none:
        return;
    }
    afterWrite(key, value);
  }

  @override
  bool readBool(String key, SenseOptionStore store) {
    final raw = read(key, store);
    // New-connection defaults ("Other Default Options"): only "Y" is on.
    if (store == SenseOptionStore.userDefault) return raw == 'Y';
    return option2bool(key, raw);
  }

  @override
  Future<void> writeBool(String key, SenseOptionStore store, bool value) {
    final raw = store == SenseOptionStore.userDefault
        ? (value ? 'Y' : defaultOptionNo as String)
        : bool2option(key, value);
    return write(key, store, raw);
  }

  @override
  Future<(bool, bool?)> ghostStartAccount() async {
    try {
      final v = jsonDecode(await bind.mainSensePrefsGet(os: 'any'));
      if (v is! Map || v['error'] != null || v['entries'] is! List) return (false, null);
      for (final e in v['entries'] as List) {
        if (e is Map && e['key'] == 'view.ghost_start') {
          final x = e['value'];
          return (true, x is bool ? x : null);
        }
      }
      return (true, null);
    } catch (_) {
      return (false, null);
    }
  }

  @override
  Future<bool> setGhostStartAccount(bool value) async {
    try {
      final r = await bind.mainSensePrefsSet(
          json: jsonEncode({'entries': [{'os': 'any', 'key': 'view.ghost_start', 'value': value}]}));
      return r.isEmpty;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<SenseAccountView?> accountView() => const SenseAccountViewPrefs().read();

  @override
  Future<bool> setAccountQuality(String mode) => const SenseAccountViewPrefs().writeQuality(mode);

  @override
  Future<bool> setAccountScale(String viewStyle) => const SenseAccountViewPrefs().writeScale(viewStyle);

  @override
  List<Map<String, dynamic>> bindings() => ShortcutModel.readBindings();

  @override
  Future<bool> setBindings(List<Map<String, dynamic>> bindings) async {
    final merged = SenseAccountViewPrefs.mergeBindings(
        bind.mainGetLocalOption(key: kShortcutLocalConfigKey), bindings);
    if (merged != null) {
      await bind.mainSetLocalOption(key: kShortcutLocalConfigKey, value: merged);
      bind.mainReloadKeyboardShortcuts();
    }
    return const SenseAccountViewPrefs().writeBindings(bindings);
  }

  @override
  bool shortcutsEnabled() => ShortcutModel.isEnabled();

  @override
  Future<void> setShortcutsEnabled(bool value) => ShortcutModel.setEnabled(value);

  @override
  bool shortcutsPassThrough() => ShortcutModel.isPassThrough();

  @override
  Future<void> setShortcutsPassThrough(bool value) => ShortcutModel.setPassThrough(value);

  @override
  String recordDir() => bind.mainVideoSaveDirectory(root: false);

  @override
  Future<String?> pickDirectory(String initial) async {
    String? start;
    try {
      if (initial.isNotEmpty && await Directory(initial).exists()) start = initial;
    } catch (_) {}
    return FilePicker.platform.getDirectoryPath(initialDirectory: start);
  }

  @override
  SenseHomeRole role() => senseHomeRoleFrom(
      incomingOnly: bind.isIncomingOnly(),
      outgoingOnly: bind.isOutgoingOnly(),
      settingsDisabled: bind.isDisableSettings());

  @override
  void afterWrite(String key, String value) {
    // Same as the stock page: turning the hardware codec on probes it.
    if (key == SenseOptionKeys.hwcodec.key && value != 'N') bind.mainCheckHwcodec();
  }
}
