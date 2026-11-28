// Sense Remote (Sürüm 13, #166 review O-1): is a connection page that goes away only being
// rebuilt by the tree (keep its session), or closed (close its session)?
//
// The tab key is the computer's id, so after "Bitir" a quick new connection to the same computer
// puts a NEW page under the SAME key while the old page (hidden window: no frames, late
// dispose) is still going. Comparing keys called the old page "tree churn" and its session was
// never closed: an invisible open connection. The page object itself tells them apart: a page
// that is only rebuilt is the same object the tab still holds.

/// True when [page] is still the page of one of the tabs ([tabPages]) and the page was not
/// closed on purpose ([explicitClose]: the stock "move to new window" / close mark).
bool senseIsTreeChurn({required bool? explicitClose, required Iterable<Object?> tabPages, required Object page}) {
  if (explicitClose != null) return false;
  return tabPages.any((p) => identical(p, page));
}

/// Pages of each id that are mounted now. A page closed while a newer page of the same id is
/// up must not clean the newer one's shared state.
class SenseMountedPages {
  final Map<String, int> _count = {};

  void add(String id) => _count[id] = (_count[id] ?? 0) + 1;

  void remove(String id) {
    final n = (_count[id] ?? 0) - 1;
    if (n > 0) {
      _count[id] = n;
    } else {
      _count.remove(id);
    }
  }

  bool contains(String id) => _count.containsKey(id);
}
