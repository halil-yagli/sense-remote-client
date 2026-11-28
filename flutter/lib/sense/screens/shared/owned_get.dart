// Sense Remote (Sürüm 13, B-11): the GetX record of a side window page (files `ft_<id>`, tunnel
// `pf_<id>`) belongs to that page's own session (its FFI), not to the computer's id. A new page
// of the same computer replaces an older page's record; the late close of an old page deletes
// only its own. (The connecting cards follow the same rule in `SenseConnectCards` with
// `session:`; the owner bookkeeping there is `SenseOwnerRegistry`.)
import 'package:get/get.dart';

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
