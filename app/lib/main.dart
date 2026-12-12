import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'screens/home_screen.dart';
import 'theme/app_theme.dart';

bool _fatalErrorShown = false;

void main() {
  runZonedGuarded(
    () {
      WidgetsFlutterBinding.ensureInitialized();

      FlutterError.onError = (details) {
        FlutterError.presentError(details);
        _showFatalError(details.exception, details.stack);
      };

      ErrorWidget.builder = (details) => Directionality(
        textDirection: TextDirection.ltr,
        child: ColoredBox(
          color: AppColors.bg,
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Text(
              'MediaStudio error:\n${details.exceptionAsString()}',
              style: const TextStyle(
                fontSize: 12,
                height: 1.4,
                color: Color(0xFFFCA5A5),
              ),
            ),
          ),
        ),
      );

      try {
        SystemChrome.setSystemUIOverlayStyle(
          const SystemUiOverlayStyle(
            statusBarColor: AppColors.bg,
            statusBarIconBrightness: Brightness.light,
            systemNavigationBarColor: AppColors.bg,
            systemNavigationBarIconBrightness: Brightness.light,
          ),
        );
      } catch (_) {}

      runApp(const MediaStudioApp());
    },
    (error, stack) {
      _showFatalError(error, stack);
    },
  );
}

void _showFatalError(Object error, StackTrace? stackTrace) {
  if (_fatalErrorShown) return;
  _fatalErrorShown = true;
  try {
    runApp(
      FatalErrorApp(
        message: error.toString(),
        stackTrace: stackTrace?.toString() ?? '',
      ),
    );
  } catch (_) {}
}

class MediaStudioApp extends StatelessWidget {
  const MediaStudioApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'MediaStudio Pro',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.buildDarkTheme(),
      home: const HomeScreen(),
    );
  }
}

class FatalErrorApp extends StatelessWidget {
  final String message;
  final String stackTrace;

  const FatalErrorApp({
    super.key,
    required this.message,
    required this.stackTrace,
  });

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'MediaStudio Pro',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.buildDarkTheme(),
      home: FatalErrorView(message: message, stackTrace: stackTrace),
    );
  }
}

class FatalErrorView extends StatelessWidget {
  final String message;
  final String stackTrace;

  const FatalErrorView({
    super.key,
    required this.message,
    required this.stackTrace,
  });

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.ltr,
      child: ColoredBox(
        color: AppColors.bg,
        child: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'MediaStudio could not start',
                    style: TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.w700,
                      color: AppColors.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 10),
                  const Text(
                    'The app hit an unexpected startup error instead of '
                    'closing silently. Details are below.',
                    style: TextStyle(
                      fontSize: 13,
                      height: 1.4,
                      color: AppColors.textSecondary,
                    ),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    message,
                    style: const TextStyle(
                      fontSize: 12.5,
                      height: 1.4,
                      color: Color(0xFFFCA5A5),
                    ),
                  ),
                  if (stackTrace.isNotEmpty) ...[
                    const SizedBox(height: 16),
                    Text(
                      stackTrace,
                      style: const TextStyle(
                        fontSize: 10.5,
                        height: 1.35,
                        color: AppColors.textMuted,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
