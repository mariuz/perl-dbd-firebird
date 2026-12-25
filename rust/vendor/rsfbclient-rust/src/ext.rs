//! Added for DBD::FirebirdRust, not in rsfbclient 0.31.0: an attachment with
//! more DPB items, a transaction from a raw TPB, the info calls of the
//! database, transaction and statement, the first phase of a two-phase
//! commit, cursor names, a statement timeout and the rows per fetch.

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

/// What an info call asks about.
#[derive(Debug, Clone, Copy)]
pub enum InfoKind {
    Database,
    Transaction,
    Sql,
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
        Ok(DbHandle(self.read_response()?.handle))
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
        Ok(DbHandle(self.read_response()?.handle))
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
