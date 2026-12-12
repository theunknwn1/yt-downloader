import 'dart:async';
import 'dart:io';

import 'package:ffmpeg_kit_flutter_new/ffmpeg_kit.dart';
import 'package:ffmpeg_kit_flutter_new/ffmpeg_session.dart';
import 'package:ffmpeg_kit_flutter_new/ffprobe_kit.dart';
import 'package:ffmpeg_kit_flutter_new/return_code.dart';

import '../models/video_info.dart';
import 'native_bridge.dart';

class MetadataCleanerResult {
  final String outputPath;
  final int outputSizeBytes;
  final bool usedAudioTranscodeFallback;

  const MetadataCleanerResult({
    required this.outputPath,
    required this.outputSizeBytes,
    required this.usedAudioTranscodeFallback,
  });
}

class MetadataCleanerService {
  static int? _activeSessionId;
  static String? _activeAndroidProcessId;
  static bool _isCancelled = false;

  static Future<void> cancel() async {
    _isCancelled = true;
    if (Platform.isAndroid || Platform.isWindows) {
      final pid = _activeAndroidProcessId;
      if (pid != null) {
        await NativeBridge.cancelBundledFFmpeg(pid);
      }
      _activeAndroidProcessId = null;
      return;
    }
    final id = _activeSessionId;
    _activeSessionId = null;
    if (id != null) {
      await FFmpegKit.cancel(id);
    } else {
      await FFmpegKit.cancel();
    }
  }

  static Future<MetadataCleanerResult> sanitizeVideo({
    required LocalVideoFile file,
    required void Function(double progress, String statusText) onProgress,
  }) async {
    _isCancelled = false;

    String? inputPath;
    String? stagedTempPath;

    try {
      if (file.realPath != null && File(file.realPath!).existsSync()) {
        inputPath = file.realPath!;
      } else if (Platform.isAndroid && file.uri != null) {
        onProgress(0.02, 'Preparing file stream...');
        stagedTempPath = await NativeBridge.stageUriToTemp(
          file.uri!,
          file.name,
        );
        inputPath = stagedTempPath;
      }

      if (inputPath == null || inputPath.isEmpty) {
        throw Exception('Unable to access selected video file.');
      }

      if (_isCancelled) throw Exception('Sanitization cancelled.');

      final outDir = await NativeBridge.getOutputDirectory();
      final baseName = MediaFormatUtils.sanitizeFilename(
        file.name.replaceFirst(RegExp(r'\.[^.]+$'), ''),
      );
      var outPath = '$outDir/clean_$baseName.mp4';
      var counter = 1;
      while (File(outPath).existsSync()) {
        outPath = '$outDir/clean_${baseName}_$counter.mp4';
        counter++;
      }

      // Attempt 1: Pure lossless packet-copy remux stripping all metadata, chapters, and data tracks
      onProgress(0.05, 'Streaming packet copy & stripping metadata...');
      final copyArgs = [
        '-y',
        '-i',
        inputPath,
        '-map',
        '0:v',
        '-map',
        '0:a?',
        '-dn',
        '-sn',
        '-c',
        'copy',
        '-map_metadata',
        '-1',
        '-map_metadata:s:v',
        '-1',
        '-map_metadata:s:a',
        '-1',
        '-map_chapters',
        '-1',
        '-fflags',
        '+bitexact',
        outPath,
      ];

      final copyOk = await _executeFFmpeg(
        args: copyArgs,
        inputPathForProbe: inputPath,
        onProgress: (pct) => onProgress(
          pct,
          'Remuxing packets & stripping tags (${(pct * 100).round()}%)...',
        ),
      );

      if (copyOk.success && File(outPath).existsSync()) {
        await NativeBridge.scanMediaFile(outPath);
        final outSize = await File(outPath).length();
        onProgress(1.0, 'Sanitized cleanly!');
        return MetadataCleanerResult(
          outputPath: outPath,
          outputSizeBytes: outSize,
          usedAudioTranscodeFallback: false,
        );
      }

      if (copyOk.cancelled || _isCancelled) {
        _deleteIfExists(outPath);
        throw Exception('Sanitization cancelled.');
      }

      _deleteIfExists(outPath);

      // Attempt 2: Keep video lossless (-c:v copy) and convert incompatible audio to AAC
      onProgress(0.05, 'Encoding audio to AAC for MP4 compatibility...');
      final fallbackArgs = [
        '-y',
        '-i',
        inputPath,
        '-map',
        '0:v',
        '-map',
        '0:a?',
        '-dn',
        '-sn',
        '-c:v',
        'copy',
        '-c:a',
        'aac',
        '-b:a',
        '192k',
        '-map_metadata',
        '-1',
        '-map_metadata:s:v',
        '-1',
        '-map_metadata:s:a',
        '-1',
        '-map_chapters',
        '-1',
        '-fflags',
        '+bitexact',
        outPath,
      ];

      final fallbackOk = await _executeFFmpeg(
        args: fallbackArgs,
        inputPathForProbe: inputPath,
        onProgress: (pct) => onProgress(
          pct,
          'Copying video + AAC audio (${(pct * 100).round()}%)...',
        ),
      );

      if (fallbackOk.success && File(outPath).existsSync()) {
        await NativeBridge.scanMediaFile(outPath);
        final outSize = await File(outPath).length();
        onProgress(1.0, 'Sanitized cleanly!');
        return MetadataCleanerResult(
          outputPath: outPath,
          outputSizeBytes: outSize,
          usedAudioTranscodeFallback: true,
        );
      }

      _deleteIfExists(outPath);
      if (fallbackOk.cancelled || _isCancelled) {
        throw Exception('Sanitization cancelled.');
      }

      throw Exception('FFmpeg remux failed. ${fallbackOk.logs}');
    } finally {
      if (stagedTempPath != null) {
        _deleteIfExists(stagedTempPath);
      }
    }
  }

  static Future<({bool success, bool cancelled, String logs})> _executeFFmpeg({
    required List<String> args,
    required String inputPathForProbe,
    required void Function(double pct) onProgress,
  }) async {
    if (Platform.isAndroid || Platform.isWindows) {
      final pid = 'clean_${DateTime.now().millisecondsSinceEpoch}';
      _activeAndroidProcessId = pid;
      final sub = NativeBridge.progressStream.listen((event) {
        if (event.processId == pid) {
          onProgress((event.percent / 100.0).clamp(0.05, 0.99));
        }
      });
      try {
        final res = await NativeBridge.runBundledFFmpeg(
          args: args,
          processId: pid,
        );
        final code = (res['exitCode'] as num?)?.toInt() ?? -1;
        final logs = (res['logs'] ?? '').toString();
        return (success: code == 0, cancelled: _isCancelled, logs: logs);
      } finally {
        await sub.cancel();
        _activeAndroidProcessId = null;
      }
    }

    // iOS path uses FFprobeKit + FFmpegKit
    double totalDurationMs = 0;
    try {
      final probeSession = await FFprobeKit.getMediaInformation(
        inputPathForProbe,
      );
      final durationStr = probeSession.getMediaInformation()?.getDuration();
      final durationSec = double.tryParse(durationStr ?? '') ?? 0;
      if (durationSec > 0) {
        totalDurationMs = durationSec * 1000.0;
      }
    } catch (_) {}

    final completer = Completer<FFmpegSession>();
    final session = await FFmpegKit.executeWithArgumentsAsync(
      args,
      (completedSession) {
        _activeSessionId = null;
        if (!completer.isCompleted) {
          completer.complete(completedSession);
        }
      },
      null,
      (stats) {
        if (totalDurationMs > 0 && stats.getTime() > 0) {
          onProgress((stats.getTime() / totalDurationMs).clamp(0.05, 0.99));
        }
      },
    );
    _activeSessionId = session.getSessionId();
    final completed = await completer.future;
    final rc = await completed.getReturnCode();
    final logs = await completed.getAllLogsAsString() ?? '';
    return (
      success: ReturnCode.isSuccess(rc),
      cancelled: ReturnCode.isCancel(rc),
      logs: logs,
    );
  }

  static void _deleteIfExists(String path) {
    try {
      final f = File(path);
      if (f.existsSync()) f.deleteSync();
    } catch (_) {}
  }
}
