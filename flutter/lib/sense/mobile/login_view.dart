// Sense Remote: iPhone sign-in and the wait with the pairing code (prototype `ipLogin`,
// `ipWait`). Same company-account flow as the desktop Controller (login_controller.dart).
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../data/panel_error.dart';
import '../screens/controller/login/login_controller.dart';
import '../sense.dart';
import '../strings/controller.dart';
import '../strings/mobile.dart';
import 'mobile_ui.dart';

/// A bare code ("timeout", "invalid_request") is no sentence for a person.
final RegExp _codeWord = RegExp(r'^[a-z0-9_]+$');

/// Why the sign-in stopped: the sentence that came with it, otherwise the usual one.
String? senseMobileLoginError(SenseLoginError? error, String detail) => switch (error) {
      null => null,
      SenseLoginError.noProvider => SenseControllerStrings.loginNoProvider,
      SenseLoginError.panelUnreachable => SenseCommonStrings.panelUnreachable,
      SenseLoginError.failed => senseFriendlyFailure(
          detail: _codeWord.hasMatch(detail.trim()) ? '' : detail, fallback: SenseControllerStrings.loginFailed),
    };

/// The sign-in page opens over the app (Safari view): the app stays in front, so iOS does not
/// stop it while it waits for the panel's answer.
class SenseMobileLoginBridge extends SenseLoginBridge {
  const SenseMobileLoginBridge();

  @override
  Future<void> openUrl(String url) async {
    try {
      await launchUrl(Uri.parse(url), mode: LaunchMode.inAppBrowserView);
    } catch (_) {
      await super.openUrl(url);
    }
  }

  @override
  Future<bool> complete(Map<String, dynamic> authBody) async {
    await _closePage();
    return super.complete(authBody);
  }

  @override
  Future<void> cancel() async {
    await _closePage();
    await super.cancel();
  }

  static Future<void> _closePage() async {
    try {
      await closeInAppWebView();
    } catch (_) {} // nothing open
  }
}

class SenseMobileLogin extends StatefulWidget {
  const SenseMobileLogin({super.key, this.backend = const SenseMobileLoginBridge()});

  final SenseLoginBackend backend;

  @override
  State<SenseMobileLogin> createState() => _SenseMobileLoginState();
}

class _SenseMobileLoginState extends State<SenseMobileLogin> {
  late final SenseLoginController _c = SenseLoginController(widget.backend);

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
        animation: _c,
        builder: (context, _) => SenseMobileGlow(
          child: SafeArea(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 26),
              child: _c.stage == SenseLoginStage.waiting ? _wait() : _start(),
            ),
          ),
        ),
      );

  Widget _start() {
    final error = senseMobileLoginError(_c.error, _c.detail);
    return _page(
      middle: [
        const SenseMark(width: 84, height: 77),
        const SizedBox(height: 20),
        Text.rich(TextSpan(children: [
          TextSpan(
              text: SenseMobileStrings.brandBold,
              style: senseMobileText(SenseMobileSize.h1, weight: SenseFontWeight.bold)),
          TextSpan(
              text: SenseMobileStrings.brandThin,
              style: senseMobileText(SenseMobileSize.h1, weight: SenseFontWeight.thin)),
        ])),
        const SizedBox(height: 4),
        _line(SenseMobileStrings.loginLead, SenseColors.textSecondary),
      ],
      bottom: [
        if (error != null) ...[_line(error, SenseColors.dangerText), const SizedBox(height: 12)],
        SenseMobileButton(
          key: const Key('sense-m-login'),
          label: _c.stage == SenseLoginStage.starting ? SenseMobileStrings.loginOpening : SenseMobileStrings.login,
          kind: SenseMobileButtonKind.primary,
          onTap: _c.busy ? null : _c.start,
        ),
        const SizedBox(height: 12),
        _line(SenseMobileStrings.loginNote, SenseColors.textMuted, SenseMobileSize.small),
      ],
    );
  }

  Widget _wait() => _page(
        middle: [
          const SenseMark(width: 60, height: 55),
          const SizedBox(height: 22),
          Text(SenseMobileStrings.codeTitle,
              textAlign: TextAlign.center, style: senseMobileText(SenseMobileSize.h2, weight: SenseFontWeight.bold)),
          const SizedBox(height: 6),
          _line(SenseMobileStrings.codeHint, SenseColors.textSecondary),
          const SizedBox(height: 18),
          if (_c.code.isEmpty)
            const SizedBox(height: 57, child: Center(child: SenseSpinner(size: 24)))
          else
            Text(SenseControllerStrings.pairingCode(_c.code),
                key: const Key('sense-m-code'),
                style: senseMobileText(SenseMobileSize.code, weight: SenseFontWeight.bold, spacing: .08)),
          const SizedBox(height: 18),
          _line(SenseMobileStrings.codeAfter, SenseColors.textMuted),
        ],
        bottom: [
          if (_c.url.isNotEmpty) ...[
            SenseMobileButton(label: SenseMobileStrings.openAgain, onTap: () => widget.backend.openUrl(_c.url)),
            const SizedBox(height: 10),
          ],
          SenseMobileButton(key: const Key('sense-m-login-cancel'), label: SenseMobileStrings.cancelLogin, onTap: _c.cancel),
        ],
      );

  static Widget _line(String text, Color color, [double size = SenseMobileSize.action]) =>
      Text(text, textAlign: TextAlign.center, style: senseMobileText(size, color: color, height: 1.45));

  /// Middle block centred, buttons at the bottom; on its side the buttons stand beside it.
  static Widget _page({required List<Widget> middle, required List<Widget> bottom}) => LayoutBuilder(
        builder: (context, box) => SingleChildScrollView(
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: box.maxHeight),
            child: senseMobileOnSide(context) ? _beside(middle, bottom) : Column(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const SizedBox(height: 24),
                Column(children: middle),
                Padding(
                  padding: const EdgeInsets.only(top: 24, bottom: 22),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 420),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: bottom),
                  ),
                ),
              ],
            ),
          ),
        ),
      );

  static Widget _beside(List<Widget> middle, List<Widget> bottom) => Row(children: [
        Expanded(child: Padding(padding: const EdgeInsets.symmetric(vertical: 16), child: Column(children: middle))),
        const SizedBox(width: 26),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 16),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: bottom),
          ),
        ),
      ]);
}

/// The brand glow of a phone page: blue at the top left, magenta on the right edge.
class SenseMobileGlow extends StatelessWidget {
  const SenseMobileGlow({super.key, required this.child});

  final Widget child;

  static const List<SenseGlowSpot> _spots = [
    SenseGlowSpot(center: Offset(0.2, 0.25), color: SenseColors.glowStart, opacity: 0.8, fadeAt: 0.6),
    SenseGlowSpot(center: Offset(0.95, 0.45), color: SenseColors.glowEnd, opacity: 0.6, fadeAt: 0.5),
  ];

  @override
  Widget build(BuildContext context) => ColoredBox(
        color: SenseColors.bg,
        child: CustomPaint(painter: const SenseGlowPainter(_spots), child: child),
      );
}
