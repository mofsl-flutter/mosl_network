import 'package:flutter/foundation.dart';

/// Whether the network log is on: the in-memory list of calls and the log file
/// (`network_logs` in the app's documents folder).
///
/// Debug builds only. A log file in the documents folder shows up in the iOS
/// Files app, where anyone holding the phone can open it, and each entry names
/// an API the app called. A release build has no use for it, so there it is off:
/// the interceptor is not attached, nothing is kept in memory, no file is
/// written, and a folder an older build left behind is deleted (see
/// `FileLogger.initialize`).
///
/// Every part of the network log asks here, so the whole of it turns off together.
class NetworkLogging {
  NetworkLogging._();

  static bool _enabled = kDebugMode;

  /// True in debug builds, false in profile and release builds.
  static bool get enabled => _enabled;

  /// Test-only: stands in for a release build (`false`) or a debug build (`true`).
  /// Put it back to `kDebugMode` afterwards.
  @visibleForTesting
  static set enabledForTesting(final bool value) => _enabled = value;
}
