import 'dart:async';

import 'package:flutter_contacts/flutter_contacts.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../guard/call_back.dart';
import '../../platform/phone_numbers.dart';
import '../../theme/tokens.dart';
import '../../ui/common.dart';

/// After a warning on a call from someone not saved, the User tapped "Call
/// back on a number you already trust" and hung up. The Guard opens the app
/// here: the contact picker opens at once, then the dialer with the number
/// they pick. CallSathi never dials for them.
class CallBackScreen extends StatefulWidget {
  const CallBackScreen({super.key, this.pick, this.dial});

  /// Tests replace the system picker and the dialer.
  final Future<String?> Function()? pick;
  final Future<void> Function(String number)? dial;

  @override
  State<CallBackScreen> createState() => _CallBackScreenState();
}

class _CallBackScreenState extends State<CallBackScreen> {
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(_pick()));
  }

  Future<void> _pick() async {
    if (_busy) return;
    setState(() => _busy = true);
    String? number;
    try {
      number = await (widget.pick ?? pickTrustedNumber)();
    } on Object {
      number = null;
    }
    if (!mounted) return;
    setState(() => _busy = false);
    if (number == null) return;
    try {
      await (widget.dial ?? CallBackTrusted.openDialer)(number);
    } on Object {
      return;
    }
    if (mounted) context.go('/calls');
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Call back')),
      body: Padding(
        padding: const EdgeInsets.all(Space.lg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('Call back on a number you already trust', style: t.titleMedium),
            const SizedBox(height: Space.sm),
            Text(
              'Pick the person or business from your contacts. Your dialer opens with their saved number, and you press call.',
              style: t.bodyMedium,
            ),
            const SizedBox(height: Space.lg),
            PrimaryAction(
              key: const Key('pickTrustedContact'),
              label: 'Pick from contacts',
              icon: Icons.contacts_outlined,
              busy: _busy,
              onPressed: _pick,
            ),
            const SizedBox(height: Space.sm),
            TextButton(onPressed: () => context.go('/calls'), child: const Text('Not now')),
          ],
        ),
      ),
    );
  }
}

/// The system contact picker, then the picked contact's main number (the
/// primary one, else the first). Null when cancelled or without a number.
Future<String?> pickTrustedNumber() async {
  final c = await FlutterContacts.native.showPicker(properties: {ContactProperty.phone});
  if (c == null || c.phones.isEmpty) return null;
  final phone = c.phones.firstWhere((p) => p.isPrimary ?? false, orElse: () => c.phones.first);
  return toE164(phone.normalizedNumber ?? phone.number) ?? phone.number;
}
