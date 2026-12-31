# Storage (`QPBX.Storage`)

**Purpose:** every media file (voicemail, recordings, faxes, prompts), encrypted
at rest. Each file gets its own random data key (AES-256-GCM); the data key is wrapped by the
master key (`QPBX.Core.Vault`, local key or AWS KMS) and kept in the file's header, so a table
stores only the file key. Plain audio exists only briefly in the temporary folder.

**Public API:** `put(area, binary)` → `{:ok, key}` (areas: voicemail, recordings, faxes,
prompts, brand (resellers' logos, through `QPBX.Notify.put_brand_logo/4`); key `area/yyyy/mm/uuid`); `put_as(key, binary)`, for a file that comes from another cell and keeps its key; `free_percent()` of the disk the files are on (`:no_disk` with S3); `get(key)` → `{:ok, binary}` (`{:error, :corrupt}` if the
file was changed, `{:error, :bad_key}` for a key that is not ours); `delete(key)`;
`decrypt_to_temp(key, extension)` → `{:ok, path}` (for FreeSWITCH to play) and `discard(path)`
(removes only files in the temporary folder); `temp_dir/0`; `move_to_s3/0` → `%{moved, failed}`
(this server's files copied to S3 and removed here once read back, one run at a time; until then `get` falls back to
the local copy; `QPBX.Release.files_to_s3/0` runs it). The data key is wrapped before the
file leaves the server, so an S3 store never holds a readable file.

**Backends:** `QPBX.Storage.Backend` behaviour (`write/2`, `read/1`, `delete/1`);
`QPBX.Storage.Local` (files under the configured root, written whole then renamed);
`QPBX.Storage.S3` (any S3-compatible store, one object per file under `<bucket>/<prefix>/`,
SigV4 through Req, HTTPS verified with `Core.TLS`, path or host style; a missing object reads as
`{:error, :enoent}`). A cell with more than one app server needs S3.
Config: `config :qpbx, QPBX.Storage, backend:, root:, temp_dir:, s3:` (production:
`QPBX_DATA_DIR`, default `/var/lib/qpbx`, `QPBX_MEDIA_TMP`, default `/run/qpbx-media`;
`QPBX_STORAGE=s3` with `QPBX_S3_ENDPOINT`, `_PORT`, `_BUCKET`, `_PREFIX`, `_REGION`,
`_URI_STYLE`, `_ACCESS_KEY`, `_SECRET_KEY`, `_CA_FILE`; Ansible `qpbx_storage_*`).

**File format:** `"QPS1"`, 2-byte length, wrapped data key (Cloak), 12-byte IV, 16-byte tag,
ciphertext; "QPS1" is the authenticated additional data.

**Events:** none.

**Gotchas:**
- `/run/qpbx-media` is tmpfs (`/run`), shared by the app and FreeSWITCH through the
  `qpbx-media` group (mode 2770, setgid); leftovers older than a day are removed by
  systemd-tmpfiles.
- Files are not deleted with their rows by the database: whoever deletes the rows deletes
  the files (see Telephony's `delete_mailbox/3`). Deleting a whole tenant leaves its files
  (no tenant deletion in the portal yet).
- Files are read whole into memory (voicemail is small); stream when recordings arrive.
