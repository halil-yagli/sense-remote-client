// Sense Remote: helpers of the iPhone screen tests (#198). Example names only.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_hbb/sense/mobile/computer_sheet.dart';
import 'package:flutter_hbb/sense/mobile/computers_view.dart';
import 'package:flutter_hbb/sense/mobile/mobile_home.dart' show SenseMobileTabs;
import 'package:flutter_hbb/sense/mobile/mobile_sheet.dart';
import 'package:flutter_hbb/sense/mobile/session/key_bar.dart';
import 'package:flutter_hbb/sense/mobile/session/session_lists.dart';
import 'package:flutter_hbb/sense/mobile/session/session_view.dart';
import 'package:flutter_hbb/sense/mobile/settings_view.dart';
import 'package:flutter_hbb/sense/screens/controller/data/peers.dart';
import 'package:flutter_hbb/sense/screens/session/lists/favorites/catalog.dart' show SenseFavOs;
import 'package:flutter_hbb/sense/screens/session/sense_remote_map.dart' show SenseMapDisplay;
import 'package:flutter_hbb/sense/screens/shared/chat/chat_controller.dart';
import 'package:flutter_hbb/sense/sense.dart';
import 'package:flutter_test/flutter_test.dart';

import '../chat/support.dart' show FakeCall, FakeFiles;
import '../controller_list/support.dart' show exampleHealth, exampleProjects;
import '../favorites/support.dart' show FakeFavIo, loadedModel, prefsJson;
import '../session_bar/fake_backend.dart' show FakeBackend;

String goldenFile(String name) => '../../goldens/mobile/$name.png';

/// True (skip) off Linux, or while the image has not been generated yet.
bool goldenSkip(String name) =>
    !Platform.isLinux || (!autoUpdateGoldenFiles && !File('test/goldens/mobile/$name.png').existsSync());

/// A phone: size and safe areas in points; [keyboard] = height of the iOS keyboard.
class Phone {
  const Phone(this.size, this.safe);
  final Size size;
  final EdgeInsets safe;

  static const se = Phone(Size(375, 667), EdgeInsets.only(top: 20));
  static const p15 = Phone(Size(393, 852), EdgeInsets.only(top: 59, bottom: 34));
  static const side = Phone(Size(852, 393), EdgeInsets.only(left: 59, right: 59, bottom: 21));
  static const seSide = Phone(Size(667, 375), EdgeInsets.zero);
}

Future<void> pumpPhone(WidgetTester tester, Widget child, {Phone phone = Phone.p15, double keyboard = 0}) async {
  tester.view.physicalSize = phone.size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: senseTheme(),
    home: Builder(
      builder: (context) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          disableAnimations: true,
          padding: keyboard > 0 ? phone.safe.copyWith(bottom: 0) : phone.safe,
          viewPadding: phone.safe,
          viewInsets: EdgeInsets.only(bottom: keyboard),
        ),
        child: Scaffold(
          backgroundColor: SenseColors.bg,
          resizeToAvoidBottomInset: false,
          body: SenseToastHost(child: child),
        ),
      ),
    ),
  ));
  await tester.pump();
}

/// Stands for the remote picture.
class FakePicture extends StatelessWidget {
  const FakePicture({super.key});

  @override
  Widget build(BuildContext context) => const SenseGlowScene(style: SenseGlowStyle.scene, child: SizedBox.expand());
}

const List<SenseMapDisplay> kDisplays = [
  SenseMapDisplay(index: 0, x: 0, y: 0, width: 1920, height: 1080, primary: true),
  SenseMapDisplay(index: 1, x: 1920, y: 0, width: 1920, height: 1080),
  SenseMapDisplay(index: 2, x: 3840, y: 0, width: 1080, height: 1920),
];

SenseMobileSession session({
  SenseMobileSessionInfo info = const SenseMobileSessionInfo(
      name: 'Media server A', stats: '58 fps · 21 ms', screenLabel: 'Ekran 2 · Ana salon', canCtrlAltDel: true, unread: 1),
  bool keysOpen = false,
  bool barOpen = true,
  Set<SenseMobileMod> mods = const {},
  List<String>? log,
}) =>
    SenseMobileSession(
      info: info,
      picture: const FakePicture(),
      padArea: (c) => c,
      keyboardField: const SizedBox.shrink(),
      keysOpen: keysOpen,
      barOpen: barOpen,
      mods: mods,
      onBar: (v) => log?.add('bar:$v'),
      onSheet: (k) => log?.add('sheet:${k.name}'),
      onKeyboard: (v) => log?.add('keyboard:$v'),
      onLeft: () => log?.add('left'),
      onRight: () => log?.add('right'),
      onMod: (m) => log?.add('mod:${m.name}'),
      onKey: (k) => log?.add('key:$k'),
      onCtrlAltDel: () => log?.add('cad'),
      onEnd: () => log?.add('end'),
    );

Widget tabs(Widget child, {int selected = 0}) => SenseMobileTabs(
      selected: selected,
      onSelect: (_) {},
      children: [for (var i = 0; i < 2; i++) i == selected ? child : const SizedBox()],
    );

SenseMobileComputers computers({
  List<SenseProject>? projects,
  SenseMobileListState state = SenseMobileListState.ready,
  bool stale = false,
  bool grantsMissing = false,
  SenseHealthCache? health,
  ValueChanged<String>? onOpen,
  Future<void> Function()? onRefresh,
}) =>
    SenseMobileComputers(
      projects: projects ?? exampleProjects(),
      state: state,
      stale: stale,
      grantsMissing: grantsMissing,
      health: health ?? exampleHealth(),
      onOpen: onOpen ?? (_) {},
      onRefresh: onRefresh ?? () async {},
    );

/// The sheet of one example computer over the list.
Widget detail(String id, {bool canConnect = true, List<String>? log}) {
  for (final p in exampleProjects()) {
    for (final c in p.computers) {
      if (c.id != id) continue;
      return SenseMobileSheetHost(
        page: tabs(computers()),
        onClose: () => log?.add('close'),
        sheet: SenseMobileComputerSheet(
          computer: c,
          project: p.name,
          health: exampleHealth(),
          canConnect: canConnect,
          ghostStart: true,
          onGhostStart: (v) => log?.add('ghost:$v'),
          onConnect: () => log?.add('connect'),
          onRelay: () => log?.add('relay'),
          onClose: () => log?.add('close'),
        ),
      );
    }
  }
  throw ArgumentError(id);
}

/// A Windows computer whose person chose these shortcuts.
Future<FakeBackend> exampleBackend({List<String> favorites = const [], FakeFavIo? io}) async {
  final fav = (io ?? FakeFavIo())
    ..prefs[SenseFavOs.win] = prefsJson(os: SenseFavOs.win, items: [for (final id in favorites) {'id': id, 'key': null}]);
  return FakeBackend()..favoritesModel = await loadedModel(fav);
}

SenseMobileActionsSheet actionsSheet(FakeBackend b, {List<String>? log}) => SenseMobileActionsSheet(
      name: 'Media server A',
      backend: b,
      ghostOn: true,
      ghostNote: null,
      onGhost: (v) => log?.add('ghost:$v'),
      onNote: (t) {
        if (t.trim().isEmpty) return false;
        log?.add('note:$t');
        return true;
      },
      notify: (m) => log?.add(m),
      onClose: () => log?.add('close'),
    );

SenseMobileViewSheet viewSheet(FakeBackend b, {List<String>? log}) => SenseMobileViewSheet(
      name: 'Media server A',
      backend: b,
      direct: false,
      onDirect: (v) => log?.add('direct:$v'),
      notify: (m) => log?.add(m),
      onClose: () => log?.add('close'),
    );

SenseMobileSettings settings({Future<void> Function()? onSignOut, ValueChanged<bool>? onDirect}) => SenseMobileSettings(
      account: 'Ayşe Örnek',
      version: 23,
      ghostStart: true,
      onGhostStart: (_) {},
      direct: false,
      onDirect: onDirect ?? (_) {},
      onLicenses: () {},
      onSource: () {},
      onSignOut: onSignOut ?? () async {},
    );

SenseChatController exampleChat({List<String>? sent, FakeCall? call}) => SenseChatController(
      sendText: (t) => sent?.add(t),
      files: FakeFiles(),
      call: call ?? FakeCall(),
      now: () => DateTime(2026, 12, 29, 14, 2),
      pollEvery: Duration.zero,
    );
