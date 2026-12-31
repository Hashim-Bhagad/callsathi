/// The alert when a message moved a Promise, or states New terms.
library;

import 'package:callsathi_core/chat.dart' show ChatApp;
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

import 'adapters/notifier.dart';

/// "1 promise moved · 2 with new terms". No names, words or amounts: those
/// are in the app.
String chatNoticeText({required int changed, required int newTerms}) => [
  if (changed > 0) '$changed ${changed == 1 ? 'promise' : 'promises'} moved',
  if (newTerms > 0) '$newTerms with new terms to check',
].join(' · ');

/// Says nothing when nothing changed. Hidden on the lock screen.
Future<void> showChatNotice(ChatApp app, {required int changed, required int newTerms}) async {
  if (changed + newTerms <= 0) return;
  await LocalNotifications.init();
  await LocalNotifications.plugin.show(
    id: switch (app) {
      ChatApp.slack => LocalNotifier.slackNewsId,
      ChatApp.whatsapp => LocalNotifier.whatsAppNewsId,
    },
    title: 'News on ${app.label}',
    body: chatNoticeText(changed: changed, newTerms: newTerms),
    notificationDetails: NotificationDetails(
      android: AndroidNotificationDetails(
        'callsathi_${app.name}',
        '${app.label} news',
        channelDescription: 'A promise moved on ${app.label}, or someone states other terms than you have',
        icon: 'ic_stat_guard',
        visibility: NotificationVisibility.secret,
      ),
    ),
    payload: '/promises',
  );
}
