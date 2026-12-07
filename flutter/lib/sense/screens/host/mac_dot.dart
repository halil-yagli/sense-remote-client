// Sense Remote (Sürüm 14, E5; prototype "Mac izin noktası"): when macOS permissions are missing the
// menu shows a dot — red when the screen or the keyboard and mouse cannot be used (Ekran Kaydı,
// Erişilebilirlik), orange when only something optional is missing (Giriş İzleme, Kamera,
// Mikrofon) — next to "Bu bilgisayar" (Host) and "Ayarlar" (Controller), and the Controller
// settings list each permission with a button that opens its pane ("macOS izinleri").
//
// Camera and microphone come from the core (`main_sense_mac_av_permission`); an answer that cannot
// be read is no warning (nothing made up). Nothing here runs on Windows (callers mount it on macOS).
import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../models/platform_model.dart';
import '../../tokens/sense_tokens.dart';
import '../controller/sense_home_strings.dart';
import 'sense_home_mac.dart';

/// Camera and microphone: the answers of `main_sense_mac_av_permission` (`granted`, `denied`,
/// `undetermined`, `restricted`); null = could not be read.
class SenseMacAv {
  const SenseMacAv({this.camera, this.microphone});

  final String? camera;
  final String? microphone;

  static const unknown = SenseMacAv();

  /// `granted` and an unreadable answer are not missing; everything else is.
  static bool missing(String? state) => state != null && state != 'granted';

  bool get cameraMissing => missing(camera);
  bool get microphoneMissing => missing(microphone);

  /// "granted" | "denied" | … from the bridge's text (a bare word or `{"state": …}`); null for the
  /// placeholder and anything unreadable.
  static String? parse(String raw) {
    const known = {'granted', 'denied', 'undetermined', 'restricted'};
    final t = raw.trim();
    if (known.contains(t)) return t;
    try {
      final v = jsonDecode(t);
      if (v is Map && v['state'] is String && known.contains(v['state'])) return v['state'] as String;
      if (v is String && known.contains(v)) return v;
    } catch (_) {}
    return null;
  }

  bool sameAs(SenseMacAv o) => camera == o.camera && microphone == o.microphone;
}

/// System side of camera and microphone; tests pass a fake.
abstract class SenseMacAvSystem {
  SenseMacAv read();

  /// Asks for [kind] (`camera` | `microphone`): the system prompt when undetermined, otherwise the
  /// pane of System Settings.
  Future<void> open(String kind, String? state);
}

class SenseMacAvBind implements SenseMacAvSystem {
  const SenseMacAvBind();

  @override
  SenseMacAv read() {
    String? one(String kind) {
      try {
        return SenseMacAv.parse(bind.mainSenseMacAvPermission(kind: kind));
      } catch (_) {
        return null;
      }
    }

    return SenseMacAv(camera: one('camera'), microphone: one('microphone'));
  }

  @override
  Future<void> open(String kind, String? state) async {
    if (state == 'undetermined') {
      try {
        await bind.mainSenseMacAvRequest(kind: kind);
        return;
      } catch (_) {}
    }
    final pane = kind == 'camera' ? 'Privacy_Camera' : 'Privacy_Microphone';
    try {
      await launchUrl(Uri.parse('x-apple.systempreferences:com.apple.preference.security?$pane'),
          mode: LaunchMode.externalApplication);
    } catch (_) {
      debugPrint('Sense Remote: failed to open System Settings');
    }
  }
}

/// Pure: the dot of the menu. Null = no dot. Red: Ekran Kaydı or Erişilebilirlik is missing for a
/// Host; orange: only Giriş İzleme, Kamera or Mikrofon is missing.
SenseLevel? senseMacDotLevel(SenseHomeRole role, SenseMacPermissions permissions, SenseMacAv av) {
  final missing = senseMacMissing(role, permissions);
  if (senseMacBlocksHost(missing)) return SenseLevel.hot;
  if (missing.isNotEmpty || av.cameraMissing || av.microphoneMissing) return SenseLevel.warn;
  return null;
}

/// Keeps the dot level up to date (the state changes in System Settings, outside the app).
class SenseMacDotWatch extends StatefulWidget {
  const SenseMacDotWatch({
    super.key,
    required this.role,
    required this.builder,
    this.system = const SenseMacPermissionBind(),
    this.av = const SenseMacAvBind(),
    this.interval = const Duration(seconds: 3),
  });

  final SenseHomeRole role;

  /// [level] is null while nothing is missing (or nothing can be read).
  final Widget Function(BuildContext context, SenseLevel? level) builder;
  final SenseMacPermissionSystem system;
  final SenseMacAvSystem av;
  final Duration interval;

  @override
  State<SenseMacDotWatch> createState() => _SenseMacDotWatchState();
}

class _SenseMacDotWatchState extends State<SenseMacDotWatch> {
  SenseLevel? _level;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _level = _read();
    _timer = Timer.periodic(widget.interval, (_) => _poll());
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  SenseLevel? _read() {
    try {
      return senseMacDotLevel(widget.role, widget.system.read(), widget.av.read());
    } catch (_) {
      return null; // unreadable: no made-up warning
    }
  }

  void _poll() {
    final now = _read();
    if (mounted && now != _level) setState(() => _level = now);
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _level);
}

/// The worse of two menu dot levels (null = none).
SenseLevel? senseWorseDot(SenseLevel? a, SenseLevel? b) {
  int rank(SenseLevel? l) => switch (l) {
        SenseLevel.hot => 2,
        SenseLevel.warn => 1,
        _ => 0,
      };
  return rank(b) > rank(a) ? b : a;
}
