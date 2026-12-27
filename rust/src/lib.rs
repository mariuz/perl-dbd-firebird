//! A C ABI over rsfbclient's pure-Rust client, for DBD::FirebirdRust, which
//! calls it through FFI::Platypus. It has the calls that DBD::FirebirdCpp
//! makes of fb-cpp: attach with a DPB, transactions from a TPB, info calls,
//! statements with their descriptions, execute and fetch.
//!
//! The attachment and the statement are boxed and given to Perl as pointers.
//! An error is kept for the thread (fbr_error) and the call returns -1 or a
//! null pointer. Text goes as bytes both ways: the client's character set is
//! the attachment's on the server, and ISO-8859-1, one character for each
//! byte, in Rust. Parameters come, and rows go, in one buffer each: a byte
//! for each value that says whether it is NULL, then each value as a 32-bit
//! length and its bytes.

use std::cell::RefCell;
use std::ffi::{c_char, CStr, CString};
use std::ptr;
use std::sync::{Arc, Mutex, OnceLock};

use rsfbclient_core::{
    charset, ArrayId, BlobFetchMode, Charset, Column, Dialect, FbError, FirebirdClientDbOps, FirebirdClientSqlOps,
    FreeStmtOp, SqlType, StmtType, TrOp,
};
use rsfbclient_rust::{
    take_status_vector, DbHandle, InfoKind, RustFbClient, RustFbClientAttachmentConfig,
    RustServiceManager, TrHandle,
};

type StmtHandle = <RustFbClient as FirebirdClientSqlOps>::StmtHandle;

const SQL_TYPE_TIME: u32 = 560;
const SQL_TYPE_DATE: u32 = 570;
const SQL_BLOB: u32 = 520;
const SQL_TEXT: u32 = 452;
const SQL_VARYING: u32 = 448;
const SQL_BOOLEAN: u32 = 32764;
const SQL_NULL: u32 = 32766;

thread_local! {
    // SQLCODE, SQLSTATE and message, each NUL-terminated, and the status
    // vector of a server's error (as on the wire)
    static ERROR: RefCell<(i32, Vec<u8>, Vec<u8>, Vec<u8>)> =
        const { RefCell::new((0, Vec::new(), Vec::new(), Vec::new())) };
}

fn set_error(e: FbError) {
    let (code, state, msg, status) = match e {
        FbError::Sql { msg, code, diagnostics } => {
            (code, diagnostics.sql_state.unwrap_or_default(), msg, take_status_vector())
        }
        other => (-902, String::new(), other.to_string(), Vec::new()),
    };
    ERROR.with(|cell| {
        let mut m = msg.into_bytes();
        m.push(0);
        let mut s = state.into_bytes();
        s.push(0);
        *cell.borrow_mut() = (code, s, m, status);
    });
}

/// The status vector of the last error of this thread, when the server sent
/// one (XDR, as on the wire), through the pointers.
#[no_mangle]
pub extern "C" fn fbr_error_status(out: *mut *const u8, len: *mut usize) {
    ERROR.with(|cell| give(&cell.borrow().3, out, len))
}

fn fail<T>(msg: &str) -> Result<T, FbError> {
    Err(FbError::Other(msg.into()))
}

/// The release of DBD::Firebird this library was built for, when it is one of
/// the prebuilt ones ($DBD_FIREBIRD_RELEASE of the build), or an empty string.
/// Makefile.PL --rust-lib compares it: the calls below change with the Perl
/// side.
#[no_mangle]
pub extern "C" fn fbr_release() -> *const c_char {
    static RELEASE: OnceLock<CString> = OnceLock::new();
    RELEASE
        .get_or_init(|| CString::new(option_env!("DBD_FIREBIRD_RELEASE").unwrap_or("")).unwrap_or_default())
        .as_ptr()
}

/// The message of the last error of this thread, its SQLCODE and SQLSTATE.
#[no_mangle]
pub extern "C" fn fbr_error(code: *mut i32, state: *mut *const c_char) -> *const c_char {
    ERROR.with(|cell| {
        let e = cell.borrow();
        unsafe {
            if !code.is_null() {
                *code = e.0;
            }
            if !state.is_null() {
                *state = (if e.1.is_empty() { b"\0".as_ptr() } else { e.1.as_ptr() }) as *const c_char;
            }
        }
        (if e.2.is_empty() { b"\0".as_ptr() } else { e.2.as_ptr() }) as *const c_char
    })
}

fn status<T>(r: Result<T, FbError>, ok: impl FnOnce(T) -> i64) -> i64 {
    match r {
        Ok(v) => ok(v),
        Err(e) => {
            set_error(e);
            -1
        }
    }
}

fn boxed<T>(r: Result<T, FbError>) -> *mut T {
    match r {
        Ok(v) => Box::into_raw(Box::new(v)),
        Err(e) => {
            set_error(e);
            ptr::null_mut()
        }
    }
}

fn cstr(p: *const c_char) -> String {
    if p.is_null() {
        String::new()
    } else {
        unsafe { CStr::from_ptr(p) }.to_string_lossy().into_owned()
    }
}

fn bytes<'a>(p: *const u8, len: usize) -> &'a [u8] {
    if p.is_null() || len == 0 {
        &[]
    } else {
        unsafe { std::slice::from_raw_parts(p, len) }
    }
}

/// Bytes as the client's Rust text (a character for each byte), and back.
fn latin1(b: &[u8]) -> String {
    b.iter().map(|&c| c as char).collect()
}

fn push_latin1(out: &mut Vec<u8>, s: &str) {
    out.extend(s.chars().map(|c| c as u32 as u8));
}

fn unlatin1(s: &str) -> Vec<u8> {
    let mut v = Vec::with_capacity(s.len());
    push_latin1(&mut v, s);
    v
}

/// Give the bytes to Perl through the pointers.
fn give(buf: &[u8], out: *mut *const u8, len: *mut usize) {
    unsafe {
        *out = buf.as_ptr();
        *len = buf.len();
    }
}

// ---- the attachment ----

pub struct Conn {
    client: RustFbClient,
    db: DbHandle,
    tr: Option<TrHandle>,
    buf: Vec<u8>,
}

macro_rules! conn {
    ($p:expr, $err:expr) => {{
        if $p.is_null() {
            set_error(FbError::Other("Database disconnected".into()));
            return $err;
        }
        unsafe { &mut *$p }
    }};
}

impl Conn {
    fn tr(&mut self) -> Result<&mut TrHandle, FbError> {
        match self.tr.as_mut() {
            Some(tr) => Ok(tr),
            None => fail("no transaction is active"),
        }
    }
}

/// Attach to db on host:port (port 0: 3050), or create it (create != 0),
/// with these DPB items (without the version byte) after the client's own.
/// The character set is that of the attachment (empty: NONE).
#[no_mangle]
pub extern "C" fn fbr_attach(
    host: *const c_char,
    port: u16,
    db: *const c_char,
    user: *const c_char,
    pass: *const c_char,
    role: *const c_char,
    charset_name: *const c_char,
    dialect: i32,
    dpb: *const u8,
    dpb_len: usize,
    create: i32,
) -> *mut Conn {
    let role = cstr(role);
    let config = RustFbClientAttachmentConfig {
        host: cstr(host),
        port: if port == 0 { 3050 } else { port },
        db_name: cstr(db),
        user: cstr(user),
        pass: cstr(pass),
        role_name: if role.is_empty() { None } else { Some(role) },
    };
    let mut name = cstr(charset_name).to_uppercase();
    if name.is_empty() {
        name = "NONE".into();
    }
    // (once for each name the program uses)
    let on_firebird: &'static str = Box::leak(name.into_boxed_str());
    let charset = Charset { on_firebird, on_rust: charset::ISO_8859_1.on_rust };
    let dialect = if dialect == 1 { Dialect::D1 } else { Dialect::D3 };
    boxed((|| {
        let mut client = RustFbClient::new(charset);
        client.set_exact_zoned_times()?;
        client.set_exact_zoned_timestamps()?;
        let db = client.attach_database_dpb(&config, dialect, bytes(dpb, dpb_len), create != 0)?;
        Ok(Conn { client, db, tr: None, buf: Vec::new() })
    })())
}

/// The cancel packet of an attachment: it is sent while a call of the
/// attachment runs (from a signal handler of the program), so it holds a
/// clone of the socket, not the attachment.
pub struct Canceller(Arc<Mutex<Box<dyn Fn() -> Result<(), FbError> + Send>>>);

/// A canceller of the attachment, or NULL (protocol 11 and older have none:
/// see fbr_error).
#[no_mangle]
pub extern "C" fn fbr_canceller(conn: *mut Conn) -> *mut Canceller {
    let c = conn!(conn, ptr::null_mut());
    match c.client.statement_interrupt() {
        Ok(f) => Box::into_raw(Box::new(Canceller(Arc::new(Mutex::new(f))))),
        Err(e) => {
            set_error(e);
            ptr::null_mut()
        }
    }
}

/// Cancel what runs on the attachment (fb_cancel_raise). The packet goes from
/// a thread of its own: the caller may be a signal handler that interrupted a
/// write of the same socket, which holds its lock. 0, or -1 when no thread
/// could be started.
#[no_mangle]
pub extern "C" fn fbr_cancel(c: *const Canceller) -> i32 {
    if c.is_null() {
        return -1;
    }
    let f = unsafe { &*c }.0.clone();
    let sent = std::thread::Builder::new().name("fbr-cancel".into()).spawn(move || {
        if let Ok(f) = f.lock() {
            let _ = f();
        }
    });
    if sent.is_ok() { 0 } else { -1 }
}

#[no_mangle]
pub extern "C" fn fbr_canceller_free(c: *mut Canceller) {
    if !c.is_null() {
        drop(unsafe { Box::from_raw(c) });
    }
}

/// Detach (a transaction still open is rolled back) and free the attachment.
#[no_mangle]
pub extern "C" fn fbr_detach(conn: *mut Conn) -> i32 {
    if conn.is_null() {
        return 0;
    }
    let mut c = unsafe { Box::from_raw(conn) };
    if let Some(mut tr) = c.tr.take() {
        let _ = c.client.transaction_operation(&mut tr, TrOp::Rollback);
    }
    status(c.client.detach_database(&mut c.db), |_| 0) as i32
}

/// Drop the database; the attachment is freed when that worked.
#[no_mangle]
pub extern "C" fn fbr_drop(conn: *mut Conn) -> i32 {
    let c = conn!(conn, -1);
    match c.client.drop_database(&mut c.db) {
        Ok(()) => {
            drop(unsafe { Box::from_raw(conn) });
            0
        }
        Err(e) => {
            set_error(e);
            -1
        }
    }
}

/// The reply of a database (tr == 0) or transaction info call, through the
/// pointers.
#[no_mangle]
pub extern "C" fn fbr_info(
    conn: *mut Conn,
    tr: i32,
    items: *const u8,
    items_len: usize,
    size: u32,
    out: *mut *const u8,
    out_len: *mut usize,
) -> i32 {
    let c = conn!(conn, -1);
    let r = (|| {
        let (kind, handle) = if tr != 0 {
            (InfoKind::Transaction, c.tr()?.id())
        } else {
            (InfoKind::Database, c.db.id())
        };
        c.client.connection()?.info(kind, handle, bytes(items, items_len), size)
    })();
    match r {
        Ok(v) => {
            c.buf = v;
            give(&c.buf, out, out_len);
            0
        }
        Err(e) => {
            set_error(e);
            -1
        }
    }
}

// ---- events: Perl has the connection that they come on ----

/// The port of the server for the connection that it sends events on, or -1.
#[no_mangle]
pub extern "C" fn fbr_event_port(conn: *mut Conn) -> i32 {
    let c = conn!(conn, -1);
    status(c.client.connection().and_then(|w| w.event_port(&c.db)), |port| port as i64) as i32
}

/// Register for the events of an event block; what comes carries the id.
#[no_mangle]
pub extern "C" fn fbr_que_events(conn: *mut Conn, block: *const u8, len: usize, id: u32) -> i32 {
    let c = conn!(conn, -1);
    status(c.client.connection().and_then(|w| w.que_event_block(&c.db, bytes(block, len), id)), |_| 0) as i32
}

/// Cancel a registration.
#[no_mangle]
pub extern "C" fn fbr_cancel_events(conn: *mut Conn, id: u32) -> i32 {
    let c = conn!(conn, -1);
    status(c.client.connection().and_then(|w| w.cancel_event_id(&c.db, id)), |_| 0) as i32
}

// ---- BLOBs piece by piece: a handle is a number of the server's ----

/// Create a BLOB in the open transaction: its handle, and its id (8 bytes)
/// through the pointers; or -1.
#[no_mangle]
pub extern "C" fn fbr_blob_create(conn: *mut Conn, out: *mut *const u8, len: *mut usize) -> i64 {
    let c = conn!(conn, -1);
    let r = (|| {
        let tr = c.tr.as_mut().ok_or_else(|| FbError::from("no transaction is active"))?;
        c.client.connection()?.blob_create(tr)
    })();
    status(r, |(handle, id)| {
        c.buf = id.to_be_bytes().to_vec();
        give(&c.buf, out, len);
        handle as i64
    })
}

/// Open the BLOB with this id (8 bytes) in the open transaction: its handle,
/// or -1.
#[no_mangle]
pub extern "C" fn fbr_blob_open(conn: *mut Conn, id: *const u8, len: usize) -> i64 {
    let c = conn!(conn, -1);
    let r = (|| {
        let id = bytes(id, len).try_into().map_err(|_| FbError::from("not the id of a BLOB"))?;
        let tr = c.tr.as_mut().ok_or_else(|| FbError::from("no transaction is active"))?;
        c.client.connection()?.blob_open(tr, u64::from_be_bytes(id))
    })();
    status(r, |handle| handle as i64)
}

/// The next bytes of the BLOB through the pointers: 1 when they are the last
/// ones, 0 when not, or -1.
#[no_mangle]
pub extern "C" fn fbr_blob_get(conn: *mut Conn, handle: u32, out: *mut *const u8, len: *mut usize) -> i32 {
    let c = conn!(conn, -1);
    let r = c.client.connection().and_then(|w| w.blob_get(handle));
    status(r, |(data, end)| {
        c.buf.clear();
        c.buf.extend_from_slice(&data);
        give(&c.buf, out, len);
        end as i64
    }) as i32
}

/// Write to the BLOB.
#[no_mangle]
pub extern "C" fn fbr_blob_put(conn: *mut Conn, handle: u32, data: *const u8, len: usize) -> i32 {
    let c = conn!(conn, -1);
    status(c.client.connection().and_then(|w| w.blob_put(handle, bytes(data, len))), |_| 0) as i32
}

/// Close the BLOB, or drop it (cancel != 0).
#[no_mangle]
pub extern "C" fn fbr_blob_end(conn: *mut Conn, handle: u32, cancel: i32) -> i32 {
    let c = conn!(conn, -1);
    status(c.client.connection().and_then(|w| w.blob_end(handle, cancel != 0)), |_| 0) as i32
}

/// The reply of a BLOB info call, through the pointers.
#[no_mangle]
pub extern "C" fn fbr_blob_info(
    conn: *mut Conn,
    handle: u32,
    items: *const u8,
    items_len: usize,
    size: u32,
    out: *mut *const u8,
    out_len: *mut usize,
) -> i32 {
    let c = conn!(conn, -1);
    let r = c.client.connection().and_then(|w| w.info(InfoKind::Blob, handle, bytes(items, items_len), size));
    status(r, |v| {
        c.buf = v;
        give(&c.buf, out, out_len);
        0
    }) as i32
}

// ---- ARRAY columns: the elements of an array (an id: 8 bytes) that a slice
// description (SDL) names ----

/// The elements of an array, through the pointers: `count` ones, of `bytes`
/// in the server's memory. wire: the bytes of each on the wire, as which they
/// come; or 0: text, each a 32-bit length and its bytes.
#[no_mangle]
pub extern "C" fn fbr_slice_get(
    conn: *mut Conn,
    id: *const u8,
    id_len: usize,
    sdl: *const u8,
    sdl_len: usize,
    size: u32,
    count: u32,
    wire: u32,
    out: *mut *const u8,
    len: *mut usize,
) -> i32 {
    let c = conn!(conn, -1);
    let r = (|| {
        let id = bytes(id, id_len).try_into().map_err(|_| FbError::from("not the id of an array"))?;
        let tr = c.tr.as_mut().ok_or_else(|| FbError::from("no transaction is active"))?;
        c.client.connection()?.slice_get(
            tr,
            u64::from_be_bytes(id),
            bytes(sdl, sdl_len),
            size,
            count as usize,
            wire as usize,
        )
    })();
    status(r, |v| {
        c.buf = v;
        give(&c.buf, out, len);
        0
    }) as i32
}

/// Store a new array, of these elements (as on the wire; `size` bytes in the
/// server's memory): its id (8 bytes) through the pointers.
#[no_mangle]
pub extern "C" fn fbr_slice_put(
    conn: *mut Conn,
    sdl: *const u8,
    sdl_len: usize,
    size: u32,
    data: *const u8,
    data_len: usize,
    out: *mut *const u8,
    len: *mut usize,
) -> i32 {
    let c = conn!(conn, -1);
    let r = (|| {
        let tr = c.tr.as_mut().ok_or_else(|| FbError::from("no transaction is active"))?;
        c.client.connection()?.slice_put(tr, bytes(sdl, sdl_len), size, bytes(data, data_len))
    })();
    status(r, |id| {
        c.buf = id.to_be_bytes().to_vec();
        give(&c.buf, out, len);
        0
    }) as i32
}

// ---- the services API ----

pub struct Service {
    manager: RustServiceManager,
    buf: Vec<u8>,
}

macro_rules! service {
    ($p:expr) => {{
        if $p.is_null() {
            set_error(FbError::Other("service: not connected".into()));
            return -1;
        }
        unsafe { &mut *$p }
    }};
}

/// Attach to the service manager of host:port (port 0: 3050), with these
/// items of an SPB (without its version) after the user's name.
#[no_mangle]
pub extern "C" fn fbr_service_attach(
    host: *const c_char,
    port: u16,
    user: *const c_char,
    pass: *const c_char,
    spb: *const u8,
    len: usize,
) -> *mut Service {
    let port = if port == 0 { 3050 } else { port };
    let r = RustServiceManager::attach(&cstr(host), port, &cstr(user), &cstr(pass), bytes(spb, len));
    boxed(r.map(|manager| Service { manager, buf: Vec::new() }))
}

/// Detach from the service manager and free it.
#[no_mangle]
pub extern "C" fn fbr_service_detach(s: *mut Service) -> i32 {
    if s.is_null() {
        return 0;
    }
    let mut s = unsafe { Box::from_raw(s) };
    status(s.manager.detach(), |_| 0) as i32
}

/// Start an action: its code and its items.
#[no_mangle]
pub extern "C" fn fbr_service_start(s: *mut Service, spb: *const u8, len: usize) -> i32 {
    let s = service!(s);
    status(s.manager.start(bytes(spb, len)), |_| 0) as i32
}

/// The reply to the items asked for, of at most `size` bytes, with the items
/// sent, through the pointers.
#[no_mangle]
pub extern "C" fn fbr_service_query(
    s: *mut Service,
    send: *const u8,
    send_len: usize,
    items: *const u8,
    items_len: usize,
    size: u32,
    out: *mut *const u8,
    out_len: *mut usize,
) -> i32 {
    let s = service!(s);
    let r = s.manager.query_raw(bytes(send, send_len), bytes(items, items_len), size);
    status(r, |v| {
        s.buf = v;
        give(&s.buf, out, out_len);
        0
    }) as i32
}

/// Start a transaction with this TPB (empty: the server's default).
#[no_mangle]
pub extern "C" fn fbr_start(conn: *mut Conn, tpb: *const u8, len: usize) -> i32 {
    let c = conn!(conn, -1);
    if c.tr.is_some() {
        return 0;
    }
    let r = (|| {
        let conn = c.client.connection()?;
        conn.begin_transaction_tpb(&mut c.db, bytes(tpb, len))
    })();
    status(r, |tr| {
        c.tr = Some(tr);
        0
    }) as i32
}

/// End the transaction: commit (op 0), commit retaining (1), rollback (2)
/// or rollback retaining (3).
#[no_mangle]
pub extern "C" fn fbr_end(conn: *mut Conn, op: i32) -> i32 {
    let c = conn!(conn, -1);
    let Some(tr) = c.tr.as_mut() else { return 0 };
    let (op, retain) = match op {
        0 => (TrOp::Commit, false),
        1 => (TrOp::CommitRetaining, true),
        2 => (TrOp::Rollback, false),
        _ => (TrOp::RollbackRetaining, true),
    };
    status(c.client.transaction_operation(tr, op), |_| {
        if !retain {
            c.tr = None;
        }
        0
    }) as i32
}

/// The first phase of a two-phase commit.
#[no_mangle]
pub extern "C" fn fbr_prepare2(conn: *mut Conn) -> i32 {
    let c = conn!(conn, -1);
    let r = (|| {
        let tr = c.tr.as_mut().ok_or_else(|| FbError::from("no transaction is active"))?;
        c.client.connection()?.prepare_transaction(tr)
    })();
    status(r, |_| 0) as i32
}

// ---- statements ----

struct Desc {
    out: [i32; 5],
    name: Vec<u8>,
    relation: Vec<u8>,
    alias: Vec<u8>,
    owner: Vec<u8>,
}

pub struct Stmt {
    conn: *mut Conn,
    handle: StmtHandle,
    kind: StmtType,
    params: Vec<Desc>,
    cols: Vec<Desc>,
    pending: Option<Vec<Column>>,
    fetched: bool, // since the last execute
    blobs: BlobFetchMode,
    buf: Vec<u8>,
}

macro_rules! stmt {
    ($p:expr, $err:expr) => {{
        if $p.is_null() {
            set_error(FbError::Other("the statement is gone".into()));
            return $err;
        }
        let s = unsafe { &mut *$p };
        let c = unsafe { &mut *s.conn };
        (s, c)
    }};
}

/// Prepare in the open transaction.
#[no_mangle]
pub extern "C" fn fbr_prepare(conn: *mut Conn, sql: *const u8, len: usize, dialect: i32) -> *mut Stmt {
    let c = conn!(conn, ptr::null_mut());
    let sql = latin1(bytes(sql, len));
    let dialect = if dialect == 1 { Dialect::D1 } else { Dialect::D3 };
    boxed((|| {
        let tr = c.tr.as_mut().ok_or_else(|| FbError::from("no transaction is active"))?;
        let (kind, mut handle) = c.client.prepare_statement(&mut c.db, tr, dialect, &sql)?;
        let (params, cols) = c.client.statement_descriptors(&mut handle)?;
        if kind == StmtType::SelectForUpd {
            handle.set_fetch_batch(1); // (for WHERE CURRENT OF)
        }
        let num = |t: u32, st: i16, sc: i16, l: i16, n: bool| [t as i32, st as i32, sc as i32, l as i32, n as i32];
        let opt = |s: &Option<String>| s.as_deref().map(unlatin1).unwrap_or_default();
        Ok(Stmt {
            conn,
            handle,
            kind,
            params: params
                .iter()
                .map(|p| Desc {
                    out: num(p.sql_type, p.sub_type, p.scale, p.length, p.nullable),
                    name: Vec::new(),
                    relation: Vec::new(),
                    alias: Vec::new(),
                    owner: Vec::new(),
                })
                .collect(),
            cols: cols
                .iter()
                .map(|d| Desc {
                    out: num(d.sql_type, d.sub_type, d.scale, d.length, d.nullable),
                    name: opt(&d.field),
                    relation: opt(&d.relation),
                    alias: unlatin1(&d.name),
                    owner: opt(&d.owner),
                })
                .collect(),
            pending: None,
            fetched: false,
            blobs: BlobFetchMode::Eager,
            buf: Vec::new(),
        })
    })())
}

/// The statement's type (isc_info_sql_stmt_*), and its numbers of
/// parameters and columns.
#[no_mangle]
pub extern "C" fn fbr_stmt_type(s: *mut Stmt, params: *mut i32, cols: *mut i32) -> i32 {
    let (s, _) = stmt!(s, -1);
    unsafe {
        *params = s.params.len() as i32;
        *cols = s.cols.len() as i32;
    }
    s.kind as i32
}

/// A column (params == 0) or a parameter: type, subtype, scale, length and
/// nullable into out[0..5]; its field, relation, alias and owner names
/// (bytes) through the pointers, 4 pairs of address and length.
#[no_mangle]
pub extern "C" fn fbr_describe(
    s: *mut Stmt,
    params: i32,
    i: i32,
    out: *mut i32,
    names: *mut *const u8,
    lens: *mut usize,
) -> i32 {
    let (s, _) = stmt!(s, -1);
    let list = if params != 0 { &s.params } else { &s.cols };
    let Some(d) = list.get(i as usize) else { return -1 };
    let out = unsafe { std::slice::from_raw_parts_mut(out, 5) };
    out.copy_from_slice(&d.out);
    let names = unsafe { std::slice::from_raw_parts_mut(names, 4) };
    let lens = unsafe { std::slice::from_raw_parts_mut(lens, 4) };
    for (k, v) in [&d.name, &d.relation, &d.alias, &d.owner].into_iter().enumerate() {
        names[k] = v.as_ptr();
        lens[k] = v.len();
    }
    0
}

fn short() -> FbError {
    FbError::Other("short parameter buffer".into())
}

/// The values of the buffer of parameters, for the parameters' types: text
/// that the server converts, BLOBs and BOOLEAN as they are.
fn read_params(s: &Stmt, buf: &[u8]) -> Result<Vec<SqlType>, FbError> {
    let n = s.params.len();
    if buf.len() < n {
        return Err(short());
    }
    let (nulls, mut rest) = buf.split_at(n);
    let mut out = Vec::with_capacity(n);
    for (i, p) in s.params.iter().enumerate() {
        if rest.len() < 4 {
            return Err(short());
        }
        let len = u32::from_le_bytes(rest[..4].try_into().unwrap()) as usize;
        if rest.len() < 4 + len {
            return Err(short());
        }
        let v = &rest[4..4 + len];
        rest = &rest[4 + len..];
        if nulls[i] != 0 {
            // 1: NULL; 2: the id of an array, or of a BLOB (which goes the
            // same way)
            out.push(match (nulls[i], v.try_into()) {
                (2, Ok(id)) => SqlType::Array(ArrayId::from_u64(u64::from_be_bytes(id))),
                _ => SqlType::Null,
            });
            continue;
        }
        let t = p.out[0] as u32;
        out.push(match t {
            // (as bytes: rsfbclient writes the UTF-8 of a TextBlob)
            SQL_BLOB => SqlType::Binary(v.to_vec()),
            SQL_BOOLEAN => SqlType::Boolean(!v.is_empty() && v != b"0"),
            _ => SqlType::Text(latin1(v)),
        });
    }
    Ok(out)
}

/// Execute with the parameters of the buffer. A statement with one row of
/// output (EXECUTE PROCEDURE, RETURNING) keeps it for fbr_fetch, unless
/// cursor != 0 (a SELECT, or a RETURNING of several rows).
#[no_mangle]
pub extern "C" fn fbr_execute(s: *mut Stmt, buf: *const u8, len: usize, cursor: i32) -> i32 {
    let (s, c) = stmt!(s, -1);
    let r = (|| {
        let params = read_params(s, bytes(buf, len))?;
        s.pending = None;
        s.fetched = false;
        // (each execute gives the statement the mode of the client)
        if let Some(blobs) = c.client.blob_ops() {
            blobs.set_fetch_mode(s.blobs);
        }
        let tr = c.tr.as_mut().ok_or_else(|| FbError::from("no transaction is active"))?;
        if cursor == 0 && !s.cols.is_empty() {
            s.pending = Some(c.client.execute2(&mut c.db, tr, &mut s.handle, params)?);
        } else {
            c.client.execute_cursor(&mut c.db, tr, &mut s.handle, params)?;
        }
        Ok(())
    })();
    status(r, |_| 0) as i32
}

// ---- batches ----

const BATCH_TEXT: usize = 255; // bytes of a value converted from text
const BATCH_BUFFER: u32 = 16 << 20; // the server's buffer for a batch
const BATCH_FLUSH: usize = 8 << 20; // execute when there is this much
const BATCH_ERRORS: u32 = 256; // errors with a message (the most there can be)

/// How the rows of a batch look, the same for all: their BLR, the length of
/// one in the server's memory, and the most bytes of each text (None: a
/// BOOLEAN).
struct Layout {
    blr: Vec<u8>,
    length: usize,
    most: Vec<Option<usize>>,
}

/// The parameters as text, which the server converts, as with execute.
fn batch_layout(params: &[Desc]) -> Layout {
    let mut blr = vec![5, 2, 4, 0]; // version5, begin, message 0
    blr.extend_from_slice(&(params.len() as u16 * 2).to_le_bytes());
    let (mut length, mut most) = (0, Vec::with_capacity(params.len()));
    for p in params {
        let t = p.out[0] as u32;
        if t == SQL_BOOLEAN {
            blr.push(23);
            length += 1;
            most.push(None);
        } else {
            let text = t == SQL_TEXT || t == SQL_VARYING;
            let n = if text {
                p.out[3] as u16 as usize
            } else if t == SQL_NULL {
                0
            } else {
                BATCH_TEXT
            };
            // not the length of the column: a server before 6.0 checks a
            // value that it need not convert in the first row of a batch
            // only, and stores longer or malformed ones of the other rows
            let size = n + (t == SQL_VARYING || n == 0) as usize;
            blr.push(38); // varying2, its character set (0: NONE)
            blr.extend_from_slice(&(if text { p.out[1] as u16 } else { 0 }).to_le_bytes());
            blr.extend_from_slice(&(size as u16).to_le_bytes());
            length += length % 2 + 2 + size;
            most.push(Some(n));
        }
        blr.extend_from_slice(&[7, 0]); // the NULL indicator
        length += length % 2 + 2;
    }
    blr.extend_from_slice(&[255, 76]); // end, eoc
    Layout { blr, length, most }
}

/// The next row of the buffer (as read_params takes one) onto the messages:
/// the bits of the NULLs, then the values. False, and nothing, when a value
/// is too long for a batch.
fn batch_row(rest: &mut &[u8], params: &[Desc], layout: &Layout, out: &mut Vec<u8>) -> Result<bool, FbError> {
    let n = params.len();
    if rest.len() < n {
        return Err(short());
    }
    let (nulls, tail) = rest.split_at(n);
    *rest = tail;
    let at = out.len();
    out.resize(at + n.div_ceil(32) * 4, 0);
    let mut fits = true;
    for i in 0..n {
        if rest.len() < 4 {
            return Err(short());
        }
        let len = u32::from_le_bytes(rest[..4].try_into().unwrap()) as usize;
        if rest.len() - 4 < len {
            return Err(short());
        }
        let mut v = &rest[4..4 + len];
        *rest = &rest[4 + len..];
        if nulls[i] != 0 {
            out[at + i / 8] |= 1 << (i % 8);
            continue;
        }
        let Some(most) = layout.most[i] else {
            out.extend_from_slice(&[(!v.is_empty() && v != b"0") as u8, 0, 0, 0]);
            continue;
        };
        if params[i].out[0] as u32 == SQL_NULL {
            v = &[]; // ("? IS NULL": only the indicator counts)
        }
        fits &= v.len() <= most;
        out.extend_from_slice(&(v.len() as u32).to_be_bytes());
        out.extend_from_slice(v);
        out.resize(out.len() + v.len().wrapping_neg() % 4, 0);
    }
    if !fits {
        out.truncate(at);
    }
    Ok(fits)
}

/// The version of the attachment's wire protocol (16, Firebird 4.0, and
/// later have batches).
#[no_mangle]
pub extern "C" fn fbr_protocol(conn: *mut Conn) -> i32 {
    let c = conn!(conn, -1);
    status(c.client.connection().map(|w| w.protocol()), |v| v as i64) as i32
}

/// Execute the statement for each of count rows, one after the other in the
/// buffer, each as fbr_execute takes its parameters, in batches. Through the
/// pointers, for each row: the rows it changed (32 bits; -1: it failed, -2:
/// the number is not known), and the length (32 bits) and bytes of the status
/// vector of its error. A row that failed without one is to be executed
/// alone: it is not in the table, and that gives its error, if it has one.
///
/// A batch runs in a savepoint: a server before 6.0 fails the whole batch on
/// a conversion error (after applying the rows before it); then the savepoint
/// is rolled back and the rows are left to run alone.
#[no_mangle]
pub extern "C" fn fbr_batch(
    s: *mut Stmt,
    buf: *const u8,
    len: usize,
    count: u32,
    dialect: i32,
    out: *mut *const u8,
    out_len: *mut usize,
) -> i32 {
    let (s, c) = stmt!(s, -1);
    let dialect = if dialect == 1 { Dialect::D1 } else { Dialect::D3 };
    let r = (|| {
        let layout = batch_layout(&s.params);
        let mut options = vec![1]; // version 1
        for (tag, value) in [(1, 1), (2, 1), (3, BATCH_BUFFER), (5, BATCH_ERRORS)] {
            // go on after an error, count the rows, the buffer, the messages
            options.push(tag);
            options.extend_from_slice(&4u32.to_le_bytes());
            options.extend_from_slice(&value.to_le_bytes());
        }
        let most = (BATCH_FLUSH / layout.length.next_multiple_of(8)).max(1);
        let tr = c.tr.as_mut().ok_or_else(|| FbError::from("no transaction is active"))?;
        let wire = c.client.connection()?;
        let mut results: Vec<(i32, Vec<u8>)> = vec![(-1, Vec::new()); count as usize];
        let mut rest = bytes(buf, len);
        let mut messages = Vec::new();
        let mut rows = Vec::new(); // the numbers of those in the messages
        for k in 0..count as usize {
            if batch_row(&mut rest, &s.params, &layout, &mut messages)? {
                rows.push(k);
            }
            if rows.is_empty() || rows.len() < most && k + 1 < count as usize {
                continue;
            }
            let created = wire.batch_create(
                tr,
                &mut s.handle,
                &layout.blr,
                layout.length as u32,
                &options,
                dialect,
                "SAVEPOINT DBD_FB_BATCH",
            )?;
            let done = if created {
                wire.batch_execute(tr, &mut s.handle, rows.len() as u32, &messages).ok()
            } else {
                None
            };
            match done {
                Some(done) => {
                    for (&k, &n) in rows.iter().zip(&done.changed) {
                        results[k].0 = n;
                    }
                    for (row, status) in done.errors {
                        if let Some(&k) = rows.get(row as usize) {
                            results[k].1 = status;
                        }
                    }
                    wire.exec_immediate(tr, dialect, "RELEASE SAVEPOINT DBD_FB_BATCH ONLY")?;
                }
                None => wire.exec_immediate(tr, dialect, "ROLLBACK TO SAVEPOINT DBD_FB_BATCH")?,
            }
            rows.clear();
            messages.clear();
        }
        Ok(results)
    })();
    match r {
        Ok(results) => {
            s.buf.clear();
            for (n, status) in results {
                s.buf.extend_from_slice(&n.to_le_bytes());
                s.buf.extend_from_slice(&(status.len() as u32).to_le_bytes());
                s.buf.extend_from_slice(&status);
            }
            give(&s.buf, out, out_len);
            0
        }
        Err(e) => {
            set_error(e);
            -1
        }
    }
}

/// The rows the last execute changed, or for a SELECT fetched (dml != 0:
/// the rows that a SELECT changed, a RETURNING of several rows).
#[no_mangle]
pub extern "C" fn fbr_affected(s: *mut Stmt, dml: i32) -> i64 {
    let (s, c) = stmt!(s, -1);
    let r = c.client.connection().and_then(|conn| conn.info(InfoKind::Sql, s.handle.id(), &[23, 1], 64));
    let buf = match r {
        Ok(b) => b,
        Err(e) => {
            set_error(e);
            return -1;
        }
    };
    let select = dml == 0 && matches!(s.kind, StmtType::Select | StmtType::SelectForUpd);
    let mut n = 0i64;
    if buf.len() >= 3 && buf[0] == 23 {
        let end = (3 + (buf[1] as usize | (buf[2] as usize) << 8)).min(buf.len());
        let mut p = 3;
        while p + 3 <= end && buf[p] != 1 {
            let (item, len) = (buf[p], buf[p + 1] as usize | (buf[p + 2] as usize) << 8);
            if p + 3 + len > end {
                break;
            }
            let mut v = 0i64;
            for (k, b) in buf[p + 3..p + 3 + len].iter().take(4).enumerate() {
                v |= (*b as i64) << (8 * k);
            }
            if if select { item == 13 } else { (14..=16).contains(&item) } {
                n += v;
            }
            p += 3 + len;
        }
    }
    n
}

/// NUMERIC(p, s) as the XS driver gives it: the digits with all s decimals.
fn numeric(v: i128, scale: i8) -> String {
    if scale >= 0 {
        return format!("{v}{}", "0".repeat(scale as usize));
    }
    let d = (-scale) as usize;
    let digits = format!("{:0w$}", v.unsigned_abs(), w = d + 1);
    let (int, frac) = digits.split_at(digits.len() - d);
    format!("{}{int}.{frac}", if v < 0 { "-" } else { "" })
}

/// A value as Perl takes it: the bytes of text and BLOBs; numbers as text;
/// a date as its days, a time as its ticks, a timestamp as both, a value
/// with a time zone as days, ticks (in UTC), zone and offset; an array as its
/// id (8 bytes).
fn push_value(out: &mut Vec<u8>, d: &Desc, v: &SqlType) {
    let mut text = |s: String| out.extend_from_slice(s.as_bytes());
    match v {
        SqlType::Text(t) | SqlType::TextBlob(t) => push_latin1(out, t),
        SqlType::Binary(b) | SqlType::Octets(b) => out.extend_from_slice(b),
        SqlType::BlobRef(b) => out.extend_from_slice(&b.id().to_be_bytes()),
        SqlType::Array(id) => out.extend_from_slice(&id.as_u64().to_be_bytes()),
        SqlType::Integer(i) => text(i.to_string()),
        SqlType::Int128(i) => text(i.to_string()),
        SqlType::Decimal(x) => text(numeric(x.coefficient(), x.scale())),
        SqlType::Floating(f) => text(format!("{f:e}")),
        SqlType::Boolean(b) => out.push(if *b { b'1' } else { b'0' }),
        SqlType::Timestamp(ts) => match d.out[0] as u32 {
            SQL_TYPE_DATE => text(ts.date.to_string()),
            SQL_TYPE_TIME => text(ts.time.to_string()),
            _ => text(format!("{} {}", ts.date, ts.time)),
        },
        // (the zone as DBD::FirebirdCpp has it: Perl makes the offset of it)
        SqlType::ZonedTime(z) => text(format!("0 {} {}", z.utc_time, z.zone_id)),
        SqlType::ZonedTimestamp(z) => text(format!("{} {} {}", z.utc_date, z.utc_time, z.zone_id)),
        other => text(format!("{other:?}")),
    }
}

/// The next row into the statement's buffer, its address and length
/// through the pointers: 1, 0 at the end, or -1.
#[no_mangle]
pub extern "C" fn fbr_fetch(s: *mut Stmt, row: *mut *const u8, len: *mut usize) -> i32 {
    let (s, c) = stmt!(s, -1);
    s.fetched = true;
    let next = match s.pending.take() {
        Some(r) => Ok(Some(r)),
        None if !s.cols.is_empty() && matches!(s.kind, StmtType::Select | StmtType::SelectForUpd) => {
            match c.tr.as_mut() {
                Some(tr) => c.client.fetch(&mut c.db, tr, &mut s.handle),
                None => Ok(None),
            }
        }
        None => Ok(None),
    };
    give_row(s, next, row, len)
}

/// A row for Perl, in the statement's buffer: 1; 0 when there is none, -1
/// on an error.
fn give_row(
    s: &mut Stmt,
    next: Result<Option<Vec<Column>>, FbError>,
    row: *mut *const u8,
    len: *mut usize,
) -> i32 {
    match next {
        Ok(Some(values)) => {
            let n = s.cols.len();
            s.buf.clear();
            s.buf.resize(n, 0);
            for (i, v) in values.iter().enumerate().take(n) {
                let at = s.buf.len();
                s.buf.extend_from_slice(&[0; 4]);
                if matches!(v.value, SqlType::Null) {
                    s.buf[i] = 1;
                    continue;
                }
                push_value(&mut s.buf, &s.cols[i], &v.value);
                let l = (s.buf.len() - at - 4) as u32;
                s.buf[at..at + 4].copy_from_slice(&l.to_le_bytes());
            }
            give(&s.buf, row, len);
            1
        }
        Ok(None) => 0,
        Err(e) => {
            set_error(e);
            -1
        }
    }
}

/// Open the cursor of each execute as a scrollable one (Firebird 5.0).
#[no_mangle]
pub extern "C" fn fbr_set_scrollable(s: *mut Stmt) -> i32 {
    let (s, _c) = stmt!(s, -1);
    s.handle.set_scrollable(true);
    0
}

/// Fetch the BLOBs as their ids (8 bytes), or (on == 0) their contents: for
/// the next execute, or (open != 0) for the rows of the cursor that is open.
/// 1, or 0 when it is too late for that: rows were fetched, and more of them
/// than Perl has seen.
#[no_mangle]
pub extern "C" fn fbr_set_blob_ids(s: *mut Stmt, on: i32, open: i32) -> i32 {
    let (s, _c) = stmt!(s, -1);
    if open != 0 && s.fetched {
        return 0;
    }
    s.blobs = if on != 0 { BlobFetchMode::Deferred } else { BlobFetchMode::Eager };
    s.handle.set_blob_fetch(s.blobs); // (for the cursor that is open)
    1
}

/// Move the scrollable cursor and fetch the row there: op 0 next, 1 prior,
/// 2 first, 3 last, 4 absolute or 5 relative to n. As fbr_fetch.
#[no_mangle]
pub extern "C" fn fbr_fetch_scroll(
    s: *mut Stmt,
    op: u32,
    n: i32,
    row: *mut *const u8,
    len: *mut usize,
) -> i32 {
    let (s, c) = stmt!(s, -1);
    s.fetched = true;
    let next = match c.tr.as_mut() {
        Some(tr) => c.client.connection().and_then(|w| w.fetch_scroll(tr, &mut s.handle, op, n)),
        None => Err(FbError::Other("no transaction".into())),
    };
    give_row(s, next, row, len)
}

/// Close the cursor (the statement stays prepared).
#[no_mangle]
pub extern "C" fn fbr_close(s: *mut Stmt) -> i32 {
    let (s, c) = stmt!(s, -1);
    s.pending = None;
    status(c.client.free_statement(&mut s.handle, FreeStmtOp::Close), |_| 0) as i32
}

/// Free the statement (alive != 0: its attachment is still there).
#[no_mangle]
pub extern "C" fn fbr_free(s: *mut Stmt, alive: i32) {
    if s.is_null() {
        return;
    }
    let mut s = unsafe { Box::from_raw(s) };
    if alive != 0 {
        let c = unsafe { &mut *s.conn };
        let _ = c.client.free_statement(&mut s.handle, FreeStmtOp::Drop);
    }
}

/// The reply of a statement info call, through the pointers.
#[no_mangle]
pub extern "C" fn fbr_stmt_info(
    s: *mut Stmt,
    items: *const u8,
    items_len: usize,
    size: u32,
    out: *mut *const u8,
    out_len: *mut usize,
) -> i32 {
    let (s, c) = stmt!(s, -1);
    let r = c.client.connection().and_then(|conn| conn.info(InfoKind::Sql, s.handle.id(), bytes(items, items_len), size));
    match r {
        Ok(v) => {
            s.buf = v;
            give(&s.buf, out, out_len);
            0
        }
        Err(e) => {
            set_error(e);
            -1
        }
    }
}

/// The timeout of each execute, in milliseconds (0: none).
#[no_mangle]
pub extern "C" fn fbr_set_timeout(s: *mut Stmt, ms: u32) -> i32 {
    let (s, _) = stmt!(s, -1);
    s.handle.set_timeout(ms);
    0
}

/// Name the statement's cursor, for WHERE CURRENT OF.
#[no_mangle]
pub extern "C" fn fbr_set_cursor(s: *mut Stmt, name: *const u8, len: usize) -> i32 {
    let (s, c) = stmt!(s, -1);
    let name = latin1(bytes(name, len));
    let r = c.client.connection().and_then(|conn| conn.set_cursor_name(&s.handle, &name));
    status(r, |_| 0) as i32
}
