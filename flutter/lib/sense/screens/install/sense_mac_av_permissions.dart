// Sense Remote (Mac, YH K6 / Sürüm 14 MK): the camera and microphone permissions of macOS for
// the video call. Unlike the three permissions of sense_mac_permissions.dart they are optional
// (the setup can go on without them; the call then shows "izin yok", O11) and they have four
// states: macOS shows its own prompt once (`undetermined`), after a refusal only System
// Settings can change it (`denied`), an administrator can forbid it (`restricted`). Nothing here
// runs on Windows.

import 'package:flutter/foundation.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../models/platform_model.dart';
import 'sense_install_strings.dart';

/// The two optional permissions, in the order they are shown.
enum SenseMacAv {
  camera('camera', 'Privacy_Camera'),
  microphone('microphone', 'Privacy_Microphone');

  const SenseMacAv(this.kind, this.pane);

  /// `kind` of `main_sense_mac_av_permission` / `main_sense_mac_av_request` (src/flutter_ffi.rs);
  /// it is also the text key `perm-<kind>` / `perm-<kind>-desc`.
  final String kind;
  final String pane;

  /// The pane of System Settings > Privacy & Security for this permission.
  String get settingsUrl =>
      'x-apple.systempreferences:com.apple.preference.security?$pane';

  /// Name as macOS shows it ("Kamera").
  String get label => senseInstallText('perm-$kind');
}

/// Answer of `main_sense_mac_av_permission`; anything else (the native side not ready yet)
/// is `unknown` and handled like `undetermined`.
enum SenseMacAvState {
  granted,
  denied,
  undetermined,
  restricted,
  unknown;

  static SenseMacAvState parse(String answer) {
    for (final state in values) {
      if (state.name == answer) return state;
    }
    return unknown;
  }

  /// Only System Settings can change it now (a refusal or an administrator rule).
  bool get blocked => this == denied || this == restricted;
}

/// State of the two permissions, read without a system prompt.
class SenseMacAvPermissions {
  const SenseMacAvPermissions({
    this.camera = SenseMacAvState.unknown,
    this.microphone = SenseMacAvState.unknown,
  });

  final SenseMacAvState camera;
  final SenseMacAvState microphone;

  SenseMacAvState state(SenseMacAv permission) =>
      permission == SenseMacAv.camera ? camera : microphone;

  bool get allGranted =>
      camera == SenseMacAvState.granted && microphone == SenseMacAvState.granted;

  bool sameAs(SenseMacAvPermissions other) =>
      camera == other.camera && microphone == other.microphone;
}

/// System side of the permissions; tests pass a fake.
abstract class SenseMacAvSystem {
  /// Current state, read without a system prompt.
  SenseMacAvPermissions read();

  /// Shows the macOS prompt (only works while `undetermined`); "" when asked.
  Future<String> request(SenseMacAv permission);

  /// Opens the pane of System Settings.
  Future<void> openSettings(SenseMacAv permission);
}

/// The one binding to the native side (`mac_perm.rs`).
class SenseMacAvBind implements SenseMacAvSystem {
  const SenseMacAvBind();

  @override
  SenseMacAvPermissions read() => SenseMacAvPermissions(
        camera: SenseMacAvState.parse(
            bind.mainSenseMacAvPermission(kind: SenseMacAv.camera.kind)),
        microphone: SenseMacAvState.parse(
            bind.mainSenseMacAvPermission(kind: SenseMacAv.microphone.kind)),
      );

  @override
  Future<String> request(SenseMacAv permission) =>
      bind.mainSenseMacAvRequest(kind: permission.kind);

  @override
  Future<void> openSettings(SenseMacAv permission) async {
    try {
      await launchUrl(Uri.parse(permission.settingsUrl),
          mode: LaunchMode.externalApplication);
    } catch (_) {
      debugPrint('Sense Remote: failed to open System Settings');
    }
  }
}
