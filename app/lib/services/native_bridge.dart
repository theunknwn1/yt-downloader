import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../models/progress_event.dart';
import '../models/video_info.dart';
import 'desktop_media_engine.dart';

export '../models/progress_event.dart';

class NativeBridge {
  static const MethodChannel _ytdlChannel = MethodChannel(
    'com.mediastudio.app/ytdl',
  );
  static const EventChannel _ytdlProgressChannel = EventChannel(
    'com.mediastudio.app/ytdl_progress',
  );
  static const EventChannel _sharedLinksChannel = EventChannel(
    'com.mediastudio.app/shared_links',
  );
  static const MethodChannel _storageChannel = MethodChannel(
    'com.mediastudio.app/storage',
  );

  static Stream<YtdlProgressEvent>? _progressStream;
  static Stream<String>? _sharedLinksStream;

  static Stream<String> get sharedLinksStream {
    if (!Platform.isAndroid) return const Stream.empty();
    _sharedLinksStream ??= _sharedLinksChannel
        .receiveBroadcastStream()
        .map((e) => (e ?? '').toString())
        .where((s) => s.isNotEmpty)
        .asBroadcastStream();
    return _sharedLinksStream!;
  }

  static Stream<YtdlProgressEvent> get progressStream {
    if (Platform.isWindows) {
      return DesktopMediaEngine.progressStream;
    }
    if (!Platform.isAndroid) {
      return const Stream.empty();
    }
    _progressStream ??= _ytdlProgressChannel.receiveBroadcastStream().map((
      event,
    ) {
      final map = Map<String, dynamic>.from(event as Map);
      return YtdlProgressEvent(
        processId: (map['processId'] ?? '').toString(),
        phase: (map['phase'] ?? '').toString(),
        percent: (map['percent'] as num?)?.toDouble() ?? 0.0,
        downloadedBytes: (map['downloadedBytes'] as num?)?.toInt() ?? 0,
        totalBytes: (map['totalBytes'] as num?)?.toInt() ?? 0,
        totalBytesEstimate: (map['totalBytesEstimate'] as num?)?.toInt() ?? 0,
        speedBytesPerSec: (map['speedBytesPerSec'] as num?)?.toInt() ?? 0,
        etaSeconds: (map['etaSeconds'] as num?)?.toInt() ?? 0,
        message: (map['message'] ?? '').toString(),
      );
    }).asBroadcastStream();
    return _progressStream!;
  }

  static Future<Map<String, dynamic>> checkYtdlAvailability() async {
    if (Platform.isWindows) {
      return DesktopMediaEngine.checkAvailability();
    }
    if (!Platform.isAndroid) {
      return {
        'available': false,
        'error': 'iOS uses the on-device Dart extractor',
      };
    }
    try {
      var status = Map<String, dynamic>.from(
        await _ytdlChannel.invokeMethod<Map>('isAvailable') ??
            {'available': false},
      );
      if (status['available'] != true && status['state'] != 'failed') {
        final ready = await _ytdlChannel
            .invokeMethod<Map>('ensureReady')
            .timeout(const Duration(minutes: 2));
        if (ready != null) {
          status = Map<String, dynamic>.from(ready);
        }
      }
      return status;
    } catch (e) {
      return {'available': false, 'state': 'failed', 'error': e.toString()};
    }
  }

  static Future<void> startDownloadService(String title) async {
    if (!Platform.isAndroid) return;
    try {
      await _ytdlChannel.invokeMethod('startDownloadService', {'title': title});
    } catch (_) {}
  }

  static Future<void> stopDownloadService() async {
    if (!Platform.isAndroid) return;
    try {
      await _ytdlChannel.invokeMethod('stopDownloadService');
    } catch (_) {}
  }

  static Future<Map<String, dynamic>> getWorkDirectory() async {
    if (Platform.isWindows) {
      return DesktopMediaEngine.getWorkDirectory();
    }
    if (!Platform.isAndroid) {
      return {};
    }
    final res = await _storageChannel.invokeMethod<Map>('getWorkDirectory');
    return Map<String, dynamic>.from(res ?? {});
  }

  static Future<int> getFreeSpaceBytes(String path) async {
    if (!Platform.isAndroid) return -1;
    try {
      return await _storageChannel.invokeMethod<int>('getFreeSpace', {
            'path': path,
          }) ??
          -1;
    } catch (_) {
      return -1;
    }
  }

  static Future<String?> getYtdlVersion() async {
    if (Platform.isWindows) {
      return DesktopMediaEngine.getVersion();
    }
    if (!Platform.isAndroid) return null;
    try {
      return await _ytdlChannel.invokeMethod<String>('getVersion');
    } catch (_) {
      return null;
    }
  }

  static Future<String> updateYoutubeDL({String channel = 'stable'}) async {
    if (!Platform.isAndroid) {
      throw UnsupportedError('yt-dlp self-update is Android-only');
    }
    final res = await _ytdlChannel.invokeMethod<String>('updateYoutubeDL', {
      'channel': channel,
    });
    return res ?? 'DONE';
  }

  static Future<String> getVideoInfoJson(
    String url, {
    String? cookiesPath,
    String? poToken,
  }) async {
    if (Platform.isWindows) {
      return DesktopMediaEngine.getVideoInfoJson(
        url,
        cookiesPath: cookiesPath,
        poToken: poToken,
      );
    }
    final res = await _ytdlChannel.invokeMethod<String>('getVideoInfo', {
      'url': url,
      'cookiesPath': cookiesPath,
      if (poToken != null && poToken.isNotEmpty) 'poToken': poToken,
    });
    if (res == null || res.trim().isEmpty) {
      throw Exception('Empty response from yt-dlp');
    }
    return res;
  }

  static Future<String> downloadVideo({
    required String url,
    required String formatSelector,
    required String outputTemplate,
    String? cookiesPath,
    String? poToken,
    required String processId,
    String title = 'MediaStudio download',
    bool safeMode = false,
  }) async {
    if (Platform.isWindows) {
      return DesktopMediaEngine.downloadVideo(
        url: url,
        formatSelector: formatSelector,
        outputTemplate: outputTemplate,
        cookiesPath: cookiesPath,
        poToken: poToken,
        processId: processId,
        title: title,
        safeMode: safeMode,
      );
    }
    final res = await _ytdlChannel.invokeMethod<String>('downloadVideo', {
      'url': url,
      'formatSelector': formatSelector,
      'outputTemplate': outputTemplate,
      'cookiesPath': cookiesPath,
      if (poToken != null && poToken.isNotEmpty) 'poToken': poToken,
      'processId': processId,
      'title': title,
      'safeMode': safeMode,
    });
    return res ?? '';
  }

  static Future<bool> cancelDownload(String? processId) async {
    if (Platform.isWindows) {
      return DesktopMediaEngine.cancel(processId);
    }
    if (!Platform.isAndroid) return false;
    try {
      return await _ytdlChannel.invokeMethod<bool>('cancelDownload', {
            'processId': processId,
          }) ??
          false;
    } catch (_) {
      return false;
    }
  }

  static Future<Map<String, dynamic>> runBundledFFmpeg({
    required List<String> args,
    required String processId,
    double totalDurationMs = 0.0,
  }) async {
    if (Platform.isWindows) {
      return DesktopMediaEngine.runFFmpeg(
        args: args,
        processId: processId,
        totalDurationMs: totalDurationMs,
      );
    }
    final res = await _ytdlChannel.invokeMethod<Map>('runBundledFFmpeg', {
      'args': args,
      'processId': processId,
      'totalDurationMs': totalDurationMs,
    });
    return Map<String, dynamic>.from(res ?? {'exitCode': -1, 'logs': ''});
  }

  static Future<void> cancelBundledFFmpeg([String? processId]) async {
    if (Platform.isWindows) {
      await DesktopMediaEngine.cancel(processId);
      return;
    }
    if (!Platform.isAndroid) return;
    try {
      await _ytdlChannel.invokeMethod('cancelFFmpeg', {'processId': processId});
    } catch (_) {}
  }

  static Future<String> stageUriToTemp(String uri, String name) async {
    final path = await _storageChannel.invokeMethod<String>('stageUriToTemp', {
      'uri': uri,
      'name': name,
    });
    if (path == null || path.isEmpty) {
      throw Exception('Failed to read selected file URI.');
    }
    return path;
  }

  static Future<String?> consumeSharedText() async {
    if (!Platform.isAndroid) return null;
    try {
      return await _storageChannel.invokeMethod<String>('consumeSharedText');
    } catch (_) {
      return null;
    }
  }

  static Future<LocalVideoFile?> pickVideoZeroCopyAndroid() async {
    final res = await _storageChannel.invokeMethod<Map>('pickVideoZeroCopy');
    if (res == null) return null;
    final map = Map<String, dynamic>.from(res);
    return LocalVideoFile(
      name: (map['name'] ?? 'video.mp4').toString(),
      sizeBytes: (map['size'] as num?)?.toInt() ?? 0,
      realPath: map['realPath'] as String?,
      uri: map['uri'] as String?,
    );
  }

  static Future<String?> _nativePath(String key) async {
    if (!Platform.isAndroid) return null;
    try {
      final paths = await _storageChannel.invokeMethod<Map>('getAppPaths');
      if (paths == null) return null;
      final value = paths[key];
      if (value is String && value.isNotEmpty) return value;
    } catch (_) {}
    return null;
  }

  static Future<Directory> getTemporaryDirectoryCompat() async {
    final native = await _nativePath('cache');
    if (native != null) return Directory(native);
    return getTemporaryDirectory();
  }

  static Future<Directory> getApplicationDocumentsDirectoryCompat() async {
    final native = await _nativePath('files');
    if (native != null) return Directory(native);
    return getApplicationDocumentsDirectory();
  }

  static Future<String> getOutputDirectory() async {
    if (Platform.isWindows) {
      final dir = await DesktopMediaEngine.getOutputDirectory();
      return dir.path;
    }
    if (Platform.isAndroid) {
      try {
        await ensureStoragePermission();
        final dir = await _storageChannel.invokeMethod<String>(
          'getDownloadsDir',
        );
        if (dir != null && dir.isNotEmpty) return dir;
      } catch (_) {}
    }
    final docs = await getApplicationDocumentsDirectoryCompat();
    final mediaDir = Directory('${docs.path}/MediaStudio');
    if (!await mediaDir.exists()) {
      await mediaDir.create(recursive: true);
    }
    return mediaDir.path;
  }

  static Future<void> openOutputLocation(String path) async {
    if (Platform.isWindows) {
      await DesktopMediaEngine.openOutputFolder(path);
      return;
    }
    if (!Platform.isAndroid) return;
    try {
      await _storageChannel.invokeMethod('openFile', {'path': path});
    } catch (_) {}
  }

  static Future<bool> ensureStoragePermission() async {
    if (!Platform.isAndroid) return true;
    try {
      return await _storageChannel.invokeMethod<bool>(
            'ensureStoragePermission',
          ) ??
          true;
    } catch (_) {
      return true;
    }
  }

  static Future<void> scanMediaFile(String path) async {
    if (!Platform.isAndroid) return;
    try {
      await _storageChannel.invokeMethod('scanMediaFile', {'path': path});
    } catch (_) {}
  }

  static Future<bool> hasManageStoragePermission() async {
    if (!Platform.isAndroid) return true;
    try {
      return await _storageChannel.invokeMethod<bool>(
            'hasManageStoragePermission',
          ) ??
          false;
    } catch (_) {
      return false;
    }
  }

  static Future<void> requestManageStoragePermission() async {
    if (!Platform.isAndroid) return;
    try {
      await _storageChannel.invokeMethod('requestManageStoragePermission');
    } catch (_) {}
  }
}
