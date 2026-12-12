import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:gal/gal.dart';
import 'package:share_plus/share_plus.dart';

import '../models/video_info.dart';
import '../services/native_bridge.dart';
import '../services/youtube_service.dart';
import '../theme/app_theme.dart';

class DownloaderTab extends StatefulWidget {
  final String? cookiesPath;
  final String? initialSharedUrl;

  const DownloaderTab({
    super.key,
    required this.cookiesPath,
    this.initialSharedUrl,
  });

  @override
  State<DownloaderTab> createState() => _DownloaderTabState();
}

class _DownloaderTabState extends State<DownloaderTab>
    with AutomaticKeepAliveClientMixin {
  final TextEditingController _urlController = TextEditingController();
  Timer? _debounce;
  Timer? _prepTimer;

  VideoInfo? _videoInfo;
  ExportMode _exportMode = ExportMode.normal;
  bool _isFetching = false;
  bool _isDownloading = false;
  double _downloadProgress = 0.0;
  DownloadPhase _downloadPhase = DownloadPhase.preparing;
  String _downloadStatus = '';
  String? _errorTitle;
  String? _errorMessage;
  String _lastFetchedUrl = '';
  DownloadResult? _completedResult;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    if (widget.initialSharedUrl != null &&
        widget.initialSharedUrl!.isNotEmpty) {
      _urlController.text = widget.initialSharedUrl!;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _fetchInfo(widget.initialSharedUrl!);
      });
    }
  }

  @override
  void didUpdateWidget(covariant DownloaderTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initialSharedUrl != null &&
        widget.initialSharedUrl != oldWidget.initialSharedUrl &&
        widget.initialSharedUrl!.isNotEmpty) {
      _urlController.text = widget.initialSharedUrl!;
      _fetchInfo(widget.initialSharedUrl!);
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _prepTimer?.cancel();
    _urlController.dispose();
    super.dispose();
  }

  void _onUrlChanged(String value) {
    _debounce?.cancel();
    final trimmed = value.trim();
    if (trimmed.isEmpty) {
      setState(() {
        _videoInfo = null;
        _errorTitle = null;
        _errorMessage = null;
        _completedResult = null;
        _lastFetchedUrl = '';
      });
      return;
    }

    if (MediaFormatUtils.isValidYoutubeUrl(trimmed)) {
      _debounce = Timer(const Duration(milliseconds: 350), () {
        _fetchInfo(trimmed);
      });
    }
  }

  Future<void> _pasteFromClipboard() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text?.trim() ?? '';
    if (text.isNotEmpty) {
      _urlController.text = text;
      setState(() {});
      await _fetchInfo(text);
    } else if (mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('Clipboard is empty')));
    }
  }

  Future<void> _fetchInfo(String rawUrl) async {
    final url = rawUrl.trim();
    if (url.isEmpty) return;
    if (url == _lastFetchedUrl && _videoInfo != null) return;

    FocusScope.of(context).unfocus();

    if (!MediaFormatUtils.isValidYoutubeUrl(url)) {
      setState(() {
        _errorTitle = 'Invalid YouTube URL';
        _errorMessage =
            'Supports watch?v=, youtu.be/, /shorts/, and /live/ links.';
        _videoInfo = null;
        _completedResult = null;
      });
      return;
    }

    setState(() {
      _isFetching = true;
      _errorTitle = null;
      _errorMessage = null;
      _videoInfo = null;
      _completedResult = null;
    });

    try {
      final info = await YouTubeService.fetchInfo(
        url: url,
        cookiesPath: widget.cookiesPath,
      );
      if (!mounted) return;
      setState(() {
        _videoInfo = info;
        _lastFetchedUrl = url;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _errorTitle = 'Fetch Failed';
        _errorMessage = e.toString().replaceFirst('Exception: ', '');
      });
    } finally {
      if (mounted) {
        setState(() => _isFetching = false);
      }
    }
  }

  Future<void> _startDownload() async {
    final info = _videoInfo;
    if (info == null || _isDownloading) return;

    setState(() {
      _isDownloading = true;
      _downloadProgress = 0.0;
      _downloadPhase = DownloadPhase.preparing;
      _downloadStatus = 'Preparing for download';
      _errorTitle = null;
      _errorMessage = null;
      _completedResult = null;
    });
    _startPrepProgress();

    try {
      final res = await YouTubeService.downloadVideo(
        info: info,
        mode: _exportMode,
        cookiesPath: widget.cookiesPath,
        onProgress: (progress) {
          if (!mounted) return;
          if (progress.phase == DownloadPhase.preparing) {
            setState(() => _downloadStatus = progress.message);
            return;
          }
          _prepTimer?.cancel();
          setState(() {
            _downloadProgress = progress.fraction;
            _downloadPhase = progress.phase;
            _downloadStatus = progress.message;
          });
        },
      );
      if (!mounted) return;
      setState(() {
        _completedResult = res;
      });
    } catch (e) {
      if (!mounted) return;
      if (YouTubeService.isCancelled) {
        _prepTimer?.cancel();
        setState(() {
          _errorTitle = null;
          _errorMessage = null;
          _isDownloading = false;
        });
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Download stopped'),
            duration: Duration(seconds: 2),
          ),
        );
        return;
      }
      setState(() {
        _errorTitle = 'Download Failed';
        _errorMessage = e.toString().replaceFirst('Exception: ', '');
      });
    } finally {
      _prepTimer?.cancel();
      if (mounted) {
        setState(() => _isDownloading = false);
      }
    }
  }

  void _startPrepProgress() {
    _prepTimer?.cancel();
    _prepTimer = Timer.periodic(const Duration(milliseconds: 150), (timer) {
      if (!mounted || !_isDownloading) {
        timer.cancel();
        return;
      }
      setState(() {
        _downloadProgress = (_downloadProgress + 0.004).clamp(0.0, 0.08);
      });
    });
  }

  Future<void> _saveToGallery(String filePath) async {
    try {
      if (Platform.isWindows) {
        await NativeBridge.openOutputLocation(filePath);
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Opened in Downloads\\MediaStudio')),
        );
        return;
      }
      if (Platform.isAndroid) {
        await NativeBridge.scanMediaFile(filePath);
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Saved in Downloads/MediaStudio and indexed in Gallery',
            ),
          ),
        );
        return;
      }
      await Gal.putVideo(filePath, album: 'MediaStudio');
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Saved to Photos / Gallery')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('Gallery save failed: $e')));
    }
  }

  Future<void> _shareFile(String filePath) async {
    if (Platform.isWindows) {
      await NativeBridge.openOutputLocation(filePath);
      return;
    }
    await SharePlus.instance.share(
      ShareParams(
        files: [XFile(filePath, mimeType: 'video/mp4')],
        text: _videoInfo?.title,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return ListView(
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      padding: const EdgeInsets.fromLTRB(20, 14, 20, 32),
      children: [
        // Quiet Workspace Header
        const Text(
          'YouTube Downloader',
          style: TextStyle(
            fontSize: 20,
            fontWeight: FontWeight.w700,
            letterSpacing: -0.4,
            color: AppColors.textPrimary,
          ),
        ),
        const SizedBox(height: 4),
        const Text(
          'Targets 1080p, ~7000 kbps and 90fps (closest available), merged into MP4 on this device.',
          style: TextStyle(
            fontSize: 13,
            color: AppColors.textSecondary,
            height: 1.4,
          ),
        ),
        const SizedBox(height: 16),

        // URL Input Surface
        Container(
          decoration: BoxDecoration(
            color: AppColors.surface,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: AppColors.border),
          ),
          padding: const EdgeInsets.all(12),
          child: Column(
            children: [
              Container(
                decoration: BoxDecoration(
                  color: AppColors.bg,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: AppColors.border),
                ),
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Row(
                  children: [
                    const Icon(
                      Icons.link_rounded,
                      color: AppColors.textMuted,
                      size: 18,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: TextField(
                        controller: _urlController,
                        enabled: !_isFetching && !_isDownloading,
                        onChanged: _onUrlChanged,
                        onSubmitted: _fetchInfo,
                        style: const TextStyle(
                          color: AppColors.textPrimary,
                          fontSize: 13.5,
                        ),
                        decoration: const InputDecoration(
                          hintText: 'https://youtube.com/watch?v=...',
                          hintStyle: TextStyle(
                            color: AppColors.textMuted,
                            fontSize: 13.5,
                          ),
                          border: InputBorder.none,
                          isDense: true,
                          contentPadding: EdgeInsets.symmetric(vertical: 12),
                        ),
                      ),
                    ),
                    if (_urlController.text.isNotEmpty)
                      GestureDetector(
                        onTap: _isFetching || _isDownloading
                            ? null
                            : () {
                                _urlController.clear();
                                _onUrlChanged('');
                              },
                        child: const Padding(
                          padding: EdgeInsets.all(4),
                          child: Icon(
                            Icons.close_rounded,
                            color: AppColors.textMuted,
                            size: 18,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: SizedBox(
                      height: 42,
                      child: OutlinedButton(
                        onPressed: _isFetching || _isDownloading
                            ? null
                            : _pasteFromClipboard,
                        style: OutlinedButton.styleFrom(
                          backgroundColor: AppColors.surfaceAlt,
                          foregroundColor: AppColors.textPrimary,
                        ),
                        child: const Text(
                          'Paste',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    flex: 2,
                    child: SizedBox(
                      height: 42,
                      child: ElevatedButton(
                        onPressed: _isFetching || _isDownloading
                            ? null
                            : () {
                                if (_urlController.text.trim().isNotEmpty) {
                                  _fetchInfo(_urlController.text);
                                } else {
                                  const sample =
                                      'https://www.youtube.com/watch?v=aqz-KE-bpKQ';
                                  _urlController.text = sample;
                                  _fetchInfo(sample);
                                }
                              },
                        style: ElevatedButton.styleFrom(
                          backgroundColor: AppColors.crimson,
                          foregroundColor: Colors.white,
                          disabledBackgroundColor: AppColors.surfaceAlt,
                          disabledForegroundColor: AppColors.textMuted,
                        ),
                        child: Text(
                          _urlController.text.trim().isNotEmpty
                              ? 'Inspect Video'
                              : 'Load Sample',
                          style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),

        // Error State
        if (_errorMessage != null) ...[
          const SizedBox(height: 14),
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: AppColors.crimsonSoft,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: AppColors.crimsonBorder),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Icon(
                  Icons.error_outline_rounded,
                  color: Color(0xFFFCA5A5),
                  size: 18,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _errorTitle ?? 'Error',
                        style: const TextStyle(
                          fontWeight: FontWeight.w600,
                          fontSize: 13,
                          color: Color(0xFFFEE2E2),
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        _errorMessage!,
                        style: const TextStyle(
                          fontSize: 12,
                          color: Color(0xFFFCA5A5),
                          height: 1.35,
                        ),
                      ),
                    ],
                  ),
                ),
                GestureDetector(
                  onTap: () => setState(() {
                    _errorMessage = null;
                    _errorTitle = null;
                  }),
                  child: const Icon(
                    Icons.close,
                    color: Color(0xFFFCA5A5),
                    size: 17,
                  ),
                ),
              ],
            ),
          ),
        ],

        // Loading State
        if (_isFetching) ...[
          const SizedBox(height: 20),
          Container(
            padding: const EdgeInsets.symmetric(vertical: 36, horizontal: 16),
            decoration: BoxDecoration(
              color: AppColors.surface,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: AppColors.border),
            ),
            child: const Column(
              children: [
                SizedBox(
                  width: 24,
                  height: 24,
                  child: CircularProgressIndicator(
                    strokeWidth: 2.2,
                    color: AppColors.textPrimary,
                  ),
                ),
                SizedBox(height: 14),
                Text(
                  'Inspecting formats',
                  style: TextStyle(
                    color: AppColors.textPrimary,
                    fontWeight: FontWeight.w600,
                    fontSize: 13.5,
                  ),
                ),
                SizedBox(height: 3),
                Text(
                  'Targeting 1080p · ~7000 kbps · 90fps',
                  style: TextStyle(color: AppColors.textMuted, fontSize: 12),
                ),
              ],
            ),
          ),
        ],

        // Preview & Download Card
        if (_videoInfo != null && !_isFetching) ...[
          const SizedBox(height: 16),
          _buildPreviewCard(_videoInfo!),
        ],

        // Completed Card
        if (_completedResult != null) ...[
          const SizedBox(height: 14),
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: AppColors.emeraldSoft,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: AppColors.emeraldBorder),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Icon(
                      Icons.check_circle_outline_rounded,
                      color: AppColors.emeraldBright,
                      size: 19,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _exportMode == ExportMode.safe
                            ? 'Saved clean MP4'
                            : 'Saved merged MP4',
                        style: const TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          color: AppColors.textPrimary,
                        ),
                      ),
                    ),
                    Text(
                      MediaFormatUtils.formatBytes(
                        _completedResult!.fileSizeBytes,
                      ),
                      style: const TextStyle(
                        fontSize: 12,
                        fontFeatures: [FontFeature.tabularFigures()],
                        fontWeight: FontWeight.w600,
                        color: AppColors.emeraldBright,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  _completedResult!.outputPath,
                  style: const TextStyle(
                    fontSize: 11,
                    color: AppColors.textSecondary,
                  ),
                ),
                const SizedBox(height: 14),
                Row(
                  children: [
                    Expanded(
                      child: SizedBox(
                        height: 40,
                        child: ElevatedButton(
                          onPressed: () =>
                              _saveToGallery(_completedResult!.outputPath),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: AppColors.emerald,
                            foregroundColor: Colors.white,
                          ),
                          child: Text(
                            Platform.isWindows
                                ? 'Open Folder'
                                : 'Save to Gallery',
                            style: const TextStyle(
                              fontWeight: FontWeight.w600,
                              fontSize: 12.5,
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: SizedBox(
                        height: 40,
                        child: OutlinedButton(
                          onPressed: () =>
                              _shareFile(_completedResult!.outputPath),
                          style: OutlinedButton.styleFrom(
                            backgroundColor: AppColors.surface,
                            foregroundColor: AppColors.textPrimary,
                          ),
                          child: Text(
                            Platform.isWindows ? 'Show in Folder' : 'Share',
                            style: const TextStyle(
                              fontWeight: FontWeight.w600,
                              fontSize: 12.5,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildPreviewCard(VideoInfo info) {
    final isMerging = _downloadPhase == DownloadPhase.mergingFFmpeg;
    return Container(
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Stack(
            children: [
              AspectRatio(
                aspectRatio: 16 / 9,
                child: Image.network(
                  info.thumbnailUrl,
                  fit: BoxFit.cover,
                  errorBuilder: (_, _, _) => Container(
                    color: AppColors.surfaceAlt,
                    child: const Center(
                      child: Icon(
                        Icons.movie_outlined,
                        color: AppColors.textMuted,
                        size: 40,
                      ),
                    ),
                  ),
                ),
              ),
              Positioned(
                bottom: 8,
                right: 8,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 7,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.78),
                    borderRadius: BorderRadius.circular(5),
                  ),
                  child: Text(
                    info.durationFormatted,
                    style: const TextStyle(
                      fontSize: 11,
                      fontFeatures: [FontFeature.tabularFigures()],
                      fontWeight: FontWeight.w600,
                      color: Colors.white,
                    ),
                  ),
                ),
              ),
            ],
          ),

          Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  info.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    height: 1.3,
                    color: AppColors.textPrimary,
                  ),
                ),
                const SizedBox(height: 5),
                Text(
                  [
                    info.author,
                    if (info.viewsFormatted.isNotEmpty) info.viewsFormatted,
                    if (info.filesizeApprox.isNotEmpty) info.filesizeApprox,
                  ].join('  ·  '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 12,
                    color: AppColors.textSecondary,
                  ),
                ),
                const SizedBox(height: 14),

                // Unified Monospace Spec Strip (replaces rainbow neon cards)
                Container(
                  decoration: BoxDecoration(
                    color: AppColors.bg,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: AppColors.border),
                  ),
                  child: IntrinsicHeight(
                    child: Row(
                      children: [
                        _specCell('RESOLUTION', info.resolution),
                        const VerticalDivider(
                          width: 1,
                          thickness: 1,
                          color: AppColors.border,
                        ),
                        _specCell('FRAMERATE', info.fps),
                        const VerticalDivider(
                          width: 1,
                          thickness: 1,
                          color: AppColors.border,
                        ),
                        _specCell(
                          'BITRATE',
                          info.bitrateKbps > 0
                              ? '${info.bitrateKbps} kbps'
                              : info.bitrate,
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 14),

                // Export Mode Switch
                Container(
                  padding: const EdgeInsets.all(3),
                  decoration: BoxDecoration(
                    color: AppColors.bg,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: AppColors.border),
                  ),
                  child: Row(
                    children: [
                      _modeOption(
                        ExportMode.normal,
                        'Normal',
                        AppColors.surfaceAlt,
                      ),
                      const SizedBox(width: 3),
                      _modeOption(
                        ExportMode.safe,
                        'Safe Mode',
                        AppColors.emeraldSoft,
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 7),
                Text(
                  _exportMode == ExportMode.safe
                      ? 'Strips metadata and chapters into a clean MP4 without an on-device re-encode.'
                      : 'Direct high-speed merge keeping native stream and AAC audio.',
                  style: const TextStyle(
                    fontSize: 11.5,
                    color: AppColors.textMuted,
                  ),
                ),
                const SizedBox(height: 14),

                // Primary Action Button
                Row(
                  children: [
                    Expanded(
                      child: SizedBox(
                        height: 46,
                        child: ElevatedButton(
                          onPressed: _isDownloading ? null : _startDownload,
                          style: ElevatedButton.styleFrom(
                            backgroundColor: _exportMode == ExportMode.safe
                                ? AppColors.emerald
                                : AppColors.crimson,
                            foregroundColor: Colors.white,
                            disabledBackgroundColor: AppColors.surfaceAlt,
                            disabledForegroundColor: AppColors.textSecondary,
                          ),
                          child: Text(
                            _isDownloading
                                ? 'Processing...'
                                : (_exportMode == ExportMode.safe
                                      ? 'Download Safe MP4 (${info.resolution})'
                                      : 'Download MP4 (${info.resolution})'),
                            style: const TextStyle(
                              fontWeight: FontWeight.w600,
                              fontSize: 14,
                            ),
                          ),
                        ),
                      ),
                    ),
                    if (_isDownloading) ...[
                      const SizedBox(width: 8),
                      SizedBox(
                        height: 46,
                        child: OutlinedButton(
                          onPressed: () => YouTubeService.cancel(),
                          style: OutlinedButton.styleFrom(
                            backgroundColor: AppColors.crimsonSoft,
                            side: const BorderSide(
                              color: AppColors.crimsonBorder,
                            ),
                            padding: const EdgeInsets.symmetric(horizontal: 14),
                          ),
                          child: const Text(
                            'Stop',
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                              color: Color(0xFFFCA5A5),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),

                if (_isDownloading) ...[
                  const SizedBox(height: 12),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Expanded(
                        child: Text(
                          _downloadStatus,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 11.5,
                            color: AppColors.textSecondary,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        isMerging
                            ? 'Merging…'
                            : '${(_downloadProgress * 100).round()}%',
                        style: const TextStyle(
                          fontSize: 12,
                          fontFeatures: [FontFeature.tabularFigures()],
                          fontWeight: FontWeight.w600,
                          color: AppColors.textPrimary,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(3),
                    child: LinearProgressIndicator(
                      value: isMerging ? null : _downloadProgress,
                      minHeight: 4,
                      backgroundColor: AppColors.surfaceAlt,
                      color: _exportMode == ExportMode.safe
                          ? AppColors.emeraldBright
                          : AppColors.crimson,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _modeOption(ExportMode mode, String label, Color activeBg) {
    final isSelected = _exportMode == mode;
    return Expanded(
      child: GestureDetector(
        onTap: _isDownloading ? null : () => setState(() => _exportMode = mode),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 8),
          decoration: BoxDecoration(
            color: isSelected ? activeBg : Colors.transparent,
            borderRadius: BorderRadius.circular(7),
            border: isSelected
                ? Border.all(
                    color: mode == ExportMode.safe
                        ? AppColors.emeraldBorder
                        : AppColors.borderStrong,
                  )
                : null,
          ),
          child: Center(
            child: Text(
              label,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: isSelected ? FontWeight.w600 : FontWeight.w500,
                color: isSelected
                    ? (mode == ExportMode.safe
                          ? AppColors.emeraldBright
                          : AppColors.textPrimary)
                    : AppColors.textMuted,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _specCell(String label, String value) {
    return Expanded(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 8),
        child: Column(
          children: [
            Text(
              label,
              style: const TextStyle(
                fontSize: 9.5,
                fontWeight: FontWeight.w600,
                letterSpacing: 0.7,
                color: AppColors.textMuted,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              value,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 13,
                fontFeatures: [FontFeature.tabularFigures()],
                fontWeight: FontWeight.w700,
                color: AppColors.textPrimary,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
