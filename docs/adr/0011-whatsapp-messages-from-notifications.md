# WhatsApp messages come from notifications, and the User's side from WhatsApp's own backup

WhatsApp has no official way for an app to read a personal account. CallSathi will read incoming one-to-one messages from the phone's own notifications, through Android's notification access. Those hold only the other person's side. The User's replies and older chats will come from the encrypted backup that WhatsApp saves on the phone, opened on the phone with the User's own 64-digit backup key. The User sets up each once and never exports a chat.

Notifications must work on their own. If the backup can't be read, CallSathi loses only the User's side and the older chats.

## Considered Options

- **Chat export:** has both sides, but the User must do it by hand for each chat.
- **WhatsApp Business app linked to the Cloud API:** official, with both sides and six months of history. It needs the Business app, partner status with Meta and a server of ours, which ADR-0006 rules out.
- **Reading the WhatsApp screen with an accessibility service:** rejected. Google is restricting apps that do this.
- **Unofficial libraries that act as a linked device:** rejected. They can put the User's account at risk.

## Consequences

- The backup part opens public sample files in the format of WhatsApp 2.26. It has not been tried on a phone. It needs the 64-digit key (a password does not open the file) and access to all files, and a WhatsApp update can break it.
- To read the backup, the opened database is written to the app's private folder for a few seconds and then deleted. It holds every chat, so a leftover one from a crash is deleted before the next read.
- Only the last 30 days are read from it, the same as messages are kept.
- The key opens every chat in the backup. It must stay in the Android Keystore store, and Private people's chats must be dropped on the phone as the file is read.
- Muted chats and the chat open on screen are probably missed by notifications. Not yet checked on a phone.
- Google Play Protect in India can block a downloaded app that asks for notification access. All of this is only in the full APK, never in the download APK.
- Groups are left out of the first version.
