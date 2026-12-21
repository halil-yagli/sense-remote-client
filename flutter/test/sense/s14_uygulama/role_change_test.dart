// Sürüm 14 UY14 (#34, 7b A4/A9): a role change that cannot finish leaves a way back.
import 'dart:async';

import 'package:flutter_hbb/sense/screens/host/role/role_category.dart';
import 'package:flutter_hbb/sense/strings/host.dart';
import 'package:flutter_test/flutter_test.dart';

import '../host/host_support.dart';

class _ThrowingRole extends FakeRole {
  @override
  Future<String> begin(String target) async => throw StateError('bridge');
}

/// The bridge after the role was stored: the new roles, and still "restarting" (it stays so until
/// the process ends).
class _StuckRestart extends FakeRole {
  bool stored = false;
  @override
  Future<String> changeStatus() async {
    stored = true;
    return '{"stage":"restarting"}';
  }

  @override
  Future<String> status() async => stored
      ? '{"roles":["host","controller"],"pending":{"target":"both","stage":"restarting"},"error":null}'
      : await super.status();
}

void main() {
  test('applying for too long: gives up with a message and a way back (Vazgeç)', () async {
    var t = kNow;
    final fake = FakeRole(roles: ['host'])..statuses = ['{"stage":"applying"}'];
    final c = SenseRoleController(fake, interval: const Duration(days: 1), now: () => t);
    await c.load();
    c.toggle(SenseRole.controller);
    await c.verify();
    expect(c.stage, SenseRoleStage.login);
    await c.tick();
    expect(c.stage, SenseRoleStage.applying);
    t += 100;
    await c.tick();
    expect(c.stage, SenseRoleStage.applying, reason: 'the admin approval may take a while');
    t += 100;
    await c.tick();
    expect(c.stage, SenseRoleStage.idle);
    expect(c.error, SenseHostStrings.roleErrApplyTimeout);
    expect(fake.calls.last, 'cancel');
    expect(c.changed, isTrue, reason: 'the choice stays; Vazgeç goes back');
    c.reset();
    expect(c.changed, isFalse);
    c.dispose();
  });

  test('reopen fails: after the wait the controller leaves "restarting" and says so', () async {
    var restarted = 0;
    final fake = FakeRole(roles: ['host'])..statuses = ['{"stage":"restarting"}'];
    final c = SenseRoleController(fake,
        interval: const Duration(days: 1),
        now: () => kNow,
        onRestart: () => restarted++,
        reopenWait: const Duration(milliseconds: 30));
    await c.load();
    c.toggle(SenseRole.controller);
    await c.verify();
    await c.tick();
    expect(c.stage, SenseRoleStage.restarting);
    expect(restarted, 1);
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(c.stage, SenseRoleStage.idle);
    expect(c.error, SenseHostStrings.roleErrReopen);
    c.dispose();
  });

  test('reopen fails while the bridge still says "restarting": the message stays, the roles are read', () async {
    final fake = _StuckRestart();
    final c = SenseRoleController(fake,
        interval: const Duration(days: 1), now: () => kNow, reopenWait: const Duration(milliseconds: 30));
    await c.load();
    c.toggle(SenseRole.controller);
    await c.verify();
    await c.tick();
    expect(c.stage, SenseRoleStage.restarting);
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(c.stage, SenseRoleStage.idle);
    expect(c.error, SenseHostStrings.roleErrReopen);
    expect(c.current, {SenseRole.host, SenseRole.controller});
    c.dispose();
  });

  test('the page opened again during a hanging reopen gets out as well', () async {
    final fake = _StuckRestart()..stored = true;
    final c = SenseRoleController(fake,
        interval: const Duration(days: 1), now: () => kNow, reopenWait: const Duration(milliseconds: 30));
    await c.load();
    expect(c.stage, SenseRoleStage.restarting);
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(c.stage, SenseRoleStage.idle);
    expect(c.error, SenseHostStrings.roleErrReopen);
    c.dispose();
  });

  test('reopen works (the process ends): nothing else happens while it is still restarting', () async {
    final fake = FakeRole(roles: ['host'])..statuses = ['{"stage":"restarting"}'];
    final c = SenseRoleController(fake,
        interval: const Duration(days: 1), now: () => kNow, reopenWait: const Duration(seconds: 30));
    await c.load();
    c.toggle(SenseRole.controller);
    await c.verify();
    await c.tick();
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(c.stage, SenseRoleStage.restarting);
    c.dispose(); // cancels the wait
  });

  test('a begin that throws does not leave "Hazırlanıyor" locked', () async {
    final c = SenseRoleController(_ThrowingRole(), interval: const Duration(days: 1), now: () => kNow);
    await c.load();
    c.toggle(SenseRole.controller);
    await c.verify();
    expect(c.stage, SenseRoleStage.idle);
    expect(c.error, SenseHostStrings.errUnavailable);
    c.dispose();
  });

  test('Vazgeç in the preparing step drops the late answer and its sign-in', () async {
    final gate = Completer<String>();
    final fake = _SlowRole(gate.future);
    final c = SenseRoleController(fake, interval: const Duration(days: 1), now: () => kNow);
    await c.load();
    c.toggle(SenseRole.controller);
    final v = c.verify();
    expect(c.stage, SenseRoleStage.starting);
    await c.cancelVerify();
    expect(c.stage, SenseRoleStage.idle);
    gate.complete('{"pairing_code":"731054","url":"https://x/y","expires_at":${kNow + 100}}');
    await v;
    expect(c.stage, SenseRoleStage.idle, reason: 'the late answer is not shown');
    expect(fake.calls.where((x) => x == 'cancel').length, 2, reason: 'cancelled again for the late sign-in');
    c.dispose();
  });
}

class _SlowRole extends FakeRole {
  _SlowRole(this.answer);
  final Future<String> answer;
  @override
  Future<String> begin(String target) => answer;
}
