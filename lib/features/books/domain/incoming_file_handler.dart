import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/router/app_router.dart';
import '../../../l10n/app_localizations.dart';
import '../../auth/domain/providers/auth_provider.dart';
import 'providers/books_provider.dart';

class IncomingBookFile {
  const IncomingBookFile({required this.path, this.name, this.mimeType});

  final String path;
  final String? name;
  final String? mimeType;

  static IncomingBookFile? fromPlatform(Object? raw) {
    if (raw is! Map) return null;
    final path = raw['path'];
    if (path is! String || path.isEmpty) return null;
    final name = raw['name'];
    final mimeType = raw['mimeType'];
    return IncomingBookFile(
      path: path,
      name: name is String && name.isNotEmpty ? name : null,
      mimeType: mimeType is String && mimeType.isNotEmpty ? mimeType : null,
    );
  }
}

/// Coordinates Android `ACTION_VIEW` incoming book files with authentication,
/// library import, temporary file cleanup, and navigation to the reader.
class IncomingFileCoordinator {
  IncomingFileCoordinator({
    required this.ref,
    required this.messengerKey,
    MethodChannel? channel,
  }) : _channel = channel ?? _defaultChannel;

  static const _defaultChannel = MethodChannel(
    'dev.u0xfaced.lira/incoming_files',
  );

  final WidgetRef ref;
  final GlobalKey<ScaffoldMessengerState> messengerKey;
  final MethodChannel _channel;

  final List<IncomingBookFile> _queue = [];
  bool _processing = false;
  bool _disposed = false;
  bool _started = false;

  void start() {
    if (_started || kIsWeb || !Platform.isAndroid) return;
    _started = true;
    _channel.setMethodCallHandler(_handleMethodCall);
    unawaited(_fetchInitialFile());
  }

  void dispose() {
    _disposed = true;
    if (_started) {
      _channel.setMethodCallHandler(null);
    }
  }

  void onAuthChanged(AuthState auth) {
    if (auth.isAuthenticated) {
      unawaited(_drainQueue());
    }
  }

  Future<void> _fetchInitialFile() async {
    try {
      final raw = await _channel.invokeMethod<Object?>('getInitialFile');
      final file = IncomingBookFile.fromPlatform(raw);
      if (file != null && !_disposed) {
        _enqueue(file);
      }
    } catch (_) {
      // Host platform might not expose the channel in isolated widget tests.
    }
  }

  Future<dynamic> _handleMethodCall(MethodCall call) async {
    if (call.method == 'onFileOpened') {
      final file = IncomingBookFile.fromPlatform(call.arguments);
      if (file != null && !_disposed) {
        _enqueue(file);
      }
    }
    return null;
  }

  void _enqueue(IncomingBookFile file) {
    _queue.add(file);
    unawaited(_drainQueue());
  }

  Future<void> _drainQueue() async {
    if (_disposed || _processing || _queue.isEmpty) return;
    if (!ref.read(authProvider).isAuthenticated) return;

    _processing = true;
    try {
      while (!_disposed &&
          _queue.isNotEmpty &&
          ref.read(authProvider).isAuthenticated) {
        final item = _queue.removeAt(0);
        await _openIncomingFile(item);
      }
    } finally {
      _processing = false;
    }
  }

  Future<void> _openIncomingFile(IncomingBookFile item) async {
    try {
      final book = await ref
          .read(booksControllerProvider.notifier)
          .importExternalBook(
            path: item.path,
            fileName: item.name,
            mimeType: item.mimeType,
          );
      if (_disposed) return;
      final router = ref.read(appRouterProvider);
      router.go('/');
      unawaited(router.push('/reader', extra: book));
    } catch (_) {
      _showOpenError();
    } finally {
      await _cleanupTempFile(item.path);
    }
  }

  void _showOpenError() {
    final messenger = messengerKey.currentState;
    final context = messenger?.context;
    if (messenger == null || context == null || !context.mounted) return;
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    if (l10n == null) return;
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          l10n.openExternalBookError,
          style: TextStyle(color: theme.colorScheme.onError),
        ),
        backgroundColor: theme.colorScheme.error,
      ),
    );
  }

  Future<void> _cleanupTempFile(String path) async {
    try {
      final file = File(path);
      final parent = file.parent;
      if (await file.exists()) {
        await file.delete();
      }
      if (parent.parent.uri.pathSegments.where((s) => s.isNotEmpty).lastOrNull ==
              'incoming' &&
          await parent.exists()) {
        await parent.delete(recursive: true);
      }
    } catch (_) {}
  }
}
