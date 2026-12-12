enum ExportMode { normal, safe }

class VideoInfo {
  final String id;
  final String title;
  final String author;
  final String thumbnailUrl;
  final int durationSeconds;
  final String durationFormatted;
  final String viewsFormatted;
  final String resolution;
  final String fps;
  final double fpsRaw;
  final String bitrate;
  final int bitrateKbps;
  final String videoFormatId;
  final String audioFormatId;
  final String formatSelector;
  final String filesizeApprox;
  final String webpageUrl;
  final String? directVideoUrl;
  final String? directAudioUrl;
  final bool isMuxedDirect;
  final String engineLabel;

  const VideoInfo({
    required this.id,
    required this.title,
    required this.author,
    required this.thumbnailUrl,
    required this.durationSeconds,
    required this.durationFormatted,
    required this.viewsFormatted,
    required this.resolution,
    required this.fps,
    required this.fpsRaw,
    required this.bitrate,
    required this.bitrateKbps,
    required this.videoFormatId,
    required this.audioFormatId,
    required this.formatSelector,
    required this.filesizeApprox,
    required this.webpageUrl,
    this.directVideoUrl,
    this.directAudioUrl,
    this.isMuxedDirect = false,
    this.engineLabel = 'yt-dlp On-Device',
  });
}

class LocalVideoFile {
  final String name;
  final int sizeBytes;
  final String? realPath;
  final String? uri;

  const LocalVideoFile({
    required this.name,
    required this.sizeBytes,
    this.realPath,
    this.uri,
  });

  String get extension {
    final parts = name.split('.');
    return parts.length > 1 ? parts.last.toUpperCase() : 'VIDEO';
  }
}

class MediaFormatUtils {
  static const int defaultTargetHeight = 1080;
  static const int defaultTargetBitrateKbps = 7000;
  static const int defaultTargetFps = 90;

  static final RegExp youtubeRegex = RegExp(
    r'^(https?://)?(www\.|m\.)?(youtube\.com/(watch\?(?:.*&)?v=|shorts/|live/|embed/|v/)|youtu\.be/)([\w-]{11})([?&].*)?$',
    caseSensitive: false,
  );

  static bool isValidYoutubeUrl(String input) {
    return youtubeRegex.hasMatch(input.trim());
  }

  static String? extractVideoId(String input) {
    final match = youtubeRegex.firstMatch(input.trim());
    return match?.group(5);
  }

  static String formatDuration(int? seconds) {
    if (seconds == null || seconds <= 0) return '0:00';
    final hrs = seconds ~/ 3600;
    final mins = (seconds % 3600) ~/ 60;
    final secs = seconds % 60;
    if (hrs > 0) {
      return '$hrs:${mins.toString().padLeft(2, '0')}:${secs.toString().padLeft(2, '0')}';
    }
    return '$mins:${secs.toString().padLeft(2, '0')}';
  }

  static String formatViews(int? views) {
    if (views == null || views <= 0) return '';
    if (views >= 1000000000) {
      return '${(views / 1000000000).toStringAsFixed(1)}B views';
    }
    if (views >= 1000000) {
      return '${(views / 1000000).toStringAsFixed(1)}M views';
    }
    if (views >= 1000) {
      return '${(views / 1000).toStringAsFixed(1)}K views';
    }
    return '$views views';
  }

  static String formatBitrate(double? kbps) {
    if (kbps == null || kbps <= 0) return 'N/A';
    if (kbps >= 1000) {
      return '${(kbps / 1000).toStringAsFixed(1)} Mbps';
    }
    return '${kbps.round()} kbps';
  }

  static String formatBytes(int bytes) {
    if (bytes <= 0) return '0 B';
    const units = ['B', 'KB', 'MB', 'GB', 'TB'];
    var size = bytes.toDouble();
    var idx = 0;
    while (size >= 1024 && idx < units.length - 1) {
      size /= 1024;
      idx++;
    }
    return '${size.toStringAsFixed(idx == 0 ? 0 : 2)} ${units[idx]}';
  }

  static String approxFilesizeLabel(int durationSec, double totalBitrateKbps) {
    if (durationSec <= 0 || totalBitrateKbps <= 0) return '';
    final approxBytes = (totalBitrateKbps * 1000 / 8) * durationSec;
    if (approxBytes >= 1024 * 1024 * 1024) {
      return '~${(approxBytes / (1024 * 1024 * 1024)).toStringAsFixed(1)} GB';
    }
    return '~${(approxBytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  static String sanitizeFilename(String name) {
    var clean = name.replaceAll(RegExp(r'[\\/*?:"<>|\n\r\t]+'), '').trim();
    clean = clean.replaceAll(RegExp(r'\s+'), ' ');
    if (clean.length > 80) clean = clean.substring(0, 80).trim();
    return clean.isEmpty ? 'youtube_video' : clean;
  }
}
