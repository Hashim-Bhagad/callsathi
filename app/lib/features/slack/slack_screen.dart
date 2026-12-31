import 'package:callsathi_core/chat.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../slack/slack_service.dart';
import '../../theme/tokens.dart';
import '../../ui/common.dart';
import '../../ui/format.dart';
import '../../ui/trust.dart' show InfoBanner;
import '../chats/chat_cards.dart' show SlackPersonQuestion;

/// What Slack needs to make the app's entry on its side. Read-only, and with
/// PKCE there is no secret to copy.
final slackManifest =
    '''
display_information:
  name: CallSathi
  description: Compares what people write with what they said on calls
oauth_config:
  redirect_urls:
    - ${SlackSignInRequest.redirectUri}
  pkce_enabled: true
  scopes:
    user:
${[for (final s in SlackSignInRequest.scopes) '      - $s'].join('\n')}
settings:
  token_rotation_enabled: true
  org_deploy_enabled: false
  socket_mode_enabled: false
''';

/// Settings > Slack: connect, pick what is read, and delete it all again.
class SlackScreen extends ConsumerWidget {
  const SlackScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final account = ref.watch(slackAccountProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('Slack')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 40),
        children: account == null || account.signedOut
            ? [_Connect(again: account), if (account != null) ...[const SizedBox(height: 20), const _Disconnect()]]
            : [_Connected(account: account)],
      ),
    );
  }
}

class _Problem extends ConsumerWidget {
  const _Problem();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final problem = ref.watch(slackProvider.select((s) => s.problem));
    if (problem == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Semantics(liveRegion: true, child: InfoBanner(icon: Icons.info_outline, text: problem)),
    );
  }
}

class _Connect extends ConsumerStatefulWidget {
  const _Connect({this.again});

  /// Set when Slack ended an earlier sign-in.
  final SlackAccount? again;

  @override
  ConsumerState<_Connect> createState() => _ConnectState();
}

class _ConnectState extends ConsumerState<_Connect> {
  late final _id = TextEditingController(text: ref.read(slackProvider.notifier).clientId);

  @override
  void dispose() {
    _id.dispose();
    super.dispose();
  }

  Widget _point(IconData icon, String text) => Padding(
    padding: const EdgeInsets.only(bottom: 10),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 18, color: Palette.grey500),
        const SizedBox(width: 10),
        Expanded(child: Text(text, style: Theme.of(context).textTheme.bodyMedium)),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final busy = ref.watch(slackProvider).busy == SlackBusy.connecting;
    final t = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (widget.again case final a?) ...[
          InfoBanner(icon: Icons.link_off, text: 'Slack ended the sign-in to ${a.teamName}. What was found before is still here.'),
          const SizedBox(height: 16),
        ],
        Text('Promises from calls and Slack in one place', style: t.titleLarge),
        const SizedBox(height: 12),
        SectionCard(
          child: Column(
            children: [
              _point(Icons.checklist, 'You pick the channels and direct messages. Nothing is picked at the start.'),
              _point(Icons.visibility_outlined, 'CallSathi can only read. It cannot post, change or delete anything in Slack.'),
              _point(
                Icons.cloud_outlined,
                "New messages from what you pick go to online AI hosts that say they don't store them to find promises, like the text of your calls does.",
              ),
              _point(Icons.format_quote, 'Only the short quote with a promise is kept on this phone, not whole chats.'),
              _point(Icons.shield_outlined, 'Messages from Private people are dropped on this phone before that.'),
            ],
          ),
        ),
        if (ref.watch(slackBuiltInClientIdProvider).isEmpty) ...[
          const SizedBox(height: 16),
          TextField(
            key: const Key('slackClientId'),
            controller: _id,
            autocorrect: false,
            keyboardType: TextInputType.visiblePassword,
            decoration: const InputDecoration(labelText: 'Slack client ID', hintText: '1234567890.1234567890'),
          ),
          ExpansionTile(
            key: const Key('slackHelp'),
            tilePadding: EdgeInsets.zero,
            title: Text('Where do I get this?', style: t.bodyMedium),
            childrenPadding: const EdgeInsets.only(bottom: 8),
            expandedCrossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '1. Copy the setup text below.\n'
                '2. Open api.slack.com/apps, tap Create New App, then From a manifest, and pick your workspace.\n'
                '3. Paste the text as YAML and create the app.\n'
                '4. On its Basic Information page, copy the Client ID and paste it here. You do not need the secret.',
                style: t.bodyMedium,
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                children: [
                  OutlinedButton.icon(
                    key: const Key('copyManifest'),
                    onPressed: () async {
                      await Clipboard.setData(ClipboardData(text: slackManifest));
                      if (!context.mounted) return;
                      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Setup text copied.')));
                    },
                    icon: const Icon(Icons.copy, size: 18),
                    label: const Text('Copy setup text'),
                  ),
                  TextButton(
                    onPressed: () => ref.read(openLinkProvider)('https://api.slack.com/apps'),
                    child: const Text('Open Slack apps'),
                  ),
                ],
              ),
            ],
          ),
        ],
        const SizedBox(height: 16),
        ListenableBuilder(
          listenable: _id,
          builder: (context, _) => PrimaryAction(
            key: const Key('connectSlack'),
            label: widget.again == null ? 'Connect Slack' : 'Connect again',
            busy: busy,
            onPressed: _id.text.trim().isEmpty ? null : () => ref.read(slackProvider.notifier).connect(_id.text),
          ),
        ),
        const _Problem(),
      ],
    );
  }
}

class _Connected extends ConsumerWidget {
  const _Connected({required this.account});
  final SlackAccount account;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final busy = ref.watch(slackProvider).busy;
    final picked = ref.watch(slackSourcesProvider);
    final questions = ref.watch(slackQuestionsProvider);
    final checked = account.checkedAt;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Card(
          child: ListTile(
            leading: const Icon(Icons.tag),
            title: Text(account.teamName),
            subtitle: Text(
              picked.isEmpty
                  ? 'Connected. Pick what to read below.'
                  : checked == null
                  ? 'Not checked yet'
                  : 'Checked ${formatWhen(checked)}',
            ),
            trailing: busy == SlackBusy.checking
                ? const BusyMark(semanticsLabel: 'Checking Slack')
                : TextButton(
                    key: const Key('slackCheckNow'),
                    onPressed: picked.isEmpty || busy != null ? null : () => ref.read(slackProvider.notifier).check(),
                    child: const Text('Check now'),
                  ),
          ),
        ),
        const _Problem(),
        for (final q in questions) ...[const SizedBox(height: 12), SlackPersonQuestion(question: q)],
        const SizedBox(height: 20),
        const _Channels(),
        const SizedBox(height: 20),
        Card(
          child: SwitchListTile(
            key: const Key('slackBackground'),
            value: ref.watch(slackBackgroundProvider).value ?? false,
            title: const Text('Check in the background'),
            subtitle: const Text('About every 15 minutes. When off, Slack is checked when you open CallSathi.'),
            onChanged: (v) => ref.read(slackBackgroundProvider.notifier).set(v),
          ),
        ),
        const SizedBox(height: 20),
        const _Disconnect(),
      ],
    );
  }
}

class _Channels extends ConsumerStatefulWidget {
  const _Channels();

  @override
  ConsumerState<_Channels> createState() => _ChannelsState();
}

class _ChannelsState extends ConsumerState<_Channels> {
  String _search = '';

  @override
  Widget build(BuildContext context) {
    final choices = ref.watch(slackChoicesProvider);
    final sources = ref.watch(slackSourcesProvider);
    final picked = {for (final s in sources) s.externalId};
    final slack = ref.read(slackProvider.notifier);
    IconData iconFor(SlackChannelType t) => switch (t) {
      SlackChannelType.dm => Icons.person_outline,
      SlackChannelType.group => Icons.group_outlined,
      SlackChannelType.privateChannel => Icons.lock_outline,
      SlackChannelType.channel => Icons.tag,
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(left: 4, bottom: 8),
          child: Eyebrow(picked.isEmpty ? 'What to read' : 'What to read (${picked.length})'),
        ),
        ...choices.when(
          skipLoadingOnReload: true,
          loading: () => const [Center(child: Padding(padding: EdgeInsets.all(24), child: BusyMark(semanticsLabel: 'Loading your channels')))],
          error: (e, _) => [
            InfoBanner(
              icon: Icons.cloud_off_outlined,
              text: e is SlackRateLimited
                  ? 'Slack asked for a short pause. Try again in a minute.'
                  : "Couldn't load your channels from Slack.",
              action: TextButton(onPressed: () => ref.invalidate(slackChoicesProvider), child: const Text('Try again')),
            ),
          ],
          data: (all) {
            final allIds = {for (final c in all) c.channel.id};
            final gone = [for (final s in sources) if (!allIds.contains(s.externalId)) s];
            final q = _search.trim().toLowerCase();
            final list = [for (final c in all) if (q.isEmpty || c.name.toLowerCase().contains(q)) c];
            final goneList = [for (final s in gone) if (q.isEmpty || s.name.toLowerCase().contains(q)) s];
            return [
              if (all.length + gone.length > 8) ...[
                TextField(
                  key: const Key('slackSearch'),
                  decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: 'Find a person or channel'),
                  onChanged: (v) => setState(() => _search = v),
                ),
                const SizedBox(height: 8),
              ],
              if (list.isEmpty && goneList.isEmpty)
                Padding(
                  padding: const EdgeInsets.all(12),
                  child: Text(all.isEmpty && gone.isEmpty ? 'You are in no channels yet.' : 'Nothing with that name.'),
                )
              else
                Card(
                  child: Column(
                    children: [
                      for (final s in goneList)
                        CheckboxListTile(
                          key: Key('slack-${s.externalId}'),
                          value: true,
                          secondary: Icon(iconFor(s.type)),
                          title: Text(s.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                          subtitle: const Text('No longer in Slack'),
                          onChanged: (_) => slack.removeSource(s.externalId),
                        ),
                      for (final c in list)
                        CheckboxListTile(
                          key: Key('slack-${c.channel.id}'),
                          value: picked.contains(c.channel.id),
                          secondary: Icon(iconFor(c.channel.type)),
                          title: Text(c.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                          onChanged: (v) => slack.setSource(c, v ?? false),
                        ),
                    ],
                  ),
                ),
              Padding(
                padding: const EdgeInsets.fromLTRB(4, 8, 4, 0),
                child: Text(
                  'The first check reads the last 7 days. Unticking one deletes what came from it.',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
            ];
          },
        ),
      ],
    );
  }
}

class _Disconnect extends ConsumerWidget {
  const _Disconnect();

  Future<void> _ask(BuildContext context, WidgetRef ref) async {
    final slack = ref.read(slackProvider.notifier);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Disconnect Slack?'),
        content: const Text(
          'Everything that came from Slack is deleted from this phone. New terms you accepted stay. Dates that only a Slack message changed go back.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          TextButton(
            style: TextButton.styleFrom(foregroundColor: Palette.red500),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Disconnect and delete'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    final told = await slack.disconnect();
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          told
              ? 'Disconnected. Everything from Slack is deleted.'
              : "Deleted from this phone. Slack couldn't be reached, so also remove CallSathi in Slack under Apps.",
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final busy = ref.watch(slackProvider).busy;
    return TextButton.icon(
      key: const Key('slackDisconnect'),
      style: TextButton.styleFrom(foregroundColor: Palette.red500),
      onPressed: busy == null || busy == SlackBusy.checking ? () => _ask(context, ref) : null,
      icon: const Icon(Icons.delete_outline, size: 18),
      label: const Text('Disconnect and delete'),
    );
  }
}
