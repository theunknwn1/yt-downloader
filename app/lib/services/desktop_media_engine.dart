import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../models/progress_event.dart';
import '../models/video_info.dart';

/// Windows (x64) implementation of the on-device media engine.
///
/// Uses the `yt-dlp.exe` and `ffmpeg.exe` binaries bundled next to the app
/// executable (with a PATH fallback) instead of the mobile plugins, so the
/// desktop build works without any MethodChannel/native plugin support.
class DesktopMediaEngine {
  static final StreamController<YtdlProgressEvent> _progressController =
      StreamController<YtdlProgressEvent>.broadcast();

  static String? _ytdlpPath;
  static String? _ffmpegPath;
  static Process? _activeProcess;
  static String? _activeProcessId;
  static bool _cancelled = false;

  static bool get isSupported => Platform.isWindows;

  static Stream<YtdlProgressEvent> get progressStream =>
      _progressController.stream;

  static void _emit(YtdlProgressEvent event) {
    if (!_progressController.isClosed) {
      _progressController.add(event);
    }
  }

  static Future<Directory> getOutputDirectory() async {
    final userProfile =
        Platform.environment['USERPROFILE'] ??
        '${Platform.environment['HOMEDRIVE'] ?? 'C:'}'
            '${Platform.environment['HOMEPATH'] ?? '\\Users\\Public'}';
    final dir = Directory(
      '$userProfile${Platform.pathSeparator}Downloads'
      '${Platform.pathSeparator}MediaStudio',
    );
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  static Future<Map<String, dynamic>> getWorkDirectory() async {
    final out = await getOutputDirectory();
    final tmp = Directory.systemTemp;
    if (!await tmp.exists()) {
      await tmp.create(recursive: true);
    }
    return {
      'outputDir': out.path,
      'tmpDir': tmp.path,
      'requiresAllFilesAccess': false,
      'hasAllFilesAccess': true,
    };
  }

  static Future<Map<String, dynamic>> checkAvailability() async {
    try {
      final missing = await _resolveTools();
      if (missing.isNotEmpty) {
        return {
          'available': false,
          'state': 'failed',
          'error': _missingMessage(missing),
        };
      }
      final version = await getVersion();
      return {
        'available': true,
        'state': 'ready',
        'ytdlp': _ytdlpPath,
        'ffmpeg': _ffmpegPath,
        'version': ?version,
      };
    } catch (e) {
      return {
        'available': false,
        'state': 'failed',
        'error': e.toString().replaceFirst('Exception: ', ''),
      };
    }
  }

  static Future<String?> getVersion() async {
    try {
      final missing = await _resolveTools();
      if (missing.isNotEmpty) return null;
      final result = await _runCapture(_ytdlpPath!, const [
        '--version',
      ], timeout: const Duration(seconds: 15));
      final out = result.stdout.trim();
      return out.isEmpty ? null : out.split('\n').first.trim();
    } catch (_) {
      return null;
    }
  }

  static Future<String> getVideoInfoJson(
    String url, {
    String? cookiesPath,
    String? poToken,
  }) async {
    await _ensureReady();
    final args = <String>[
      '-J',
      '--no-playlist',
      '--no-warnings',
      '--no-mtime',
      '--encoding',
      'utf-8',
    ];
    if (poToken != null && poToken.isNotEmpty) {
      args.addAll(['--extractor-args', 'youtube:po_token=web+$poToken']);
    }
    if (cookiesPath != null &&
        cookiesPath.isNotEmpty &&
        File(cookiesPath).existsSync()) {
      args.addAll(['--cookies', cookiesPath]);
    }
    args.add(url);

    final result = await _runCapture(
      _ytdlpPath!,
      args,
      timeout: const Duration(seconds: 90),
    );
    if (result.exitCode != 0 || result.stdout.trim().isEmpty) {
      throw Exception(
        'Failed to fetch video metadata. ${_tail(result.stderr)}',
      );
    }
    return result.stdout;
  }

  static Future<String> downloadVideo({
    required String url,
    required String formatSelector,
    required String outputTemplate,
    String? cookiesPath,
    String? poToken,
    required String processId,
    required String title,
    bool safeMode = false,
  }) async {
    await _ensureReady();
    _cancelled = false;

    final args = <String>[
      '-f',
      formatSelector,
      '--merge-output-format',
      'mp4',
      '-o',
      outputTemplate,
      '--no-playlist',
      '--no-warnings',
      '--no-mtime',
      '--windows-filenames',
      '--newline',
      '--progress',
      '--encoding',
      'utf-8',
      '--concurrent-fragments',
      '4',
      '--retries',
      '10',
      '--fragment-retries',
      '10',
      '--progress-template',
      'download:MSPROG|%(progress.status)s|%(progress.downloaded_bytes)s|'
          '%(progress.total_bytes)s|%(progress.total_bytes_estimate)s|'
          '%(progress.speed)s|%(progress.eta)s|%(info.format_id)s|'
          '%(info.vcodec)s|%(info.acodec)s|'
          '%(progress.fragment_index)s|%(progress.fragment_count)s',
      '--progress-template',
      'postprocess:MSPOST|%(progress.postprocessor)s|%(progress.status)s',
    ];
    if (poToken != null && poToken.isNotEmpty) {
      args.addAll(['--extractor-args', 'youtube:po_token=web+$poToken']);
    }
    final ffmpegPath = _ffmpegPath;
    if (ffmpegPath != null) {
      args.addAll(['--ffmpeg-location', File(ffmpegPath).parent.path]);
    }
    if (safeMode) {
      args.addAll([
        '--postprocessor-args',
        'Merger+ffmpeg:-map_metadata -1 -map_chapters -1 '
            '-movflags +faststart',
      ]);
    }
    if (cookiesPath != null &&
        cookiesPath.isNotEmpty &&
        File(cookiesPath).existsSync()) {
      args.addAll(['--cookies', cookiesPath]);
    }
    args.add(url);

    final logs = StringBuffer();
    final parser = _YtDlpProgressParser(
      processId,
      isMultiFormat: formatSelector.contains('+'),
    );

    final process = await Process.start(_ytdlpPath!, args);
    _activeProcess = process;
    _activeProcessId = processId;

    final stdoutSub = process.stdout
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter())
        .listen((line) {
          logs.writeln(line);
          parser.handle(line);
        });
    final stderrSub = process.stderr
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter())
        .listen((line) {
          logs.writeln(line);
          parser.handle(line);
        });

    int exitCode;
    try {
      exitCode = await process.exitCode;
    } finally {
      await stdoutSub.cancel();
      await stderrSub.cancel();
      _activeProcess = null;
      _activeProcessId = null;
    }

    if (_cancelled) {
      throw Exception('Download cancelled.');
    }
    if (exitCode != 0) {
      throw Exception(
        'yt-dlp failed (exit $exitCode). ${_tail(logs.toString())}',
      );
    }
    return 'DONE';
  }

  static Future<Map<String, dynamic>> runFFmpeg({
    required List<String> args,
    required String processId,
    double totalDurationMs = 0.0,
  }) async {
    await _ensureFFmpeg();
    _cancelled = false;

    final processArgs = <String>[
      '-hide_banner',
      '-nostats',
      '-progress',
      'pipe:1',
      ...args,
    ];

    final logs = StringBuffer();
    double durationMs = totalDurationMs;
    double lastPercent = -1;
    final durationRegex = RegExp(r'Duration:\s*(\d+):(\d+):(\d+(?:\.\d+)?)');
    final timeRegex = RegExp(r'time=(\d+):(\d+):(\d+(?:\.\d+)?)');

    void emitPercent(double percent) {
      if (percent < 0) return;
      final clamped = percent.clamp(0.0, 100.0).toDouble();
      if (clamped <= lastPercent) return;
      lastPercent = clamped;
      _emit(
        YtdlProgressEvent(
          processId: processId,
          phase: 'downloading',
          percent: clamped,
          downloadedBytes: 0,
          totalBytes: 0,
          totalBytesEstimate: 0,
          speedBytesPerSec: 0,
          etaSeconds: 0,
          message: 'Processing  ·  ${clamped.toStringAsFixed(0)}%',
        ),
      );
    }

    void handleStderrLine(String line) {
      logs.writeln(line);
      final match = durationRegex.firstMatch(line);
      if (durationMs <= 0 && match != null) {
        final hours = int.tryParse(match.group(1)!) ?? 0;
        final minutes = int.tryParse(match.group(2)!) ?? 0;
        final seconds = double.tryParse(match.group(3)!) ?? 0;
        durationMs = ((hours * 3600) + (minutes * 60) + seconds) * 1000.0;
      }
      final timeMatch = timeRegex.firstMatch(line);
      if (durationMs > 0 && timeMatch != null) {
        final hours = int.tryParse(timeMatch.group(1)!) ?? 0;
        final minutes = int.tryParse(timeMatch.group(2)!) ?? 0;
        final seconds = double.tryParse(timeMatch.group(3)!) ?? 0;
        final elapsedMs = ((hours * 3600) + (minutes * 60) + seconds) * 1000.0;
        emitPercent(elapsedMs / durationMs * 100.0);
      }
    }

    void handleStdoutLine(String line) {
      final trimmed = line.trim();
      if (trimmed == 'progress=end') {
        emitPercent(100);
        return;
      }
      final idx = trimmed.indexOf('=');
      if (idx <= 0) return;
      final key = trimmed.substring(0, idx);
      final value = trimmed.substring(idx + 1);
      if (durationMs <= 0) return;
      double? microseconds;
      if (key == 'out_time_us') {
        microseconds = double.tryParse(value);
      } else if (key == 'out_time_ms') {
        // FFmpeg reports "ms" here but the value is microseconds.
        microseconds = double.tryParse(value);
      } else if (key == 'out_time') {
        final parts = value.split(':');
        if (parts.length == 3) {
          final h = double.tryParse(parts[0]) ?? 0;
          final m = double.tryParse(parts[1]) ?? 0;
          final s = double.tryParse(parts[2]) ?? 0;
          microseconds = ((h * 3600) + (m * 60) + s) * 1000000;
        }
      }
      if (microseconds != null && microseconds > 0) {
        emitPercent(microseconds / (durationMs * 1000.0) * 100.0);
      }
    }

    final process = await Process.start(_ffmpegPath!, processArgs);
    _activeProcess = process;
    _activeProcessId = processId;

    final stdoutSub = process.stdout
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter())
        .listen(handleStdoutLine);
    final stderrSub = process.stderr
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter())
        .listen(handleStderrLine);

    int exitCode;
    try {
      exitCode = await process.exitCode;
    } finally {
      await stdoutSub.cancel();
      await stderrSub.cancel();
      _activeProcess = null;
      _activeProcessId = null;
    }

    return {'exitCode': exitCode, 'logs': _tail(logs.toString())};
  }

  static Future<bool> cancel([String? processId]) async {
    final process = _activeProcess;
    if (process == null) return false;
    if (processId != null &&
        _activeProcessId != null &&
        processId != _activeProcessId) {
      return false;
    }
    _cancelled = true;
    try {
      if (Platform.isWindows) {
        await Process.run('taskkill', [
          '/PID',
          '${process.pid}',
          '/T',
          '/F',
        ]).timeout(const Duration(seconds: 5));
      } else {
        process.kill();
      }
    } catch (_) {
      try {
        process.kill();
      } catch (_) {}
    }
    return true;
  }

  static Future<void> openOutputFolder(String path) async {
    try {
      final file = File(path);
      if (await file.exists()) {
        await Process.run('explorer.exe', ['/select,${file.path}']);
        return;
      }
      final out = await getOutputDirectory();
      await Process.run('explorer.exe', [out.path]);
    } catch (_) {
      try {
        final out = await getOutputDirectory();
        await Process.run('explorer.exe', [out.path]);
      } catch (_) {}
    }
  }

  static Future<void> _ensureReady() async {
    final missing = await _resolveTools();
    if (missing.isNotEmpty) {
      throw Exception(_missingMessage(missing));
    }
  }

  static Future<void> _ensureFFmpeg() async {
    _ffmpegPath ??= await _resolveBinary('ffmpeg.exe');
    if (_ffmpegPath == null) {
      throw Exception(_missingMessage(['ffmpeg.exe']));
    }
  }

  static Future<List<String>> _resolveTools() async {
    final missing = <String>[];
    _ytdlpPath ??= await _resolveBinary('yt-dlp.exe');
    _ffmpegPath ??= await _resolveBinary('ffmpeg.exe');
    if (_ytdlpPath == null) missing.add('yt-dlp.exe');
    if (_ffmpegPath == null) missing.add('ffmpeg.exe');
    return missing;
  }

  static String _missingMessage(List<String> missing) {
    return 'MediaStudio engine binaries are missing (${missing.join(', ')}). '
        'Place them next to mediastudio.exe or add them to PATH.';
  }

  static Future<String?> _resolveBinary(String exeName) async {
    final exeDir = File(Platform.resolvedExecutable).parent.path;
    final local = File('$exeDir${Platform.pathSeparator}$exeName');
    if (await local.exists()) return local.path;

    final pathEnv = Platform.environment['PATH'] ?? '';
    final separator = Platform.isWindows ? ';' : ':';
    for (final rawDir in pathEnv.split(separator)) {
      final dir = rawDir.trim();
      if (dir.isEmpty) continue;
      final candidate = File('$dir${Platform.pathSeparator}$exeName');
      if (await candidate.exists()) return candidate.path;
    }
    return null;
  }

  static Future<({int exitCode, String stdout, String stderr})> _runCapture(
    String executable,
    List<String> args, {
    Duration timeout = const Duration(seconds: 60),
  }) async {
    final process = await Process.start(executable, args);
    final out = StringBuffer();
    final err = StringBuffer();
    final outDone = process.stdout
        .transform(const Utf8Decoder(allowMalformed: true))
        .forEach(out.write);
    final errDone = process.stderr
        .transform(const Utf8Decoder(allowMalformed: true))
        .forEach(err.write);

    int exitCode;
    try {
      exitCode = await process.exitCode.timeout(timeout);
    } on TimeoutException {
      try {
        await Process.run('taskkill', ['/PID', '${process.pid}', '/T', '/F']);
      } catch (_) {
        process.kill();
      }
      await Future.wait([
        outDone.catchError((_) {}),
        errDone.catchError((_) {}),
      ]);
      throw Exception('The media engine timed out. Please try again.');
    }
    await Future.wait([outDone, errDone]);
    return (exitCode: exitCode, stdout: out.toString(), stderr: err.toString());
  }

  static String _tail(String text, {int maxChars = 2000}) {
    final trimmed = text.trim();
    if (trimmed.length <= maxChars) return trimmed;
    return '...${trimmed.substring(trimmed.length - maxChars)}';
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
}

class _YtDlpProgressParser {
  _YtDlpProgressParser(this.processId, {required this.isMultiFormat});

  final String processId;
  final bool isMultiFormat;
  int completedStreams = 0;
  String? lastFinishedFormatId;
  bool _mergeAnnounced = false;

  void handle(String line) {
    if (line.contains('MSPOST|')) {
      const marker = 'MSPOST|';
      final rest = line.substring(line.indexOf(marker) + marker.length);
      final separator = rest.indexOf('|');
      final postProcessor =
          (separator >= 0 ? rest.substring(0, separator) : rest).trim();
      if (_isPostProcessor(postProcessor)) {
        _announceMerge();
      }
      return;
    }
    if (line.contains('MSPROG|')) {
      _handleDownloadProgress(line);
      return;
    }
    if (line.contains('[Merger]') ||
        line.contains('[ExtractAudio]') ||
        line.contains('[VideoRemuxer]') ||
        line.contains('[VideoConvertor]')) {
      _announceMerge();
    }
  }

  bool _isPostProcessor(String name) {
    final lower = name.toLowerCase();
    return lower.contains('merger') ||
        lower.contains('extractaudio') ||
        lower.contains('remuxer') ||
        lower.contains('convertor');
  }

  void _announceMerge() {
    if (_mergeAnnounced) return;
    _mergeAnnounced = true;
    DesktopMediaEngine._emit(
      YtdlProgressEvent(
        processId: processId,
        phase: 'mergingFFmpeg',
        percent: -1,
        downloadedBytes: 0,
        totalBytes: 0,
        totalBytesEstimate: 0,
        speedBytesPerSec: 0,
        etaSeconds: 0,
        message: 'Merging video & audio...',
      ),
    );
  }

  void _handleDownloadProgress(String line) {
    const marker = 'MSPROG|';
    final fields = line
        .substring(line.indexOf(marker) + marker.length)
        .split('|');
    if (fields.length < 9) return;

    final status = fields[0].trim();
    final downloaded = int.tryParse(fields[1].trim()) ?? 0;
    final total = int.tryParse(fields[2].trim()) ?? 0;
    final totalEstimate = int.tryParse(fields[3].trim()) ?? 0;
    final speed = double.tryParse(fields[4].trim())?.round() ?? 0;
    final eta = int.tryParse(fields[5].trim()) ?? 0;
    final formatId = fields[6].trim();
    final vcodec = fields[7].trim();
    final acodec = fields[8].trim();
    final fragmentIndex = fields.length > 9
        ? int.tryParse(fields[9].trim()) ?? 0
        : 0;
    final fragmentCount = fields.length > 10
        ? int.tryParse(fields[10].trim()) ?? 0
        : 0;

    final noVideo = vcodec.isEmpty || vcodec == 'none' || vcodec == 'NA';
    final hasAudio = acodec.isNotEmpty && acodec != 'none' && acodec != 'NA';
    final isAudio = isMultiFormat
        ? completedStreams >= 1
        : (noVideo && hasAudio);

    final effectiveTotal = total > 0 ? total : totalEstimate;
    double percent;
    if (effectiveTotal > 65536) {
      percent = (downloaded / effectiveTotal * 100.0).clamp(0.0, 100.0);
    } else if (fragmentCount > 0 && fragmentIndex > 0) {
      percent = (fragmentIndex / fragmentCount * 100.0).clamp(0.0, 99.9);
    } else {
      percent = -1;
    }

    final displayTotal = effectiveTotal > 65536 ? effectiveTotal : 0;
    final phase = isAudio ? 'downloadingAudio' : 'downloadingVideo';

    DesktopMediaEngine._emit(
      YtdlProgressEvent(
        processId: processId,
        phase: phase,
        percent: percent,
        downloadedBytes: downloaded,
        totalBytes: displayTotal,
        totalBytesEstimate: totalEstimate,
        speedBytesPerSec: speed,
        etaSeconds: eta,
        message: _message(
          isAudio: isAudio,
          downloaded: downloaded,
          total: displayTotal,
          percent: percent,
          speed: speed,
          eta: eta,
        ),
      ),
    );

    if (status == 'finished' &&
        formatId.isNotEmpty &&
        formatId != lastFinishedFormatId) {
      lastFinishedFormatId = formatId;
      completedStreams += 1;
      if (isMultiFormat && completedStreams >= 2) {
        _announceMerge();
      }
    }
  }

  String _message({
    required bool isAudio,
    required int downloaded,
    required int total,
    required double percent,
    required int speed,
    required int eta,
  }) {
    final parts = <String>[isAudio ? 'Downloading audio' : 'Downloading video'];
    if (total > 0) {
      parts.add(
        '${MediaFormatUtils.formatBytes(downloaded)} / '
        '${MediaFormatUtils.formatBytes(total)}',
      );
    }
    if (percent >= 0) {
      parts.add('${percent.toStringAsFixed(percent >= 10 ? 0 : 1)}%');
    }
    if (speed > 0) {
      parts.add('${MediaFormatUtils.formatBytes(speed)}/s');
    }
    if (eta > 0) {
      parts.add('ETA ${DesktopMediaEngine._formatEta(eta)}');
    }
    return parts.join('  ·  ');
  }
}
