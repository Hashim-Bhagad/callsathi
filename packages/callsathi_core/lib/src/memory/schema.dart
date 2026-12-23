/// Memory schema (FINAL_PLAN section 3, SPEC "Memory store").
///
/// Versioned with `PRAGMA user_version`; each migration runs in its own
/// transaction. Never edit a shipped migration: append a new one.
///
/// Times are Unix ms. IDs are INTEGER PRIMARY KEY. Amounts are paise.
///
/// Vectors: `passage.embedding`, `person.profile_vec` and
/// `note_section.embedding` are float32 BLOB columns (the ADR-0008 fallback).
/// When sqlite-vec loads, the vector index also keeps `*_vec` vec0 tables in
/// the same encrypted file; those, and their AFTER DELETE triggers, are created
/// by the vector index itself (see retrieval), because a trigger that names a
/// missing vec0 table would break every delete.
library;

typedef Migration = List<String>;

/// v6: which recording a Call was built from, so one dialer recording is
/// never attached to two Calls (one of them possibly another Person's).
/// It holds a keyed hash of the recording's source URI (the Private-gate
/// HMAC key), never the URI or path text, which can hold a phone number.
const Migration _v6 = [
  'ALTER TABLE call ADD COLUMN recording_uri_hmac TEXT',
  'CREATE UNIQUE INDEX call_recording_uri ON call(recording_uri_hmac) WHERE recording_uri_hmac IS NOT NULL',
];

const List<Migration> migrations = [
  _v1,
  _v2,
  _v3,
  _v4,
  _v5,
  _v6,
  _v7,
  _v8,
  _v9,
  _v10,
  _v11,
  _v12,
  _v13,
];

int get latestSchemaVersion => migrations.length;

const Migration _v1 = [
  '''
CREATE TABLE meta(
  key   TEXT PRIMARY KEY,
  value TEXT
)''',
  '''
CREATE TABLE person(
  id                 INTEGER PRIMARY KEY,
  display_name       TEXT,
  name_source        TEXT NOT NULL DEFAULT 'inferred' CHECK(name_source IN ('saved','inferred','user')),
  name_confidence    REAL,
  contact_lookup_key TEXT,
  role               TEXT,
  role_confidence    REAL,
  role_source        TEXT CHECK(role_source IS NULL OR role_source IN ('inferred','user')),
  org                TEXT,
  aliases_json       TEXT NOT NULL DEFAULT '[]',
  name_evidence      TEXT,           -- 'self_intro' | 'agreeing_calls' | NULL ("Probably" needs one)
  profile_text       TEXT,
  profile_vec        BLOB,
  brief_json         TEXT,
  call_count         INTEGER NOT NULL DEFAULT 0,
  first_call_at      INTEGER,
  last_call_at       INTEGER,
  is_sample          INTEGER NOT NULL DEFAULT 0,
  updated_at         INTEGER NOT NULL
)''',
  '''
CREATE TABLE person_phone(
  e164      TEXT PRIMARY KEY,
  person_id INTEGER NOT NULL REFERENCES person(id) ON DELETE CASCADE
)''',
  'CREATE INDEX person_phone_person ON person_phone(person_id)',
  '''
CREATE TABLE private_number(
  hmac TEXT PRIMARY KEY            -- hex HMAC-SHA256(e164, Keystore key): the only trace of a Private person
)''',
  '''
CREATE TABLE private_contact(
  lookup_key TEXT PRIMARY KEY      -- re-hash a Private person's numbers when their Saved contact changes
)''',
  '''
CREATE TABLE call(
  id                  INTEGER PRIMARY KEY,
  person_id           INTEGER NOT NULL REFERENCES person(id) ON DELETE CASCADE,
  source_key          TEXT NOT NULL UNIQUE,
  e164                TEXT NOT NULL,
  direction           TEXT NOT NULL CHECK(direction IN ('in','out','missed')),
  started_at          INTEGER NOT NULL,
  ended_at            INTEGER,
  duration_s          INTEGER NOT NULL DEFAULT 0,
  live_streamed       INTEGER NOT NULL DEFAULT 0,
  speaker_on_s        INTEGER NOT NULL DEFAULT 0,
  trust_level         TEXT NOT NULL DEFAULT 'unchecked'
                        CHECK(trust_level IN ('looks_real','be_careful','likely_scam','unchecked')),
  trust_reasons_json  TEXT NOT NULL DEFAULT '[]',
  trust_mistake       INTEGER NOT NULL DEFAULT 0,
  voice_live_state    TEXT,
  voice_live_p_max    REAL,
  voice_post_p_median REAL,
  model_id            TEXT,
  audio_path          TEXT,
  audio_source        TEXT NOT NULL DEFAULT 'none' CHECK(audio_source IN ('dialer','live_capture','none')),
  audio_expires_at    INTEGER,
  pinned              INTEGER NOT NULL DEFAULT 0,
  user_speaker_id     TEXT,
  speaker_confidence  REAL,
  summary_en          TEXT,          -- JSON array of 3 lines: who, what, next
  summary_is_draft    INTEGER NOT NULL DEFAULT 0,
  recap_draft         TEXT,
  scam_signals_json   TEXT,
  stt_job_id          TEXT,
  ingest_state        TEXT NOT NULL DEFAULT 'awaiting_recording',
  ingest_rev          INTEGER NOT NULL DEFAULT 0,
  proc_version        TEXT,
  is_sample           INTEGER NOT NULL DEFAULT 0,
  is_replay           INTEGER NOT NULL DEFAULT 0
)''',
  'CREATE INDEX call_person_started ON call(person_id, started_at)',
  'CREATE INDEX call_started ON call(started_at)',
  '''
CREATE TABLE turn(
  id            INTEGER PRIMARY KEY,
  call_id       INTEGER NOT NULL REFERENCES call(id) ON DELETE CASCADE,
  idx           INTEGER NOT NULL,
  speaker_id    TEXT,
  speaker       TEXT NOT NULL DEFAULT 'unknown' CHECK(speaker IN ('user','other','unknown')),
  t_start_ms    INTEGER NOT NULL,
  t_end_ms      INTEGER NOT NULL,
  text_original TEXT NOT NULL,
  UNIQUE(call_id, idx)
)''',
  '''
CREATE TABLE passage(
  id            INTEGER PRIMARY KEY,
  call_id       INTEGER NOT NULL REFERENCES call(id) ON DELETE CASCADE,
  person_id     INTEGER,
  idx           INTEGER NOT NULL,
  turn_from     INTEGER NOT NULL,
  turn_to       INTEGER NOT NULL,
  t_start_ms    INTEGER NOT NULL,
  t_end_ms      INTEGER NOT NULL,
  text_original TEXT NOT NULL,
  rewrite_en    TEXT,
  keywords_en   TEXT,               -- space-separated
  embed_text    TEXT,
  embedding     BLOB,               -- float32[768], fallback when sqlite-vec is unavailable
  embed_ver     TEXT,
  UNIQUE(call_id, idx)
)''',
  'CREATE INDEX passage_person ON passage(person_id)',
  '''
CREATE VIRTUAL TABLE passage_fts USING fts5(
  rewrite_en, keywords_en, person_text, text_original,
  tokenize = 'porter unicode61 remove_diacritics 2'
)''',
  '''
CREATE TABLE entity(
  id         INTEGER PRIMARY KEY,
  passage_id INTEGER REFERENCES passage(id) ON DELETE CASCADE,
  call_id    INTEGER NOT NULL REFERENCES call(id) ON DELETE CASCADE,
  turn_idx   INTEGER,
  kind       TEXT NOT NULL CHECK(kind IN ('amount','quantity','date','place','phone','role','org','item','name')),
  raw_text   TEXT NOT NULL,
  value_num  REAL,
  unit       TEXT,
  value_date TEXT,
  t_ms       INTEGER,
  user_saved INTEGER NOT NULL DEFAULT 0
)''',
  'CREATE INDEX entity_passage ON entity(passage_id)',
  'CREATE INDEX entity_call_kind ON entity(call_id, kind)',
  '''
CREATE TABLE promise(
  id             INTEGER PRIMARY KEY,
  call_id        INTEGER NOT NULL REFERENCES call(id) ON DELETE CASCADE,
  person_id      INTEGER NOT NULL REFERENCES person(id) ON DELETE CASCADE,
  passage_id     INTEGER,
  turn_idx       INTEGER,
  owed_by        TEXT NOT NULL CHECK(owed_by IN ('user','other')),
  what           TEXT NOT NULL,
  amount_paise   INTEGER,
  due_at         INTEGER,
  due_phrase     TEXT,
  status         TEXT NOT NULL DEFAULT 'open' CHECK(status IN ('open','done','cancelled')),
  confidence     REAL NOT NULL,
  needs_review   INTEGER NOT NULL DEFAULT 0,
  user_confirmed INTEGER NOT NULL DEFAULT 0,
  extraction_key TEXT NOT NULL UNIQUE
)''',
  'CREATE INDEX promise_status_due ON promise(status, due_at)',
  'CREATE INDEX promise_person ON promise(person_id)',
  '''
CREATE TABLE task(
  id           INTEGER PRIMARY KEY,
  promise_id   INTEGER NOT NULL UNIQUE REFERENCES promise(id) ON DELETE CASCADE,
  title        TEXT NOT NULL,
  due_at       INTEGER,
  state        TEXT NOT NULL DEFAULT 'draft' CHECK(state IN ('draft','confirmed','done')),
  target       TEXT NOT NULL DEFAULT 'local' CHECK(target IN ('local','calendar')),
  external_ref TEXT
)''',
  '''
CREATE TABLE note(
  id         INTEGER PRIMARY KEY,
  person_id  INTEGER REFERENCES person(id) ON DELETE CASCADE,
  call_id    INTEGER REFERENCES call(id) ON DELETE CASCADE,
  kind       TEXT NOT NULL CHECK(kind IN ('pitch','general','chip')),
  title      TEXT,
  body       TEXT NOT NULL,
  updated_at INTEGER NOT NULL
)''',
  '''
CREATE TABLE note_section(
  id        INTEGER PRIMARY KEY,
  note_id   INTEGER NOT NULL REFERENCES note(id) ON DELETE CASCADE,
  idx       INTEGER NOT NULL,
  heading   TEXT,
  body      TEXT NOT NULL,
  embedding BLOB
)''',
  '''
CREATE VIRTUAL TABLE note_fts USING fts5(
  heading, body,
  tokenize = 'porter unicode61 remove_diacritics 2'
)''',
  '''
CREATE TABLE proof_clip(
  id             INTEGER PRIMARY KEY,
  call_id        INTEGER NOT NULL REFERENCES call(id) ON DELETE CASCADE,
  passage_id     INTEGER,
  t_start_ms     INTEGER NOT NULL,
  t_end_ms       INTEGER NOT NULL,
  file_path      TEXT,
  quote_original TEXT NOT NULL,
  quote_english  TEXT,
  pinned         INTEGER NOT NULL DEFAULT 1,
  created_at     INTEGER NOT NULL,
  shared_at      INTEGER
)''',
  '''
CREATE TABLE trust_event(
  id          INTEGER PRIMARY KEY,
  call_id     INTEGER NOT NULL REFERENCES call(id) ON DELETE CASCADE,
  t_ms        INTEGER NOT NULL,
  kind        TEXT NOT NULL CHECK(kind IN ('voice','lexicon','llm','liveness','otp','alert','level')),
  value       TEXT,
  detail_json TEXT
)''',
  'CREATE INDEX trust_event_call ON trust_event(call_id, t_ms)',
  '''
CREATE TABLE job(
  id           INTEGER PRIMARY KEY,
  kind         TEXT NOT NULL,
  call_id      INTEGER REFERENCES call(id) ON DELETE CASCADE,
  state        TEXT NOT NULL DEFAULT 'queued' CHECK(state IN ('queued','running','done','failed','cancelled')),
  attempts     INTEGER NOT NULL DEFAULT 0,
  next_run_at  INTEGER NOT NULL,
  last_error   TEXT,
  payload_json TEXT,
  created_at   INTEGER NOT NULL
)''',
  'CREATE INDEX job_state_next ON job(state, next_run_at)',
  '''
CREATE VIRTUAL TABLE person_fts USING fts5(
  display_name, role, org, aliases, profile_text,
  tokenize = 'porter unicode61 remove_diacritics 2'
)''',
  // FTS rows are not reached by foreign-key cascades: clear them in triggers.
  '''
CREATE TRIGGER passage_ad AFTER DELETE ON passage BEGIN
  DELETE FROM passage_fts WHERE rowid = old.id;
END''',
  '''
CREATE TRIGGER person_ad AFTER DELETE ON person BEGIN
  DELETE FROM person_fts WHERE rowid = old.id;
END''',
  '''
CREATE TRIGGER note_section_ad AFTER DELETE ON note_section BEGIN
  DELETE FROM note_fts WHERE rowid = old.id;
END''',
];

/// v2: indexes for the hot read paths (measured on the 5k-call benchmark),
/// and a lease on running jobs so two engines never run the same job.
const Migration _v2 = [
  'CREATE INDEX promise_call ON promise(call_id, turn_idx, id)',
  'CREATE INDEX person_contact_lookup ON person(contact_lookup_key) WHERE contact_lookup_key IS NOT NULL',
  'CREATE INDEX person_last_call ON person(last_call_at DESC, id DESC)',
  'CREATE INDEX note_person_updated ON note(person_id, updated_at DESC)',
  'CREATE INDEX note_section_note_idx ON note_section(note_id, idx)',
  'CREATE INDEX proof_clip_call_start ON proof_clip(call_id, t_start_ms)',
  "CREATE INDEX call_risky_started ON call(started_at DESC, id DESC) WHERE trust_level IN ('be_careful','likely_scam')",
  'CREATE INDEX call_pinned_started ON call(started_at DESC, id DESC) WHERE pinned = 1',
  'CREATE INDEX job_call_state ON job(call_id, state)',
  // Unix ms until which the engine that claimed a running job owns it. A
  // running job whose lease has passed was left by a killed engine.
  'ALTER TABLE job ADD COLUMN lease_until INTEGER',
];

/// v3: a new token for each claim, independent of clock and SQLite row-id reuse.
const Migration _v3 = [
  'ALTER TABLE job ADD COLUMN claim_token TEXT',
  // Local cleanup must not wait for a connectivity event.
  "UPDATE job SET next_run_at = 0 WHERE kind = 'cleanup' AND state = 'queued' AND next_run_at = 8640000000000000",
  "UPDATE job SET payload_json = NULL WHERE kind = 'cleanup' AND state = 'done'",
];

/// v4: a write generation per vector owner table in `meta`, bumped in the
/// writer's transaction, so the BLOB-scan cache in every engine (app, Guard,
/// overlay) notices another engine's vector writes with one key lookup. These
/// only touch `meta`, so they never depend on sqlite-vec.
const Migration _v4 = [
  "CREATE TRIGGER IF NOT EXISTS vector_gen_passage_ai AFTER INSERT ON passage WHEN NEW.embedding IS NOT NULL "
      "BEGIN INSERT INTO meta(key, value) VALUES ('vector_gen:passage', '1') ON CONFLICT(key) DO UPDATE SET value = CAST(COALESCE(CAST(value AS INTEGER), 0) + 1 AS TEXT); END",
  "CREATE TRIGGER IF NOT EXISTS vector_gen_passage_au AFTER UPDATE OF embedding ON passage WHEN OLD.embedding IS NOT NULL OR NEW.embedding IS NOT NULL "
      "BEGIN INSERT INTO meta(key, value) VALUES ('vector_gen:passage', '1') ON CONFLICT(key) DO UPDATE SET value = CAST(COALESCE(CAST(value AS INTEGER), 0) + 1 AS TEXT); END",
  "CREATE TRIGGER IF NOT EXISTS vector_gen_passage_ad AFTER DELETE ON passage WHEN OLD.embedding IS NOT NULL "
      "BEGIN INSERT INTO meta(key, value) VALUES ('vector_gen:passage', '1') ON CONFLICT(key) DO UPDATE SET value = CAST(COALESCE(CAST(value AS INTEGER), 0) + 1 AS TEXT); END",
  "CREATE TRIGGER IF NOT EXISTS vector_gen_person_ai AFTER INSERT ON person WHEN NEW.profile_vec IS NOT NULL "
      "BEGIN INSERT INTO meta(key, value) VALUES ('vector_gen:person', '1') ON CONFLICT(key) DO UPDATE SET value = CAST(COALESCE(CAST(value AS INTEGER), 0) + 1 AS TEXT); END",
  "CREATE TRIGGER IF NOT EXISTS vector_gen_person_au AFTER UPDATE OF profile_vec ON person WHEN OLD.profile_vec IS NOT NULL OR NEW.profile_vec IS NOT NULL "
      "BEGIN INSERT INTO meta(key, value) VALUES ('vector_gen:person', '1') ON CONFLICT(key) DO UPDATE SET value = CAST(COALESCE(CAST(value AS INTEGER), 0) + 1 AS TEXT); END",
  "CREATE TRIGGER IF NOT EXISTS vector_gen_person_ad AFTER DELETE ON person WHEN OLD.profile_vec IS NOT NULL "
      "BEGIN INSERT INTO meta(key, value) VALUES ('vector_gen:person', '1') ON CONFLICT(key) DO UPDATE SET value = CAST(COALESCE(CAST(value AS INTEGER), 0) + 1 AS TEXT); END",
  "CREATE TRIGGER IF NOT EXISTS vector_gen_note_section_ai AFTER INSERT ON note_section WHEN NEW.embedding IS NOT NULL "
      "BEGIN INSERT INTO meta(key, value) VALUES ('vector_gen:note_section', '1') ON CONFLICT(key) DO UPDATE SET value = CAST(COALESCE(CAST(value AS INTEGER), 0) + 1 AS TEXT); END",
  "CREATE TRIGGER IF NOT EXISTS vector_gen_note_section_au AFTER UPDATE OF embedding ON note_section WHEN OLD.embedding IS NOT NULL OR NEW.embedding IS NOT NULL "
      "BEGIN INSERT INTO meta(key, value) VALUES ('vector_gen:note_section', '1') ON CONFLICT(key) DO UPDATE SET value = CAST(COALESCE(CAST(value AS INTEGER), 0) + 1 AS TEXT); END",
  "CREATE TRIGGER IF NOT EXISTS vector_gen_note_section_ad AFTER DELETE ON note_section WHEN OLD.embedding IS NOT NULL "
      "BEGIN INSERT INTO meta(key, value) VALUES ('vector_gen:note_section', '1') ON CONFLICT(key) DO UPDATE SET value = CAST(COALESCE(CAST(value AS INTEGER), 0) + 1 AS TEXT); END",
];

/// v5: Ask history (SPEC story 70, kept across restarts). One row per Ask
/// question, in the same encrypted file as the rest of Memory. Text only:
/// a spoken question is stored as its words, never as audio. Errors are
/// stored as a short code, never as raw error text.
///
/// Evidence is stored by id plus a fingerprint (a SHA-256 prefix of what the
/// id named when it was shown), so a reused or deleted id is noticed and
/// dropped on display. Ids are JSON arrays so privacy deletes can read them
/// with `json_each`.
const Migration _v5 = [
  '''
CREATE TABLE ask_turn(
  id                   INTEGER PRIMARY KEY,
  conversation_id      TEXT NOT NULL,
  question             TEXT NOT NULL,
  by_voice             INTEGER NOT NULL DEFAULT 0,
  person_id            INTEGER,                 -- the Person the question was scoped to ("Ask about this Person")
  created_at           INTEGER NOT NULL,
  status               TEXT NOT NULL CHECK(status IN ('answered','no_answer','sources','people','error')),
  error_code           TEXT CHECK(error_code IS NULL OR error_code IN ('timeout','offline','ai_failed','memory')),
  offline              INTEGER NOT NULL DEFAULT 0,
  can_retry            INTEGER NOT NULL DEFAULT 0,
  answer_text          TEXT,                    -- the guarded answer with [[p:ID]] / [[n:ID]] markers
  passage_ids_json     TEXT NOT NULL DEFAULT '[]' CHECK(CASE WHEN json_valid(passage_ids_json) THEN json_type(passage_ids_json) = 'array' ELSE 0 END),
  note_ids_json        TEXT NOT NULL DEFAULT '[]' CHECK(CASE WHEN json_valid(note_ids_json) THEN json_type(note_ids_json) = 'array' ELSE 0 END),
  people_ids_json      TEXT NOT NULL DEFAULT '[]' CHECK(CASE WHEN json_valid(people_ids_json) THEN json_type(people_ids_json) = 'array' ELSE 0 END), -- People shown as cards (fast path)
  -- Every Person whose calls or Notes the answer was built from, captured
  -- with the evidence, so a privacy erase still finds the turn after the
  -- cited rows themselves are gone.
  evidence_people_json TEXT NOT NULL DEFAULT '[]' CHECK(CASE WHEN json_valid(evidence_people_json) THEN json_type(evidence_people_json) = 'array' ELSE 0 END),
  fingerprints_json    TEXT NOT NULL DEFAULT '{}' CHECK(CASE WHEN json_valid(fingerprints_json) THEN json_type(fingerprints_json) = 'object' ELSE 0 END), -- 'p:ID' / 'n:ID' -> fingerprint
  cite_ms_json         TEXT NOT NULL DEFAULT '{}' CHECK(CASE WHEN json_valid(cite_ms_json) THEN json_type(cite_ms_json) = 'object' ELSE 0 END), -- 'p:ID' -> the moment the chip opens
  unverified_json      TEXT NOT NULL DEFAULT '[]' CHECK(CASE WHEN json_valid(unverified_json) THEN json_type(unverified_json) = 'array' ELSE 0 END),
  steps_json           TEXT NOT NULL DEFAULT '[]' CHECK(CASE WHEN json_valid(steps_json) THEN json_type(steps_json) = 'array' ELSE 0 END), -- the visible step labels
  is_sample            INTEGER NOT NULL DEFAULT 0
)''',
  'CREATE INDEX ask_turn_conversation ON ask_turn(conversation_id, created_at, id)',
  'CREATE INDEX ask_turn_created ON ask_turn(created_at DESC, id DESC)',
  'CREATE INDEX ask_turn_person ON ask_turn(person_id) WHERE person_id IS NOT NULL',
];

/// v7: inquiry briefs. One row per Call where an Unsaved person asked about
/// the User's work: the card (each field with the turn idx it came from) and
/// the state the User gave it. Keyed by Call, so a Person merge never moves
/// it and erasing a Person (or marking them Private) removes it with their
/// Calls.
const Migration _v7 = [
  '''
CREATE TABLE inquiry(
  call_id      INTEGER PRIMARY KEY REFERENCES call(id) ON DELETE CASCADE,
  brief_json   TEXT NOT NULL CHECK(CASE WHEN json_valid(brief_json) THEN json_type(brief_json) = 'object' ELSE 0 END),
  state        TEXT NOT NULL DEFAULT 'new' CHECK(state IN ('new','followed_up','not_lead')),
  proc_version TEXT NOT NULL,
  created_at   INTEGER NOT NULL,
  updated_at   INTEGER NOT NULL
)''',
  'CREATE INDEX inquiry_state ON inquiry(state)',
];

/// v8: English transcript lines. One row per transcript turn, made on demand
/// the first time the User reads a Call's transcript in English, so it is
/// never paid for twice. A line that failed the number check stores its
/// original words. Keyed to the turn itself (call_id, idx): erasing a Call
/// (or its Person, or marking them Private) removes it, and so does a fresh
/// transcription that rewrites the turns.
const Migration _v8 = [
  '''
CREATE TABLE turn_en(
  call_id      INTEGER NOT NULL REFERENCES call(id) ON DELETE CASCADE,
  idx          INTEGER NOT NULL,
  text_en      TEXT NOT NULL,
  proc_version TEXT NOT NULL,
  created_at   INTEGER NOT NULL,
  PRIMARY KEY(call_id, idx),
  FOREIGN KEY(call_id, idx) REFERENCES turn(call_id, idx) ON DELETE CASCADE
)''',
];

/// v9: chats (Slack now, exported WhatsApp chats later) beside the calls.
/// Only adds tables: calls and Promises are untouched. Memory keeps the short
/// quote a fact came from, never a whole channel. Slack tokens are not here;
/// they live in the Android Keystore store. (Written as v7 on feat/slack and
/// renumbered to follow main's v7 inquiry and v8 turn_en.)
const Migration _v9 = [
  '''
CREATE TABLE chat_source(
  id            INTEGER PRIMARY KEY,
  kind          TEXT NOT NULL CHECK(kind IN ('slack','whatsapp')),
  account_id    TEXT NOT NULL,          -- the Slack workspace
  external_id   TEXT NOT NULL,          -- the channel
  name          TEXT NOT NULL,
  type          TEXT NOT NULL CHECK(type IN ('channel','private_channel','group','dm')),
  other_user_id TEXT,                   -- the other side of a direct message
  read_to       TEXT,                   -- the newest message time already read
  checked_at    INTEGER,
  created_at    INTEGER NOT NULL,
  UNIQUE(kind, account_id, external_id)
)''',
  '''
CREATE TABLE chat_person(
  id           INTEGER PRIMARY KEY,
  kind         TEXT NOT NULL CHECK(kind IN ('slack','whatsapp')),
  account_id   TEXT NOT NULL,
  external_id  TEXT NOT NULL,
  display_name TEXT NOT NULL,
  person_id    INTEGER REFERENCES person(id) ON DELETE CASCADE,
  state        TEXT NOT NULL DEFAULT 'open' CHECK(state IN ('open','linked','no')), -- 'no': not anyone in Memory
  matched_by   TEXT CHECK(matched_by IS NULL OR matched_by IN ('phone','user')),
  updated_at   INTEGER NOT NULL,
  UNIQUE(kind, account_id, external_id)
)''',
  'CREATE INDEX chat_person_person ON chat_person(person_id) WHERE person_id IS NOT NULL',
  '''
CREATE TABLE chat_fact(
  id             INTEGER PRIMARY KEY,
  source_id      INTEGER NOT NULL REFERENCES chat_source(id) ON DELETE CASCADE,
  chat_person_id INTEGER NOT NULL REFERENCES chat_person(id) ON DELETE CASCADE,
  message_id     TEXT NOT NULL,
  thread_id      TEXT,
  sent_at        INTEGER NOT NULL,
  by_user        INTEGER NOT NULL DEFAULT 0, -- the User wrote the message
  kind           TEXT NOT NULL CHECK(kind IN ('promise','change')),
  owed_by        TEXT NOT NULL CHECK(owed_by IN ('user','other')),
  what           TEXT NOT NULL,
  amount_paise   INTEGER,
  due_at         INTEGER,
  due_phrase     TEXT,
  quote          TEXT NOT NULL,
  permalink      TEXT,
  status         TEXT NOT NULL DEFAULT 'open' CHECK(status IN ('open','done','cancelled')),
  confidence     REAL NOT NULL,
  linked_upto    INTEGER NOT NULL DEFAULT 0, -- the newest Promise id already compared with this fact
  extraction_key TEXT NOT NULL UNIQUE
)''',
  'CREATE INDEX chat_fact_source ON chat_fact(source_id, message_id)',
  'CREATE INDEX chat_fact_person ON chat_fact(chat_person_id, sent_at)',
  '''
CREATE TABLE fact_match(
  id                INTEGER PRIMARY KEY,
  fact_id           INTEGER NOT NULL UNIQUE REFERENCES chat_fact(id) ON DELETE CASCADE,
  promise_id        INTEGER NOT NULL REFERENCES promise(id) ON DELETE CASCADE,
  state             TEXT NOT NULL CHECK(state IN ('agrees','differs','use_call','use_chat','superseded')),
  call_amount_paise INTEGER,            -- what the call said, kept for Undo
  call_due_at       INTEGER,
  call_due_phrase   TEXT,
  call_what         TEXT,
  call_confirmed    INTEGER NOT NULL DEFAULT 0,
  decided_at        INTEGER
)''',
  'CREATE INDEX fact_match_promise ON fact_match(promise_id, state)',
];

/// v10: whether a dated Promise came on time ([WordRecord]), and the User's
/// own changes to topics (`memory/topics.dart`).
///
/// Topics themselves are worked out when read, so an erased Call leaves no
/// text behind in them. Only what the User typed or removed is stored, per
/// Passage position, and it goes with the Call.
const Migration _v10 = [
  '''
CREATE TABLE promise_outcome(
  promise_id INTEGER PRIMARY KEY REFERENCES promise(id) ON DELETE CASCADE,
  days_late  INTEGER NOT NULL CHECK(days_late >= 0), -- 0: on time
  source     TEXT NOT NULL CHECK(source IN ('user','auto')), -- auto: marked done on or before the due time
  decided_at INTEGER NOT NULL
)''',
  '''
CREATE TRIGGER promise_outcome_reopened AFTER UPDATE OF status ON promise WHEN new.status <> 'done'
BEGIN
  DELETE FROM promise_outcome WHERE promise_id = new.id;
END''',
  '''
CREATE TABLE topic_edit(
  call_id     INTEGER NOT NULL REFERENCES call(id) ON DELETE CASCADE,
  passage_idx INTEGER NOT NULL,          -- passage.idx, stable across a reprocess
  title       TEXT,                      -- the User's title; the same title is the same topic
  removed     INTEGER NOT NULL DEFAULT 0, -- the User took it out of its topic
  updated_at  INTEGER NOT NULL,
  PRIMARY KEY(call_id, passage_idx)
)''',
];

/// v11: WhatsApp messages kept for 30 days, what a Promise said first when a
/// message or a later call changed it, and Overviews.
///
/// The current terms stay in `promise` and `chat_fact`, so everything that
/// reads a Promise sees the latest word. `chat/settle.dart` works them out
/// again from `promise_start` and the messages, so taking a message away
/// also takes away what it changed.
const Migration _v11 = [
  '''
CREATE TABLE chat_message(
  id             INTEGER PRIMARY KEY,
  source_id      INTEGER NOT NULL REFERENCES chat_source(id) ON DELETE CASCADE,
  chat_person_id INTEGER NOT NULL REFERENCES chat_person(id) ON DELETE CASCADE,
  external_id    TEXT NOT NULL,
  sent_at        INTEGER NOT NULL,
  by_user        INTEGER NOT NULL DEFAULT 0,
  text           TEXT,                   -- NULL once its writer deleted it
  media          TEXT,                   -- 'voice', 'photo', ...: something that is not text came with it
  state          TEXT NOT NULL DEFAULT 'new' CHECK(state IN ('new','read','small_talk')),
  urgent         INTEGER NOT NULL DEFAULT 0, -- has an amount or a date
  edited_at      INTEGER,
  deleted_at     INTEGER,
  UNIQUE(source_id, external_id)
)''',
  'CREATE INDEX chat_message_person ON chat_message(chat_person_id, sent_at)',
  "CREATE INDEX chat_message_new ON chat_message(source_id) WHERE state = 'new'",
  '''
CREATE TABLE promise_start(
  id             INTEGER PRIMARY KEY,
  promise_id     INTEGER UNIQUE REFERENCES promise(id) ON DELETE CASCADE,
  fact_id        INTEGER UNIQUE REFERENCES chat_fact(id) ON DELETE CASCADE,
  what           TEXT NOT NULL,
  amount_paise   INTEGER,
  due_at         INTEGER,
  due_phrase     TEXT,
  user_confirmed INTEGER NOT NULL DEFAULT 0,
  CHECK((promise_id IS NULL) <> (fact_id IS NULL))
)''',
  // A later message about a Promise that was made in a chat. `fact_match`
  // is the same for a Promise made on a call.
  '''
CREATE TABLE chat_follow(
  fact_id    INTEGER PRIMARY KEY REFERENCES chat_fact(id) ON DELETE CASCADE,
  root_id    INTEGER NOT NULL REFERENCES chat_fact(id) ON DELETE CASCADE,
  state      TEXT NOT NULL CHECK(state IN ('agrees','differs','use_call','use_chat','superseded')),
  decided_at INTEGER
)''',
  'CREATE INDEX chat_follow_root ON chat_follow(root_id)',
  // A later call that said an earlier call Promise again: the later one
  // stands. A row without an old Promise only means "already compared".
  '''
CREATE TABLE promise_follow(
  promise_id     INTEGER PRIMARY KEY REFERENCES promise(id) ON DELETE CASCADE,
  old_promise_id INTEGER UNIQUE REFERENCES promise(id) ON DELETE CASCADE
)''',
  '''
CREATE TRIGGER promise_follow_gone AFTER DELETE ON promise_follow WHEN old.old_promise_id IS NOT NULL
BEGIN
  UPDATE promise SET status = 'open' WHERE id = old.old_promise_id AND status = 'cancelled';
END''',
  '''
CREATE TABLE person_overview(
  person_id INTEGER PRIMARY KEY REFERENCES person(id) ON DELETE CASCADE,
  built_at  INTEGER NOT NULL,
  seen      TEXT NOT NULL                -- the newest call and message it was built from
)''',
  '''
CREATE TABLE overview_line(
  id           INTEGER PRIMARY KEY,
  person_id    INTEGER NOT NULL REFERENCES person(id) ON DELETE CASCADE,
  idx          INTEGER NOT NULL,
  kind         TEXT NOT NULL CHECK(kind IN ('who','topics','status','change')),
  text         TEXT NOT NULL,
  by_user      INTEGER NOT NULL DEFAULT 0, -- the User wrote it: never replaced
  removed      INTEGER NOT NULL DEFAULT 0, -- the User took it out: never comes back
  call_id      INTEGER REFERENCES call(id) ON DELETE CASCADE,
  chat_kind    TEXT CHECK(chat_kind IS NULL OR chat_kind IN ('slack','whatsapp')),
  message_id   INTEGER,                  -- chat_message; the quote stays when the message goes after 30 days
  source_at    INTEGER,
  source_quote TEXT
)''',
  'CREATE INDEX overview_line_person ON overview_line(person_id, idx)',
];

/// v12: Plans, things the User and a Person will do together ("let's meet at
/// 7"). Nobody owes them. A row here makes a `chat_fact` a Plan.
///
/// Messages read before this had their Plans filed as Promises, so those
/// still kept are read once more. A Promise that another message or a call is
/// tied to stays as it is.
const Migration _v12 = [
  'CREATE TABLE chat_plan(fact_id INTEGER PRIMARY KEY REFERENCES chat_fact(id) ON DELETE CASCADE)',
  '''
UPDATE chat_message SET state = 'new', urgent = 1 WHERE state = 'read' AND text IS NOT NULL AND EXISTS (
  SELECT 1 FROM chat_fact f WHERE f.source_id = chat_message.source_id AND f.message_id = chat_message.external_id AND f.status = 'open'
  AND f.id NOT IN (SELECT fact_id FROM fact_match) AND f.id NOT IN (SELECT fact_id FROM chat_follow) AND f.id NOT IN (SELECT root_id FROM chat_follow)
)''',
  '''
DELETE FROM chat_fact WHERE status = 'open'
  AND id NOT IN (SELECT fact_id FROM fact_match) AND id NOT IN (SELECT fact_id FROM chat_follow) AND id NOT IN (SELECT root_id FROM chat_follow)
  AND EXISTS (SELECT 1 FROM chat_message cm WHERE cm.source_id = chat_fact.source_id AND cm.external_id = chat_fact.message_id AND cm.state = 'new')
''',
];

/// v13: one sentence from the AI beside each Promise from a message. The
/// messages still kept are read once more to get theirs, and because a short
/// one ("Sorry, Saturday now") was often missed. As in v12, what another
/// message or a call is tied to stays.
const Migration _v13 = [
  'ALTER TABLE chat_fact ADD COLUMN summary TEXT',
  '''
UPDATE chat_message SET state = 'new', urgent = 1 WHERE state = 'read' AND text IS NOT NULL AND NOT EXISTS (
  SELECT 1 FROM chat_fact f WHERE f.source_id = chat_message.source_id AND f.message_id = chat_message.external_id AND (f.status <> 'open'
  OR f.id IN (SELECT fact_id FROM fact_match) OR f.id IN (SELECT fact_id FROM chat_follow) OR f.id IN (SELECT root_id FROM chat_follow))
)''',
  '''
DELETE FROM chat_fact WHERE EXISTS (
  SELECT 1 FROM chat_message cm WHERE cm.source_id = chat_fact.source_id AND cm.external_id = chat_fact.message_id AND cm.state = 'new'
) AND status = 'open'
  AND id NOT IN (SELECT fact_id FROM fact_match) AND id NOT IN (SELECT fact_id FROM chat_follow) AND id NOT IN (SELECT root_id FROM chat_follow)
''',
];
