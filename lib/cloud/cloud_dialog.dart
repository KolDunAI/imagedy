import 'dart:async';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:glass_ui/glass_ui.dart';
import 'package:material_ui/material_ui.dart';

import '../ui/app_icons.dart';
import 'cloud_store.dart';
import 'cloud_sync.dart';
import 'google_auth.dart';

String cloudStatusText(CloudSync sync) {
  if (!sync.connected) return 'Google Drive: off';
  final t = sync.lastSync;
  final at = t == null
      ? ''
      : ' at ${'${t.hour}'.padLeft(2, '0')}:${'${t.minute}'.padLeft(2, '0')}';
  return switch (sync.status) {
    CloudStatus.off => 'Google Drive: on',
    CloudStatus.syncing => 'Syncing…',
    CloudStatus.ok => 'Synced$at',
    CloudStatus.error => 'Not synced: ${sync.error}',
  };
}

/// State of the sync on the project list; opens the dialog.
class CloudButton extends StatelessWidget {
  const CloudButton({super.key, required this.sync, this.labelled = false});
  final CloudSync sync;

  /// With the state in words.
  final bool labelled;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: sync,
    builder: (context, _) {
      final failed = sync.status == CloudStatus.error;
      final text = cloudStatusText(sync);
      return GlassButton(
        key: const ValueKey('cloud'),
        icon: switch (sync.status) {
          _ when !sync.connected => AppIcons.cloud,
          CloudStatus.syncing => AppIcons.cloudSync,
          CloudStatus.error => AppIcons.cloudOff,
          _ => AppIcons.cloudDone,
        },
        danger: failed,
        label: labelled ? (failed ? 'Not synced' : text) : null,
        tooltip: text,
        onPressed: () => showCloudDialog(context, sync),
      );
    },
  );
}

Future<void> showCloudDialog(BuildContext context, CloudSync sync) =>
    showDialog<void>(
      context: context,
      builder: (_) => _CloudDialog(sync: sync),
    );

class _CloudDialog extends StatefulWidget {
  const _CloudDialog({required this.sync});
  final CloudSync sync;

  @override
  State<_CloudDialog> createState() => _CloudDialogState();
}

class _CloudDialogState extends State<_CloudDialog> {
  late GoogleClient? _client =
      GoogleClient.builtIn ?? widget.sync.settings.client;
  Completer<void>? _cancel;
  bool _busy = false;
  String? _error;

  /// Android knows the app by its signature, a computer needs the file.
  bool get _needsClient => !Platform.isAndroid && _client == null;

  @override
  void dispose() {
    _cancel?.complete();
    super.dispose();
  }

  Future<void> _connect() async {
    final cancel = _cancel = Completer<void>();
    setState(() {
      _busy = true;
      _error = null;
    });
    final error = await widget.sync.connectGoogle(
      client: _client,
      cancel: cancel.future,
    );
    _cancel = null;
    if (!mounted) return;
    setState(() {
      _busy = false;
      _error = error;
    });
  }

  Future<void> _pickClient() async {
    String? error;
    try {
      final f = await openFile(
        acceptedTypeGroups: const [
          XTypeGroup(label: 'JSON', extensions: ['json']),
        ],
      );
      if (f == null) return;
      _client = GoogleClient.parseFile(await f.readAsString());
      widget.sync.settings.client = _client;
    } on CloudException catch (e) {
      error = e.message;
    } catch (_) {
      error = 'Could not read the file';
    }
    if (mounted) setState(() => _error = error);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.sync,
    builder: (context, _) {
      final sync = widget.sync;
      final p = GlassScope.paletteOf(context);
      final muted = TextStyle(fontSize: 12.5, color: p.textMuted);
      const red = TextStyle(color: Colors.red);
      // the first sync runs after the sign-in and shows its own state
      final signingIn = _busy && !sync.connected;
      return GlassDialog(
        title: const Text('Google Drive'),
        content: SizedBox(
          width: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                signingIn && !Platform.isAndroid
                    ? 'Sign in in the browser that has opened, then come back '
                          'here.'
                    : 'Your projects are kept the same on all devices signed '
                          'in to one Google account. They are stored in the '
                          '"Multiedy" folder of your Drive. Multiedy does not '
                          'see your other files there.',
                style: const TextStyle(fontSize: 14),
              ),
              const SizedBox(height: 8),
              Text(
                'If a project was edited on two devices, both versions are '
                'kept.',
                style: muted,
              ),
              if (sync.connected) ...[
                const SizedBox(height: 14),
                if (sync.email != null) Text('Account: ${sync.email}'),
                Text(
                  cloudStatusText(sync),
                  style: sync.status == CloudStatus.error ? red : muted,
                ),
                const SizedBox(height: 10),
                GlassButton(
                  key: const ValueKey('cloudSyncNow'),
                  icon: AppIcons.cloudSync,
                  label: 'Sync now',
                  tooltip: 'Sync now',
                  onPressed: sync.status == CloudStatus.syncing
                      ? null
                      : sync.syncNow,
                ),
              ],
              if (!Platform.isAndroid && GoogleClient.builtIn == null) ...[
                const SizedBox(height: 14),
                if (_client == null)
                  Text(
                    'On a computer, first choose the client file from Google '
                    'Cloud (client_secret_….json). This is needed only once.',
                    style: muted,
                  ),
                const SizedBox(height: 6),
                GlassButton(
                  key: const ValueKey('cloudClient'),
                  icon: AppIcons.openImage,
                  label: _client == null
                      ? 'Choose client file…'
                      : 'Replace client file…',
                  tooltip: 'Client file from Google Cloud',
                  onPressed: _busy ? null : _pickClient,
                ),
              ],
              if (_error != null && !sync.connected) ...[
                const SizedBox(height: 10),
                Text(_error!, style: red),
              ],
            ],
          ),
        ),
        actions: [
          if (sync.connected)
            GlassTextButton(
              onPressed: sync.disconnect,
              child: const Text('Disconnect'),
            ),
          GlassTextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(signingIn ? 'Cancel' : 'Close'),
          ),
          if (!sync.connected || sync.status == CloudStatus.error)
            GlassTextButton(
              key: const ValueKey('cloudSignIn'),
              primary: true,
              onPressed: _busy || _needsClient ? null : _connect,
              child: Text(
                signingIn
                    ? 'Signing in…'
                    : sync.connected
                    ? 'Sign in again'
                    : 'Sign in',
              ),
            ),
        ],
      );
    },
  );
}

/// A message about the sync with one action.
SnackBar cloudSnackBar(
  String text, {
  required String action,
  required VoidCallback onAction,
}) => SnackBar(
  duration: const Duration(seconds: 20),
  behavior: SnackBarBehavior.floating,
  backgroundColor: const Color(0x00000000),
  elevation: 0,
  padding: EdgeInsets.zero,
  content: Center(
    child: Builder(
      builder: (context) => GlassCard(
        clear: true,
        radius: 20,
        padding: const EdgeInsets.fromLTRB(18, 6, 8, 6),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: Text(
                text,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: GlassScope.paletteOf(context).text,
                ),
              ),
            ),
            const SizedBox(width: 10),
            GlassTextButton(
              primary: true,
              onPressed: () {
                ScaffoldMessenger.of(context).hideCurrentSnackBar();
                onAction();
              },
              child: Text(action),
            ),
          ],
        ),
      ),
    ),
  ),
);
