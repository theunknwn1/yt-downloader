import 'package:youtube_explode_dart/youtube_explode_dart.dart' as ye;

import '../models/video_info.dart';

class StreamSelector {
  /// Extracts raw video bitrate in kbps from vbr or tbr.
  static double getBitrate(Map<String, dynamic> fmt) {
    final vbr = fmt['vbr'];
    final tbr = fmt['tbr'];
    if (vbr is num && vbr > 0) return vbr.toDouble();
    if (tbr is num && tbr > 0) return tbr.toDouble();
    return 0.0;
  }

  static int getEffectiveHeight(Map<String, dynamic> fmt) {
    final h = (fmt['height'] as num?)?.toInt() ?? 0;
    final w = (fmt['width'] as num?)?.toInt() ?? 0;
    if (h > 0 && w > 0 && w < h) return w;
    return h;
  }

  static int _compareYtDlpFormats(Map<String, dynamic> a, Map<String, dynamic> b) {
    // Compare descending: returns negative if a is better than b
    final ha = getEffectiveHeight(a);
    final hb = getEffectiveHeight(b);
    if (ha != hb) return hb.compareTo(ha);

    // Default target is 90 fps: prefer the stream closest to it.
    final fpsTarget = MediaFormatUtils.defaultTargetFps.toDouble();
    final fpsA = (a['fps'] as num?)?.toDouble() ?? 0.0;
    final fpsB = (b['fps'] as num?)?.toDouble() ?? 0.0;
    final fdA = (fpsA - fpsTarget).abs();
    final fdB = (fpsB - fpsTarget).abs();
    if (fdA != fdB) return fdA.compareTo(fdB);
    if (fpsA != fpsB) return fpsB.compareTo(fpsA);

    // Default target is ~7000 kbps: prefer the stream closest to it,
    // preferring direct HTTPS DASH over HLS m3u8 when tied or within 500 kbps.
    final target = MediaFormatUtils.defaultTargetBitrateKbps.toDouble();
    final dA = (getBitrate(a) - target).abs();
    final dB = (getBitrate(b) - target).abs();
    final dashA = !(a['protocol'] ?? '').toString().toLowerCase().contains('m3u8');
    final dashB = !(b['protocol'] ?? '').toString().toLowerCase().contains('m3u8');
    if (dashA != dashB && (dA - dB).abs() <= 500.0) {
      return dashA ? -1 : 1;
    }
    if (dA != dB) return dA.compareTo(dB);

    final brA = getBitrate(a);
    final brB = getBitrate(b);
    if (brA != brB) return brB.compareTo(brA);

    final avcA = (a['vcodec'] ?? '').toString().toLowerCase().contains('avc') ? 1 : 0;
    final avcB = (b['vcodec'] ?? '').toString().toLowerCase().contains('avc') ? 1 : 0;
    return avcB.compareTo(avcA);
  }

  /// Selects the best on-device stream: up to 1080p, closest to ~7000 kbps.
  static VideoInfo selectFromYtDlpJson(Map<String, dynamic> info, String originalUrl) {
    if (info['is_live'] == true) {
      throw Exception('Live streams cannot be downloaded until the stream has ended.');
    }

    final rawFormats = (info['formats'] as List<dynamic>? ?? [])
        .whereType<Map<String, dynamic>>()
        .toList();

    final videoFormats = rawFormats.where((f) {
      final vcodec = (f['vcodec'] ?? '').toString();
      return vcodec.isNotEmpty && vcodec != 'none';
    }).toList();

    if (videoFormats.isEmpty) {
      throw Exception('No video streams found for this video.');
    }

    final under1080 = videoFormats.where((f) {
      final h = getEffectiveHeight(f);
      return h > 0 && h <= MediaFormatUtils.defaultTargetHeight;
    }).toList();

    final pool = under1080.isNotEmpty ? under1080 : videoFormats;
    pool.sort(_compareYtDlpFormats);
    final bestVideo = pool.first;

    final audioCandidates = rawFormats.where((f) {
      final vcodec = (f['vcodec'] ?? '').toString();
      final acodec = (f['acodec'] ?? '').toString();
      return (vcodec.isEmpty || vcodec == 'none') &&
          acodec.isNotEmpty &&
          acodec != 'none';
    }).toList();

    Map<String, dynamic>? bestAudio;
    if (audioCandidates.isNotEmpty) {
      final m4aCandidates = audioCandidates.where((f) {
        final ext = (f['ext'] ?? '').toString().toLowerCase();
        final acodec = (f['acodec'] ?? '').toString().toLowerCase();
        return ext == 'm4a' || acodec.contains('mp4a');
      }).toList();
      final audioPool = m4aCandidates.isNotEmpty ? m4aCandidates : audioCandidates;
      audioPool.sort((a, b) {
        final abrA = ((a['abr'] ?? a['tbr']) as num?)?.toDouble() ?? 0.0;
        final abrB = ((b['abr'] ?? b['tbr']) as num?)?.toDouble() ?? 0.0;
        return abrB.compareTo(abrA);
      });
      bestAudio = audioPool.first;
    }

    final vHeight = (bestVideo['height'] as num?)?.toInt();
    final effHeight = getEffectiveHeight(bestVideo);
    final resLabel = vHeight != null && vHeight > 0
        ? '${effHeight > 0 ? effHeight : vHeight}p'
        : ((bestVideo['resolution'] ?? '1080p').toString());

    final fpsVal = (bestVideo['fps'] as num?)?.toDouble() ?? 30.0;
    final fpsLabel = '${fpsVal.round()}fps';
    final bitrateVal = getBitrate(bestVideo);
    final bitrateKbps = bitrateVal.round();
    final bitrateLabel = MediaFormatUtils.formatBitrate(bitrateVal);

    final videoFormatId = (bestVideo['format_id'] ?? '').toString();
    final audioFormatId = bestAudio != null
        ? (bestAudio['format_id'] ?? 'bestaudio[ext=m4a]/bestaudio').toString()
        : 'bestaudio[ext=m4a]/bestaudio';
    final formatSelector =
        '$videoFormatId+bestaudio[ext=m4a]/$videoFormatId+bestaudio/bestvideo[height<=${MediaFormatUtils.defaultTargetHeight}]+bestaudio/best[height<=${MediaFormatUtils.defaultTargetHeight}]/best';

    final durationSec = (info['duration'] as num?)?.toInt() ?? 0;
    final audioAbr = bestAudio != null
        ? (((bestAudio['abr'] ?? bestAudio['tbr']) as num?)?.toDouble() ?? 128.0)
        : 128.0;

    final videoId = (info['id'] ?? '').toString();
    final thumb = (info['thumbnail'] ?? '').toString().isNotEmpty
        ? info['thumbnail'].toString()
        : 'https://img.youtube.com/vi/$videoId/maxresdefault.jpg';

    return VideoInfo(
      id: videoId,
      title: (info['title'] ?? 'YouTube Video').toString(),
      author: (info['uploader'] ?? info['channel'] ?? 'YouTube Creator').toString(),
      thumbnailUrl: thumb,
      durationSeconds: durationSec,
      durationFormatted: MediaFormatUtils.formatDuration(durationSec),
      viewsFormatted: MediaFormatUtils.formatViews((info['view_count'] as num?)?.toInt()),
      resolution: resLabel,
      fps: fpsLabel,
      fpsRaw: fpsVal,
      bitrate: bitrateLabel,
      bitrateKbps: bitrateKbps,
      videoFormatId: videoFormatId,
      audioFormatId: audioFormatId,
      formatSelector: formatSelector,
      filesizeApprox: MediaFormatUtils.approxFilesizeLabel(durationSec, bitrateVal + audioAbr),
      webpageUrl: (info['webpage_url'] ?? originalUrl).toString(),
      engineLabel: 'yt-dlp On-Device',
    );
  }

  /// Fallback / iOS pure-Dart stream selection using youtube_explode_dart manifest.
  static VideoInfo selectFromExplodeManifest(
    ye.Video video,
    ye.StreamManifest manifest,
  ) {
    final allVideo = manifest.video.toList();
    if (allVideo.isEmpty) {
      throw Exception('No video streams found for this video.');
    }

    int effectiveHeight(ye.VideoStreamInfo s) {
      final h = s.videoResolution.height;
      final w = s.videoResolution.width;
      if (h > 0 && w > 0 && w < h) return w;
      return h;
    }

    final under1080 = allVideo.where((s) {
      final h = effectiveHeight(s);
      return h > 0 && h <= MediaFormatUtils.defaultTargetHeight;
    }).toList();

    final pool = under1080.isNotEmpty ? under1080 : allVideo;

    pool.sort((a, b) {
      final ha = effectiveHeight(a);
      final hb = effectiveHeight(b);
      if (ha != hb) return hb.compareTo(ha);

      // Default target is 90 fps: prefer the stream closest to it.
      final fpsTarget = MediaFormatUtils.defaultTargetFps.toDouble();
      final fpsA = a.framerate.framesPerSecond.toDouble();
      final fpsB = b.framerate.framesPerSecond.toDouble();
      final fdA = (fpsA - fpsTarget).abs();
      final fdB = (fpsB - fpsTarget).abs();
      if (fdA != fdB) return fdA.compareTo(fdB);
      if (fpsA != fpsB) return fpsB.compareTo(fpsA);

      // Default target is ~7000 kbps: prefer the stream closest to it.
      final target = MediaFormatUtils.defaultTargetBitrateKbps.toDouble();
      final dA = (a.bitrate.kiloBitsPerSecond - target).abs();
      final dB = (b.bitrate.kiloBitsPerSecond - target).abs();
      if (dA != dB) return dA.compareTo(dB);

      final brA = a.bitrate.kiloBitsPerSecond;
      final brB = b.bitrate.kiloBitsPerSecond;
      if (brA != brB) return brB.compareTo(brA);

      final avcA = a.videoCodec.toLowerCase().contains('avc') ? 1 : 0;
      final avcB = b.videoCodec.toLowerCase().contains('avc') ? 1 : 0;
      return avcB.compareTo(avcA);
    });

    final bestVideo = pool.first;
    final isMuxed = bestVideo is ye.MuxedStreamInfo;

    ye.AudioStreamInfo? bestAudio;
    if (!isMuxed && manifest.audioOnly.isNotEmpty) {
      final audioList = manifest.audioOnly.toList();
      final m4aList = audioList
          .where((a) =>
              a.container.name.toLowerCase() == 'mp4' ||
              a.audioCodec.toLowerCase().contains('mp4a'))
          .toList();
      final audioPool = m4aList.isNotEmpty ? m4aList : audioList;
      audioPool.sort((a, b) =>
          b.bitrate.kiloBitsPerSecond.compareTo(a.bitrate.kiloBitsPerSecond));
      bestAudio = audioPool.first;
    }

    final effH = effectiveHeight(bestVideo);
    final fpsVal = bestVideo.framerate.framesPerSecond.toDouble();
    final bitrateKbps = bestVideo.bitrate.kiloBitsPerSecond;
    final durationSec = video.duration?.inSeconds ?? 0;
    final audioKbps = bestAudio?.bitrate.kiloBitsPerSecond ?? 128.0;

    return VideoInfo(
      id: video.id.value,
      title: video.title,
      author: video.author,
      thumbnailUrl: video.thumbnails.highResUrl,
      durationSeconds: durationSec,
      durationFormatted: MediaFormatUtils.formatDuration(durationSec),
      viewsFormatted: MediaFormatUtils.formatViews(video.engagement.viewCount),
      resolution: '${effH > 0 ? effH : bestVideo.videoResolution.height}p',
      fps: '${fpsVal.round()}fps',
      fpsRaw: fpsVal,
      bitrate: MediaFormatUtils.formatBitrate(bitrateKbps),
      bitrateKbps: bitrateKbps.round(),
      videoFormatId: bestVideo.tag.toString(),
      audioFormatId: bestAudio?.tag.toString() ?? 'muxed',
      formatSelector: bestVideo.tag.toString(),
      filesizeApprox:
          MediaFormatUtils.approxFilesizeLabel(durationSec, bitrateKbps + audioKbps),
      webpageUrl: video.url,
      directVideoUrl: bestVideo.url.toString(),
      directAudioUrl: bestAudio?.url.toString(),
      isMuxedDirect: isMuxed,
      engineLabel: 'Dart Direct Extractor',
    );
  }
}
