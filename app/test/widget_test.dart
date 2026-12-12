import 'package:flutter_test/flutter_test.dart';
import 'package:mediastudio/models/video_info.dart';
import 'package:mediastudio/services/stream_selector.dart';

void main() {
  test('URL validation supports standard, shorts, live, and mobile links', () {
    expect(
      MediaFormatUtils.isValidYoutubeUrl('https://www.youtube.com/watch?v=aqz-KE-bpKQ'),
      isTrue,
    );
    expect(
      MediaFormatUtils.isValidYoutubeUrl('https://youtu.be/aqz-KE-bpKQ?si=abc123'),
      isTrue,
    );
    expect(
      MediaFormatUtils.isValidYoutubeUrl('https://www.youtube.com/shorts/kJQP7kiw5Fk'),
      isTrue,
    );
    expect(
      MediaFormatUtils.isValidYoutubeUrl('https://www.youtube.com/live/jfKfPfyJRdk?si=xyz'),
      isTrue,
    );
    expect(
      MediaFormatUtils.isValidYoutubeUrl('https://m.youtube.com/watch?v=dQw4w9WgXcQ'),
      isTrue,
    );
    expect(
      MediaFormatUtils.isValidYoutubeUrl('https://example.com/video'),
      isFalse,
    );
  });

  test('StreamSelector targets 1080p closest to 7000 kbps with AVC tie-break and AAC audio', () {
    final mockInfo = <String, dynamic>{
      'id': 'aqz-KE-bpKQ',
      'title': 'Big Buck Bunny 60fps',
      'uploader': 'Blender Foundation',
      'duration': 634,
      'is_live': false,
      'formats': [
        {'format_id': '18', 'vcodec': 'avc1.42001E', 'acodec': 'mp4a.40.2', 'height': 360, 'fps': 30, 'tbr': 600, 'ext': 'mp4'},
        {'format_id': '399', 'vcodec': 'av01.0.09M.08', 'acodec': 'none', 'height': 1080, 'fps': 60, 'vbr': 1568.15, 'ext': 'mp4'},
        {'format_id': '303', 'vcodec': 'vp9', 'acodec': 'none', 'height': 1080, 'fps': 60, 'vbr': 2127.26, 'ext': 'webm'},
        {'format_id': '312', 'vcodec': 'avc1.64002A', 'acodec': 'none', 'height': 1080, 'fps': 60, 'vbr': 7417.75, 'ext': 'mp4'},
        {'format_id': '313', 'vcodec': 'vp9', 'acodec': 'none', 'height': 2160, 'fps': 60, 'vbr': 18000, 'ext': 'webm'},
        {'format_id': '251', 'vcodec': 'none', 'acodec': 'opus', 'ext': 'webm', 'abr': 160},
        {'format_id': '140', 'vcodec': 'none', 'acodec': 'mp4a.40.2', 'ext': 'm4a', 'abr': 128},
      ],
    };

    final selected = StreamSelector.selectFromYtDlpJson(
      mockInfo,
      'https://www.youtube.com/watch?v=aqz-KE-bpKQ',
    );

    expect(selected.resolution, '1080p');
    expect(selected.fps, '60fps');
    expect(selected.videoFormatId, '312');
    expect(selected.bitrateKbps, 7418);
    expect(selected.audioFormatId, '140');
    expect(selected.formatSelector, startsWith('312+bestaudio[ext=m4a]'));
  });
}
