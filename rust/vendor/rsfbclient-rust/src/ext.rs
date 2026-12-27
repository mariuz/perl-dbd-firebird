//! Added for DBD::FirebirdRust, not in rsfbclient 0.31.0: an attachment with
//! more DPB items, a transaction from a raw TPB, the info calls of the
//! database, transaction and statement, the first phase of a two-phase
//! commit, cursor names, a statement timeout, the rows per fetch, scrollable
//! cursors and batches.

use super::*;
use std::cell::RefCell;

thread_local! {
    static STATUS: RefCell<Vec<u8>> = const { RefCell::new(Vec::new()) };
}

/// Keep the status vector of the last response of this thread (as on the
/// wire: XDR, ending with isc_arg_end).
pub(crate) fn set_status_vector(raw: &[u8]) {
    STATUS.with(|s| {
        let mut s = s.borrow_mut();
        s.clear();
        s.extend_from_slice(raw);
    });
}

/// The status vector of the last response of this thread that had one, as on
/// the wire; it is empty after this.
pub fn take_status_vector() -> Vec<u8> {
    STATUS.with(|s| std::mem::take(&mut *s.borrow_mut()))
}

/// What the rows of a batch did.
#[derive(Debug, Default)]
pub struct BatchResult {
    /// For each row the number of rows it changed, -1 when it failed, or -2
    /// when it ran and the number is not known.
    pub changed: Vec<i32>,
    /// The rows that failed, with their status vectors (as on the wire): the
    /// first ones, as many as the batch was created for.
    pub errors: Vec<(u32, Vec<u8>)>,
}

/// A response in a series: the error of the server is a value, so that the
/// next response is read too; an incomplete one is an error of the parse.
fn response_or_error(resp: &mut Bytes, op_code: u32) -> Result<Result<(), FbError>, FbError> {
    if op_code != WireOp::Response as u32 {
        return err_conn_rejected(op_code);
    }
    match parse_response(resp) {
        Ok(_) => Ok(Ok(())),
        Err(e @ FbError::Sql { .. }) => Ok(Err(e)),
        Err(e) => Err(e),
    }
}

/// `op_get_slice` or `op_put_slice` (then with the elements).
fn slice_request(op: WireOp, tr: u32, id: u64, sdl: &[u8], bytes: u32, elements: &[u8]) -> BytesMut {
    let mut req = BytesMut::with_capacity(40 + sdl.len() + elements.len());
    req.put_u32(op as u32);
    req.put_u32(tr);
    req.put_u64(id);
    req.put_u32(bytes);
    req.put_wire_bytes(sdl);
    req.put_u32(0); // (no parameters of the SDL)
    req.put_u32(if elements.is_empty() { 0 } else { bytes });
    req.put_slice(elements);
    req
}

/// What an info call asks about.
#[derive(Debug, Clone, Copy)]
pub enum InfoKind {
    Database,
    Transaction,
    Sql,
    Blob,
}

impl DbHandle {
    /// The handle's number on the wire.
    pub fn id(&self) -> u32 {
        self.0
    }
}

impl TrHandle {
    pub fn id(&self) -> u32 {
        self.0
    }
}

impl StmtHandleData {
    pub fn id(&self) -> u32 {
        self.handle.0
    }

    /// Timeout of each execute in milliseconds (protocol 16, Firebird 4.0,
    /// and later); 0: none.
    pub fn set_timeout(&mut self, ms: u32) {
        self.timeout_ms = ms;
    }

    /// Rows asked for in each op_fetch; 0: the default. A positioned UPDATE
    /// or DELETE (WHERE CURRENT OF) needs 1.
    pub fn set_fetch_batch(&mut self, rows: u32) {
        self.batch = rows;
    }

    /// Open the cursor of each execute as a scrollable one (protocol 18,
    /// Firebird 5.0): then a fetch takes one row, so that the cursor of the
    /// server is where the program is.
    pub fn set_scrollable(&mut self, on: bool) {
        self.scrollable = on;
        self.batch = if on { 1 } else { 0 };
    }

    /// How the next fetch gets the BLOBs. An execute sets it to the mode of
    /// the client (`FirebirdClientBlobOps::set_fetch_mode`).
    pub fn set_blob_fetch(&mut self, mode: BlobFetchMode) {
        self.blob_fetch = mode;
    }
}

impl FirebirdWireConnection {
    /// Move the scrollable cursor and fetch the row there: `op` 0 next,
    /// 1 prior, 2 first, 3 last, 4 absolute or 5 relative to `n`. None when
    /// there is no row there (the cursor stays open, and can move again).
    pub fn fetch_scroll(
        &mut self,
        tr_handle: &mut TrHandle,
        stmt_handle: &mut StmtHandleData,
        op: u32,
        n: i32,
    ) -> Result<Option<Vec<Column>>, FbError> {
        if op != 0 && self.version < ProtocolVersion::V18 {
            return Err(
                "Scrollable cursors are not supported by this server (they need Firebird 5.0)"
                    .into(),
            );
        }
        stmt_handle.prefetched.clear();
        stmt_handle.fetch_error = None;
        stmt_handle.cursor_eof = false;
        let mut req = BytesMut::with_capacity(32 + stmt_handle.blr.len());
        req.put_u32(if op == 0 { WireOp::Fetch as u32 } else { 112 }); // op_fetch_scroll
        req.put_u32(stmt_handle.handle.0);
        req.put_wire_bytes(&stmt_handle.blr);
        req.put_u32(0); // message number
        req.put_u32(1); // one row
        if op != 0 {
            req.put_u32(op); // fetch_next .. fetch_relative
            req.put_i32(n);
        }
        self.socket.write_all(&req)?;
        self.socket.flush()?;
        if stmt_handle.has_blob {
            self.read_batch_deferring_blobs(tr_handle, stmt_handle, 1)?;
        } else {
            self.read_batch_columns(stmt_handle, 1)?;
        }
        if let Some(row) = stmt_handle.prefetched.pop_front() {
            return Ok(Some(row));
        }
        match stmt_handle.fetch_error.take() {
            Some(error) => Err(error),
            None => Ok(None),
        }
    }

    /// Create a BLOB to write piece by piece: its handle and its id.
    pub fn blob_create(&mut self, tr_handle: &mut TrHandle) -> Result<(u32, u64), FbError> {
        let (handle, id) = self.create_blob(tr_handle)?;
        Ok((handle.0, id.0))
    }

    /// Open a BLOB to read piece by piece: its handle.
    pub fn blob_open(&mut self, tr_handle: &mut TrHandle, id: u64) -> Result<u32, FbError> {
        Ok(self.open_blob(tr_handle, BlobId(id))?.0)
    }

    /// The next bytes of a BLOB (at most 64 kB), and whether they are the
    /// last ones.
    pub fn blob_get(&mut self, handle: u32) -> Result<(Bytes, bool), FbError> {
        self.get_segment(BlobHandle(handle))
    }

    /// Add to a BLOB, in segments as long as they can be.
    pub fn blob_put(&mut self, handle: u32, data: &[u8]) -> Result<(), FbError> {
        for segment in data.chunks(65535) {
            self.socket.write_all(&put_segment(handle, segment))?;
            self.socket.flush()?;
            self.read_response()?;
        }
        Ok(())
    }

    /// Close a BLOB, or drop it (op_cancel_blob).
    pub fn blob_end(&mut self, handle: u32, cancel: bool) -> Result<(), FbError> {
        if !cancel {
            return self.close_blob(BlobHandle(handle));
        }
        let mut req = BytesMut::with_capacity(8);
        req.put_u32(WireOp::CancelBlob as u32);
        req.put_u32(handle);
        self.socket.write_all(&req)?;
        self.socket.flush()?;
        self.read_response()?;
        Ok(())
    }

    /// The `count` elements of an array, those that `sdl` (a slice
    /// description) names, which take `bytes` in the server's memory. With
    /// `wire` (not 0) each has so many bytes on the wire, and they come as
    /// they are; with 0 they are text (`blr_varying`): each comes as its
    /// length (32 bits, little-endian) and its bytes.
    pub fn slice_get(
        &mut self,
        tr_handle: &mut TrHandle,
        id: u64,
        sdl: &[u8],
        bytes: u32,
        count: usize,
        wire: usize,
    ) -> Result<Vec<u8>, FbError> {
        self.socket.write_all(&slice_request(WireOp::GetSlice, tr_handle.0, id, sdl, bytes, &[]))?;
        self.socket.flush()?;
        let (reported, encoded) = read_with(
            &mut self.socket,
            &mut self.buff,
            &mut self.pending,
            &mut self.lazy_count,
            |resp, lazy| {
                let op_code = skip_lazy_responses(resp, lazy)?;
                if op_code == WireOp::Response as u32 {
                    parse_response(resp)?; // (an error)
                }
                if op_code != WireOp::Slice as u32 {
                    return err_conn_rejected(op_code);
                }
                Ok((resp.get_u32()?, resp.get_u32()?))
            },
        )?;
        // The elements are read as they come: they can be many MB, which
        // read_with would parse again from the start with each packet.
        let result = if reported != bytes || encoded != bytes {
            Err("Unexpected length of an array".into())
        } else if wire > 0 {
            let mut out = Vec::new();
            self.read_bytes(count * wire, &mut out).map(|_| out)
        } else {
            self.read_texts(count, bytes as usize / count.max(1))
        };
        if result.is_err() {
            // What is left of the array would be taken for the next answer.
            let socket = match &self.socket {
                FbStream::Plain(socket, _) => socket,
                FbStream::Encrypted(stream) => stream.socket(),
            };
            let _ = socket.shutdown(std::net::Shutdown::Both);
            self.pending = Bytes::new();
        }
        result
    }

    /// Store a new array: its id. `elements` are those that `sdl` names, as
    /// they go on the wire; they take `bytes` in the server's memory.
    pub fn slice_put(
        &mut self,
        tr_handle: &mut TrHandle,
        sdl: &[u8],
        bytes: u32,
        elements: &[u8],
    ) -> Result<u64, FbError> {
        self.socket
            .write_all(&slice_request(WireOp::PutSlice, tr_handle.0, 0, sdl, bytes, elements))?;
        self.socket.flush()?;
        Ok(self.read_response()?.object_id)
    }

    /// `n` texts, of which each has at most `size` bytes with its length of 2.
    fn read_texts(&mut self, n: usize, size: usize) -> Result<Vec<u8>, FbError> {
        let mut out = Vec::new();
        for _ in 0..n {
            let at = out.len();
            self.read_bytes(4, &mut out)?;
            let len = u32::from_be_bytes([out[at], out[at + 1], out[at + 2], out[at + 3]]);
            if len as usize + 2 > size {
                return Err("Unexpected length of an array element".into());
            }
            out[at..].copy_from_slice(&len.to_le_bytes());
            let len = len as usize;
            self.read_bytes(len.next_multiple_of(4), &mut out)?;
            out.truncate(at + 4 + len); // (without the padding)
        }
        Ok(out)
    }

    /// The next `n` bytes that the server sent, added to `out`.
    fn read_bytes(&mut self, mut n: usize, out: &mut Vec<u8>) -> Result<(), FbError> {
        while n > 0 {
            if self.pending.is_empty() {
                let len = self.socket.read(&mut self.buff)?;
                if len == 0 {
                    return Err("Connection closed by the server".into());
                }
                self.pending = Bytes::copy_from_slice(&self.buff[..len]);
            }
            let part = self.pending.split_to(n.min(self.pending.len()));
            out.extend_from_slice(&part);
            n -= part.len();
        }
        Ok(())
    }

    /// The version of the wire protocol (13: Firebird 3.0, 16: 4.0 ...).
    pub fn protocol(&self) -> u16 {
        self.version.number()
    }

    /// Ask for the connection that the server sends events on: the port to
    /// connect to, on the same host (op_connect_request). The caller has that
    /// connection, where `wait_for_event` keeps its own.
    pub fn event_port(&mut self, db_handle: &DbHandle) -> Result<u16, FbError> {
        self.socket.write_all(&connect_request(db_handle.0))?;
        self.socket.flush()?;
        parse_aux_port(&self.read_response()?.data)
    }

    /// Have the server send one event, which carries `event_id`, when one of
    /// the names of the event block `epb` is posted more often than it says.
    pub fn que_event_block(
        &mut self,
        db_handle: &DbHandle,
        epb: &[u8],
        event_id: u32,
    ) -> Result<(), FbError> {
        self.socket.write_all(&que_events(db_handle.0, epb, event_id))?;
        self.socket.flush()?;
        self.read_response()?;
        Ok(())
    }

    /// The server forgets the registration `event_id`.
    pub fn cancel_event_id(&mut self, db_handle: &DbHandle, event_id: u32) -> Result<(), FbError> {
        self.socket.write_all(&cancel_events(db_handle.0, event_id))?;
        self.socket.flush()?;
        self.read_response()?;
        Ok(())
    }

    /// Create a batch for the statement, of rows that `blr` describes and
    /// that take `length` bytes in the server's memory, with the parameters
    /// `options` (protocol 16, Firebird 4.0, and later: an older server
    /// closes the connection). The server keeps its answer until it has
    /// another one to send, so `sql`, which sets a savepoint, goes along.
    /// False if the server refused the batch: then only `sql` has run.
    pub fn batch_create(
        &mut self,
        tr_handle: &mut TrHandle,
        stmt_handle: &mut StmtHandleData,
        blr: &[u8],
        length: u32,
        options: &[u8],
        dialect: Dialect,
        sql: &str,
    ) -> Result<bool, FbError> {
        if self.version < ProtocolVersion::V16 {
            return Err("Batches are not supported by this server (they need Firebird 4.0)".into());
        }
        let mut req = BytesMut::with_capacity(128 + blr.len());
        req.put_u32(WireOp::BatchCreate as u32);
        req.put_u32(stmt_handle.handle.0);
        req.put_wire_bytes(blr);
        req.put_u32(length);
        req.put_wire_bytes(options);
        req.put_slice(&exec_immediate(
            tr_handle.0,
            dialect as u32,
            sql,
            &self.charset,
            self.version,
        )?);
        self.socket.write_all(&req)?;
        self.socket.flush()?;
        let (created, ran) = read_with(
            &mut self.socket,
            &mut self.buff,
            &mut self.pending,
            &mut self.lazy_count,
            |resp, lazy_count| {
                let op_code = skip_lazy_responses(resp, lazy_count)?;
                let created = response_or_error(resp, op_code)?;
                let op_code = next_op_code(resp)?;
                Ok((created, response_or_error(resp, op_code)?))
            },
        )?;
        if ran.is_err() && created.is_ok() {
            self.batch_release(stmt_handle)?;
        }
        ran.map(|_| created.is_ok())
    }

    /// Execute the batch with `count` rows, each as op_execute has its
    /// values, and free it.
    pub fn batch_execute(
        &mut self,
        tr_handle: &mut TrHandle,
        stmt_handle: &mut StmtHandleData,
        count: u32,
        messages: &[u8],
    ) -> Result<BatchResult, FbError> {
        let mut req = BytesMut::with_capacity(24 + messages.len());
        req.put_u32(WireOp::BatchMsg as u32);
        req.put_u32(stmt_handle.handle.0);
        req.put_u32(count);
        req.put_slice(messages);
        req.put_u32(WireOp::BatchExec as u32);
        req.put_u32(stmt_handle.handle.0);
        req.put_u32(tr_handle.0);
        self.socket.write_all(&req)?;
        self.socket.flush()?;
        // (the error to report is the first one: its status vector is kept)
        let (error, result) = read_with(
            &mut self.socket,
            &mut self.buff,
            &mut self.pending,
            &mut self.lazy_count,
            |resp, lazy_count| {
                let op_code = skip_lazy_responses(resp, lazy_count)?;
                let added = response_or_error(resp, op_code)?;
                let mut error = added.err().map(|e| (e, take_status_vector()));
                let op_code = next_op_code(resp)?;
                if op_code != WireOp::BatchCs as u32 {
                    let ran = response_or_error(resp, op_code)?;
                    if let (None, Err(e)) = (&error, ran) {
                        error = Some((e, take_status_vector()));
                    }
                    return Ok((error, BatchResult::default()));
                }
                resp.get_u32()?; // statement
                resp.get_u32()?; // rows
                let updates = resp.get_u32()?;
                let with_status = resp.get_u32()?;
                let without = resp.get_u32()?;
                let mut result = BatchResult::default();
                for _ in 0..updates {
                    result.changed.push(resp.get_i32()?);
                }
                for _ in 0..with_status {
                    let row = resp.get_u32()?;
                    match parse_status_vector(resp) {
                        Ok(()) | Err(FbError::Sql { .. }) => {}
                        Err(e) => return Err(e),
                    }
                    result.errors.push((row, take_status_vector()));
                }
                for _ in 0..without {
                    resp.get_u32()?; // a row whose error is left out
                }
                Ok((error, result))
            },
        )?;
        self.batch_release(stmt_handle)?;
        match error {
            Some((e, status)) => {
                set_status_vector(&status);
                Err(e)
            }
            None => Ok(result),
        }
    }

    // (its response is read ahead of the next one, as with free_statement)
    fn batch_release(&mut self, stmt_handle: &StmtHandleData) -> Result<(), FbError> {
        let mut req = BytesMut::with_capacity(8);
        req.put_u32(WireOp::BatchRls as u32);
        req.put_u32(stmt_handle.handle.0);
        self.socket.write_all(&req)?;
        self.lazy_count += 1;
        Ok(())
    }

    /// Attach with these DPB items after the client's own (`extra` without
    /// the version byte).
    #[allow(clippy::too_many_arguments)]
    pub fn attach_database_dpb(
        &mut self,
        db_name: &str,
        user: &str,
        pass: &str,
        role_name: Option<&str>,
        dialect: Dialect,
        no_db_triggers: bool,
        extra: &[u8],
    ) -> Result<DbHandle, FbError> {
        self.socket.write_all(&attach_dpb(
            db_name,
            user,
            pass,
            self.version,
            self.charset.clone(),
            role_name,
            dialect,
            no_db_triggers,
            self.auth_plugin.as_ref(),
            &self.srp_key,
            extra,
        )?)?;
        self.socket.flush()?;
        Ok(DbHandle(self.read_attach_response(user, pass)?.handle))
    }

    /// Create a database with these DPB items (page size, character set ...).
    pub fn create_database_dpb(
        &mut self,
        db_name: &str,
        user: &str,
        pass: &str,
        role_name: Option<&str>,
        dialect: Dialect,
        extra: &[u8],
    ) -> Result<DbHandle, FbError> {
        self.socket.write_all(&create_dpb(
            db_name,
            user,
            pass,
            self.version,
            self.charset.clone(),
            None,
            role_name,
            dialect,
            self.auth_plugin.as_ref(),
            &self.srp_key,
            extra,
        )?)?;
        self.socket.flush()?;
        Ok(DbHandle(self.read_attach_response(user, pass)?.handle))
    }

    /// The raw reply of an info call (database, transaction or statement
    /// `handle`) for these items, in a buffer of `size` bytes.
    pub fn info(
        &mut self,
        kind: InfoKind,
        handle: u32,
        items: &[u8],
        size: u32,
    ) -> Result<Vec<u8>, FbError> {
        let op = match kind {
            InfoKind::Database => WireOp::InfoDatabase,
            InfoKind::Transaction => WireOp::InfoTransaction,
            InfoKind::Sql => WireOp::InfoSql,
            InfoKind::Blob => WireOp::InfoBlob,
        };
        self.socket.write_all(&info_request(op, handle, items, size))?;
        self.socket.flush()?;
        Ok(self.read_response()?.data.to_vec())
    }

    /// Start a transaction with this TPB (empty: the server's default).
    pub fn begin_transaction_tpb(
        &mut self,
        db_handle: &mut DbHandle,
        tpb: &[u8],
    ) -> Result<TrHandle, FbError> {
        self.begin_transaction_with_buffer(db_handle, tpb)
    }

    /// The first phase of a two-phase commit (op_prepare2).
    pub fn prepare_transaction(&mut self, tr_handle: &mut TrHandle) -> Result<(), FbError> {
        let mut req = BytesMut::with_capacity(16);
        req.put_u32(WireOp::Prepare2 as u32);
        req.put_u32(tr_handle.0);
        req.put_wire_bytes(&[]);
        self.socket.write_all(&req)?;
        self.socket.flush()?;
        self.read_response()?;
        Ok(())
    }

    /// Name the cursor of a statement, for WHERE CURRENT OF (op_set_cursor).
    pub fn set_cursor_name(
        &mut self,
        stmt_handle: &StmtHandleData,
        name: &str,
    ) -> Result<(), FbError> {
        let mut name = self.charset.encode(name)?.into_owned();
        name.push(0);
        let mut req = BytesMut::with_capacity(16 + name.len());
        req.put_u32(WireOp::SetCursor as u32);
        req.put_u32(stmt_handle.handle.0);
        req.put_wire_bytes(&name);
        req.put_u32(0); // cursor type
        self.socket.write_all(&req)?;
        self.socket.flush()?;
        self.read_response()?;
        Ok(())
    }
}

impl RustFbClient {
    /// The connection, once attached.
    pub fn connection(&mut self) -> Result<&mut FirebirdWireConnection, FbError> {
        self.conn.as_mut().ok_or_else(|| "Firebird is not attached".into())
    }

    /// Connect and attach with more DPB items (`create`: create the database).
    pub fn attach_database_dpb(
        &mut self,
        config: &RustFbClientAttachmentConfig,
        dialect: Dialect,
        extra: &[u8],
        create: bool,
    ) -> Result<DbHandle, FbError> {
        let role = config.role_name.as_deref();
        let mut conn = match self.conn.take() {
            Some(conn) => conn,
            None => FirebirdWireConnection::connect(
                &config.host,
                config.port,
                &config.db_name,
                &config.user,
                &config.pass,
                self.charset.clone(),
            )?,
        };
        let result = if create {
            conn.create_database_dpb(&config.db_name, &config.user, &config.pass, role, dialect, extra)
        } else {
            conn.attach_database_dpb(
                &config.db_name,
                &config.user,
                &config.pass,
                role,
                dialect,
                false,
                extra,
            )
        };
        self.conn.replace(conn);
        result
    }
}
