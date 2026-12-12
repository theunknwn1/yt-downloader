import 'dart:async';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/video_info.dart';
import '../services/native_bridge.dart';
import '../theme/app_theme.dart';
import '../widgets/cleaner_tab.dart';
import '../widgets/downloader_tab.dart';
import '../widgets/settings_sheet.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  int _activeTab = 0; // 0 = Downloader, 1 = Sanitizer
  String? _cookiesPath;
  String? _sharedUrl;
  StreamSubscription<String>? _sharedSub;

  @override
  void initState() {
    super.initState();
    _loadPrefsAndIntents();
    _sharedSub = NativeBridge.sharedLinksStream.listen((shared) {
      if (MediaFormatUtils.isValidYoutubeUrl(shared) && mounted) {
        setState(() {
          _activeTab = 0;
          _sharedUrl = shared;
        });
      }
    });
  }

  @override
  void dispose() {
    _sharedSub?.cancel();
    super.dispose();
  }

  Future<void> _loadPrefsAndIntents() async {
    String? cookies;
    try {
      final prefs = await SharedPreferences.getInstance();
      cookies = prefs.getString('cookies_path');
    } catch (_) {}
    final shared = await NativeBridge.consumeSharedText();

    if (!mounted) return;
    setState(() {
      _cookiesPath = cookies;
      if (shared != null && MediaFormatUtils.isValidYoutubeUrl(shared)) {
        _sharedUrl = shared;
      }
    });
  }

  Future<void> _saveSettings(String? cookiesPath) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (cookiesPath != null) {
        await prefs.setString('cookies_path', cookiesPath);
      } else {
        await prefs.remove('cookies_path');
      }
    } catch (_) {}

    if (!mounted) return;
    setState(() {
      _cookiesPath = cookiesPath;
    });
  }

  void _openSettings() {
    FocusScope.of(context).unfocus();
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => SettingsSheet(
        cookiesPath: _cookiesPath,
        onSave: _saveSettings,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: () => FocusScope.of(context).unfocus(),
      child: Scaffold(
        backgroundColor: AppColors.bg,
        body: SafeArea(
          child: Column(
            children: [
              // Editorial Top Bar
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 14, 20, 14),
                child: Row(
                  children: [
                    Container(
                      width: 30,
                      height: 30,
                      decoration: BoxDecoration(
                        color: AppColors.crimson,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: const Icon(
                        Icons.play_arrow_rounded,
                        color: Colors.white,
                        size: 20,
                      ),
                    ),
                    const SizedBox(width: 10),
                    const Text(
                      'MediaStudio',
                      style: TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w700,
                        letterSpacing: -0.4,
                        color: AppColors.textPrimary,
                      ),
                    ),
                    const Spacer(),
                    InkWell(
                      onTap: _openSettings,
                      borderRadius: BorderRadius.circular(8),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                        decoration: BoxDecoration(
                          color: AppColors.surface,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: AppColors.border),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.tune_rounded,
                              color: AppColors.textSecondary,
                              size: 16,
                            ),
                            const SizedBox(width: 6),
                            const Text(
                              'On-Device',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: AppColors.textSecondary,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),

              // Clean Minimal Segmented Control
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                child: Container(
                  padding: const EdgeInsets.all(3),
                  decoration: BoxDecoration(
                    color: AppColors.surface,
                    borderRadius: BorderRadius.circular(11),
                    border: Border.all(color: AppColors.border),
                  ),
                  child: Row(
                    children: [
                      _buildTabButton(index: 0, label: 'Downloader'),
                      const SizedBox(width: 3),
                      _buildTabButton(index: 1, label: 'Metadata Cleaner'),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 8),

              Expanded(
                child: IndexedStack(
                  index: _activeTab,
                  children: [
                    DownloaderTab(
                      cookiesPath: _cookiesPath,
                      initialSharedUrl: _sharedUrl,
                    ),
                    const CleanerTab(),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildTabButton({required int index, required String label}) {
    final isActive = _activeTab == index;
    return Expanded(
      child: GestureDetector(
        onTap: () {
          FocusScope.of(context).unfocus();
          setState(() => _activeTab = index);
        },
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          curve: Curves.easeOut,
          padding: const EdgeInsets.symmetric(vertical: 9),
          decoration: BoxDecoration(
            color: isActive ? AppColors.surfaceAlt : Colors.transparent,
            borderRadius: BorderRadius.circular(8),
            border: isActive ? Border.all(color: AppColors.borderStrong) : null,
          ),
          child: Center(
            child: Text(
              label,
              style: TextStyle(
                fontSize: 13,
                fontWeight: isActive ? FontWeight.w600 : FontWeight.w500,
                color: isActive ? AppColors.textPrimary : AppColors.textMuted,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
