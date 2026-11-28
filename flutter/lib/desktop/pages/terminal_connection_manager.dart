import 'package:flutter/foundation.dart';
import 'package:get/get.dart';
import '../../models/model.dart';

/// Manages terminal connections to ensure one FFI instance per peer
class TerminalConnectionManager {
  static final Map<String, FFI> _connections = {};
  static final Map<String, int> _connectionRefCount = {};
  
  // Track service IDs per peer
  static final Map<String, String> _serviceIds = {};

  /// Get or create an FFI instance for a peer
  static FFI getConnection({
    required String peerId,
    required String? password,
    String loginMethod = '',
    required bool? isSharedPassword,
    required bool? forceRelay,
    required String? connToken,
  }) {
    final existingFfi = _connections[peerId];
    if (existingFfi != null && !existingFfi.closed) {
      // Increment reference count
      _connectionRefCount[peerId] = (_connectionRefCount[peerId] ?? 0) + 1;
      debugPrint('[TerminalConnectionManager] Reusing existing connection for peer $peerId. Reference count: ${_connectionRefCount[peerId]}');
      return existingFfi;
    }

    // Create new FFI instance for first terminal
    debugPrint('[TerminalConnectionManager] Creating new terminal connection for peer $peerId');
    final ffi = FFI(null);
    ffi.start(
      peerId,
      password: password,
      loginMethod: loginMethod,
      isSharedPassword: isSharedPassword,
      forceRelay: forceRelay,
      connToken: connToken,
      isTerminal: true,
    );
    
    _connections[peerId] = ffi;
    _connectionRefCount[peerId] = 1;
    
    // Register the FFI instance with Get for dependency injection
    Get.put<FFI>(ffi, tag: 'terminal_$peerId');
    
    debugPrint('[TerminalConnectionManager] New connection created. Total connections: ${_connections.length}');
    return ffi;
  }

  /// Sense Remote (Sürüm 13, B-4): connections no tab holds any more, with the pages still to
  /// release them (identity of the FFI → references left).
  static final Map<FFI, int> _orphans = {};

  /// Sense Remote (Sürüm 13, B-4): the connection of [peerId] belongs to no tab any more (its
  /// pages were closed but not disposed yet, e.g. in the hidden window). It is taken out so a
  /// new tab starts its own connection (with its card); the old pages' late release closes it.
  static void forgetOrphan(String peerId) {
    final ffi = _connections.remove(peerId);
    final refs = _connectionRefCount.remove(peerId) ?? 0;
    if (ffi == null) return;
    final tag = 'terminal_$peerId';
    if (Get.isRegistered<FFI>(tag: tag) && identical(Get.find<FFI>(tag: tag), ffi)) {
      Get.delete<FFI>(tag: tag);
    }
    if (refs <= 0) {
      ffi.close();
    } else {
      _orphans[ffi] = refs;
    }
  }

  /// Release a connection reference
  /// Sense Remote (Sürüm 13, B-4): with [ffi], a page of a forgotten connection releases only
  /// that one (never the newer connection of the same computer).
  static void releaseConnection(String peerId, {FFI? ffi}) {
    if (ffi != null && _orphans.containsKey(ffi)) {
      final left = _orphans[ffi]! - 1;
      if (left <= 0) {
        _orphans.remove(ffi);
        ffi.close();
      } else {
        _orphans[ffi] = left;
      }
      return;
    }
    final refCount = _connectionRefCount[peerId] ?? 0;
    debugPrint('[TerminalConnectionManager] Releasing connection for peer $peerId. Current ref count: $refCount');
    
    if (refCount <= 1) {
      // Last reference, close the connection
      final ffi = _connections[peerId];
      if (ffi != null) {
        debugPrint('[TerminalConnectionManager] Closing connection for peer $peerId (last reference)');
        ffi.close();
        _connections.remove(peerId);
        _connectionRefCount.remove(peerId);
        Get.delete<FFI>(tag: 'terminal_$peerId');
      }
    } else {
      // Decrement reference count
      _connectionRefCount[peerId] = refCount - 1;
      debugPrint('[TerminalConnectionManager] Connection still in use. New ref count: ${_connectionRefCount[peerId]}');
    }
  }

  /// Check if a connection exists for a peer
  static bool hasConnection(String peerId) {
    final ffi = _connections[peerId];
    return ffi != null && !ffi.closed;
  }
  
  /// Sense Remote (Sürüm 13, B-4): the connection of [peerId] is up (the peer info came).
  /// A connection still at its card (offline, password, busy) is not.
  static bool isConnected(String peerId) {
    final ffi = _connections[peerId];
    if (ffi == null || ffi.closed) return false;
    try {
      return ffi.ffiModel.pi.isSet.value;
    } catch (_) {
      return false;
    }
  }

  /// Get existing connection without creating new one
  static FFI? getExistingConnection(String peerId) {
    return _connections[peerId];
  }

  /// Get connection count for debugging
  static int getConnectionCount() => _connections.length;
  
  /// Get terminal count for a peer
  static int getTerminalCount(String peerId) => _connectionRefCount[peerId] ?? 0;
  
  /// Get service ID for a peer
  static String? getServiceId(String peerId) => _serviceIds[peerId];
  
  /// Set service ID for a peer
  static void setServiceId(String peerId, String serviceId) {
    _serviceIds[peerId] = serviceId;
    debugPrint('[TerminalConnectionManager] Service ID for $peerId: $serviceId');
  }
}

/// Sense Remote (Sürüm 13, B-4): may a new terminal tab of a computer open now? A tab of a
/// connection still at its card (not up yet) would share that dead connection with no card of
/// its own (an empty black terminal); the computer's first tab, with the card, is shown instead.
bool senseTerminalMayAddTab({required bool hasConnection, required bool connected}) =>
    !hasConnection || connected;

/// Sense Remote (Sürüm 13, B-4): a connection of the computer is there but none of the window's
/// tabs holds it (closed tabs, pages not disposed yet): the new tab must not share it.
bool senseTerminalOrphan({required bool hasConnection, required bool hasTab}) =>
    hasConnection && !hasTab;
