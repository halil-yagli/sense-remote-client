// Sense Remote: the video call inside the chat (Sürüm 15 #196, onay 2026-12-08 seçenek A
// "Sahne üstte"; prototype `#kamera-sohbet` `.ks-stage`, `.ks-self`, `.ks-ring`,
// `.ks-ctl`, `.ks-warnline`, `.ks-mini`). No free, dragged camera window any more:
//  - the stage (16:9) at the top of the chat: the other side large, "Sen" at the bottom
//    right (120×68). "Sen" cannot be hidden while this side's camera is on (G-B5);
//  - the ringing of a video call sits in the stage (logo ring, 30 sn bar, İptal or
//    Reddet / Kabul et); the camera does not start before the call is accepted (G8);
//  - one button row under it (Mikrofon ▾ · Kamera ▾ · time · Aramayı bitir);
//  - "–" makes the chat the call card at the icon's corner (264 px, not dragged).
// Pictures are drawn only by the connection's owner window (G-C1, [SenseCallRegistry]).

import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../../../sense.dart';
import '../../../strings/call.dart';
import '../../../strings/chat.dart';
import '../chat/chat_call.dart' show SenseCallTicker;
import '../chat/chat_controller.dart';
import '../chat/chat_entry.dart' show senseCallClock;
import 'call_flow.dart';
import 'call_hub.dart';
import 'call_strip.dart';
import 'data/cam_state.dart';

abstract final class SenseCallStageSize {
  /// `.ks-stage{margin:10px 12px 0}`, `.ks-ctl{margin:8px 12px 0}`.
  static const EdgeInsets margin = EdgeInsets.fromLTRB(12, 10, 12, 0);
  static const EdgeInsets rowMargin = EdgeInsets.fromLTRB(12, 8, 12, 0);
  static const double ratio = 16 / 9;
  static const double radius = SenseRadii.categoryLarge;

  /// "Sen" in the stage: `callTileSmall` (120×68), 8 px from the corner.
  static const Size self = Size(SenseSizes.callTileSmallWidth, SenseSizes.callTileSmallHeight);
  static const double selfInset = 8;

  /// "Sen" on the call card: two thirds (80×46), 6 px from the corner.
  static const Size selfMini = Size(80, 46);
  static const double selfInsetMini = 6;

  static const double logoWidth = 40;
  static const double logoHeight = 36;
  static const double logoSmallWidth = 20;
  static const double logoSmallHeight = 18;
  static const double nameLeft = 8;
  static const double nameBottom = 7;
  static const double nameLeftSmall = 5;
  static const double nameBottomSmall = 4;
  static const double labelOpacity = 0.6;

  /// Sürüm 16 (#205): gap between "Sen" and its "görüntün gönderilmiyor" line.
  static const double pausedGap = 6;
  static const double hotLineOpacity = 0.6;
  static const double shadowOpacity = 0.6;

  // `.ks-ring`.
  static const double ringBox = 54;
  static const double ringMarkWidth = 34;
  static const double ringMarkHeight = 31;
  static const double ringLine = 2;
  static const double ringGlowOpacity = 0.35;
  static const double ringBarShare = 0.6;
  static const double ringBar = 3;
  static const double ringGap = 6;

  /// The chat during a video call (`.ks-pane`, 440 px at every window size) and with ⤢
  /// (`.ks-pane.wide`).
  static const double chat = SenseSizes.popupWidth;
  static const double wideChat = 640;

  // `.ks-mini`: the call card at the icon.
  static const double miniWidth = 264;
  static const EdgeInsets miniHeadPadding = EdgeInsets.fromLTRB(10, 7, 6, 7);
  static const EdgeInsets miniStagePadding = EdgeInsets.symmetric(horizontal: 8);
  static const EdgeInsets miniRowPadding = EdgeInsets.fromLTRB(8, 6, 8, 8);
  static const double miniLogoWidth = 18;
  static const double miniLogoHeight = 16;
  static const double miniGap = 8;
  static const double badge = 16;
}

/// Draws the picture of one side; null = the hub's picture (goldens pass a still).
typedef SenseCallPicture = Widget? Function(bool own);

/// The chat shows the call's pictures or its ringing (a video call of the owner window).
bool senseCallInChat(SenseCallHub? hub) => hub != null && (hub.showVideo || hub.ringVideo);

/// "● Görüşmede · 01:35" / "● Aranıyor…" / "● Gelen arama" in the header (`.ks-live`).
class SenseCallLive extends StatelessWidget {
  const SenseCallLive({super.key, required this.chat});

  final SenseChatController chat;

  @override
  Widget build(BuildContext context) {
    return SenseCallTicker(
      controller: chat,
      builder: (context, elapsed) {
        final text = switch (chat.phase) {
          SenseCallPhase.active => SenseChatStrings.inCall(senseCallClock(elapsed)),
          SenseCallPhase.calling => SenseChatStrings.calling,
          SenseCallPhase.incoming => SenseCallStrings.ringingIn,
          SenseCallPhase.idle => '',
        };
        if (text.isEmpty) return const SizedBox.shrink();
        return Row(mainAxisSize: MainAxisSize.min, children: [
          const SenseStatusDot(color: SenseColors.ok, size: 7),
          const SizedBox(width: 5),
          Text(
            text,
            key: const Key('sense-call-live'),
            maxLines: 1,
            style: SenseTextStyles.of(size: SenseFontSize.hint, color: SenseColors.textMuted)
                .copyWith(fontFeatures: const [ui.FontFeature.tabularFigures()]),
          ),
        ]);
      },
    );
  }
}

/// The call part of the chat: the stage with its ringing, or the stage, the button row
/// and the camera permission line. Nothing when the chat shows no video.
class SenseChatVideo extends StatelessWidget {
  const SenseChatVideo({
    super.key,
    required this.hub,
    required this.peerName,
    required this.onAnswer,
    this.flow,
    this.picture,
  });

  final SenseCallHub hub;

  /// "Sahadaki kişi" / "Sense Department".
  final String peerName;

  /// Incoming: Kabul et (true) / Reddet (false). Calling: İptal is `chat.endCall`.
  final ValueChanged<bool> onAnswer;

  /// The ringing's 30 sn; null = a full bar.
  final SenseCallFlow? flow;
  final SenseCallPicture? picture;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([hub, hub.chat]),
      builder: (context, _) {
        if (hub.ringVideo) {
          return Padding(
            padding: SenseCallStageSize.margin,
            child: _StageFrame(
              key: const Key('sense-call-stage-ring'),
              child: _Ring(hub: hub, flow: flow, peerName: peerName, onAnswer: onAnswer),
            ),
          );
        }
        if (!hub.showVideo) return const SizedBox.shrink();
        return Column(
          key: const Key('sense-chat-video'),
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: SenseCallStageSize.margin,
              child: SenseCallStage(hub: hub, peerName: peerName, picture: picture),
            ),
            Padding(
              padding: SenseCallStageSize.rowMargin,
              child: SenseCallTicker(
                controller: hub.chat,
                builder: (context, elapsed) => SenseCallStrip(hub: hub, elapsed: elapsed, onEnd: hub.chat.endCall),
              ),
            ),
            SenseCallWarnLine(hub: hub),
          ],
        );
      },
    );
  }
}

/// The 16:9 frame of the stage.
class _StageFrame extends StatelessWidget {
  const _StageFrame({super.key, required this.child, this.radius = SenseCallStageSize.radius});

  final Widget child;
  final double radius;

  @override
  Widget build(BuildContext context) {
    return AspectRatio(
      aspectRatio: SenseCallStageSize.ratio,
      child: Container(
        decoration: BoxDecoration(
          color: SenseColors.bg,
          border: Border.all(color: SenseColors.line),
          borderRadius: BorderRadius.circular(radius),
        ),
        child: ClipRRect(borderRadius: BorderRadius.circular(radius - 1), child: child),
      ),
    );
  }
}

/// `.ks-stage`: the other side large, "Sen" small at the bottom right. [mini] = the call
/// card's stage ("Sen" 80×46).
class SenseCallStage extends StatelessWidget {
  const SenseCallStage({
    super.key,
    required this.hub,
    required this.peerName,
    this.picture,
    this.mini = false,
  });

  final SenseCallHub hub;
  final String peerName;
  final SenseCallPicture? picture;
  final bool mini;

  @override
  Widget build(BuildContext context) {
    final s = hub.state;
    final self = mini ? SenseCallStageSize.selfMini : SenseCallStageSize.self;
    final inset = mini ? SenseCallStageSize.selfInsetMini : SenseCallStageSize.selfInset;
    final camOn = s.me == SenseCamStatus.on;
    return _StageFrame(
      key: const Key('sense-call-stage'),
      radius: mini ? SenseRadii.category : SenseCallStageSize.radius,
      child: Stack(fit: StackFit.expand, children: [
        _view(own: false, small: mini),
        // "Sen" is painted last and has no hide button: while the camera is on the other
        // side sees you (G-B5).
        Positioned(
          right: inset,
          bottom: inset,
          width: self.width,
          height: self.height,
          child: Semantics(
            hint: camOn ? SenseCallStrings.selfLocked : null,
            child: Container(
              decoration: BoxDecoration(
                color: SenseColors.surface,
                border: Border.all(
                  color: camOn
                      ? SenseColors.hot.withOpacity(SenseCallStageSize.hotLineOpacity)
                      : SenseColors.lineStrong,
                ),
                borderRadius: BorderRadius.circular(SenseRadii.button),
                boxShadow: [
                  BoxShadow(
                    color: SenseColors.bg.withOpacity(SenseCallStageSize.shadowOpacity),
                    offset: const Offset(0, 8),
                    blurRadius: 20,
                  ),
                ],
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(SenseRadii.button - 1),
                child: _view(own: true, small: true),
              ),
            ),
          ),
        ),
        // Sürüm 16 (#205): own camera held for the link: "Sen" is too small for the line, so
        // it stands just above it (not on the call card, which has no room).
        if (!mini && s.me == SenseCamStatus.paused)
          Positioned(
            right: inset,
            bottom: inset + self.height + SenseCallStageSize.pausedGap,
            child: Container(
              key: const Key('sense-call-me-paused'),
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
              decoration: BoxDecoration(
                color: SenseColors.bg.withOpacity(SenseCallStageSize.labelOpacity),
                borderRadius: BorderRadius.circular(5),
              ),
              child: Text(SenseCallStrings.pausedOwnLine,
                  maxLines: 1,
                  style: SenseTextStyles.of(size: SenseFontSize.hintSmall, color: SenseColors.warn)),
            ),
          ),
      ]),
    );
  }

  Widget _view({required bool own, required bool small}) {
    final s = hub.state;
    final look = senseTileLook(s, own: own);
    final image = own ? hub.meImage : hub.peerImage;
    final custom = picture?.call(own);
    final pic = look.picture ? (custom ?? (image == null ? null : _Picture(image: image))) : null;
    return SenseCallView(
      key: Key(own ? 'sense-call-view-me' : 'sense-call-view-peer'),
      name: own ? SenseCallStrings.me : peerName,
      muted: own ? !hub.micOn : !s.peerMic,
      look: look,
      picture: pic,
      small: small,
    );
  }
}

class _Picture extends StatelessWidget {
  const _Picture({required this.image});

  final ui.Image image;

  @override
  Widget build(BuildContext context) => RawImage(image: image, fit: BoxFit.cover, filterQuality: FilterQuality.medium);
}

/// One side filling its box (`.ks-stage .cam`, `.ks-nocam`, `.ks-vn`): the picture, or
/// the Sense logo with why (G-B4); the name at the bottom left with red "sessiz" (G-B3).
class SenseCallView extends StatelessWidget {
  const SenseCallView({
    super.key,
    required this.name,
    required this.muted,
    required this.look,
    this.picture,
    this.small = false,
  });

  final String name;
  final bool muted;
  final SenseTileLook look;
  final Widget? picture;

  /// "Sen" and the call card: the logo only, a smaller name.
  final bool small;

  @override
  Widget build(BuildContext context) {
    final body = picture ??
        ColoredBox(
          color: SenseColors.surface,
          child: Center(
            child: Padding(
              padding: const EdgeInsets.all(8),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                SenseMark(
                  width: small ? SenseCallStageSize.logoSmallWidth : SenseCallStageSize.logoWidth,
                  height: small ? SenseCallStageSize.logoSmallHeight : SenseCallStageSize.logoHeight,
                ),
                if (!small && look.title != null) ...[
                  const SizedBox(height: 6),
                  Text(look.title!,
                      key: const Key('sense-call-view-title'),
                      textAlign: TextAlign.center,
                      style: SenseTextStyles.of(
                          size: SenseFontSize.hintSmall, weight: SenseFontWeight.bold, color: SenseColors.textSecondary)),
                  if (look.line != null)
                    Text(look.line!,
                        textAlign: TextAlign.center,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: SenseTextStyles.of(size: SenseFontSize.hintSmall, color: SenseColors.textMuted)),
                ],
              ]),
            ),
          ),
        );
    return Semantics(
      container: true,
      label: [name, if (muted) SenseCallStrings.muted, if (!look.picture && look.title != null) look.title!].join(' · '),
      child: Stack(fit: StackFit.expand, children: [
        ExcludeSemantics(child: body),
        Positioned(
          left: small ? SenseCallStageSize.nameLeftSmall : SenseCallStageSize.nameLeft,
          bottom: small ? SenseCallStageSize.nameBottomSmall : SenseCallStageSize.nameBottom,
          child: ExcludeSemantics(child: _Name(name: name, muted: muted, small: small)),
        ),
      ]),
    );
  }
}

class _Name extends StatelessWidget {
  const _Name({required this.name, required this.muted, required this.small});

  final String name;
  final bool muted;
  final bool small;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: EdgeInsets.symmetric(horizontal: small ? 5 : 7, vertical: small ? 1 : 2),
      decoration: BoxDecoration(
        color: SenseColors.bg.withOpacity(SenseCallStageSize.labelOpacity),
        borderRadius: BorderRadius.circular(5),
      ),
      child: Text.rich(
        TextSpan(children: [
          TextSpan(text: name),
          if (muted)
            TextSpan(
              text: ' · ${SenseCallStrings.muted}',
              style: const TextStyle(fontWeight: SenseFontWeight.bold, color: SenseColors.dangerText),
            ),
        ]),
        key: Key(muted ? 'sense-call-name-muted' : 'sense-call-name'),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: SenseTextStyles.of(size: small ? SenseFontSize.capsSmall - 1 : SenseFontSize.hintSmall),
      ),
    );
  }
}

/// `.ks-ring`: the ringing of a video call in the stage. The caller: "… aranıyor" with
/// İptal; the other side: "… görüntülü arıyor" with Reddet / Kabul et.
class _Ring extends StatelessWidget {
  const _Ring({required this.hub, required this.flow, required this.peerName, required this.onAnswer});

  final SenseCallHub hub;
  final SenseCallFlow? flow;
  final String peerName;
  final ValueChanged<bool> onAnswer;

  @override
  Widget build(BuildContext context) {
    final f = flow;
    if (f == null) return _content(30, 1);
    return ListenableBuilder(listenable: f, builder: (context, _) => _content(f.secondsLeft, f.fractionLeft));
  }

  Widget _content(int seconds, double left) {
    final incoming = hub.chat.phase == SenseCallPhase.incoming;
    final title = incoming
        ? SenseCallStrings.incoming(peerName, SenseCallStrings.video)
        : SenseCallStrings.calling(peerName);
    final line = incoming
        ? SenseCallStrings.incomingLine(video: true, seconds: seconds)
        : SenseCallStrings.callingLine(SenseCallStrings.video, seconds);
    return Semantics(
      container: true,
      liveRegion: true,
      label: title,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: SenseColors.bg,
          gradient: RadialGradient(
            center: const Alignment(0, -0.2),
            radius: 0.9,
            colors: [SenseColors.glowStart.withOpacity(SenseCallStageSize.ringGlowOpacity), SenseColors.bg],
          ),
        ),
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(8),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Container(
                width: SenseCallStageSize.ringBox,
                height: SenseCallStageSize.ringBox,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(color: SenseColors.ok, width: SenseCallStageSize.ringLine),
                ),
                child: const SenseBreathe(
                  child: SenseMark(width: SenseCallStageSize.ringMarkWidth, height: SenseCallStageSize.ringMarkHeight),
                ),
              ),
              const SizedBox(height: SenseCallStageSize.ringGap),
              ExcludeSemantics(
                child: Text(title,
                    key: const Key('sense-call-ring-title'),
                    textAlign: TextAlign.center,
                    style: SenseTextStyles.of(size: SenseFontSize.body, weight: SenseFontWeight.bold)),
              ),
              Text(line,
                  key: const Key('sense-call-ring-line'),
                  textAlign: TextAlign.center,
                  style: SenseTextStyles.of(size: SenseFontSize.hintSmall, color: SenseColors.textMuted)),
              const SizedBox(height: SenseCallStageSize.ringGap),
              FractionallySizedBox(
                widthFactor: SenseCallStageSize.ringBarShare,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(SenseCallStageSize.ringBar),
                  child: Container(
                    height: SenseCallStageSize.ringBar,
                    color: SenseColors.hover,
                    alignment: Alignment.centerLeft,
                    child: FractionallySizedBox(
                      key: const Key('sense-call-ring-bar'),
                      widthFactor: left.clamp(0.0, 1.0),
                      heightFactor: 1,
                      child: const ColoredBox(color: SenseColors.ok),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: SenseCallStageSize.ringGap + 4),
              Row(mainAxisSize: MainAxisSize.min, children: [
                if (incoming) ...[
                  SenseButton(
                    key: const Key('sense-call-ring-reject'),
                    label: SenseCallStrings.reject,
                    size: SenseButtonSize.small,
                    onPressed: () => onAnswer(false),
                  ),
                  const SizedBox(width: SenseCallStageSize.ringGap),
                  SenseButton(
                    key: const Key('sense-call-ring-accept'),
                    label: SenseCallStrings.accept,
                    kind: SenseButtonKind.primary,
                    size: SenseButtonSize.small,
                    onPressed: () => onAnswer(true),
                  ),
                ] else
                  SenseButton(
                    key: const Key('sense-call-ring-cancel'),
                    label: SenseCallStrings.cancel,
                    size: SenseButtonSize.small,
                    onPressed: hub.chat.endCall,
                  ),
              ]),
            ]),
          ),
        ),
      ),
    );
  }
}

/// `.ks-warnline`: this side's camera has no permission — "Ayarları aç" opens the system
/// setting (Windows `ms-settings:privacy-webcam`, macOS Gizlilik → Kamera).
class SenseCallWarnLine extends StatelessWidget {
  const SenseCallWarnLine({super.key, required this.hub});

  final SenseCallHub hub;

  @override
  Widget build(BuildContext context) {
    if (hub.state.me != SenseCamStatus.denied) return const SizedBox.shrink();
    final style = SenseTextStyles.of(size: SenseFontSize.hintSmall, color: SenseColors.textMuted);
    return Padding(
      key: const Key('sense-call-warn'),
      padding: SenseCallStageSize.rowMargin,
      child: Row(children: [
        const SenseStatusDot(color: SenseColors.hot, size: 7),
        const SizedBox(width: 6),
        Flexible(child: Text(SenseCallStrings.deniedWarn, maxLines: 2, style: style)),
        Text(' · ', style: style),
        SenseInteractive(
          key: const Key('sense-call-warn-settings'),
          onTap: hub.toggleCamera,
          semanticLabel: SenseCallStrings.openSettings,
          builder: (context, s) => Text(
            SenseCallStrings.openSettings,
            style: style.copyWith(color: SenseColors.text, decoration: TextDecoration.underline),
          ),
        ),
      ]),
    );
  }
}

/// `.ks-mini`: the chat made small during a video call — the call card at the icon's
/// corner (not dragged). The header opens the chat; the pictures and the buttons go on.
class SenseCallMiniCard extends StatelessWidget {
  const SenseCallMiniCard({
    super.key,
    required this.hub,
    required this.peerName,
    required this.onOpen,
    this.unread = 0,
    this.picture,
  });

  final SenseCallHub hub;
  final String peerName;
  final VoidCallback onOpen;
  final int unread;
  final SenseCallPicture? picture;

  @override
  Widget build(BuildContext context) {
    final head = MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        key: const Key('sense-call-mini-head'),
        behavior: HitTestBehavior.opaque,
        onTap: onOpen,
        child: Padding(
          padding: SenseCallStageSize.miniHeadPadding,
          child: Row(children: [
            const SenseMark(width: SenseCallStageSize.miniLogoWidth, height: SenseCallStageSize.miniLogoHeight),
            const SizedBox(width: SenseCallStageSize.miniGap),
            Expanded(child: Align(alignment: Alignment.centerLeft, child: SenseCallLive(chat: hub.chat))),
            if (unread > 0) ...[
              Container(
                key: const Key('sense-call-mini-unread'),
                height: SenseCallStageSize.badge,
                constraints: const BoxConstraints(minWidth: SenseCallStageSize.badge),
                padding: const EdgeInsets.symmetric(horizontal: 6),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: SenseColors.text,
                  borderRadius: BorderRadius.circular(SenseCallStageSize.badge / 2),
                ),
                child: Text(
                  unread > 99 ? '99+' : '$unread',
                  style: SenseTextStyles.of(
                      size: SenseFontSize.capsSmall, weight: SenseFontWeight.bold, color: SenseColors.bg, height: 1),
                ),
              ),
              const SizedBox(width: 6),
            ],
            SensePopupIconButton(
              key: const Key('sense-call-mini-open'),
              glyph: '',
              icon: SenseGlyphKind.expand,
              tooltip: SenseCallStrings.openChat,
              onPressed: onOpen,
            ),
          ]),
        ),
      ),
    );
    return Semantics(
      container: true,
      explicitChildNodes: true,
      label: SenseCallStrings.miniCard,
      child: Container(
        key: const Key('sense-call-mini'),
        width: SenseCallStageSize.miniWidth,
        decoration: BoxDecoration(
          color: SenseColors.surface,
          border: Border.all(color: SenseColors.line),
          borderRadius: BorderRadius.circular(SenseRadii.popup),
          boxShadow: SensePopupShell.shadow,
        ),
        child: ListenableBuilder(
          listenable: hub,
          builder: (context, _) => Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              head,
              Padding(
                padding: SenseCallStageSize.miniStagePadding,
                child: SenseCallStage(hub: hub, peerName: peerName, picture: picture, mini: true),
              ),
              Padding(
                padding: SenseCallStageSize.miniRowPadding,
                child: SenseCallTicker(
                  controller: hub.chat,
                  builder: (context, elapsed) => SenseCallStrip(
                    hub: hub,
                    elapsed: elapsed,
                    onEnd: hub.chat.endCall,
                    endLabel: SenseCallStrings.end,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
