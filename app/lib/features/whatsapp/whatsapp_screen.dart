import 'package:callsathi_core/chat.dart' show parseBackupKey;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../platform/platform_api.dart';
import '../../theme/tokens.dart';
import '../../ui/common.dart';
import '../../ui/format.dart';
import '../../ui/trust.dart' show InfoBanner;
import '../../whatsapp/whatsapp_backup.dart';
import '../../whatsapp/whatsapp_service.dart';
import '../chats/chat_cards.dart' show WhatsAppPersonQuestion;
import '../onboarding/onboarding_screen.dart' show PrivatePeoplePicker;
import '../settings/permissions_list.dart' show RestrictedSettingsGuide;

/// Settings > WhatsApp: what is read and where it goes, the Private list,
/// notification access, and turning it off again. Full APK only.
class WhatsAppScreen extends ConsumerStatefulWidget {
  const WhatsAppScreen({super.key});

  @override
  ConsumerState<WhatsAppScreen> createState() => _WhatsAppScreenState();
}

class _WhatsAppScreenState extends ConsumerState<WhatsAppScreen> with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  /// Back from one of the phone's access pages.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    ref.invalidate(whatsAppAccessProvider);
    ref.invalidate(whatsAppFilesAllowedProvider);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('WhatsApp')),
    body: ListView(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 40),
      children: [ref.watch(whatsAppOnProvider) ? const _On() : const _Setup()],
    ),
  );
}

/// What it reads, first. Then the Private list, then the phone's own switch.
class _Setup extends ConsumerWidget {
  const _Setup();

  Future<void> _start(BuildContext context, WidgetRef ref) async {
    final checked = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (ctx) => SizedBox(
        height: MediaQuery.sizeOf(ctx).height * 0.85,
        child: PrivatePeoplePicker(
          builder: (ctx, list, save, canSave) => Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(Space.lg, 0, Space.lg, Space.lg),
                  children: [
                    Text('Who is Private?', style: Theme.of(ctx).textTheme.titleLarge),
                    const SizedBox(height: 4),
                    Text(
                      'One list for calls and WhatsApp. Nothing from these people is ever kept. Tick family and friends.',
                      style: Theme.of(ctx).textTheme.bodyMedium,
                    ),
                    const SizedBox(height: 12),
                    list,
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.all(Space.lg),
                child: PrimaryAction(
                  key: const Key('whatsAppPrivateDone'),
                  label: 'Continue',
                  onPressed: canSave
                      ? () async {
                          if (await save() && ctx.mounted) Navigator.pop(ctx, true);
                        }
                      : null,
                ),
              ),
            ],
          ),
        ),
      ),
    );
    if (checked != true || !context.mounted) return;
    final whatsApp = ref.read(whatsAppProvider.notifier);
    final allowed = await ref.read(whatsAppInboxProvider).isEnabled();
    await whatsApp.turnOn();
    if (!allowed) await whatsApp.openAccess();
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = Theme.of(context).textTheme;
    Widget point(IconData icon, String text) => Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 18, color: Palette.grey500),
          const SizedBox(width: 10),
          Expanded(child: Text(text, style: t.bodyMedium)),
        ],
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('See where things stand, from calls and WhatsApp together', style: t.titleLarge),
        const SizedBox(height: 12),
        SectionCard(
          child: Column(
            children: [
              point(
                Icons.notifications_outlined,
                'CallSathi reads new one-to-one messages from the notifications WhatsApp shows. Groups are left out.',
              ),
              point(Icons.chat_outlined, 'It sees what they write to you. Your own replies are not included unless you add them later.'),
              point(Icons.shield_outlined, 'Messages from Private people are never kept.'),
              point(Icons.hourglass_empty, 'If you never had a call with someone, their messages wait on this phone and are not sent anywhere.'),
              point(
                Icons.cloud_outlined,
                "The rest go to online AI hosts that say they don't store them, to find promises and write a short Overview. First the names, phone numbers, addresses "
                'and account numbers CallSathi can find are hidden. Amounts, dates and cities are not.',
              ),
              point(Icons.auto_delete_outlined, 'Full messages are deleted after 30 days. Promises, Overviews and short quotes stay.'),
            ],
          ),
        ),
        const SizedBox(height: 16),
        PrimaryAction(
          key: const Key('whatsAppTurnOn'),
          label: 'Check Private people and turn on',
          onPressed: () => _start(context, ref),
        ),
        const SizedBox(height: 8),
        Text('After that, your phone asks you to allow notification access for CallSathi.', style: t.bodySmall),
        if (ref.watch(whatsAppHasDataProvider)) ...[
          const SizedBox(height: 16),
          const WhatsAppDeleteButton(),
        ],
      ],
    );
  }
}

class _On extends ConsumerWidget {
  const _On();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final allowed = ref.watch(whatsAppAccessProvider).value;
    final state = ref.watch(whatsAppProvider);
    final waiting = ref.watch(whatsAppWaitingProvider);
    final whatsApp = ref.read(whatsAppProvider.notifier);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (allowed == false) ...[
          InfoBanner(
            key: const Key('whatsAppNoAccess'),
            icon: Icons.notifications_off_outlined,
            color: Palette.yellow400,
            text: 'One step left: allow notification access for CallSathi. Until then no message is read.',
            action: TextButton(
              key: const Key('whatsAppOpenAccess'),
              onPressed: whatsApp.openAccess,
              child: const Text('Open settings'),
            ),
          ),
          const SizedBox(height: 12),
          RestrictedSettingsGuide(
            onOpen: () => ref.read(platformApiProvider).openRestrictedSettingsGuide(),
            when: 'Only if the switch is grey or Android says Restricted',
          ),
          const SizedBox(height: 12),
        ],
        Card(
          child: ListTile(
            leading: const Icon(Icons.chat_outlined),
            title: const Text('WhatsApp is on'),
            subtitle: Text(
              allowed == false
                  ? 'Waiting for notification access'
                  : 'New messages are read as they come. Muted chats and the chat you have open may be missed.',
            ),
            trailing: state.checking
                ? const BusyMark(semanticsLabel: 'Checking WhatsApp')
                : TextButton(key: const Key('whatsAppCheckNow'), onPressed: whatsApp.check, child: const Text('Check now')),
          ),
        ),
        if (state.problem case final p?)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Semantics(liveRegion: true, child: InfoBanner(icon: Icons.info_outline, text: p)),
          ),
        for (final q in ref.watch(whatsAppQuestionsProvider).value ?? const []) ...[
          const SizedBox(height: 12),
          WhatsAppPersonQuestion(question: q),
        ],
        const SizedBox(height: 12),
        Card(
          child: Column(
            children: [
              if (waiting > 0) ...[
                ListTile(
                  leading: const Icon(Icons.hourglass_empty),
                  title: Text('$waiting ${waiting == 1 ? 'message waits' : 'messages wait'}'),
                  subtitle: const Text('From people you never had a call with. Not sent anywhere, and deleted after 30 days.'),
                ),
                const Divider(),
              ],
              const _YourSide(),
            ],
          ),
        ),
        const SizedBox(height: 20),
        Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton.icon(
            key: const Key('whatsAppTurnOff'),
            onPressed: () async {
              final messenger = ScaffoldMessenger.of(context);
              await whatsApp.turnOff();
              messenger
                ..hideCurrentSnackBar()
                ..showSnackBar(const SnackBar(content: Text('WhatsApp is off. What was found before stays.')));
            },
            icon: const Icon(Icons.pause_circle_outline, size: 18),
            label: const Text('Turn off'),
          ),
        ),
        const WhatsAppDeleteButton(),
      ],
    );
  }
}

/// The User's own replies, from WhatsApp's encrypted backup.
class _YourSide extends ConsumerWidget {
  const _YourSide();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final backup = ref.watch(whatsAppBackupProvider);
    if (!backup.isOn) {
      return ListTile(
        key: const Key('whatsAppYourSide'),
        leading: const Icon(Icons.reply_outlined),
        title: const Text('Add your own replies'),
        subtitle: const Text("Notifications show only what others write. Your side is in WhatsApp's encrypted backup."),
        trailing: const Icon(Icons.chevron_right),
        onTap: () => _setUp(context),
      );
    }
    final at = backup.readAtMs;
    return ListTile(
      key: const Key('whatsAppYourSide'),
      leading: const Icon(Icons.reply_outlined),
      title: const Text('Your own replies are included'),
      subtitle: Text(backup.trouble?.text ?? (at == null ? 'Read once a day.' : 'From the backup of ${formatDayMonth(at)}, ${formatClock(at)}.')),
      trailing: TextButton(
        key: const Key('whatsAppYourSideOff'),
        onPressed: backup.trouble == BackupTrouble.noAccess
            ? ref.read(whatsAppProvider.notifier).openFilesAccess
            : ref.read(whatsAppProvider.notifier).disconnectBackup,
        child: Text(backup.trouble == BackupTrouble.noAccess ? 'Allow' : 'Stop'),
      ),
    );
  }

  Future<void> _setUp(BuildContext context) => showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (_) => const _BackupSetup(),
  );
}

class _BackupSetup extends ConsumerStatefulWidget {
  const _BackupSetup();

  @override
  ConsumerState<_BackupSetup> createState() => _BackupSetupState();
}

class _BackupSetupState extends ConsumerState<_BackupSetup> {
  final _text = TextEditingController();
  bool _busy = false;
  String? _problem;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _connect() async {
    final key = parseBackupKey(_text.text);
    if (key == null) return setState(() => _problem = 'The key has 64 digits and letters from a to f.');
    setState(() {
      _busy = true;
      _problem = null;
    });
    final trouble = await ref.read(whatsAppProvider.notifier).connectBackup(key);
    if (!mounted) return;
    if (trouble == null) return Navigator.pop(context);
    setState(() {
      _busy = false;
      _problem = trouble.text;
    });
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final allowed = ref.watch(whatsAppFilesAllowedProvider).value ?? false;
    Widget step(String n, String title, String body, [Widget? action]) => Padding(
      padding: const EdgeInsets.only(bottom: Space.lg),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(width: 24, child: Text(n, style: t.titleSmall)),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [Text(title, style: t.titleSmall), const SizedBox(height: 2), Text(body, style: t.bodyMedium), ?action],
            ),
          ),
        ],
      ),
    );
    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(Space.lg, 0, Space.lg, Space.lg + MediaQuery.viewInsetsOf(context).bottom),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('Add your own replies', style: t.titleLarge),
          const SizedBox(height: Space.sm),
          Text(
            'CallSathi opens the backup on this phone and keeps only one-to-one messages of the last 30 days with people you had a call with. '
            'Those go to the online AI like the others, with names and numbers hidden. The key opens all your chats, so it stays locked on this phone.',
            style: t.bodyMedium,
          ),
          const SizedBox(height: Space.lg),
          step(
            '1',
            'Make a key in WhatsApp',
            'Settings, Chats, Chat backup, End-to-end encrypted backup. Choose the 64-digit key, not a password. '
                'Write it down: without it WhatsApp cannot restore your chats. Then tap Back up.',
          ),
          step(
            '2',
            'Allow access to all files',
            allowed ? 'Allowed.' : "WhatsApp's backup is in its own folder.",
            allowed
                ? null
                : TextButton(
                    key: const Key('backupAllow'),
                    onPressed: ref.read(whatsAppProvider.notifier).openFilesAccess,
                    child: const Text('Open settings'),
                  ),
          ),
          step('3', 'Paste the key', 'CallSathi keeps it only if it opens the backup.'),
          TextField(
            key: const Key('backupKey'),
            controller: _text,
            enabled: !_busy,
            autocorrect: false,
            enableSuggestions: false,
            enableIMEPersonalizedLearning: false,
            minLines: 2,
            maxLines: 4,
            decoration: InputDecoration(labelText: '64-digit key', errorText: _problem, errorMaxLines: 3),
          ),
          const SizedBox(height: Space.lg),
          PrimaryAction(
            key: const Key('backupConnect'),
            label: _busy ? 'Opening the backup' : 'Add my replies',
            onPressed: _busy || !allowed ? null : _connect,
          ),
        ],
      ),
    );
  }
}

class WhatsAppDeleteButton extends ConsumerWidget {
  const WhatsAppDeleteButton({super.key});

  Future<void> _ask(BuildContext context, WidgetRef ref) async {
    final whatsApp = ref.read(whatsAppProvider.notifier);
    final messenger = ScaffoldMessenger.of(context);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete everything from WhatsApp?'),
        content: const Text(
          'Its messages, quotes, and the Promises and Overview lines that came from them are deleted from this phone, and WhatsApp is turned off. '
          'New terms you accepted stay. Dates that only a message changed go back. Your chats in WhatsApp are not touched.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          TextButton(
            key: const Key('whatsAppDeleteConfirm'),
            style: TextButton.styleFrom(foregroundColor: Palette.red500),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await whatsApp.deleteAll();
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(const SnackBar(content: Text('Everything from WhatsApp is deleted.')));
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) => TextButton.icon(
    key: const Key('whatsAppDelete'),
    style: TextButton.styleFrom(foregroundColor: Palette.red500),
    onPressed: () => _ask(context, ref),
    icon: const Icon(Icons.delete_outline, size: 18),
    label: const Text('Delete everything from WhatsApp'),
  );
}
