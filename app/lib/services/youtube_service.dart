import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:ffmpeg_kit_flutter_new/ffmpeg_kit.dart';
import 'package:ffmpeg_kit_flutter_new/ffmpeg_session.dart';
import 'package:ffmpeg_kit_flutter_new/return_code.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart' as ye;

import '../models/video_info.dart';
import 'native_bridge.dart';
import 'stream_selector.dart';

class DownloadResult {
  final String outputPath;
  final int fileSizeBytes;

  const DownloadResult({required this.outputPath, required this.fileSizeBytes});
}

enum DownloadPhase {
  fetchingMetadata,
  preparing,
  downloadingVideo,
  downloadingAudio,
  downloading,
  mergingFFmpeg,
  finalizing,
  completed,
  failed,
}

class DownloadProgress {
  final double fraction;
  final DownloadPhase phase;
  final String message;
  final int downloadedBytes;
  final int totalBytes;
  final int speedBytesPerSec;
  final int etaSeconds;

  const DownloadProgress({
    required this.fraction,
    required this.phase,
    required this.message,
    this.downloadedBytes = 0,
    this.totalBytes = 0,
    this.speedBytesPerSec = 0,
    this.etaSeconds = 0,
  });
}

class YouTubeService {
  static String? _activeProcessId;
  static int? _activeFFmpegSessionId;
  static bool _isCancelled = false;

  /// Optional fallback-only PO-token / extraction endpoint, disabled by default
  /// so 100% offline/on-device extraction remains the default path.
  static String fallbackServerUrl = '';

  static bool get isCancelled => _isCancelled;

  static Future<String?> _tryFetchFallbackPoToken(String videoUrl) async {
    final endpoint = fallbackServerUrl.trim();
    if (endpoint.isEmpty) return null;
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 10);
    try {
      final base = Uri.parse(endpoint);
      final uri = base.replace(
        queryParameters: {...base.queryParameters, 'url': videoUrl},
      );
      final req = await client.getUrl(uri).timeout(const Duration(seconds: 10));
      final res = await req.close().timeout(const Duration(seconds: 10));
      if (res.statusCode != 200) return null;
      final body = await res.transform(utf8.decoder).join();
      final decoded = jsonDecode(body);
      if (decoded is Map<String, dynamic>) {
        final token = (decoded['poToken'] ?? decoded['po_token'] ?? '')
            .toString()
            .trim();
        return token.isEmpty ? null : token;
      }
      return null;
    } catch (_) {
      return null;
    } finally {
      client.close(force: true);
    }
  }

  static Future<void> cancel() async {
    _isCancelled = true;
    if (_activeProcessId != null) {
      await NativeBridge.cancelDownload(_activeProcessId);
      await NativeBridge.cancelBundledFFmpeg(_activeProcessId);
      _activeProcessId = null;
    }
    if (_activeFFmpegSessionId != null && !Platform.isWindows) {
      await FFmpegKit.cancel(_activeFFmpegSessionId);
      _activeFFmpegSessionId = null;
    }
  }

  static Future<VideoInfo> fetchInfo({
    required String url,
    String? cookiesPath,
  }) async {
    final cleanUrl = url.trim();
    if (!MediaFormatUtils.isValidYoutubeUrl(cleanUrl)) {
      throw Exception(
        'Invalid YouTube URL. Supports watch?v=, youtu.be/, /shorts/, and /live/ links.',
      );
    }

    if (Platform.isAndroid || Platform.isWindows) {
      final avail = await NativeBridge.checkYtdlAvailability();
      if (avail['available'] != true) {
        final reason = (avail['error'] ?? avail['state'] ?? 'initializing')
            .toString();
        throw Exception(
          'Download engine is not ready ($reason). Please try again in a moment.',
        );
      }
      String rawJson;
      try {
        rawJson =
            await NativeBridge.getVideoInfoJson(
              cleanUrl,
              cookiesPath: cookiesPath,
            ).timeout(
              const Duration(seconds: 60),
              onTimeout: () => throw Exception(
                'Timed out while fetching video metadata. Check your connection and try again.',
              ),
            );
      } catch (e) {
        final poToken = await _tryFetchFallbackPoToken(cleanUrl);
        if (poToken == null) rethrow;
        rawJson =
            await NativeBridge.getVideoInfoJson(
              cleanUrl,
              cookiesPath: cookiesPath,
              poToken: poToken,
            ).timeout(
              const Duration(seconds: 60),
              onTimeout: () => throw Exception(
                'Timed out while fetching video metadata. Check your connection and try again.',
              ),
            );
      }
      final decoded = jsonDecode(rawJson) as Map<String, dynamic>;
      return StreamSelector.selectFromYtDlpJson(decoded, cleanUrl);
    }

    // iOS / fallback pure-Dart extractor (fully on-device).
    return _fetchWithYoutubeExplode(cleanUrl);
  }

  static Future<VideoInfo> _fetchWithYoutubeExplode(String url) async {
    final yt = ye.YoutubeExplode();
    try {
      final video = await yt.videos.get(url);
      if (video.isLive) {
        throw Exception(
          'Live streams cannot be downloaded until the stream has ended.',
        );
      }
      final manifest = await yt.videos.streams.getManifest(
        video.id,
        ytClients: [
          ye.YoutubeApiClient.androidVr,
          ye.YoutubeApiClient.safari,
          ye.YoutubeApiClient.tv,
        ],
      );
      return StreamSelector.selectFromExplodeManifest(video, manifest);
    } finally {
      yt.close();
    }
  }

  static Future<DownloadResult> downloadVideo({
    required VideoInfo info,
    required ExportMode mode,
    String? cookiesPath,
    required void Function(DownloadProgress progress) onProgress,
  }) async {
    _isCancelled = false;

    if ((Platform.isAndroid || Platform.isWindows) &&
        info.engineLabel == 'yt-dlp On-Device') {
      return _downloadWithAndroidYtDlp(
        info: info,
        mode: mode,
        cookiesPath: cookiesPath,
        onProgress: onProgress,
      );
    }

    return _downloadWithExplodeAndFFmpeg(
      info: info,
      mode: mode,
      onProgress: onProgress,
    );
  }

  static Future<DownloadResult> _downloadWithAndroidYtDlp({
    required VideoInfo info,
    required ExportMode mode,
    String? cookiesPath,
    required void Function(DownloadProgress progress) onProgress,
  }) async {
    onProgress(
      const DownloadProgress(
        fraction: 0.02,
        phase: DownloadPhase.preparing,
        message: 'Preparing for download',
      ),
    );

    StreamSubscription<YtdlProgressEvent>? progressSub;
    Directory? cleanupDir;
    try {
      String outDirPath;
      String tmpRootPath;
      var requiresAllFilesAccess = false;
      var hasAllFilesAccess = true;
      try {
        final paths = await NativeBridge.getWorkDirectory();
        outDirPath = (paths['outputDir'] as String?)?.trim() ?? '';
        tmpRootPath = (paths['tmpDir'] as String?)?.trim() ?? '';
        requiresAllFilesAccess = paths['requiresAllFilesAccess'] == true;
        hasAllFilesAccess = paths['hasAllFilesAccess'] == true;
      } catch (_) {
        outDirPath = '';
        tmpRootPath = '';
      }

      if (requiresAllFilesAccess && !hasAllFilesAccess) {
        await NativeBridge.requestManageStoragePermission();
        throw Exception(
          'All Files Access is required to save videos to Download/MediaStudio. '
          'Grant it in Settings, then try again.',
        );
      }

      if (outDirPath.isEmpty) {
        outDirPath = await NativeBridge.getOutputDirectory();
      }
      if (tmpRootPath.isEmpty) {
        tmpRootPath = outDirPath;
      }

      await _ensureDiskSpace(outDirPath, info);

      final workDir = Directory(
        '$tmpRootPath/ytdl_${DateTime.now().millisecondsSinceEpoch}',
      );
      await workDir.create(recursive: true);
      cleanupDir = workDir;

      final processId = 'dl_${DateTime.now().millisecondsSinceEpoch}';
      _activeProcessId = processId;

      final safeTitle = MediaFormatUtils.sanitizeFilename(info.title);
      final outTemplate = mode == ExportMode.safe
          ? '${workDir.path}/raw.%(ext)s'
          : '${workDir.path}/$safeTitle.%(ext)s';

      onProgress(
        const DownloadProgress(
          fraction: 0.05,
          phase: DownloadPhase.preparing,
          message: 'Preparing for download',
        ),
      );

      var lastFraction = 0.0;
      progressSub = NativeBridge.progressStream.listen((event) {
        if (event.processId != processId) return;
        final phase = _phaseFromString(event.phase);
        if (phase == null) return;
        final percent = event.percent >= 0 ? event.percent : null;
        final total = event.totalBytes > 0
            ? event.totalBytes
            : event.totalBytesEstimate;
        final mapped = _fractionForPhase(phase, percent);
        if (mapped > lastFraction) lastFraction = mapped;
        onProgress(
          DownloadProgress(
            fraction: lastFraction,
            phase: phase,
            message: event.message.isNotEmpty
                ? event.message
                : _phaseMessage(phase, percent),
            downloadedBytes: event.downloadedBytes,
            totalBytes: total,
            speedBytesPerSec: event.speedBytesPerSec,
            etaSeconds: event.etaSeconds,
          ),
        );
      });

      try {
        await NativeBridge.downloadVideo(
          url: info.webpageUrl,
          formatSelector: info.formatSelector,
          outputTemplate: outTemplate,
          cookiesPath: cookiesPath,
          processId: processId,
          title: info.title,
          safeMode: mode == ExportMode.safe,
        );
      } catch (e) {
        if (_isCancelled) rethrow;
        final poToken = await _tryFetchFallbackPoToken(info.webpageUrl);
        if (poToken == null) rethrow;
        await NativeBridge.downloadVideo(
          url: info.webpageUrl,
          formatSelector: info.formatSelector,
          outputTemplate: outTemplate,
          cookiesPath: cookiesPath,
          poToken: poToken,
          processId: processId,
          title: info.title,
          safeMode: mode == ExportMode.safe,
        );
      }

      await progressSub.cancel();
      progressSub = null;
      _activeProcessId = null;

      if (_isCancelled) throw Exception('Download cancelled.');

      final downloadedFiles = workDir
          .listSync()
          .whereType<File>()
          .where((f) => !f.path.endsWith('.part') && !f.path.endsWith('.ytdl'))
          .toList();

      if (downloadedFiles.isEmpty) {
        throw Exception('Failed to locate downloaded video file.');
      }

      final sourceFile = downloadedFiles.firstWhere(
        (f) => f.path.endsWith('.mp4'),
        orElse: () => downloadedFiles.first,
      );

      final targetFilename = mode == ExportMode.safe
          ? '${safeTitle}_safe.mp4'
          : '$safeTitle.mp4';
      final finalPath = _uniquePath(outDirPath, targetFilename);

      onProgress(
        const DownloadProgress(
          fraction: 0.96,
          phase: DownloadPhase.finalizing,
          message: 'Saving MP4 to Downloads',
        ),
      );
      await _moveFile(sourceFile.path, finalPath);

      await NativeBridge.scanMediaFile(finalPath);
      final size = await File(finalPath).length();
      onProgress(
        const DownloadProgress(
          fraction: 1.0,
          phase: DownloadPhase.completed,
          message: 'Download complete',
        ),
      );
      return DownloadResult(outputPath: finalPath, fileSizeBytes: size);
    } finally {
      await progressSub?.cancel();
      _activeProcessId = null;
      final dir = cleanupDir;
      if (dir != null) {
        try {
          if (await dir.exists()) {
            await dir.delete(recursive: true);
          }
        } catch (_) {}
      }
    }
  }

  static DownloadPhase? _phaseFromString(String value) {
    switch (value) {
      case 'fetchingMetadata':
        return DownloadPhase.fetchingMetadata;
      case 'downloadingVideo':
        return DownloadPhase.downloadingVideo;
      case 'downloadingAudio':
        return DownloadPhase.downloadingAudio;
      case 'mergingFFmpeg':
        return DownloadPhase.mergingFFmpeg;
      case 'finalizing':
        return DownloadPhase.finalizing;
      case 'completed':
        return DownloadPhase.completed;
      case 'failed':
        return DownloadPhase.failed;
      default:
        return null;
    }
  }

  static double _fractionForPhase(DownloadPhase phase, double? percent) {
    final p = ((percent ?? 0) / 100.0).clamp(0.0, 1.0);
    switch (phase) {
      case DownloadPhase.fetchingMetadata:
        return 0.02;
      case DownloadPhase.downloadingVideo:
        return (0.08 + p * 0.58).clamp(0.08, 0.66);
      case DownloadPhase.downloadingAudio:
        return (0.66 + p * 0.20).clamp(0.66, 0.86);
      case DownloadPhase.mergingFFmpeg:
        return 0.90;
      case DownloadPhase.finalizing:
        return 0.94;
      case DownloadPhase.completed:
        return 1.0;
      case DownloadPhase.failed:
        return 0.0;
      default:
        return 0.05;
    }
  }

  static String _phaseMessage(DownloadPhase phase, double? percent) {
    final pct = percent != null ? '  ·  ${percent.toStringAsFixed(1)}%' : '';
    switch (phase) {
      case DownloadPhase.downloadingVideo:
        return 'Downloading video$pct';
      case DownloadPhase.downloadingAudio:
        return 'Downloading audio$pct';
      case DownloadPhase.mergingFFmpeg:
        return 'Merging video & audio...';
      case DownloadPhase.completed:
        return 'Download complete';
      case DownloadPhase.failed:
        return 'Download failed';
      default:
        return 'Downloading$pct';
    }
  }

  static int _estimateDownloadBytes(VideoInfo info) {
    final seconds = info.durationSeconds;
    if (seconds <= 0) return 0;
    final kbps =
        (info.bitrateKbps > 0
            ? info.bitrateKbps
            : MediaFormatUtils.defaultTargetBitrateKbps) +
        192;
    return ((kbps * 1000 / 8) * seconds).round();
  }

  static Future<void> _ensureDiskSpace(
    String outDirPath,
    VideoInfo info,
  ) async {
    if (!Platform.isAndroid) return;
    final estimate = _estimateDownloadBytes(info);
    if (estimate <= 0) return;
    final free = await NativeBridge.getFreeSpaceBytes(outDirPath);
    if (free <= 0) return;
    final required = (estimate * 2.2).round();
    if (free < required) {
      throw Exception(
        'Not enough free space. Need about '
        '${MediaFormatUtils.formatBytes(required)} but only '
        '${MediaFormatUtils.formatBytes(free)} is available. '
        'Free up space and try again.',
      );
    }
  }

  static Future<void> _moveFile(String sourcePath, String destPath) async {
    final source = File(sourcePath);
    if (!await source.exists()) {
      throw Exception('Downloaded file is missing.');
    }
    try {
      await source.rename(destPath);
      return;
    } on FileSystemException {
      await source.copy(destPath);
      try {
        await source.delete();
      } catch (_) {}
    }
  }

  static Future<DownloadResult> _downloadWithExplodeAndFFmpeg({
    required VideoInfo info,
    required ExportMode mode,
    required void Function(DownloadProgress progress) onProgress,
  }) async {
    onProgress(
      const DownloadProgress(
        fraction: 0.02,
        phase: DownloadPhase.preparing,
        message: 'Preparing for download',
      ),
    );

    final tmpDir = await NativeBridge.getTemporaryDirectoryCompat();
    final workDir = Directory(
      '${tmpDir.path}/ye_${DateTime.now().millisecondsSinceEpoch}',
    );
    await workDir.create(recursive: true);
    final yt = ye.YoutubeExplode();

    try {
      final safeTitle = MediaFormatUtils.sanitizeFilename(info.title);
      final manifest = await yt.videos.streams.getManifest(
        info.id,
        ytClients: [
          ye.YoutubeApiClient.androidVr,
          ye.YoutubeApiClient.safari,
          ye.YoutubeApiClient.tv,
        ],
      );

      final videoStreamInfo = manifest.video.firstWhere(
        (s) => s.tag.toString() == info.videoFormatId,
        orElse: () => manifest.video.first,
      );

      final rawMuxedPath = '${workDir.path}/raw.mp4';
      var finalizeStart = 0.72;
      if (videoStreamInfo is ye.MuxedStreamInfo) {
        onProgress(
          const DownloadProgress(
            fraction: 0.08,
            phase: DownloadPhase.downloading,
            message: 'Preparing video stream',
          ),
        );
        await _saveStreamToFile(
          yt.videos.streams.get(videoStreamInfo),
          videoStreamInfo.size.totalBytes,
          rawMuxedPath,
          (received, total) {
            final ratio = total > 0 ? received / total : 0.0;
            onProgress(
              DownloadProgress(
                fraction: (0.08 + ratio * 0.62).clamp(0.08, 0.70).toDouble(),
                phase: DownloadPhase.downloading,
                message: _byteProgressMessage(
                  received: received,
                  total: total,
                  percent: ratio * 100,
                ),
              ),
            );
          },
        );
      } else {
        final videoTmp = '${workDir.path}/v.${videoStreamInfo.container.name}';
        final audioStreamInfo = manifest.audioOnly.firstWhere(
          (a) => a.tag.toString() == info.audioFormatId,
          orElse: () => manifest.audioOnly.withHighestBitrate(),
        );
        final audioTmp = '${workDir.path}/a.${audioStreamInfo.container.name}';

        onProgress(
          const DownloadProgress(
            fraction: 0.08,
            phase: DownloadPhase.downloading,
            message: 'Preparing video + audio streams',
          ),
        );
        var videoReceived = 0;
        var videoTotal = 0;
        var audioReceived = 0;
        var audioTotal = 0;
        void emitParallelProgress() {
          final received = videoReceived + audioReceived;
          final total = videoTotal + audioTotal;
          final ratio = total > 0 ? received / total : 0.0;
          onProgress(
            DownloadProgress(
              fraction: (0.08 + ratio * 0.62).clamp(0.08, 0.70).toDouble(),
              phase: DownloadPhase.downloading,
              message: _byteProgressMessage(
                received: received,
                total: total,
                percent: ratio * 100,
              ),
            ),
          );
        }

        await Future.wait([
          _saveStreamToFile(
            yt.videos.streams.get(videoStreamInfo),
            videoStreamInfo.size.totalBytes,
            videoTmp,
            (received, total) {
              videoReceived = received;
              videoTotal = total;
              emitParallelProgress();
            },
          ),
          _saveStreamToFile(
            yt.videos.streams.get(audioStreamInfo),
            audioStreamInfo.size.totalBytes,
            audioTmp,
            (received, total) {
              audioReceived = received;
              audioTotal = total;
              emitParallelProgress();
            },
          ),
        ]);
        if (_isCancelled) throw Exception('Download cancelled.');

        onProgress(
          const DownloadProgress(
            fraction: 0.72,
            phase: DownloadPhase.finalizing,
            message: 'Merging video and audio',
          ),
        );
        final mergeSession = await _runFFmpegAsync([
          '-y',
          '-i',
          videoTmp,
          '-i',
          audioTmp,
          '-c',
          'copy',
          '-movflags',
          '+faststart',
          rawMuxedPath,
        ]);
        final mergeRc = await mergeSession.getReturnCode();
        if (!ReturnCode.isSuccess(mergeRc)) {
          throw Exception('Failed to merge video and audio.');
        }
        finalizeStart = 0.90;
      }

      if (_isCancelled) throw Exception('Download cancelled.');

      final outDir = await NativeBridge.getOutputDirectory();
      final targetFilename = mode == ExportMode.safe
          ? '${safeTitle}_safe.mp4'
          : '$safeTitle.mp4';
      final finalPath = _uniquePath(outDir, targetFilename);

      if (mode == ExportMode.safe) {
        onProgress(
          DownloadProgress(
            fraction: finalizeStart,
            phase: DownloadPhase.mergingFFmpeg,
            message: 'Merging video & audio...',
          ),
        );
        final safeTemp = '${workDir.path}/safe.mp4';
        await _runSafeReencode(
          inputPath: rawMuxedPath,
          outputPath: safeTemp,
          totalDurationMs: info.durationSeconds * 1000.0,
          onProgress: (ratio) => onProgress(
            DownloadProgress(
              fraction: finalizeStart + ratio * (0.98 - finalizeStart),
              phase: DownloadPhase.mergingFFmpeg,
              message: 'Merging video & audio...  ·  ${(ratio * 100).round()}%',
            ),
          ),
        );
        await _moveFile(safeTemp, finalPath);
      } else {
        onProgress(
          const DownloadProgress(
            fraction: 0.96,
            phase: DownloadPhase.finalizing,
            message: 'Saving MP4 to Downloads',
          ),
        );
        await _moveFile(rawMuxedPath, finalPath);
      }

      await NativeBridge.scanMediaFile(finalPath);
      final size = await File(finalPath).length();
      onProgress(
        const DownloadProgress(
          fraction: 1.0,
          phase: DownloadPhase.completed,
          message: 'Download complete',
        ),
      );
      return DownloadResult(outputPath: finalPath, fileSizeBytes: size);
    } finally {
      yt.close();
      try {
        if (await workDir.exists()) {
          await workDir.delete(recursive: true);
        }
      } catch (_) {}
    }
  }

  static Future<void> _saveStreamToFile(
    Stream<List<int>> stream,
    int totalBytes,
    String targetPath,
    void Function(int received, int total) onProgress,
  ) async {
    final file = File(targetPath);
    final sink = file.openWrite();
    var received = 0;
    try {
      await for (final chunk in stream) {
        if (_isCancelled) throw Exception('Download cancelled.');
        sink.add(chunk);
        received += chunk.length;
        if (totalBytes > 0) {
          onProgress(received, totalBytes);
        }
      }
      await sink.flush();
    } finally {
      await sink.close();
    }
  }

  static Future<void> _runSafeReencode({
    required String inputPath,
    required String outputPath,
    required double totalDurationMs,
    required void Function(double ratio) onProgress,
  }) async {
    // Android: use a low-memory lossless remux instead of a libx264 re-encode.
    // Re-encoding 1080p on-device can exhaust memory and kill the process.
    if (Platform.isAndroid) {
      return _runSafeRemuxAndroid(
        inputPath: inputPath,
        outputPath: outputPath,
        totalDurationMs: totalDurationMs,
        onProgress: onProgress,
      );
    }

    final args = [
      '-y',
      '-i',
      inputPath,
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
      '-c:v',
      'libx264',
      '-preset',
      'fast',
      '-crf',
      '18',
      '-pix_fmt',
      'yuv420p',
      '-c:a',
      'aac',
      '-b:a',
      '192k',
      '-movflags',
      '+faststart',
      outputPath,
    ];

    final session = await _runFFmpegAsync(
      args,
      totalDurationMs: totalDurationMs,
      onProgress: onProgress,
    );
    final rc = await session.getReturnCode();
    if (!ReturnCode.isSuccess(rc)) {
      final logs = await session.getAllLogsAsString();
      throw Exception('Safe Mode FFmpeg re-encode failed. ${logs ?? ''}');
    }
  }

  static Future<void> _runSafeRemuxAndroid({
    required String inputPath,
    required String outputPath,
    required double totalDurationMs,
    required void Function(double ratio) onProgress,
  }) async {
    final baseArgs = [
      '-y',
      '-i',
      inputPath,
      '-map',
      '0:v:0',
      '-map',
      '0:a:0?',
      '-dn',
      '-sn',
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
      '-movflags',
      '+faststart',
    ];

    Future<bool> attempt(List<String> codecArgs) async {
      final pid = 'safe_${DateTime.now().millisecondsSinceEpoch}';
      _activeProcessId = pid;
      final sub = NativeBridge.progressStream.listen((event) {
        if (event.processId == pid) {
          onProgress((event.percent / 100.0).clamp(0.0, 0.99));
        }
      });
      try {
        final res = await NativeBridge.runBundledFFmpeg(
          args: [...baseArgs, ...codecArgs, outputPath],
          processId: pid,
          totalDurationMs: totalDurationMs,
        );
        final code = (res['exitCode'] as num?)?.toInt() ?? -1;
        return code == 0 && File(outputPath).existsSync();
      } catch (_) {
        return false;
      } finally {
        await sub.cancel();
        _activeProcessId = null;
      }
    }

    // 1) Lossless packet copy: fast, minimal memory, strips all metadata.
    if (await attempt(['-c', 'copy'])) return;
    _deleteFileQuietly(outputPath);
    if (_isCancelled) throw Exception('Download cancelled.');

    // 2) Keep video, transcode only audio to AAC for MP4 compatibility.
    if (await attempt(['-c:v', 'copy', '-c:a', 'aac', '-b:a', '192k'])) return;
    _deleteFileQuietly(outputPath);

    throw Exception('Safe Mode could not finalize this video on-device.');
  }

  static void _deleteFileQuietly(String path) {
    try {
      final f = File(path);
      if (f.existsSync()) f.deleteSync();
    } catch (_) {}
  }

  static Future<FFmpegSession> _runFFmpegAsync(
    List<String> args, {
    double totalDurationMs = 0,
    void Function(double ratio)? onProgress,
  }) async {
    final completer = Completer<FFmpegSession>();
    final session = await FFmpegKit.executeWithArgumentsAsync(
      args,
      (completedSession) {
        _activeFFmpegSessionId = null;
        if (!completer.isCompleted) {
          completer.complete(completedSession);
        }
      },
      null,
      (stats) {
        if (onProgress != null && totalDurationMs > 0 && stats.getTime() > 0) {
          onProgress((stats.getTime() / totalDurationMs).clamp(0.0, 0.99));
        }
      },
    );
    _activeFFmpegSessionId = session.getSessionId();
    return completer.future;
  }

  static String _byteProgressMessage({
    required int received,
    required int total,
    required double percent,
    double? speedBytesPerSec,
    int? etaSeconds,
  }) {
    final parts = <String>[];
    if (total > 0) {
      parts.add(
        '${MediaFormatUtils.formatBytes(received)} / '
        '${MediaFormatUtils.formatBytes(total)}',
      );
    }
    parts.add('${percent.toStringAsFixed(percent >= 10 ? 0 : 1)}%');
    if (speedBytesPerSec != null && speedBytesPerSec > 0) {
      parts.add('${MediaFormatUtils.formatBytes(speedBytesPerSec.round())}/s');
    }
    if (etaSeconds != null && etaSeconds > 0) {
      parts.add('ETA ${_formatEta(etaSeconds)}');
    }
    return parts.join('  ·  ');
  }

  static String _formatEta(int seconds) {
    if (seconds < 60) return '${seconds}s';
    final minutes = seconds ~/ 60;
    final secs = seconds % 60;
    if (minutes < 60) {
      return '${minutes}m ${secs.toString().padLeft(2, '0')}s';
    }
    final hours = minutes ~/ 60;
    final remMinutes = minutes % 60;
    return '${hours}h ${remMinutes.toString().padLeft(2, '0')}m';
  }

  static String _uniquePath(String dir, String filename) {
    var candidate = '$dir/$filename';
    if (!File(candidate).existsSync()) return candidate;
    final stem = filename.replaceFirst(RegExp(r'\.mp4$'), '');
    var i = 1;
    while (File('$dir/${stem}_$i.mp4').existsSync()) {
      i++;
    }
    return '$dir/${stem}_$i.mp4';
  }
}
