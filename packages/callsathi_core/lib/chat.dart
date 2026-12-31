/// Chats beside calls: Slack and WhatsApp reading, the Promises and New terms
/// found in the messages, and the Overview of a Person.
library;

export 'src/chat/chat_extract.dart';
export 'src/chat/chat_search.dart';
export 'src/chat/chat_store.dart';
export 'src/chat/compare.dart';
export 'src/chat/overview.dart';
export 'src/chat/settle.dart' show DealRef;
export 'src/chat/slack_api.dart';
export 'src/chat/slack_session.dart';
export 'src/chat/slack_sync.dart' hide clearBadBatches, giveUpOnBatch, linkLate;
export 'src/chat/stand_ins.dart';
export 'src/chat/whatsapp.dart';
export 'src/chat/whatsapp_backup.dart';
export 'src/chat/whatsapp_sync.dart';
