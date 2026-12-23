/// The app start screen when the phone's key store cannot be read
/// (`KeysUnavailable` in bootstrap). Nothing else opens: Memory and the
/// audio stay sealed and untouched. The local log is a plain file, so it can
/// still be shared from here.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../platform/platform_api.dart';
import '../../theme/theme.dart';
import '../../ui/common.dart';

class KeysErrorApp extends StatelessWidget {
  const KeysErrorApp({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = buildCallSathiTheme();
    return MaterialApp(
      title: 'CallSathi',
      debugShowCheckedModeBanner: false,
      theme: theme,
      darkTheme: theme,
      themeMode: ThemeMode.dark,
      home: const KeysErrorScreen(),
    );
  }
}

class KeysErrorScreen extends ConsumerWidget {
  const KeysErrorScreen({super.key});

  static const message = "CallSathi can't open its keys on this phone. Your data is untouched.";

  Future<void> _exportLog(BuildContext context, WidgetRef ref) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      final api = ref.read(platformApiProvider);
      final path = await api.exportLog();
      if (!context.mounted) return;
      if (path == null) {
        messenger.showSnackBar(const SnackBar(content: Text('The log is empty.')));
        return;
      }
      await api.shareFile(path, text: 'CallSathi log');
    } on Object {
      if (!context.mounted) return;
      messenger.showSnackBar(const SnackBar(content: Text("Couldn't share the log.")));
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = Theme.of(context).textTheme;
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Icon(Icons.key_off_outlined, size: 40),
                const SizedBox(height: 16),
                Text(message, key: const Key('keysError'), style: t.titleLarge),
                const SizedBox(height: 12),
                Text(
                  'Restart the phone and open CallSathi again. If it still fails, share the log.',
                  style: t.bodyMedium,
                ),
                const SizedBox(height: 24),
                PrimaryAction(
                  key: const Key('keysErrorExportLog'),
                  label: 'Share the log',
                  icon: Icons.share_outlined,
                  onPressed: () => _exportLog(context, ref),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
