import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../services/native_bridge.dart';
import '../theme/app_theme.dart';

class SettingsSheet extends StatefulWidget {
  final String? cookiesPath;
  final Future<void> Function(String? cookiesPath) onSave;

  const SettingsSheet({
    super.key,
    required this.cookiesPath,
    required this.onSave,
  });

  @override
  State<SettingsSheet> createState() => _SettingsSheetState();
}

class _SettingsSheetState extends State<SettingsSheet> {
  String? _cookiesPath;
  String? _ytdlVersion;
  bool _ytdlAvailable = false;
  bool _aria2cAvailable = false;
  bool _hasManageStorage = false;
  bool _isUpdatingYtdl = false;
  String? _updateMessage;

  @override
  void initState() {
    super.initState();
    _cookiesPath = widget.cookiesPath;
    _loadStatus();
  }

  Future<void> _loadStatus() async {
    final avail = await NativeBridge.checkYtdlAvailability();
    final ver = await NativeBridge.getYtdlVersion();
    final storage = await NativeBridge.hasManageStoragePermission();
    if (!mounted) return;
    setState(() {
      _ytdlAvailable = avail['available'] == true;
      _aria2cAvailable = avail['aria2c'] == true;
      _ytdlVersion = ver;
      _hasManageStorage = storage;
    });
  }

  Future<void> _updateYtDlp() async {
    setState(() {
      _isUpdatingYtdl = true;
      _updateMessage = 'Updating yt-dlp binary...';
    });
    try {
      final status = await NativeBridge.updateYoutubeDL();
      final ver = await NativeBridge.getYtdlVersion();
      if (!mounted) return;
      setState(() {
        _ytdlVersion = ver;
        _updateMessage = '$status · ${ver ?? "ready"}';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _updateMessage = 'Update failed: $e';
      });
    } finally {
      if (mounted) {
        setState(() => _isUpdatingYtdl = false);
      }
    }
  }

  Future<void> _pickCookiesFile() async {
    final picked = await FilePicker.pickFile(
      dialogTitle: 'Select Netscape cookies.txt',
      type: FileType.custom,
      allowedExtensions: ['txt'],
    );
    if (picked?.path != null) {
      setState(() => _cookiesPath = picked!.path);
    }
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Container(
        decoration: const BoxDecoration(
          color: AppColors.surface,
          borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
          border: Border(top: BorderSide(color: AppColors.borderStrong)),
        ),
        padding: EdgeInsets.only(
          left: 20,
          right: 20,
          top: 12,
          bottom: MediaQuery.of(context).viewInsets.bottom + 24,
        ),
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Center(
                child: Container(
                  width: 36,
                  height: 4,
                  decoration: BoxDecoration(
                    color: AppColors.borderStrong,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              const Text(
                'Settings',
                style: TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w700,
                  color: AppColors.textPrimary,
                ),
              ),
              const SizedBox(height: 16),
              const Text(
                'ON-DEVICE PROCESSING',
                style: TextStyle(
                  fontSize: 10.5,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 0.8,
                  color: AppColors.textMuted,
                ),
              ),
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: AppColors.bg,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: AppColors.border),
                ),
                child: const Text(
                  'Downloads, merging, and metadata cleaning all run locally. Nothing is uploaded to a server.',
                  style: TextStyle(fontSize: 12.5, color: AppColors.textSecondary, height: 1.4),
                ),
              ),

              if (Platform.isAndroid) ...[
                const SizedBox(height: 16),
                _settingCard(
                  title: 'yt-dlp & aria2c',
                  subtitle: _ytdlAvailable
                      ? '${_ytdlVersion ?? "bundled"} · ${_aria2cAvailable ? "aria2c active" : "native"}'
                      : 'Unavailable',
                  trailing: OutlinedButton(
                    onPressed: _isUpdatingYtdl || !_ytdlAvailable ? null : _updateYtDlp,
                    style: OutlinedButton.styleFrom(
                      backgroundColor: AppColors.surface,
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                      minimumSize: Size.zero,
                    ),
                    child: _isUpdatingYtdl
                        ? const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2, color: AppColors.textPrimary),
                          )
                        : const Text('Update', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
                  ),
                  footer: _updateMessage,
                ),
                const SizedBox(height: 10),
                _settingCard(
                  title: 'Storage Access',
                  subtitle: _hasManageStorage
                      ? 'Granted for direct Downloads access'
                      : 'Required on Android 11+ for direct large-file paths',
                  trailing: ElevatedButton(
                    onPressed: _hasManageStorage
                        ? null
                        : () async {
                            await NativeBridge.requestManageStoragePermission();
                            await Future.delayed(const Duration(seconds: 1));
                            await _loadStatus();
                          },
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppColors.emerald,
                      foregroundColor: Colors.white,
                      disabledBackgroundColor: AppColors.emeraldSoft,
                      disabledForegroundColor: AppColors.emeraldBright,
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                      minimumSize: Size.zero,
                    ),
                    child: Text(
                      _hasManageStorage ? 'Granted' : 'Allow',
                      style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                _settingCard(
                  title: 'YouTube Cookies (Optional)',
                  subtitle: _cookiesPath != null ? _cookiesPath!.split('/').last : 'None selected',
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (_cookiesPath != null)
                        IconButton(
                          onPressed: () => setState(() => _cookiesPath = null),
                          icon: const Icon(Icons.close, color: AppColors.textMuted, size: 17),
                          visualDensity: VisualDensity.compact,
                        ),
                      OutlinedButton(
                        onPressed: _pickCookiesFile,
                        style: OutlinedButton.styleFrom(
                          backgroundColor: AppColors.surface,
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                          minimumSize: Size.zero,
                        ),
                        child: const Text('Select', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
                      ),
                    ],
                  ),
                ),
              ],

              const SizedBox(height: 20),
              SizedBox(
                width: double.infinity,
                height: 46,
                child: ElevatedButton(
                  onPressed: () async {
                    await widget.onSave(_cookiesPath);
                    if (context.mounted) Navigator.pop(context);
                  },
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppColors.crimson,
                    foregroundColor: Colors.white,
                  ),
                  child: const Text(
                    'Done',
                    style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _settingCard({
    required String title,
    required String subtitle,
    required Widget trailing,
    String? footer,
  }) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppColors.surfaceAlt,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: const TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                        color: AppColors.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 11.5, color: AppColors.textSecondary),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              trailing,
            ],
          ),
          if (footer != null) ...[
            const SizedBox(height: 8),
            Text(
              footer,
              style: const TextStyle(fontSize: 11, color: AppColors.emeraldBright),
            ),
          ],
        ],
      ),
    );
  }
}
