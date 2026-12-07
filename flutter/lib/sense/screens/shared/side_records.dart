// Sense Remote (Sürüm 14, KG, D13-3): the GetX record and shared state of a side window page
// (here the camera window) belong to that page's own session. The camera window's dispose
// awaits the close, so a quick close-and-open of the same computer builds the new page BEFORE
// the old one finishes: the old page must not delete the new page's FFI record or the shared
// state (`CurrentDisplayState`, …) of the same computer id. Same rule as `remote_page.dart`
// (Sürüm 13, #166 O-1), kept here so it can be tested without a window.
import 'package:get/get.dart';

import 'owned_get.dart';
import 'page_churn.dart';

class SenseSideRecords<T extends Object> {
  final SenseMountedPages _mounted = SenseMountedPages();

  /// A page of [id] came up: its session replaces an older page's record.
  void enter(String id, T session) {
    SenseOwnedGet.put<T>(id, session);
    _mounted.add(id);
  }

  /// First line of the page's dispose (before any await): this page no longer counts as up.
  void unmount(String id) => _mounted.remove(id);

  /// Last lines of the page's dispose (after the awaits): drops this page's own record. True
  /// when no newer page of [id] is up, so the id's shared state may go too.
  bool release(String id, T session) {
    SenseOwnedGet.delete<T>(id, session);
    return !_mounted.contains(id);
  }

  /// The record under [id] (tests).
  static T? recordOf<T extends Object>(String id) => Get.isRegistered<T>(tag: id) ? Get.find<T>(tag: id) : null;
}
