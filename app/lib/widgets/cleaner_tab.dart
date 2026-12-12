import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:gal/gal.dart';
import 'package:share_plus/share_plus.dart';

import '../models/video_info.dart';
import '../services/metadata_cleaner_service.dart';
import '../services/native_bridge.dart';
import '../theme/app_theme.dart';

class CleanerTab extends StatefulWidget {
  const CleanerTab({super.key});

  @override
  State<CleanerTab> createState() => _CleanerTabState();
}

class _CleanerTabState extends State<CleanerTab>
    with AutomaticKeepAliveClientMixin {
  LocalVideoFile? _selectedFile;
  bool _isRunning = false;
  double _progress = 0.0;
  String _statusText = '';
  String? _errorMessage;
  MetadataCleanerResult? _result;

  @override
  bool get wantKeepAlive => true;

  Future<void> _pickVideo() async {
    setState(() => _errorMessage = null);
    try {
      LocalVideoFile? picked;
      if (Platform.isAndroid) {
        picked = await NativeBridge.pickVideoZeroCopyAndroid();
      } else {
        final f = await FilePicker.pickFile(
          dialogTitle: 'Select Video to Clean',
          type: FileType.custom,
          allowedExtensions: ['mp4', 'mov', 'mkv', 'webm'],
        );
        if (f != null && f.path != null) {
          final bytes = f.lengthSync() ?? await f.length() ?? 0;
          picked = LocalVideoFile(
            name: f.name,
            sizeBytes: bytes,
            realPath: f.path,
          );
        }
      }

      if (picked != null && mounted) {
        setState(() {
          _selectedFile = picked;
          _result = null;
          _progress = 0.0;
          _statusText = '';
        });
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _errorMessage = 'Failed to select file: $e');
    }
  }

  Future<void> _startSanitize() async {
    final file = _selectedFile;
    if (file == null || _isRunning) return;

    setState(() {
      _isRunning = true;
      _progress = 0.02;
      _statusText = 'Preparing packet copy...';
      _errorMessage = null;
      _result = null;
    });

    try {
      final res = await MetadataCleanerService.sanitizeVideo(
        file: file,
        onProgress: (pct, text) {
          if (!mounted) return;
          setState(() {
            _progress = pct;
            _statusText = text;
          });
        },
      );
      if (!mounted) return;
      setState(() {
        _result = res;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _errorMessage = e.toString().replaceFirst('Exception: ', '');
      });
    } finally {
      if (mounted) {
        setState(() => _isRunning = false);
      }
    }
  }

  Future<void> _saveToGallery(String path) async {
    try {
      if (Platform.isWindows) {
        await NativeBridge.openOutputLocation(path);
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Opened in Downloads\\MediaStudio')),
        );
        return;
      }
      await Gal.putVideo(path, album: 'MediaStudio');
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

  Future<void> _shareFile(String path) async {
    if (Platform.isWindows) {
      await NativeBridge.openOutputLocation(path);
      return;
    }
    await SharePlus.instance.share(
      ShareParams(files: [XFile(path, mimeType: 'video/mp4')]),
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 14, 20, 32),
      children: [
        const Text(
          'Metadata Cleaner',
          style: TextStyle(
            fontSize: 20,
            fontWeight: FontWeight.w700,
            letterSpacing: -0.4,
            color: AppColors.textPrimary,
          ),
        ),
        const SizedBox(height: 4),
        const Text(
          'Strips device, location, and chapter tags locally on your phone without re-encoding or uploading.',
          style: TextStyle(
            fontSize: 13,
            color: AppColors.textSecondary,
            height: 1.4,
          ),
        ),
        const SizedBox(height: 16),

        // Picker Zone
        if (_selectedFile == null)
          Material(
            color: AppColors.surface,
            borderRadius: BorderRadius.circular(14),
            child: InkWell(
              onTap: _pickVideo,
              borderRadius: BorderRadius.circular(14),
              child: Container(
                padding: const EdgeInsets.symmetric(
                  vertical: 44,
                  horizontal: 20,
                ),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: AppColors.borderStrong),
                ),
                child: Column(
                  children: [
                    Container(
                      width: 48,
                      height: 48,
                      decoration: BoxDecoration(
                        color: AppColors.surfaceAlt,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: AppColors.border),
                      ),
                      child: const Icon(
                        Icons.add_rounded,
                        color: AppColors.textPrimary,
                        size: 24,
                      ),
                    ),
                    const SizedBox(height: 14),
                    const Text(
                      'Select Video File',
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        color: AppColors.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 4),
                    const Text(
                      'MP4, MOV, MKV, WEBM · Processed 100% offline',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 12,
                        color: AppColors.textMuted,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),

        // Selected File Surface
        if (_selectedFile != null && _result == null)
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: AppColors.surface,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: AppColors.border),
            ),
            child: Column(
              children: [
                Row(
                  children: [
                    Container(
                      width: 42,
                      height: 42,
                      decoration: BoxDecoration(
                        color: AppColors.surfaceAlt,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: AppColors.border),
                      ),
                      child: const Icon(
                        Icons.movie_outlined,
                        color: AppColors.textSecondary,
                        size: 20,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            _selectedFile!.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                              color: AppColors.textPrimary,
                            ),
                          ),
                          const SizedBox(height: 3),
                          Text(
                            '${MediaFormatUtils.formatBytes(_selectedFile!.sizeBytes)}  ·  ${_selectedFile!.extension}',
                            style: const TextStyle(
                              fontSize: 12,
                              fontFeatures: [FontFeature.tabularFigures()],
                              color: AppColors.textSecondary,
                            ),
                          ),
                        ],
                      ),
                    ),
                    OutlinedButton(
                      onPressed: _isRunning
                          ? null
                          : () {
                              setState(() {
                                _selectedFile = null;
                                _result = null;
                                _errorMessage = null;
                              });
                            },
                      style: OutlinedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 6,
                        ),
                        minimumSize: Size.zero,
                      ),
                      child: const Text(
                        'Change',
                        style: TextStyle(fontSize: 12),
                      ),
                    ),
                  ],
                ),
                const Divider(color: AppColors.border, height: 24),
                Row(
                  children: [
                    Expanded(
                      child: SizedBox(
                        height: 46,
                        child: ElevatedButton(
                          onPressed: _isRunning ? null : _startSanitize,
                          style: ElevatedButton.styleFrom(
                            backgroundColor: AppColors.emerald,
                            foregroundColor: Colors.white,
                            disabledBackgroundColor: AppColors.surfaceAlt,
                            disabledForegroundColor: AppColors.textSecondary,
                          ),
                          child: Text(
                            _isRunning ? 'Cleaning...' : 'Clean & Export MP4',
                            style: const TextStyle(
                              fontWeight: FontWeight.w600,
                              fontSize: 14,
                            ),
                          ),
                        ),
                      ),
                    ),
                    if (_isRunning) ...[
                      const SizedBox(width: 8),
                      SizedBox(
                        height: 46,
                        child: OutlinedButton(
                          onPressed: () => MetadataCleanerService.cancel(),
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
                if (_isRunning) ...[
                  const SizedBox(height: 12),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Expanded(
                        child: Text(
                          _statusText,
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
                        '${(_progress * 100).round()}%',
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
                  ClipRRect(
                    borderRadius: BorderRadius.circular(3),
                    child: LinearProgressIndicator(
                      value: _progress,
                      minHeight: 4,
                      backgroundColor: AppColors.surfaceAlt,
                      color: AppColors.emeraldBright,
                    ),
                  ),
                ],
              ],
            ),
          ),

        // Error State
        if (_errorMessage != null) ...[
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: AppColors.crimsonSoft,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: AppColors.crimsonBorder),
            ),
            child: Row(
              children: [
                const Icon(
                  Icons.error_outline_rounded,
                  color: Color(0xFFFCA5A5),
                  size: 18,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    _errorMessage!,
                    style: const TextStyle(
                      fontSize: 12,
                      color: Color(0xFFFCA5A5),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],

        // Success Card
        if (_result != null) ...[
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
                    const Expanded(
                      child: Text(
                        'Metadata stripped & saved',
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          color: AppColors.textPrimary,
                        ),
                      ),
                    ),
                    Text(
                      MediaFormatUtils.formatBytes(_result!.outputSizeBytes),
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
                  _result!.usedAudioTranscodeFallback
                      ? 'Video stream copied losslessly; audio converted to AAC.'
                      : 'Lossless packet copy complete. Zero network transfer.',
                  style: const TextStyle(
                    fontSize: 12,
                    color: AppColors.textSecondary,
                    height: 1.4,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  _result!.outputPath,
                  style: const TextStyle(
                    fontSize: 11,
                    color: AppColors.textMuted,
                  ),
                ),
                const SizedBox(height: 14),
                Row(
                  children: [
                    Expanded(
                      child: SizedBox(
                        height: 40,
                        child: ElevatedButton(
                          onPressed: () => _saveToGallery(_result!.outputPath),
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
                          onPressed: () => _shareFile(_result!.outputPath),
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
                const SizedBox(height: 8),
                SizedBox(
                  width: double.infinity,
                  height: 40,
                  child: OutlinedButton(
                    onPressed: () {
                      setState(() {
                        _selectedFile = null;
                        _result = null;
                        _errorMessage = null;
                      });
                    },
                    style: OutlinedButton.styleFrom(
                      backgroundColor: AppColors.surface,
                      foregroundColor: AppColors.textSecondary,
                    ),
                    child: const Text(
                      'Clean Another File',
                      style: TextStyle(
                        fontWeight: FontWeight.w600,
                        fontSize: 12.5,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}
