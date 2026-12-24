# CallSathi

An on-device call companion for people whose work runs on phone calls. It checks whether the voice on a call is real and turns every call into memory the user can search and act on.

## Language

### People

**User**:
The phone owner who uses CallSathi.
_Avoid_: Customer, owner

**Other party**:
Whoever is on the other end of a call, whichever side dialled.
_Avoid_: Caller (except for incoming calls), contact

**Caller**:
The other party on an incoming call only.

**Person**:
Anyone the user has talked to on a call, whether saved in the address book or not.
_Avoid_: Contact, caller

**Unsaved person**:
A Person with no address-book entry, identified from the call log and from what was said ("Raju, courier").
_Avoid_: Unknown number, stranger

**Saved contact**:
An entry in the phone's own address book.
_Avoid_: Person, contact (on its own)

**Private person**:
A Person the user has excluded from CallSathi, such as family and friends. Their calls and messages never enter Memory: no recording, no transcript, nothing stored. Only the on-phone voice check runs on their calls, so a cloned voice is still caught.

### Safety

**Trust check**:
The live risk assessment of the other party on a call with an Unsaved person, in either direction. It combines whether the voice sounds AI-generated with whether the talk sounds like a scam. On calls with saved contacts only the AI-voice part runs.
_Avoid_: Caller check, verification, scam detection

**Trust level**:
The result of a Trust check: Looks real, Be careful, or Likely scam, always shown with the reasons behind it. An AI voice on its own is Be careful, because many genuine businesses use AI voices. Urgency or secrecy on its own is also only Be careful. Likely scam needs strong signs of a scam in what the other party says: a request for an OTP, PIN or password, an arrest threat, a remote-access app, fake KYC, or urgency plus secrecy plus a request for money.
_Avoid_: Verdict, score

**Emergency contact**:
The one person the user chooses to get an SMS when a Trust check says Likely scam. Nothing else sends it: an OTP during a risky call triggers the OTP shield on the phone only.
_Avoid_: Trusted contact, family member, guardian

**Proof clip**:
A short, time-stamped piece of call audio, with its transcript line, that shows what was said. Only calls that still have their audio can produce one. Making a Proof clip pins its call, so the audio isn't deleted after 30 days.
_Avoid_: Recording, evidence

### Commitments

**Promise**:
Something the User or a Person commits to do for the other, on a call or in a chat, such as a delivery, a payment, a quote or a callback. It records who owes it, who it is owed to, what it is, when it is due, and its Source.
_Avoid_: Commitment, action item, to-do

**Plan**:
Something the User and a Person will do together at a stated day or time, such as a meeting. Nobody owes it, so it is not a Promise and no count includes it.
_Avoid_: Shared promise, event, appointment

**Task**:
A Promise the user owes. Tasks are the only Promises that go to the user's calendar or to-do list.
_Avoid_: Action item, reminder

**Dates kept**:
How many of a Person's last few dated Promises to the user came on time. Counted only from Promises the user marked done, shown as a count, never as a rating.
_Avoid_: Trust score, reliability score, rating

**Source**:
Where something was said: on a call, or in a chat such as WhatsApp. Every version of a Promise shows its Source.
_Avoid_: Channel, origin, platform

**New terms**:
An amount, or an earlier date for something the User owes, that a Person says in a message. It sits beside the Promise in the Person's own words and does not change it until it is settled.
_Avoid_: Request, mismatch, conflict

### Memory

**Memory**:
Everything CallSathi has learned from the user's calls, chats and notes, which the agent searches to answer questions.
_Avoid_: History, archive, knowledge base

**Overview**:
A short description of a Person, worked out from their calls and chats together: who they are, what they and the User talk about, and where things stand.
_Avoid_: Profile, summary, bio

**Stand-in**:
A replacement word such as "[Person 1]" that the phone puts in place of a name, phone number, address, or account or ID number before text goes to the online AI, and swaps back in the answer.
_Avoid_: Mask, token, placeholder, alias

**Waiting message**:
A chat message from someone the User has not had a call with yet. It stays on the phone, is not part of Memory, and is deleted after 30 days if no call comes.
_Avoid_: Pending message, unread message

**Topic**:
Calls about the same thing, with everyone who spoke about it, under one title. A call can be in more than one Topic. Topics are worked out on the phone when they are shown; only the user's own title or removal is stored.
_Avoid_: Thread, project, folder, cluster

**Note**:
Text the user writes into CallSathi, such as pitch notes. Notes are part of Memory.
