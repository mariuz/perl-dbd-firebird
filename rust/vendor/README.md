# rsfbclient-rust, vendored

A copy of the crate `rsfbclient-rust` 0.31.0 (the pure-Rust client of
[rsfbclient](https://github.com/fernandobatels/rsfbclient), by Luis Fernando
Batels and its contributors), under the MIT license (`LICENSE`), with the
changes DBD::FirebirdRust needs. `Cargo.toml` puts it in place of the crate
of crates.io (`[patch.crates-io]`); the other crates, `rsfbclient-core`
included, come from crates.io as `Cargo.lock` pins them.

- Version: 0.31.0 as on crates.io (tag v0.31.0, commit
  de607ffc6cebdaf1ca0b0c2729b235c35276eb72), without `Cargo.lock`,
  `Cargo.toml.orig` and `.cargo_vcs_info.json`; `LICENSE` is the one of the
  repository
- Each change is marked with a comment that has "(DBD::FirebirdRust)"

## The changes

They add to rsfbclient; they change nothing it did, but for the fixes.

- `src/ext.rs` (new): what the driver calls that the crate keeps to itself:
  the ids of the handles; attach and create with more DPB items; a
  transaction with a TPB of its own; database, transaction and statement
  info calls (`isc_info_*` items in, the raw answer out);
  `op_prepare` (two-phase commit); `op_set_cursor` (a cursor name);
  scrollable cursors (the cursor flag of execute, `op_fetch_scroll`);
  batches (`op_batch_create`, `op_batch_msg`, `op_batch_exec`,
  `op_batch_rls`, `op_batch_cs`) and the version of the protocol;
  the port of the connection of events, and event registrations as they are
  (an event block, an id), for a caller that reads that connection itself;
  BLOBs step by step (create, open, read, write, close or drop, and
  `op_info_blob`), and their ids in the rows of a statement;
  arrays with any slice description and of any size (`op_get_slice`,
  `op_put_slice`; the crate's own have at most 65536 elements and 4 MB);
  a statement timeout and a fetch batch size for each statement; the
  status vector of the last error, as the server sent it
- `src/wire.rs`: `attach`/`create` with extra DPB items, `execute`/`execute2`
  with a statement timeout (the protocol 16 field) and cursor flags (the
  protocol 18 field), and the raw status vector kept when it is parsed
- `src/client.rs`: the timeout, the batch size and the scrollable flag of a
  statement; the module
  `ext`; a read that a signal interrupted is read again (the events of
  DBD::FirebirdPP use SIGIO, and a program has signals of its own); the
  BLOBs that come with the rows are not used by a statement that was set to
  fetch their ids after it was executed
- `src/events.rs`: the same for the event channel
- `src/services.rs`: the reply of a query as it is, up to the size asked for
- `src/consts.rs`: `op_set_cursor` (69), `op_prepare2` (51), `op_info_blob` (43) and the
  `op_batch_*` codes (99 to 103)
- `src/lib.rs`: exports of `ext`
- Fix, `src/xsqlda.rs`: the text columns of a row are declared as
  `blr_varying2` with their character set (up to OCTETS), not `blr_varying`.
  Firebird 6.0 reads a length without a character set in characters of the
  connection's, so a CHAR(5) on a UTF8 connection had room for one
  character and its fetch failed with a string truncation
- Fix, `src/blr.rs`: a text parameter is declared as `blr_varying2` in the
  connection's character set (CS_dynamic), as the client library does, not
  as `blr_text`. A `blr_text` is a CHAR: Firebird 6.0 keeps bytes / 4
  characters of it on a UTF8 connection, so a value too long for its
  column was cut instead of refused
- Fix, `src/wire.rs`: the proof of the password that goes with an attach (a
  server with WireCrypt=Disabled) is made for the user's name in upper case,
  unless it is quoted, as the one of an encrypted login: a name in lower
  case was refused
- Fix, `src/client.rs`, `src/wire.rs`: a server with more than one plugin in
  its `AuthServer` goes on with the next one when it does not take a proof of
  the password, in the login (`op_cont_auth`) or, without wire encryption, in
  the reply to the attach. The client goes on too, so a wrong password is the
  server's login error, not "Connection rejected with code 92 (ContAuth)".
  After a refused proof it does not go on to `Legacy_Auth`
- Fix, `src/client.rs`, `src/wire.rs`: without wire encryption, when the
  server names another plugin than `Srp256` in its accept, the login goes on
  with the attach, which names that plugin. The client sent an `op_cont_auth`
  before the attach, which the server refuses ("unavailable database")

The changes could go to rsfbclient upstream.

## Updating

Replace `rsfbclient-rust` with the new version's crate (`cargo package` or
the one of `~/.cargo/registry`), put the changes back (search for
"(DBD::FirebirdRust)" in this copy), change the version in `../Cargo.toml`
and above, and run the tests with `DBD_FIREBIRD_TEST_RUST=1`.
