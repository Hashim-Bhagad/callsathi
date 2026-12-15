# Vector search runs in the encrypted SQLite file through sqlite-vec

Memory needs vector search over Passages, Person profiles and Note sections. A heavy User (100 calls a day, about 6 Passages a call) reaches about 220,000 Passages in a year. At 768 float32 dimensions that is about 650 MB, too much to hold in RAM for a scan in Dart. Cloud vector databases (Pinecone, Qdrant Cloud, Postgres with pgvector) would move call memory off the phone and need a backend, so ADR-0006 rules them out. The team chose the `sqlite-vec` extension. It adds `vec0` virtual tables to SQLite, runs KNN search in C inside the database, and supports float32, int8 and binary vectors. Its data lives in shadow tables in the same `callsathi.db` file, so SQLite3MultipleCiphers encrypts it with everything else, and one database still holds Memory. This overrides row 37 of the planning decision log (float32 BLOBs scanned in Dart). Those BLOBs are now the fallback.

## How it is used

- One `vec0` table each for Passages, Person profiles and Note sections. The rowid equals the owning row's id, for example `passage_vec(rowid = passage.id, embedding float[768] distance_metric=cosine)`. Add the Person id and the call time as metadata or partition columns if the installed version supports them **[verify]**, so `search_calls` can filter before ranking.
- `search_calls` runs a KNN query (`WHERE embedding MATCH :q AND k = 30`) beside the FTS5 query and merges both lists with reciprocal rank fusion in Dart, as in FINAL_PLAN section 5.3.
- Foreign-key cascades don't reach virtual tables. An `AFTER DELETE` trigger on `passage`, `person` and `note_section` deletes the matching `vec0` row, the same way the FTS5 rows are cleared. Deleting a Person must leave no vectors behind.
- Vectors are written in the same transaction as the digest, with the `ingest_rev` check, so a late embedding can't bring back a deleted Person.
- **Loading:** the `sqlite3` package can load an extension from a library (`SqliteExtension.inLibrary(..., 'sqlite3_vec_init')`). A loadable extension calls SQLite through the API table it is given, so it should run on top of sqlite3mc **[verify on device]**.
- **Packaging:** either ship `sqlite-vec` as a prebuilt Android library or compile its single C file with our build hooks.

## Considered options

- **float32 BLOBs, scanned in Dart.** Simplest, and fine for demo data, but memory grows without limit. Kept as the fallback.
- **libSQL (Turso's SQLite fork, native vectors and a DiskANN index).** Better at very large scale, but it replaces our SQLite build and its Android encryption support is unproven.
- **ObjectBox (an on-device vector database with HNSW).** A second database next to SQLite, which doubles the deletion and consistency work.
- **Pinecone, Qdrant or pgvector.** Rejected by ADR-0006: memory would leave the phone, and we have no backend.

## Consequences

- **Dec 16 morning go or no-go**, in the same database risk test as `PRAGMA cipher_version` and FTS5: open an encrypted `callsathi.db`, load `sqlite-vec`, create a `vec0` table, insert 1,000 random 768-d vectors, run a KNN query, close, reopen with the key and query again. If any step fails, use the BLOB fallback for Round 2. `search_calls` is the only code that touches vectors, so switching later changes one file.
- Vector search stops depending on RAM. Memory scales to hundreds of thousands of Passages without loading them all.
- Switching to `int8[768]` later costs one migration that re-quantises stored vectors. Speech-to-text and the digest never re-run.
- A version or ABI mismatch between `sqlite-vec` and sqlite3mc is a new build risk. Pin both versions in `pubspec.lock` and the build config.
- `sqlite-vec` still compares every row; it has no approximate index. Past roughly a million vectors, revisit libSQL or ObjectBox.

## Amendment, Dec 14 2026: the spike, and a fallback that is a switch

This amendment replaces the go or no-go test under Consequences with the fuller test below, and makes the fallback cheap to take at any point, including on demo day.

**The BLOB column is the source of truth; `vec0` is a derived index.** Every embedding is written as a normalised float32 BLOB on its owner row (`passage.embedding`, `person.profile_vec`, `note_section.embedding`), in the same transaction as the digest. When `sqlite-vec` is loaded, the same transaction also writes the `vec0` row. `vec0` can be rebuilt from the BLOBs at any time: `INSERT INTO passage_vec(rowid, embedding) SELECT id, embedding FROM passage WHERE embedding IS NOT NULL`. This doubles vector storage (about 6 KB per Passage). That's fine for the hackathon. Drop the BLOB copy once `sqlite-vec` has proven itself.

**One port, two adapters.** `search_calls` talks to a `VectorIndex` port: `knn(kind, query, k, {candidateIds})` returning `(id, score)` pairs, plus `rebuild(kind)`.
- `SqliteVecIndex`: KNN in C through `vec0`.
- `BlobScanIndex`: dot products over the BLOBs in Dart. With candidate ids from the SQL filter, it reads only those rows. Without them, it keeps one `Float32List` per kind in memory. It reloads when a cheap `count(*), max(id)` check changes, and runs in `Isolate.run` above 10,000 vectors. It is tested to 20,000 Passages (about 60 MB). Beyond that, it scans the last 12 months only.

Both adapters return exact results, so one shared contract test checks that they return the same ids for the same data.

**Choosing at startup.** The app loads `sqlite-vec` and runs `SELECT vec_version()`. If either step throws, or `--dart-define=VECTOR_INDEX=blob` is set, it uses `BlobScanIndex`, logs why, and shows the active index on the Debug screen. If `vec0` is empty while BLOBs exist, it rebuilds the index before the first search.

**The Dec 16 spike** (Dev B, 2-hour time box, decided with the 1 pm go or no-go, on both test phones, in a **release** APK):
1. Open an encrypted `callsathi.db`. `PRAGMA cipher_version` returns a value, and an FTS5 table can be created.
2. Load `libsqlite_vec.so` from `jniLibs/arm64-v8a` through `SqliteExtension.inLibrary(..., 'sqlite3_vec_init')`. `SELECT vec_version()` returns a value.
3. Create `passage_vec` with `float[768] distance_metric=cosine`. Try a `person_id` metadata column and record whether it works.
4. Insert 5,000 random normalised vectors in one transaction, and record the time.
5. Run a KNN query with k = 30. The ids must exactly match a Dart brute-force scan of the same vectors. Record the time; the target is under 50 ms.
6. Delete an owner row. The trigger must remove its `vec0` row.
7. Close, reopen with the key, and query again. Opening with a wrong key must fail. A copy pulled with `adb` must not start with `SQLite format 3`, which shows the vectors are inside the encrypted file.

**Go:** every step passes on both phones. **No-go:** ship with `VECTOR_INDEX=blob` and move on; don't spend more than the time box. Retry `sqlite-vec` only after the Round 2 submission. Before the spike, on Dec 15 after submitting, Dev B prepares the arm64 `.so` (a prebuilt release asset if one exists **[verify]**, otherwise `sqlite-vec.c` compiled with the NDK) and runs steps 1–7 on the laptop with a Dart CLI against sqlite3mc. At the Final, hour 0 on the iQOO 16 checks that the Debug screen shows `sqlite-vec`.
