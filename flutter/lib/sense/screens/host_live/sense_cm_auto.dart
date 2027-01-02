// Sense Remote (#218): the Host card that opened by itself goes back to the icon.
//
// The card opens by itself while a login waits for an answer, which is also the moment a
// password is being checked. It never closed again, so it stayed on top of the Host's screen for
// the whole session. The Controller does not see the card (#109) and may not click on it, so
// everything under it was dead for the Controller. Pure logic, no window calls.

enum SenseCmAutoStep { none, open, close }

class SenseCmAutoCard {
  bool _auto = false;
  final Set<int> _dismissed = {};

  /// Connections in [waiting] the person at the Host has not put aside with "–".
  bool attention(Set<int> waiting) {
    _dismissed.retainAll(waiting);
    return waiting.any((id) => !_dismissed.contains(id));
  }

  /// "–" while somebody waits: the card does not come back for these.
  void dismiss(Set<int> waiting) => _dismissed.addAll(waiting);

  /// [attention]: a peer waits for an answer. [live]: a connection is on. [inCall]: the person
  /// at the Host is in a voice call and uses the card. [opening]: the card is on its way open.
  SenseCmAutoStep next(
      {required bool attention, required bool open, required bool live, required bool inCall, bool opening = false}) {
    if (attention) {
      if (open) return SenseCmAutoStep.none;
      _auto = true;
      return SenseCmAutoStep.open;
    }
    if (!_auto) return SenseCmAutoStep.none;
    // Still on its way open: it is closed once it is there.
    if (!open && opening) return SenseCmAutoStep.none;
    // Closed already, in use, or every connection ended ("Bağlantı sona erdi" needs the card).
    if (!open || inCall || !live) {
      _auto = false;
      return SenseCmAutoStep.none;
    }
    // Stays set until the card is really closed: a close while the window is busy is retried.
    return SenseCmAutoStep.close;
  }
}
