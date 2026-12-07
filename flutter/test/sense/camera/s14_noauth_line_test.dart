// Sürüm 14 (Y4): the camera bar must not say "bağlanıyor" while the permission is off.
import 'package:flutter_hbb/sense/screens/camera/sense_camera_bar.dart';
import 'package:flutter_hbb/sense/strings/camera.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('no permission: the line names the camera, not "Kamera bağlanıyor…" (the box says why)', () {
    const s = SenseCameraBarState(name: 'PC', problem: SenseCameraProblem.noAuth);
    expect(s.line, 'Kamera 1');
  });

  test('the hint under it says the permission is off at the panel', () {
    expect(SenseCameraStrings.hintNoAuth, contains('panelden kapalı'));
    expect(SenseCameraStrings.hint, contains('panelden açık'));
  });
}
