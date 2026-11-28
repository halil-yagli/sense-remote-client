// Sense Remote (Sürüm 13, #177): who owns a per-connection thing and how many mounted widgets
// hold it.
//
// A connection window rebuilds its body when the peer info comes (a layer is put in front of
// the cards) and again when the first picture comes (the body goes into BlockableOverlay).
// Each time a layer widget is mounted anew with the SAME owner (controller, message handler):
// the new widget's initState runs BEFORE the old widget's dispose. A plain map lost the entry
// on that old dispose (the timer stopped, the hub entry went), and the "Bağlanılıyor" card never
// went away (#177; #150 was the same trap for the layer controller).
//
// Rules:
//  - [hold] counts one more mounted widget of [owner]; another owner takes the id over.
//  - [release] counts one down and frees the id only when the LAST holder of the SAME owner
//    left. A release by an owner that no longer owns the id changes nothing (an old page that
//    goes away late never removes the new page's entry).
//  - Owners are compared with `==` (a method torn off twice is `==`, not `identical`).
class SenseOwnerRegistry<T extends Object> {
  final Map<String, T> _owners = {};
  final Map<String, int> _holds = {};

  /// The owner of [id], if any.
  T? operator [](String id) => _owners[id];

  /// How many mounted widgets hold [id] for its owner (0 when free).
  int holds(String id) => _holds[id] ?? 0;

  /// [owner] is the owner of [id] now.
  bool owns(String id, Object? owner) => owner != null && _owners.containsKey(id) && _owners[id] == owner;

  /// One more holder of [owner] for [id]. Returns true when [owner] was not the owner before
  /// (the caller sets the thing up); a different old owner is dropped with all its holds.
  bool hold(String id, T owner) {
    final fresh = !owns(id, owner);
    if (fresh) {
      _owners[id] = owner;
      _holds[id] = 0;
    }
    _holds[id] = (_holds[id] ?? 0) + 1;
    return fresh;
  }

  /// One holder of [owner] for [id] left. Returns true when it was the last one and [id] is free
  /// now (the caller tears the thing down). False when holders remain or [owner] is not the owner.
  bool release(String id, T owner) {
    if (!owns(id, owner)) return false;
    final left = holds(id) - 1;
    if (left > 0) {
      _holds[id] = left;
      return false;
    }
    _owners.remove(id);
    _holds.remove(id);
    return true;
  }

  /// [owner] takes [id] without a holder (a store entry, not a mounted widget).
  void put(String id, T owner) {
    if (owns(id, owner)) return;
    _owners[id] = owner;
    _holds[id] = 0;
  }

  /// Frees [id]. With [only], only when [only] is its owner. Returns the owner that was dropped.
  T? drop(String id, {Object? only}) {
    if (only != null && !owns(id, only)) return null;
    _holds.remove(id);
    return _owners.remove(id);
  }
}
