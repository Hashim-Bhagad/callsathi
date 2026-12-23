import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../data/models.dart';
import '../data/providers.dart';
import '../platform/platform_api.dart';
import '../theme/tokens.dart';

/// The one-tap call at the end of a Person's row, the same in every list.
/// Nothing for a Person with no number or with a Likely scam call.
class CallButton extends ConsumerWidget {
  const CallButton({super.key, required this.person, this.e164});
  final PersonRow person;

  /// The number to call; the Person's first one when null.
  final String? e164;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final number = e164 ?? person.numbers.firstOrNull;
    if (number == null || number.isEmpty || ref.watch(scamPeopleProvider).contains(person.id)) {
      return const SizedBox.shrink();
    }
    return IconButton(
      // "Call Probably: Sunita" reads badly; the row already says Probably.
      tooltip: 'Call ${person.title}',
      icon: const Icon(Icons.call_outlined, color: Palette.amber500),
      onPressed: () => ref.read(platformApiProvider).dial(number),
    );
  }
}
