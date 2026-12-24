# WhatsApp text has identifying details replaced on the phone before the online AI sees it

WhatsApp messages come from people who don't use CallSathi and don't know their words are being read. Before any of that text goes to the online AI, the phone swaps names, phone numbers, addresses, and account and ID numbers for Stand-ins such as "[Person 1]", and puts the real words back in the answer. Amounts, dates and cities stay, because the AI has to compare and add them, and they say little without a name.

Rules do the first version: known formats, plus every name the phone already has in Contacts and People. A small Hindi and Hinglish detection model (about 58 MB) is added only if it passes a test on made-up messages.

## Considered Options

- **A language model on the phone that reads and filters the chats (Gemma 4 E2B or E4B):** rejected as too much work before the Final. It is a 2.5 to 3.5 GB download with no published speed on the iQOO 16's chip and no Hindi or Hinglish scores we could find. ADR-0005 stands.
- **Hide amounts too:** rejected. The AI could no longer add them or say which is higher.
- **Send the text as it is, like call text today:** rejected for messages.

## Consequences

- Hiding is not complete. A name the rules don't know can get through, and the subject of a message is still sent. Never claim that nothing personal leaves the phone.
- Calls are unchanged for now: their names and amounts still go to the online AI. An Ask question that names a Person, and the call lines Ask uses, still carry that name.
- A voice note goes to transcription as sound, so nothing in it can be hidden first.
- Quotes come back holding Stand-ins. They must be restored and checked against the real message before they are saved.
