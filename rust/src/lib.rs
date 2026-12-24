//! A C ABI over rsfbclient's pure-Rust client, for DBD::FirebirdRust
//! (called from Perl through FFI::Platypus).
//!
//! The handles are boxed and given to Perl as pointers. An error is kept
//! for the thread (fbr_error) and the call returns a negative number or a
//! null pointer. Parameters come, and rows go, in one buffer each: a byte
//! per value that says whether it is NULL, then each value as a 32-bit
//! length and its bytes (text, as Perl gives and takes it).

use std::cell::RefCell;
use std::ffi::{c_char, CStr};
use std::ptr;

use rsfbclient_core::{
    charset, Dialect, FbError, FirebirdClientDbOps, FirebirdClientSqlOps, FreeStmtOp, SqlType,
    StmtType, TrDataAccessMode, TrIsolationLevel, TrLockResolution, TrOp, TrRecordVersion,
    TransactionConfiguration,
};
use rsfbclient_rust::{DbHandle, RustFbClient, RustFbClientAttachmentConfig, TrHandle};

type StmtHandle = <RustFbClient as FirebirdClientSqlOps>::StmtHandle;

const SQL_TYPE_TIME: u32 = 560;
const SQL_TYPE_DATE: u32 = 570;
const SQL_BLOB: u32 = 520;
const SQL_BOOLEAN: u32 = 32764;
const SQL_FLOAT: u32 = 482;

thread_local! {
    static ERROR: RefCell<(i32, Vec<u8>)> = const { RefCell::new((0, Vec::new())) };
}

fn set_error(e: FbError) {
    let (code, msg) = match e {
        FbError::Sql { msg, code, .. } => (code, msg),
        other => (-902, other.to_string()),
    };
    ERROR.with(|cell| {
        let mut m = msg.into_bytes();
        m.push(0);
        *cell.borrow_mut() = (code, m);
    });
}

/// The message of the last error of this thread (NUL-terminated), and its SQLCODE.
#[no_mangle]
pub extern "C" fn fbr_error(code: *mut i32) -> *const c_char {
    ERROR.with(|cell| {
        let e = cell.borrow();
        if !code.is_null() {
            unsafe { *code = e.0 };
        }
        if e.1.is_empty() {
            b"\0".as_ptr() as *const c_char
        } else {
            e.1.as_ptr() as *const c_char
        }
    })
}

pub struct Conn {
    client: RustFbClient,
    db: DbHandle,
    tr: Option<TrHandle>,
    dialect: Dialect,
}

impl Conn {
    /// Start a transaction when there is none.
    fn tr(&mut self) -> Result<(), FbError> {
        if self.tr.is_none() {
            let conf = TransactionConfiguration {
                data_access: TrDataAccessMode::ReadWrite,
                isolation: TrIsolationLevel::ReadCommited(TrRecordVersion::RecordVersion),
                lock_resolution: TrLockResolution::Wait(None),
            };
            self.tr = Some(self.client.begin_transaction(&mut self.db, conf)?);
        }
        Ok(())
    }
}

pub struct Col {
    sql_type: u32,
    sub_type: i16,
    scale: i16,
    length: i16,
    nullable: bool,
    name: Vec<u8>,
    relation: Vec<u8>,
}

pub struct Stmt {
    conn: *mut Conn,
    handle: StmtHandle,
    kind: StmtType,
    params: Vec<Col>,
    cols: Vec<Col>,
    open: bool,
    pending: Option<Vec<rsfbclient_core::Column>>,
    row: Vec<u8>,
}

fn cstr(p: *const c_char) -> String {
    if p.is_null() {
        String::new()
    } else {
        unsafe { CStr::from_ptr(p) }.to_string_lossy().into_owned()
    }
}

/// An error for a null handle (one that Perl freed, or never had).
fn null() -> i64 {
    set_error(FbError::Other("no such handle".into()));
    -1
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

/// Attach to db on host:port (port 0: 3050) in the pure-Rust client.
#[no_mangle]
pub extern "C" fn fbr_connect(
    host: *const c_char,
    port: u16,
    db: *const c_char,
    user: *const c_char,
    pass: *const c_char,
    role: *const c_char,
    dialect: i32,
    utf8: i32,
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
    let dialect = if dialect == 1 { Dialect::D1 } else { Dialect::D3 };
    // (the connection's character set is UTF8; utf8 is for the Perl side)
    let _ = utf8;
    let mut client = RustFbClient::new(charset::UTF_8);
    match client.attach_database(&config, dialect, false) {
        Ok(db) => Box::into_raw(Box::new(Conn { client, db, tr: None, dialect })),
        Err(e) => {
            set_error(e);
            ptr::null_mut()
        }
    }
}

#[no_mangle]
pub extern "C" fn fbr_disconnect(conn: *mut Conn) -> i32 {
    if conn.is_null() {
        return 0;
    }
    let mut c = unsafe { Box::from_raw(conn) };
    if let Some(mut tr) = c.tr.take() {
        let _ = c.client.transaction_operation(&mut tr, TrOp::Rollback);
    }
    status(c.client.detach_database(&mut c.db), |_| 0) as i32
}

/// Commit (commit != 0) or roll back the transaction, if there is one.
#[no_mangle]
pub extern "C" fn fbr_end(conn: *mut Conn, commit: i32) -> i32 {
    if conn.is_null() {
        return null() as i32;
    }
    let c = unsafe { &mut *conn };
    let Some(mut tr) = c.tr.take() else { return 0 };
    let op = if commit != 0 { TrOp::Commit } else { TrOp::Rollback };
    status(c.client.transaction_operation(&mut tr, op), |_| 0) as i32
}

/// Whether a transaction is open.
#[no_mangle]
pub extern "C" fn fbr_in_tr(conn: *mut Conn) -> i32 {
    if conn.is_null() {
        return 0;
    }
    unsafe { &*conn }.tr.is_some() as i32
}

fn param(p: &rsfbclient_core::ParameterDesc) -> Col {
    Col {
        sql_type: p.sql_type,
        sub_type: p.sub_type,
        scale: p.scale,
        length: p.length,
        nullable: p.nullable,
        name: Vec::new(),
        relation: Vec::new(),
    }
}

fn column(d: &rsfbclient_core::ColumnDesc) -> Col {
    Col {
        sql_type: d.sql_type,
        sub_type: d.sub_type,
        scale: d.scale,
        length: d.length,
        nullable: d.nullable,
        name: d.name.as_bytes().to_vec(),
        relation: d.relation.clone().unwrap_or_default().into_bytes(),
    }
}

fn text<'a>(p: *const u8, len: usize) -> std::borrow::Cow<'a, str> {
    String::from_utf8_lossy(if len == 0 { &[] } else { unsafe { std::slice::from_raw_parts(p, len) } })
}

#[no_mangle]
pub extern "C" fn fbr_prepare(conn: *mut Conn, sql: *const u8, len: usize) -> *mut Stmt {
    if conn.is_null() {
        null();
        return ptr::null_mut();
    }
    let c = unsafe { &mut *conn };
    let sql = text(sql, len);
    let r = (|| {
        c.tr()?;
        let tr = c.tr.as_mut().unwrap();
        let (kind, mut handle) = c.client.prepare_statement(&mut c.db, tr, c.dialect, &sql)?;
        let (params, cols) = c.client.statement_descriptors(&mut handle)?;
        Ok::<_, FbError>(Stmt {
            conn,
            handle,
            kind,
            params: params.iter().map(param).collect(),
            cols: cols.iter().map(column).collect(),
            open: false,
            pending: None,
            row: Vec::new(),
        })
    })();
    match r {
        Ok(s) => Box::into_raw(Box::new(s)),
        Err(e) => {
            set_error(e);
            ptr::null_mut()
        }
    }
}

/// The statement's type (isc_info_sql_stmt_*), its numbers of parameters and columns.
#[no_mangle]
pub extern "C" fn fbr_stmt_info(s: *mut Stmt, params: *mut i32, cols: *mut i32) -> i32 {
    if s.is_null() {
        return null() as i32;
    }
    let s = unsafe { &*s };
    unsafe {
        *params = s.params.len() as i32;
        *cols = s.cols.len() as i32;
    }
    s.kind as i32
}

/// A column (params == 0) or a parameter: type, subtype, scale, length and
/// nullable into out[0..5]; its name and relation through the pointers.
#[no_mangle]
pub extern "C" fn fbr_describe(
    s: *mut Stmt,
    params: i32,
    i: i32,
    out: *mut i32,
    name: *mut *const u8,
    name_len: *mut usize,
    rel: *mut *const u8,
    rel_len: *mut usize,
) -> i32 {
    if s.is_null() {
        return null() as i32;
    }
    let s = unsafe { &*s };
    let list = if params != 0 { &s.params } else { &s.cols };
    let Some(c) = list.get(i as usize) else { return -1 };
    let out = unsafe { std::slice::from_raw_parts_mut(out, 5) };
    out[0] = c.sql_type as i32;
    out[1] = c.sub_type as i32;
    out[2] = c.scale as i32;
    out[3] = c.length as i32;
    out[4] = c.nullable as i32;
    unsafe {
        *name = c.name.as_ptr();
        *name_len = c.name.len();
        *rel = c.relation.as_ptr();
        *rel_len = c.relation.len();
    }
    0
}

fn short() -> FbError {
    FbError::Other("short parameter buffer".into())
}

/// The values of the buffer of parameters, as SqlType for the parameters' types.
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
            out.push(SqlType::Null);
            continue;
        }
        out.push(match p.sql_type {
            SQL_BLOB if p.sub_type == 1 => SqlType::TextBlob(String::from_utf8_lossy(v).into_owned()),
            SQL_BLOB => SqlType::Binary(v.to_vec()),
            SQL_BOOLEAN => SqlType::Boolean(!v.is_empty() && v != b"0"),
            _ => SqlType::Text(String::from_utf8_lossy(v).into_owned()),
        });
    }
    Ok(out)
}

/// Execute with the parameters of the buffer. A SELECT opens its cursor; a
/// statement with one row of output (EXECUTE PROCEDURE, RETURNING) keeps it
/// for fbr_fetch. Returns the rows changed (0 for a SELECT), or -1.
#[no_mangle]
pub extern "C" fn fbr_execute(s: *mut Stmt, buf: *const u8, len: usize) -> i64 {
    if s.is_null() {
        return null();
    }
    let s = unsafe { &mut *s };
    let c = unsafe { &mut *s.conn };
    let buf = if len == 0 { &[][..] } else { unsafe { std::slice::from_raw_parts(buf, len) } };
    let r = (|| {
        let params = read_params(s, buf)?;
        if s.open {
            c.client.free_statement(&mut s.handle, FreeStmtOp::Close)?;
            s.open = false;
        }
        s.pending = None;
        c.tr()?;
        let tr = c.tr.as_mut().unwrap();
        match s.kind {
            StmtType::Select | StmtType::SelectForUpd => {
                c.client.execute_cursor(&mut c.db, tr, &mut s.handle, params)?;
                s.open = true;
                Ok(0)
            }
            _ if !s.cols.is_empty() => {
                let row = c.client.execute2(&mut c.db, tr, &mut s.handle, params)?;
                s.pending = Some(row);
                Ok(1)
            }
            _ => Ok(c.client.execute(&mut c.db, tr, &mut s.handle, params)? as i64),
        }
    })();
    status(r, |n| n)
}

const DAYS_TO_1970: i64 = 40587; // from 1858-11-17

/// Year, month and day of a Firebird date (days from 1858-11-17).
fn civil(days: i32) -> (i64, u32, u32) {
    let z = days as i64 - DAYS_TO_1970 + 719468;
    let era = z.div_euclid(146097);
    let doe = z.rem_euclid(146097);
    let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let d = (doy - (153 * mp + 2) / 5 + 1) as u32;
    let m = if mp < 10 { mp + 3 } else { mp - 9 } as u32;
    let y = yoe + era * 400 + if m <= 2 { 1 } else { 0 };
    (y, m, d)
}

fn push_date(out: &mut Vec<u8>, days: i32) {
    let (y, m, d) = civil(days);
    out.extend_from_slice(format!("{y:04}-{m:02}-{d:02}").as_bytes());
}

fn push_time(out: &mut Vec<u8>, ticks: u32) {
    let s = ticks / 10000;
    out.extend_from_slice(
        format!("{:02}:{:02}:{:02}.{:04}", s / 3600, s / 60 % 60, s % 60, ticks % 10000).as_bytes(),
    );
}

fn push_offset(out: &mut Vec<u8>, minutes: i16) {
    let sign = if minutes < 0 { '-' } else { '+' };
    let m = minutes.unsigned_abs();
    out.extend_from_slice(format!(" {sign}{:02}:{:02}", m / 60, m % 60).as_bytes());
}

/// A value as Perl takes it: text, or the bytes of a binary BLOB.
fn push_value(out: &mut Vec<u8>, col: &Col, v: &SqlType) {
    match v {
        SqlType::Text(t) | SqlType::TextBlob(t) => out.extend_from_slice(t.as_bytes()),
        SqlType::Binary(b) | SqlType::Octets(b) => out.extend_from_slice(b),
        SqlType::Integer(i) => out.extend_from_slice(i.to_string().as_bytes()),
        SqlType::Int128(i) => out.extend_from_slice(i.to_string().as_bytes()),
        SqlType::Decimal(d) => out.extend_from_slice(d.to_string().as_bytes()),
        SqlType::Floating(f) => {
            let s = if col.sql_type == SQL_FLOAT { format!("{}", *f as f32) } else { format!("{f}") };
            let s = if s.len() > 17 { format!("{f:e}") } else { s };
            out.extend_from_slice(s.as_bytes())
        }
        SqlType::Boolean(b) => out.push(if *b { b'1' } else { b'0' }),
        SqlType::Timestamp(ts) => match col.sql_type {
            SQL_TYPE_DATE => push_date(out, ts.date),
            SQL_TYPE_TIME => push_time(out, ts.time),
            _ => {
                push_date(out, ts.date);
                out.push(b' ');
                push_time(out, ts.time);
            }
        },
        SqlType::ZonedTime(z) => {
            push_time(out, z.utc_time);
            push_offset(out, z.offset_minutes);
        }
        SqlType::ZonedTimestamp(z) => {
            push_date(out, z.utc_date);
            out.push(b' ');
            push_time(out, z.utc_time);
            push_offset(out, z.offset_minutes);
        }
        other => out.extend_from_slice(format!("{other:?}").as_bytes()),
    }
}

/// The next row into the statement's buffer, its address and length
/// through the pointers: 1, 0 at the end, or -1.
#[no_mangle]
pub extern "C" fn fbr_fetch(s: *mut Stmt, row: *mut *const u8, len: *mut usize) -> i32 {
    if s.is_null() {
        return null() as i32;
    }
    let s = unsafe { &mut *s };
    let c = unsafe { &mut *s.conn };
    let next = match s.pending.take() {
        Some(r) => Ok(Some(r)),
        None if !s.open => Ok(None),
        None => match c.tr.as_mut() {
            Some(tr) => c.client.fetch(&mut c.db, tr, &mut s.handle),
            None => Ok(None),
        },
    };
    match next {
        Ok(Some(values)) => {
            let n = s.cols.len();
            s.row.clear();
            s.row.resize(n, 0);
            for (i, v) in values.iter().enumerate().take(n) {
                let at = s.row.len();
                s.row.extend_from_slice(&[0; 4]);
                if matches!(v.value, SqlType::Null) {
                    s.row[i] = 1;
                    continue;
                }
                push_value(&mut s.row, &s.cols[i], &v.value);
                let l = (s.row.len() - at - 4) as u32;
                s.row[at..at + 4].copy_from_slice(&l.to_le_bytes());
            }
            unsafe {
                *row = s.row.as_ptr();
                *len = s.row.len();
            }
            1
        }
        Ok(None) => {
            if s.open {
                let _ = c.client.free_statement(&mut s.handle, FreeStmtOp::Close);
                s.open = false;
            }
            0
        }
        Err(e) => {
            set_error(e);
            -1
        }
    }
}

/// Close the cursor (the statement stays prepared).
#[no_mangle]
pub extern "C" fn fbr_close(s: *mut Stmt) -> i32 {
    if s.is_null() {
        return 0;
    }
    let s = unsafe { &mut *s };
    s.pending = None;
    if !s.open {
        return 0;
    }
    s.open = false;
    let c = unsafe { &mut *s.conn };
    status(c.client.free_statement(&mut s.handle, FreeStmtOp::Close), |_| 0) as i32
}

/// Free the statement (alive != 0: its connection is still there).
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

/// Run a statement without parameters or rows (DDL, SET ...).
#[no_mangle]
pub extern "C" fn fbr_immediate(conn: *mut Conn, sql: *const u8, len: usize) -> i32 {
    if conn.is_null() {
        return null() as i32;
    }
    let c = unsafe { &mut *conn };
    let sql = text(sql, len);
    let r = (|| {
        c.tr()?;
        let tr = c.tr.as_mut().unwrap();
        c.client.exec_immediate(&mut c.db, tr, c.dialect, &sql)
    })();
    status(r, |_| 0) as i32
}
