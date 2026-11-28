// Sense Remote (Sürüm 13, B-1, B-11): the connecting cards and the GetX record of a side
// window page (files, terminal, tunnel) belong to that page's own session, not to the
// computer's id. A new page of the same computer always starts with fresh ones; the late
// close of an old page removes only its own (the rule of `SenseSessionHub.unregisterConnect`).
import 'package:get/get.dart';

import '../session/layers/connect_cards.dart';

abstract final class SenseSideCards {
  /// The card controller of [id] for a page that just started its own session: a controller
  /// left by an older page of the same computer (its session is over) goes first.
  static SenseConnectController open(String id,
      {required SenseConnectKind kind, required SenseConnectHost host}) {
    if (SenseConnectCards.find(id) != null) SenseConnectCards.remove(id);
    return SenseConnectCards.controllerFor(id, kind: kind, host: host);
  }

  /// The page that opened [mine] closes: removed only while it is still the one of [id].
  static void close(String id, SenseConnectController? mine) {
    if (mine != null && identical(SenseConnectCards.find(id), mine)) SenseConnectCards.remove(id);
  }
}

/// GetX record of a page's own session object (the [FFI] under tag `ft_<id>`, `pf_<id>`).
abstract final class SenseOwnedGet {
  /// Records [value] under [tag]; an older page's record under the same tag goes first
  /// (`Get.put` keeps an existing record and would hand the old session to the new page).
  static void put<T extends Object>(String tag, T value) {
    if (Get.isRegistered<T>(tag: tag) && !identical(Get.find<T>(tag: tag), value)) {
      Get.delete<T>(tag: tag, force: true);
    }
    Get.put<T>(value, tag: tag);
  }

  /// Deletes the record under [tag] only while it is still [value].
  static void delete<T extends Object>(String tag, T value) {
    if (Get.isRegistered<T>(tag: tag) && identical(Get.find<T>(tag: tag), value)) {
      Get.delete<T>(tag: tag);
    }
  }
}
