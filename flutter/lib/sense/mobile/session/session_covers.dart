// Sense Remote: what covers the iPhone session while there is no picture — connecting, a password
// or code, the refusals, reconnecting and the end (prototype `ipRe`, `ipEnd`). The states and the
// texts are the desktop's (connect_cards.dart, session_layers.dart); only the drawing is new.
import 'package:flutter/material.dart';

import '../../../common.dart' show translate;
import '../../screens/session/layers/connect_cards.dart';
import '../../sense.dart';
import '../../strings/connect.dart';
import '../../screens/session/layers/layer_strings.dart';
import '../../strings/mobile.dart';
import '../mobile_ui.dart';

/// Full-screen cover: Sense mark, title, text, buttons. Scrolls on a phone lying on its side and
/// over the keyboard.
class SenseMobileCover extends StatelessWidget {
  const SenseMobileCover({
    super.key,
    required this.title,
    this.titleColor = SenseColors.text,
    this.text = '',
    this.hint = '',
    this.breathe = false,
    this.children = const [],
    this.buttons = const [],
  });

  final String title;
  final Color titleColor;
  final String text;
  final String hint;

  /// Something is on its way.
  final bool breathe;
  final List<Widget> children;
  final List<Widget> buttons;

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    const mark = SenseMark(width: 60, height: 55);
    // A field on its side: the keyboard takes half of the height, so it stands beside the text.
    final split = children.isNotEmpty && senseMobileOnSide(context);
    final head = [
      Center(child: breathe ? SenseBreathe(spec: SenseMotion.breathe, child: mark) : mark),
      const SizedBox(height: 20),
      Text(title,
          textAlign: TextAlign.center,
          style: senseMobileText(SenseMobileSize.h2, weight: SenseFontWeight.bold, color: titleColor, height: 1.25)),
      if (text.isNotEmpty) ...[const SizedBox(height: 8), _line(text, SenseColors.textSecondary)],
    ];
    final rest = [
      ...children,
      if (hint.isNotEmpty) ...[const SizedBox(height: 10), _line(hint, SenseColors.textMuted)],
      SizedBox(height: split ? 12 : 22),
      for (var i = 0; i < buttons.length; i++) ...[
        if (i > 0) const SizedBox(height: 10),
        buttons[i],
      ],
    ];
    Widget column(List<Widget> list) =>
        Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: list);
    return Material(
      color: SenseColors.bg,
      child: Padding(
        padding: EdgeInsets.only(bottom: media.viewInsets.bottom),
        child: SafeArea(
          child: LayoutBuilder(
            builder: (context, box) => SingleChildScrollView(
              child: ConstrainedBox(
                constraints: BoxConstraints(minHeight: box.maxHeight),
                child: Center(
                  child: ConstrainedBox(
                    constraints: BoxConstraints(maxWidth: split ? 700 : 420),
                    child: Padding(
                      padding: EdgeInsets.symmetric(horizontal: 26, vertical: split ? 4 : 20),
                      child: split
                          ? Row(children: [
                              Expanded(child: column(head)),
                              const SizedBox(width: 26),
                              Expanded(child: column(rest)),
                            ])
                          : column([...head, ...rest]),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  static Widget _line(String t, Color c) =>
      Text(t, textAlign: TextAlign.center, style: senseMobileText(SenseMobileSize.action, color: c, height: 1.45));
}

/// The connecting states of [SenseConnectController]. The password goes straight to the
/// connection and is not kept on the phone.
class SenseMobileConnectCover extends StatefulWidget {
  const SenseMobileConnectCover({super.key, required this.controller, this.name = ''});

  final SenseConnectController controller;

  /// Name from the list (the connection itself knows it only later).
  final String name;

  @override
  State<SenseMobileConnectCover> createState() => _SenseMobileConnectCoverState();
}

class _SenseMobileConnectCoverState extends State<SenseMobileConnectCover> {
  final TextEditingController _field = TextEditingController();

  /// Turning the phone moves the field; it keeps its keyboard.
  final GlobalKey _fieldPlace = GlobalKey();

  SenseConnectController get _c => widget.controller;
  String get _name => widget.name.isEmpty ? _c.host.peerName : widget.name;

  @override
  void dispose() {
    _field.dispose();
    super.dispose();
  }

  void _password() {
    final v = _field.text;
    _field.clear();
    if (v.isNotEmpty) _c.submitPassword(v);
  }

  void _code() {
    final v = _field.text;
    _field.clear();
    if (v.trim().isNotEmpty) _c.submitCode(v);
  }

  Widget _btn(String key, String label, VoidCallback? f, [SenseMobileButtonKind kind = SenseMobileButtonKind.normal]) =>
      SenseMobileButton(key: Key('sense-m-c-$key'), label: label, kind: kind, onTap: f);

  static String _stock(String text) {
    try {
      return translate(text);
    } catch (_) {
      return text;
    }
  }

  @override
  Widget build(BuildContext context) {
    final card = _c.card;
    if (card == null) return const SizedBox.shrink();
    const primary = SenseMobileButtonKind.primary;
    final close = _btn('close', SenseMobileStrings.backToList, _c.close);
    final retry = _btn('retry', SenseConnectStrings.retry, _c.retrying ? null : _c.retryNow, primary);
    final retryIn = _c.retryIn;
    final wait = retryIn == null ? '' : SenseConnectStrings.retryIn(retryIn);
    // The usual failure: reason, "Yeniden dene", back.
    Widget fail(String title, String text, {Color color = SenseColors.dangerText, String? hint, bool again = true}) =>
        SenseMobileCover(
            title: title, titleColor: color, text: text, hint: hint ?? wait, buttons: [if (again) retry, close]);

    switch (card) {
      case SenseConnectCard.connecting:
      case SenseConnectCard.waitingAccept:
        final accept = card == SenseConnectCard.waitingAccept;
        return SenseMobileCover(
          title: SenseConnectStrings.connectingTitle,
          text: _name,
          breathe: true,
          hint: wait.isNotEmpty
              ? wait
              : accept
                  ? SenseConnectStrings.stepAccept
                  : const [
                      SenseConnectStrings.stepFind,
                      SenseConnectStrings.stepLink,
                      SenseConnectStrings.stepImage,
                    ][_c.step.clamp(0, 2)],
          buttons: [_btn('cancel', SenseMobileStrings.giveUp, _c.close)],
        );
      case SenseConnectCard.busy:
        final since = _c.busySince;
        final held = since == null ? null : _c.now().millisecondsSinceEpoch ~/ 1000 - since;
        return fail(
          SenseConnectStrings.busyTitle,
          SenseConnectStrings.busyBodyDetail(_name,
              by: _c.panel?.busyBy, minutes: held == null ? null : (held < 0 ? 0 : held) ~/ 60),
          color: SenseColors.warn,
          hint: wait.isEmpty ? SenseConnectStrings.busyHint : wait,
        );
      case SenseConnectCard.offline:
        final seen = _c.panel?.lastSeenAt;
        return fail(
          SenseConnectStrings.offlineTitle,
          seen == null || seen <= 0
              ? SenseConnectStrings.offlineBody
              : SenseConnectStrings.offlineBodySeen(
                  SenseConnectStrings.seenAt(DateTime.fromMillisecondsSinceEpoch(seen * 1000), _c.now())),
          color: SenseColors.warn,
        );
      case SenseConnectCard.notFound:
        return fail(SenseConnectStrings.offlineTitle, SenseConnectStrings.notFoundBody, color: SenseColors.warn);
      case SenseConnectCard.password:
      case SenseConnectCard.passwordWrong:
        final wrong = card == SenseConnectCard.passwordWrong;
        return SenseMobileCover(
          title: wrong ? SenseConnectStrings.passwordWrongTitle : SenseConnectStrings.passwordTitle,
          titleColor: wrong ? SenseColors.dangerText : SenseColors.text,
          text: wrong ? SenseConnectStrings.passwordWrongBody(_name) : SenseConnectStrings.passwordBody(_name),
          hint: wait,
          buttons: [
            _btn('connect', SenseConnectStrings.connect, _password, primary),
            _btn('give-up', SenseConnectStrings.giveUp, _c.close),
          ],
          children: [
            const SizedBox(height: 18),
            KeyedSubtree(
              key: _fieldPlace,
              child: SenseMobileField(
                key: const Key('sense-m-c-field'),
                controller: _field,
                hint: SenseConnectStrings.passwordHint,
                obscure: true,
                autofocus: true,
                error: wrong,
                onSubmitted: (_) => _password(),
              ),
            ),
          ],
        );
      case SenseConnectCard.otp:
      case SenseConnectCard.otpWrong:
        final wrong = card == SenseConnectCard.otpWrong;
        return SenseMobileCover(
          title: SenseConnectStrings.otpTitle,
          titleColor: wrong ? SenseColors.dangerText : SenseColors.text,
          text: wrong ? SenseConnectStrings.otpWrongLine : SenseConnectStrings.otpBody,
          hint: wait,
          buttons: [
            _btn('verify', SenseConnectStrings.verify, _code, primary),
            _btn('give-up', SenseConnectStrings.giveUp, _c.close),
          ],
          children: [
            const SizedBox(height: 18),
            KeyedSubtree(
              key: _fieldPlace,
              child: SenseMobileField(
                key: const Key('sense-m-c-field'),
                controller: _field,
                hint: SenseConnectStrings.otpHint,
                autofocus: true,
                error: wrong,
                maxLength: 7,
                keyboardType: TextInputType.number,
                onSubmitted: (_) => _code(),
              ),
            ),
          ],
        );
      case SenseConnectCard.denied:
        return fail(SenseConnectStrings.deniedTitle, SenseConnectStrings.deniedBody);
      case SenseConnectCard.noPermission:
        return fail(SenseConnectStrings.noPermissionTitle, senseNoPermissionBody(_c.kind, _name, policy: _c.policyOff),
            again: _c.policyClosed);
      case SenseConnectCard.timeout:
        return fail(SenseConnectStrings.timeoutTitle, SenseConnectStrings.timeoutBody(_name));
      case SenseConnectCard.network:
        return fail(SenseConnectStrings.networkTitle, SenseConnectStrings.networkBody);
      case SenseConnectCard.failed:
        return fail(SenseConnectStrings.failedTitle, SenseConnectStrings.failedBody);
      case SenseConnectCard.refused:
        final r = _c.refused ?? (code: '', local: false);
        final (head, body) = SenseConnectStrings.refused(r.code, local: r.local, name: _name);
        return fail(head, body,
            hint: r.code.isEmpty ? wait : SenseConnectStrings.refusedCode(r.code),
            again: !r.local && r.code == 'actor_invalid');
      case SenseConnectCard.relay:
        VoidCallback? go(bool relay) => _c.retrying ? null : () => _c.retryNow(relay: relay);
        return SenseMobileCover(
          title: SenseConnectStrings.failedTitle,
          titleColor: SenseColors.warn,
          text: SenseConnectStrings.relayBody,
          hint: wait,
          buttons: [
            _btn('relay', SenseConnectStrings.viaRelay, go(true), primary),
            _btn('retry', SenseConnectStrings.retry, go(false)),
            close,
          ],
        );
      case SenseConnectCard.error:
        return fail(_c.dropped ? SenseLayerStrings.lostTitle : SenseConnectStrings.failedTitle,
            SenseConnectStrings.errorBody(_c.message) ?? _stock(_c.message));
      case SenseConnectCard.security:
        return fail(SenseConnectStrings.securityTitle, _stock(_c.message), again: false);
      case SenseConnectCard.sessions:
        return SenseMobileCover(
          title: SenseConnectStrings.sessionsTitle,
          text: SenseConnectStrings.sessionsBody,
          hint: wait,
          buttons: [
            _btn('connect', SenseConnectStrings.connect, _c.submitSession, primary),
            _btn('cancel', SenseConnectStrings.cancel, _c.close),
          ],
          children: [
            const SizedBox(height: 18),
            SenseMobileCard(children: [
              for (var i = 0; i < _c.sessions.length; i++)
                SenseMobileRow(
                  title: _c.sessions[i].name,
                  selected: i == _c.chosenSession,
                  trailing: i == _c.chosenSession
                      ? const SenseGlyph(SenseGlyphKind.check, size: SenseMobileSize.action, color: SenseColors.text)
                      : null,
                  onTap: () => _c.chooseSession(i),
                ),
            ]),
          ],
        );
    }
  }
}

/// The transport is lost and tried again (iOS stops it while the app is in the background).
class SenseMobileLostCover extends StatelessWidget {
  const SenseMobileLostCover({super.key, required this.afterBackground, required this.onGiveUp});

  final bool afterBackground;
  final VoidCallback onGiveUp;

  @override
  Widget build(BuildContext context) => SenseMobileCover(
        title: SenseMobileStrings.reconnectTitle,
        text: afterBackground ? SenseMobileStrings.reconnectAfterBackground : SenseMobileStrings.reconnectText,
        breathe: true,
        buttons: [
          SenseMobileButton(
              key: const Key('sense-m-lost-end'), label: SenseMobileStrings.giveUp, onTap: onGiveUp),
        ],
      );
}

class SenseMobileEndedCover extends StatelessWidget {
  const SenseMobileEndedCover({
    super.key,
    required this.reason,
    required this.connecting,
    required this.failed,
    required this.busy,
    required this.backHomeIn,
    required this.onReconnect,
    required this.onList,
  });

  final String reason;

  /// "Yeniden bağlan" is on its way / got no answer / found someone else connected.
  final bool connecting;
  final bool failed;
  final bool busy;
  final int backHomeIn;
  final VoidCallback onReconnect;
  final VoidCallback onList;

  @override
  Widget build(BuildContext context) => SenseMobileCover(
        title: SenseLayerStrings.endedTitle,
        text: busy
            ? SenseLayerStrings.reasonBusy
            : failed
                ? SenseLayerStrings.reconnectFailed
                : reason,
        hint: connecting ? '' : SenseMobileStrings.backHome(backHomeIn),
        breathe: connecting,
        buttons: [
          SenseMobileButton(
            key: const Key('sense-m-reconnect'),
            label: connecting ? SenseLayerStrings.reconnecting2 : SenseLayerStrings.reconnect,
            kind: SenseMobileButtonKind.primary,
            onTap: connecting ? null : onReconnect,
          ),
          SenseMobileButton(key: const Key('sense-m-back'), label: SenseMobileStrings.backToList, onTap: onList),
        ],
      );
}

/// Nothing was touched for a long time: the connection closes soon.
class SenseMobileIdleStrip extends StatelessWidget {
  const SenseMobileIdleStrip({super.key, required this.seconds, required this.onKeep});

  final int seconds;
  final VoidCallback onKeep;

  @override
  Widget build(BuildContext context) => Container(
        key: const Key('sense-m-idle'),
        padding: const EdgeInsets.fromLTRB(16, 6, 6, 6),
        decoration: BoxDecoration(
          color: SenseColors.raised,
          borderRadius: BorderRadius.circular(SenseMobileSize.controlRadius),
          border: Border.all(color: SenseColors.warn),
        ),
        child: Row(children: [
          Expanded(
            child: Text(
                '${SenseLayerStrings.idlePrefix}${SenseLayerStrings.idleCount(seconds)}${SenseLayerStrings.idleSuffix}',
                style: senseMobileText(SenseMobileSize.small)),
          ),
          const SizedBox(width: 8),
          SizedBox(
            width: 110,
            child: SenseMobileButton(
              label: SenseLayerStrings.keepGoing,
              height: SenseMobileSize.touch,
              size: SenseMobileSize.action,
              onTap: onKeep,
            ),
          ),
        ]),
      );
}

/// "Vazgeç" of the covers of a session that is already up.
class SenseMobileButtonEnd extends StatelessWidget {
  const SenseMobileButtonEnd({super.key, required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) =>
      SenseMobileButton(key: const Key('sense-m-lost-end'), label: SenseMobileStrings.giveUp, onTap: onTap);
}
