// In a release build the network log is off: no interceptor on the client, nothing
// kept in memory, no file written, and the folder an older build left behind is
// deleted. A debug build keeps all of it.
//
// A test run is a debug run, so a release build is stood in for with
// NetworkLogging.enabledForTesting = false.

import 'dart:io';

import 'package:base_network/base_dio_client.dart';
import 'package:base_network/helper/network_file_logger.dart';
import 'package:base_network/helper/network_log_interceptor.dart';
import 'package:base_network/helper/network_logging.dart';
import 'package:base_network/models/api_error.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

/// Points the app-wide `FileLogger()` (the one the interceptor writes through) at
/// a temp folder, as the other logging tests do.
class _FakePathProvider extends PathProviderPlatform {
  _FakePathProvider(this.basePath);

  final String basePath;

  /// Makes the documents folder lookup throw, as a platform that is not ready can.
  bool failLookup = false;

  @override
  Future<String?> getApplicationDocumentsPath() async {
    if (failLookup) throw StateError('platform not ready');
    return basePath;
  }
}

class _Client extends BaseDioClient {
  @override
  String get accessToken => 'token';

  @override
  Future<bool> get checkConnectivity async => true;

  @override
  Object get noInternetException => 'offline';

  @override
  void onRequestSubmit() {}

  @override
  void onErrorOccurred(final DioException e, final Object? request) {}

  @override
  void handleFallbackUrl(final Uri uri) {}

  @override
  Future<bool> newTokenFound(final UnauthorizedException failure) async => false;

  @override
  bool shouldFireUnAuthorized(final String endUrl) => false;

  @override
  void callCleverTap(final String s, final Map<String, String> map) {}
}

class _Next extends RequestInterceptorHandler {
  bool forwarded = false;

  @override
  void next(final RequestOptions requestOptions) => forwarded = true;
}

class _NextError extends ErrorInterceptorHandler {
  bool forwarded = false;

  @override
  void next(final DioException error) => forwarded = true;
}

RequestOptions _request() => RequestOptions(
      path: 'https://api.example.test/v3/quotes?client=C1',
      method: 'GET',
      headers: <String, dynamic>{'Authorization': 'Bearer token'},
    );

Response<dynamic> _response(final int status) => Response<dynamic>(
      requestOptions: _request(),
      statusCode: status,
      statusMessage: 'x',
      data: 'abc',
    );

void main() {
  late Directory docs;
  late Directory singletonDocs;
  late _FakePathProvider pathProvider;

  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    singletonDocs = Directory.systemTemp.createTempSync('network_logging_singleton_');
    pathProvider = _FakePathProvider(singletonDocs.path);
    PathProviderPlatform.instance = pathProvider;
  });

  tearDownAll(() {
    if (singletonDocs.existsSync()) singletonDocs.deleteSync(recursive: true);
  });

  /// The folder an older build wrote, with two files in it.
  Directory oldFolder() {
    final Directory folder = Directory('${docs.path}/network_logs')..createSync(recursive: true);
    File('${folder.path}/network_log000.txt').writeAsStringSync('[NETWORK] GET https://api.example.test/v3/quotes');
    File('${folder.path}/network_log001.txt').writeAsStringSync('[NETWORK] POST https://api.example.test/v3/order');
    return folder;
  }

  FileLogger fileLogger() => FileLogger.forTesting(documentsDirectory: () async => docs);

  /// Waits until [done] holds, up to two seconds. For work a client starts on its own.
  Future<bool> eventually(final bool Function() done) async {
    final Stopwatch watch = Stopwatch()..start();
    while (watch.elapsed < const Duration(seconds: 2)) {
      if (done()) return true;
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    return done();
  }

  setUp(() => docs = Directory.systemTemp.createTempSync('network_logging_test_'));

  tearDown(() {
    NetworkLogging.enabledForTesting = kDebugMode;
    if (docs.existsSync()) docs.deleteSync(recursive: true);
  });

  group('the switch', () {
    test('follows the build mode', () {
      expect(NetworkLogging.enabled, kDebugMode);
    });
  });

  group('the client', () {
    test('a release build has no network logger interceptor', () {
      NetworkLogging.enabledForTesting = false;

      final List<Interceptor> attached = _Client().interceptorsForTesting;

      expect(attached.whereType<NetworkLoggerInterceptor>(), isEmpty);
    });

    test('a debug build has the network logger interceptor', () {
      NetworkLogging.enabledForTesting = true;

      final List<Interceptor> attached = _Client().interceptorsForTesting;

      expect(attached.whereType<NetworkLoggerInterceptor>(), hasLength(1));
    });

    test('the list helper drops only the logger when it is off', () {
      final List<Interceptor> off = baseInterceptorsFor(logNetwork: false);
      final List<Interceptor> on = baseInterceptorsFor(logNetwork: true);

      expect(off.whereType<NetworkLoggerInterceptor>(), isEmpty);
      expect(on.whereType<NetworkLoggerInterceptor>(), hasLength(1));
      expect(on.length - off.length, 1, reason: 'the rest of the list is the same');
    });
  });

  group('the interceptor', () {
    test('release: passes every call on and keeps nothing', () {
      NetworkLogging.enabledForTesting = false;
      final NetworkLoggerInterceptor interceptor = NetworkLoggerInterceptor()..clearLogs();
      final _Next request = _Next();
      final _NextError error = _NextError();

      interceptor.onRequest(_request(), request);
      interceptor.onResponse(_response(200), ResponseInterceptorHandler());
      interceptor.onError(
        DioException(requestOptions: _request(), response: _response(500), type: DioExceptionType.badResponse),
        error,
      );

      expect(request.forwarded, isTrue, reason: 'the call still goes through');
      expect(error.forwarded, isTrue);
      expect(interceptor.networkLogs, isEmpty);
    });

    test('debug: keeps the calls, as before', () {
      NetworkLogging.enabledForTesting = true;
      final NetworkLoggerInterceptor interceptor = NetworkLoggerInterceptor()..clearLogs();

      interceptor.onRequest(_request(), _Next());
      interceptor.onResponse(_response(200), ResponseInterceptorHandler());

      expect(interceptor.networkLogs, hasLength(1));
      interceptor.clearLogs();
    });
  });

  group('the file logger', () {
    test('release: writes nothing and creates no folder', () async {
      NetworkLogging.enabledForTesting = false;
      final FileLogger logger = fileLogger();

      await logger.writeLog('GET https://api.example.test/v3/quotes');
      await logger.initialize();

      expect(Directory('${docs.path}/network_logs').existsSync(), isFalse);
      expect(docs.listSync(), isEmpty);
    });

    test('release: reads nothing and has no log path', () async {
      NetworkLogging.enabledForTesting = false;
      final FileLogger logger = fileLogger();

      expect(await logger.readLogs(maxLines: 10), isEmpty);
      expect(await logger.currentLogPath, isEmpty);
      expect(docs.listSync(), isEmpty, reason: 'even reading must not create the folder');
    });

    test('release: initialize deletes the folder an older build left, files and all', () async {
      final Directory folder = oldFolder();
      expect(folder.existsSync(), isTrue);
      NetworkLogging.enabledForTesting = false;

      await fileLogger().initialize();

      expect(folder.existsSync(), isFalse);
    });

    test('release: reading or clearing also removes the leftovers, and a second call is harmless', () async {
      final Directory folder = oldFolder();
      NetworkLogging.enabledForTesting = false;
      final FileLogger logger = fileLogger();

      await logger.readLogs();
      await logger.clearLogs();
      await logger.initialize();

      expect(folder.existsSync(), isFalse);
    });

    test('release: with no leftovers initialize does nothing and does not throw', () async {
      NetworkLogging.enabledForTesting = false;

      await fileLogger().initialize();

      expect(docs.listSync(), isEmpty);
    });

    test('release: a folder created later in the same run is deleted by the next launch', () async {
      NetworkLogging.enabledForTesting = false;
      await fileLogger().initialize();
      final Directory folder = oldFolder();

      await fileLogger().initialize();

      expect(folder.existsSync(), isFalse);
    });

    test('debug: still writes, reads and clears', () async {
      NetworkLogging.enabledForTesting = true;
      final FileLogger logger = fileLogger();

      await logger.writeLog('hello', level: 'INFO');
      final List<String> lines = await logger.readLogs(maxLines: 10);

      expect(lines.join('\n'), contains('hello'));
      expect(await logger.currentLogPath, contains('network_log'));
      expect(Directory('${docs.path}/network_logs').existsSync(), isTrue);

      await logger.clearLogs();
      expect(await logger.readLogs(maxLines: 10), isEmpty);
    });

    test('debug: does not delete the folder', () async {
      final Directory folder = oldFolder();
      NetworkLogging.enabledForTesting = true;

      await fileLogger().initialize();

      expect(folder.existsSync(), isTrue);
    });
  });

  group('a client cleans up on its own', () {
    // The app-wide FileLogger() is one object for the whole run, so each test
    // starts it fresh and clears what the one before left.
    setUp(() {
      FileLogger().resetLeftoverCleanupForTesting();
      final Directory folder = Directory('${singletonDocs.path}/network_logs');
      if (folder.existsSync()) folder.deleteSync(recursive: true);
    });

    tearDown(() => pathProvider.failLookup = false);

    Directory leftover() {
      final Directory folder = Directory('${singletonDocs.path}/network_logs')..createSync(recursive: true);
      File('${folder.path}/network_log000.txt').writeAsStringSync('[NETWORK] GET https://api.example.test/v3/quotes');
      return folder;
    }

    test('a release client deletes the old folder although nobody called initialize()', () async {
      final Directory folder = leftover();
      NetworkLogging.enabledForTesting = false;

      _Client();

      expect(await eventually(() => !folder.existsSync()), isTrue);
    });

    test('a debug client leaves the folder alone', () async {
      final Directory folder = leftover();
      NetworkLogging.enabledForTesting = true;

      _Client();
      await Future<void>.delayed(const Duration(milliseconds: 200));

      expect(folder.existsSync(), isTrue);
    });

    test('a release client is still built when the cleanup cannot run, and nothing escapes', () async {
      leftover();
      NetworkLogging.enabledForTesting = false;
      pathProvider.failLookup = true;

      expect(_Client.new, returnsNormally);
      await Future<void>.delayed(const Duration(milliseconds: 200));

      pathProvider.failLookup = false;
      FileLogger().resetLeftoverCleanupForTesting();
    });
  });

  group('leftovers that cannot all be deleted', () {
    // A file in a read-only folder cannot be deleted by the owner.
    void lock(final Directory dir) => Process.runSync('chmod', <String>['555', dir.path]);
    void unlock(final Directory dir) => Process.runSync('chmod', <String>['755', dir.path]);
    final bool canTest = !Platform.isWindows;

    test('one file that cannot be deleted does not keep the others, and the rest goes next time', () async {
      final Directory folder = oldFolder();
      final Directory locked = Directory('${folder.path}/locked')..createSync();
      File('${locked.path}/blocked.txt').writeAsStringSync('x');
      lock(locked);
      NetworkLogging.enabledForTesting = false;
      final FileLogger logger = fileLogger();
      try {
        await logger.initialize();

        expect(File('${folder.path}/network_log000.txt').existsSync(), isFalse);
        expect(File('${folder.path}/network_log001.txt').existsSync(), isFalse);
      } finally {
        unlock(locked);
      }

      // The blocker is gone: the next call finishes the job, so the failure was
      // not remembered as "done".
      await logger.initialize();

      expect(folder.existsSync(), isFalse);
    }, skip: canTest ? false : 'needs POSIX permissions');
  });
}
