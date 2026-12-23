/* vim: set noai ts=4 et sw=4: */
/*

   Copyright (c) 2010, 2011  Popa Marius Adrian <mapopa@gmail.com>
   Copyright (c) 2011-2013, 2024, 2025  Damyan Ivanov <dmn@debian.org>
   Copyright (c) 2010  Mike Pomraning <mjp@pilcrow.madison.wi.us>
   Copyright (c) 1999-2008  Edwin Pratomo
   Portions Copyright (c) 2001-2005  Daniel Ritz

   You may distribute under the terms of either the GNU General Public
   License or the Artistic License, as specified in the Perl README file.

*/

#include "Firebird.h"
#include <stdint.h>

#ifndef WIN32
#include <pthread.h>
#include <signal.h>
#include <unistd.h>
#ifdef __linux__
#include <sys/syscall.h>
#endif
#endif

#ifndef _MSC_VER
#include <inttypes.h>
#endif

DBISTATE_DECLARE;

#define ERRBUFSIZE  255

#define IB_SQLtimeformat(xxh, format, sv)                             \
do {                                                                  \
    STRLEN len;                                                       \
    char *frmt = NULL;                                                \
    char *buf = SvPV(sv, len);                                        \
    if (len < 2 || len > 30)  break;                                  \
    Newx(frmt, len + 1, char);                                        \
    strcpy(frmt, buf);                                                \
    if (format) Safefree(format);                                     \
    format = frmt;                                                    \
} while (0)

#define IB_alloc_sqlda(sqlda, n)                             \
do {                                                         \
    short len = n;                                           \
    char *tmp;                                               \
    if (sqlda)                                               \
    {                                                        \
        Safefree(sqlda);                                     \
        sqlda = NULL;                                        \
    }                                                        \
    Newxz(tmp, XSQLDA_LENGTH(len), char);                    \
    sqlda = (XSQLDA*)tmp;                                    \
    sqlda->sqln = len;                                       \
    sqlda->version = SQLDA_OK_VERSION;                       \
} while (0)

#ifndef is_ascii_string
#warning "Using built-in implementation of is_ascii_string."
#warning "Upgrading perl to 5.12 is suggested."
// for perl before 5.12.0 RC1
// taken straight from the perl source
bool is_ascii_string(const U8 *s, STRLEN len) {
    const U8* const send = s + (len ? len : strlen((const char *)s));
    const U8* x = s;

    for (; x < send; ++x) {
        if (!UTF8_IS_INVARIANT(*x))
            break;

    }

    return x == send;
}
#endif

int create_cursor_name(SV *sth, imp_sth_t *imp_sth)
{
    ISC_STATUS status[ISC_STATUS_LENGTH];
#define CURSOR_NAME_LEN 22

    Newxz(imp_sth->cursor_name, CURSOR_NAME_LEN, char);
    snprintf(imp_sth->cursor_name, CURSOR_NAME_LEN, "perl%16.16X", (uint32_t)imp_sth->stmt);
    isc_dsql_set_cursor_name(status, &(imp_sth->stmt), imp_sth->cursor_name, 0);
    if (ib_error_check(sth, status))
        return FALSE;
    return TRUE;
}

void maybe_upgrade_to_utf8(imp_dbh_t *imp_dbh, SV *sv) {
    if (imp_dbh->ib_enable_utf8) {
        U8 *p;
        STRLEN len;
        p = (U8*)SvPV(sv, len);

        if (!is_ascii_string(p, len)
                && is_utf8_string(p, len)) {
            SvUTF8_on(sv);
        }
    }
}

void dbd_init(dbistate_t *dbistate)
{
    DBISTATE_INIT;
}


/*
 * Firebird 4.0+ INT128 (incl. NUMERIC/DECIMAL(19..38)) and DECFLOAT: ask the
 * server to send/accept these as VARCHAR. Firebird converts exactly in both
 * directions (respecting the scale of NUMERIC/DECIMAL), so values are fetched
 * as exact decimal strings and any string (or Math::BigInt / Math::BigFloat
 * object) the server can parse can be bound.
 * Returns 1 if the XSQLVAR was changed.
 */
static int ib_coerce_to_text(XSQLVAR *var)
{
    switch (var->sqltype & ~1)
    {
        case SQL_INT128:
        case SQL_DEC16:
        case SQL_DEC34:
            var->sqltype    = SQL_VARYING | (var->sqltype & 1);
            var->sqllen     = IB_NUMERIC_TEXT_LEN;
            var->sqlscale   = 0;
            var->sqlsubtype = 0;    /* character set NONE: plain ASCII digits */
            return 1;
    }
    return 0;
}


/*
 * ib_bignum: replace the decimal string in sv with CLS->new(string),
 * i.e. a Math::BigInt or Math::BigFloat object.
 */
static void ib_make_bignum(SV *sv, const char *cls)
{
    dSP;
    int count;

    ENTER;
    SAVETMPS;
    PUSHMARK(SP);
    XPUSHs(sv_2mortal(newSVpv(cls, 0)));
    XPUSHs(sv_2mortal(newSVsv(sv)));
    PUTBACK;
    count = call_method("new", G_SCALAR);
    SPAGAIN;
    if (count == 1)
        sv_setsv(sv, POPs);
    PUTBACK;
    FREETMPS;
    LEAVE;
}


/* undo a prepare that failed. DBI does not call dbd_st_destroy for the
   handle, so the statement must be dropped here: the client library keeps
   the address of imp_sth->stmt, and would write to it at the detach, after
   DBI has freed the imp_sth (memory corruption, seen with Firebird 3) */
void ib_cleanup_st_prepare (imp_sth_t *imp_sth)
{
    if (imp_sth->stmt)
    {
        ISC_STATUS status[ISC_STATUS_LENGTH];
        isc_dsql_free_statement(status, &(imp_sth->stmt), DSQL_drop);
        imp_sth->stmt = 0;
    }
    FREE_SETNULL(imp_sth->in_sqlda);
    FREE_SETNULL(imp_sth->out_sqlda);
    FREE_SETNULL(imp_sth->out_desc);
    FREE_SETNULL(imp_sth->in_desc);
    FREE_SETNULL(imp_sth->dateformat);
    FREE_SETNULL(imp_sth->timeformat);
    FREE_SETNULL(imp_sth->timestampformat);
}


void ib_cleanup_st_execute (imp_sth_t *imp_sth)
{
    if (imp_sth->in_sqlda)
    {
        int i;
        XSQLVAR *var = imp_sth->in_sqlda->sqlvar;

        for (i = 0; i < imp_sth->in_sqlda->sqln; i++, var++)
        {
            Safefree(var->sqldata);
            var->sqldata = NULL;
            if (var->sqlind)
                *(var->sqlind) = -1;    /* isNULL */
        }
    }
}

/* the statement handle was dropped behind the caller's back */
#define STH_GONE_MSG "statement handle is no longer valid: prepared statements are dropped when a transaction that ran DDL ends; prepare it again"

/* lower level error handling */
void do_error(SV *h, int rc, char *what)
{
    D_imp_xxh(h);
    SV *errstr = DBIc_ERRSTR(imp_xxh);

    sv_setiv(DBIc_ERR(imp_xxh), (IV)rc);
    sv_setpv(errstr, what);

    if (DBIc_TRACE_LEVEL(imp_xxh) >= 2)
        PerlIO_printf(DBIc_LOGPIO(imp_xxh), "%s error %d recorded: %s\n", 
            what, rc, SvPV(errstr,PL_na));
}

#define CALC_AVAILABLE(buff) sizeof(buff) - strlen(buff) - 1

/*
   decode status vector into a char pointer (implemented by a mortal scalar)
   Returns NULL if there is no error
 */
char* ib_error_decode(const ISC_STATUS *status) {
    SV *sv = NULL;
    long sqlcode;
#if !defined(FB_API_VER) || FB_API_VER < 20
    ISC_STATUS *pvector = status;
#else
    const ISC_STATUS *pvector = status;
#endif
#if defined (INCLUDE_TYPES_PUB_H) || defined(FIREBIRD_IMPL_TYPES_PUB_H)
    ISC_SCHAR msg[1024];
#else
    char msg[1024];
#endif

    if (status[0] != 1 || status[1] <= 0)
	return NULL;

    if ((sqlcode = isc_sqlcode(status)) != 0)
    {
	isc_sql_interprete((short) sqlcode, msg, sizeof(msg));
	sv = sv_2mortal(newSVpv(msg, 0));
    }

#if !defined(FB_API_VER) || FB_API_VER < 20
    while (isc_interprete(msg, &pvector))
#else
    while (fb_interpret(msg, sizeof(msg), &pvector))
#endif
    {
	if ( sv != NULL ) {
	    sv_catpvn(sv, "\n-", 2);
	    sv_catpv(sv, msg);
	}
	else sv = sv_2mortal(newSVpv(msg,0));
    }

    sv_catpvn(sv, "\0", 1);  // NUL-terminate

    return SvPV_nolen(sv);
}

/* higher level error handling, check and decode status */
int ib_error_check(SV *h, ISC_STATUS *status)
{
    char *msg = ib_error_decode(status);

    if (msg == NULL)
	return SUCCESS;

    do_error(h, isc_sqlcode(status), msg);
    return FAILURE;
}


/*
 * ib_dbi_metadata: TYPE, PRECISION and SCALE as DBI defines them, from the
 * server's description of a column (before any coercion, see OUT_DESC).
 * NUMERIC/DECIMAL are stored as SMALLINT/INTEGER/BIGINT/INT128 with
 * sqlsubtype 1 (NUMERIC) or 2 (DECIMAL) and a negative sqlscale; the
 * declared precision is not part of the description: it is looked up in
 * the system tables for table/view/procedure columns (ib_declared_precision),
 * otherwise PRECISION is the largest precision the storage type allows.
 */
static int ib2sql_type(int ibtype);

static int ib_is_exact_numeric(const XSQLVAR *var)
{
    return var->sqlsubtype == 1 || var->sqlsubtype == 2 || var->sqlscale < 0;
}

static int ib_dbi_type(const XSQLVAR *var)
{
    int t = var->sqltype & ~1;

    switch (t)
    {
        case SQL_SHORT:
        case SQL_LONG:
#ifdef SQL_INT64
        case SQL_INT64:
#endif
        case SQL_INT128:
            if (var->sqlsubtype == 2)
                return DBI_SQL_DECIMAL;
            if (var->sqlsubtype == 1 || var->sqlscale < 0)
                return DBI_SQL_NUMERIC;
            break;

        case SQL_DOUBLE:    /* dialect 1 NUMERIC/DECIMAL */
            if (var->sqlscale < 0)
                return var->sqlsubtype == 2 ? DBI_SQL_DECIMAL : DBI_SQL_NUMERIC;
            break;

        case SQL_TYPE_DATE:
            return DBI_SQL_TYPE_DATE;
        case SQL_TYPE_TIME:
            return DBI_SQL_TYPE_TIME;
        case SQL_TIMESTAMP:
            return DBI_SQL_TYPE_TIMESTAMP;
        case SQL_TIME_TZ:
        case SQL_TIME_TZ_EX:
            return DBI_SQL_TYPE_TIME_TZ;
        case SQL_TIMESTAMP_TZ:
        case SQL_TIMESTAMP_TZ_EX:
            return DBI_SQL_TYPE_TIMESTAMP_TZ;

        case SQL_BLOB:
            return var->sqlsubtype == 1 ? DBI_SQL_LONGVARCHAR : DBI_SQL_LONGVARBINARY;
    }
    return ib2sql_type(var->sqltype);
}

/* returns -1 for "not applicable" (undef) */
static int ib_dbi_precision(const XSQLVAR *var)
{
    int numeric = ib_is_exact_numeric(var);

    switch (var->sqltype & ~1)
    {
        case SQL_SHORT:  return numeric ? 4 : 5;
        case SQL_LONG:   return numeric ? 9 : 10;
#ifdef SQL_INT64
        case SQL_INT64:  return numeric ? 18 : 19;
#endif
        case SQL_INT128: return numeric ? 38 : 39;
        case SQL_FLOAT:  return 7;
        case SQL_DOUBLE: return 15;
        case SQL_DEC16:  return 16;
        case SQL_DEC34:  return 34;
#ifdef SQL_BOOLEAN
        case SQL_BOOLEAN: return 1;
#endif
        case SQL_TEXT:
        case SQL_VARYING:
            return var->sqllen;         /* octets, as DBI specifies */
        case SQL_BLOB:   return 2147483647;
        case SQL_TYPE_DATE: return 10;  /* YYYY-MM-DD */
        case SQL_TYPE_TIME: return 13;  /* HH:MM:SS.ffff */
        case SQL_TIMESTAMP: return 24;  /* YYYY-MM-DD HH:MM:SS.ffff */
        case SQL_TIME_TZ:
        case SQL_TIME_TZ_EX:
            return 21;                  /* as in type_info */
        case SQL_TIMESTAMP_TZ:
        case SQL_TIMESTAMP_TZ_EX:
            return 32;
    }
    return -1;
}

/* returns -1 for "not applicable" (undef) */
static int ib_dbi_scale(const XSQLVAR *var)
{
    switch (var->sqltype & ~1)
    {
        case SQL_SHORT:
        case SQL_LONG:
#ifdef SQL_INT64
        case SQL_INT64:
#endif
        case SQL_INT128:
            return -var->sqlscale;
        case SQL_DOUBLE:
            return var->sqlscale < 0 ? -var->sqlscale : -1;
        case SQL_TYPE_TIME:
        case SQL_TIMESTAMP:
        case SQL_TIME_TZ:
        case SQL_TIME_TZ_EX:
        case SQL_TIMESTAMP_TZ:
        case SQL_TIMESTAMP_TZ_EX:
            return 4;                   /* fractional seconds digits */
    }
    return -1;
}

/* append a name as an SQL string literal ('' for each quote) */
static void ib_sv_cat_literal(SV *sql, const char *s, int len)
{
    int i;

    sv_catpvs(sql, "'");
    for (i = 0; i < len; i++)
    {
        if (s[i] == '\'')
            sv_catpvs(sql, "'");
        sv_catpvn(sql, s + i, 1);
    }
    sv_catpvs(sql, "'");
}

#ifndef isc_info_sql_sqlda_start
#define isc_info_sql_sqlda_start 20
#endif
#ifndef isc_info_sql_relation_schema
#define isc_info_sql_relation_schema 33     /* Firebird 6.0 */
#endif

/* major ODS version of the database: 12 is Firebird 3.0, 13 is 4.0 and 5.0,
   14 is 6.0; 0 when unknown */
static int ib_ods(imp_dbh_t *imp_dbh)
{
    if (!imp_dbh->ods && imp_dbh->db)
    {
        ISC_STATUS status[ISC_STATUS_LENGTH];
        char req[] = { isc_info_ods_version, isc_info_end };
        char buf[32];

        if (isc_database_info(status, &(imp_dbh->db), sizeof(req), req,
                              sizeof(buf), buf) == 0
            && buf[0] == isc_info_ods_version)
            imp_dbh->ods = (int) isc_vax_integer(buf + 3,
                                (short) isc_vax_integer(buf + 1, 2));
    }
    return imp_dbh->ods;
}

/* does the database have SQL schemas (Firebird 6.0+)? */
static int ib_has_schemas(imp_dbh_t *imp_dbh)
{
    return ib_ods(imp_dbh) >= 14;
}

/* the names of a select-list item, as indexes in imp_sth->out_names */
enum { IB_NAME_ALIAS, IB_NAME_COLUMN, IB_NAME_TABLE, IB_NAME_SCHEMA, IB_NAMES };

/* the longest name an XSQLVAR has room for; the client library cuts longer
   ones (Firebird 4.0+: up to 63 characters) there */
#define IB_XSQLVAR_NAME_MAX 31

/*
 * Ask the server for the full names of all select-list items (input:
 * parameters), once per statement; they go to imp_sth->out_names (in_names).
 * Errors are not reported.
 */
static void ib_st_load_names(imp_dbh_t *imp_dbh, imp_sth_t *imp_sth,
                             int input)
{
    ISC_STATUS status[ISC_STATUS_LENGTH];
    int  count = input ? imp_sth->in_sqlda->sqld : imp_sth->out_sqlda->sqld;
    AV   *names = newAV();
    int  seen = 0;                  /* last item fully described */
    const int size = 32000;
    char *buf;

    if (input)
        imp_sth->in_names = names;
    else
        imp_sth->out_names = names;
    Newx(buf, size, char);

    /* a reply that does not fit is continued from the next item */
    while (seen < count)
    {
        char req[] = { isc_info_sql_sqlda_start, 2,
                       (char) ((seen + 1) & 0xff), (char) ((seen + 1) >> 8),
                       isc_info_sql_select, isc_info_sql_describe_vars,
                       isc_info_sql_sqlda_seq, isc_info_sql_alias,
                       isc_info_sql_field, isc_info_sql_relation,
                       isc_info_sql_describe_end,
                       isc_info_sql_describe_end };
        const char *p = buf, *end = buf + size;
        const char *name[IB_NAMES];
        int  name_len[IB_NAMES];
        int  k, seq = 0, before = seen;

        if (input)
            req[4] = isc_info_sql_bind;

        /* a server without schemas does not know this item */
        if (ib_has_schemas(imp_dbh))
            req[sizeof(req) - 2] = isc_info_sql_relation_schema;

        for (k = 0; k < IB_NAMES; k++)
            name_len[k] = 0;

        if (isc_dsql_sql_info(status, &(imp_sth->stmt), sizeof(req), req,
                              (short) size, buf))
            break;

        while (p < end)
        {
            char item = *p++;
            int  len;

            if (item == isc_info_sql_select || item == isc_info_sql_bind)
                continue;
            if (item == isc_info_sql_describe_end)
            {
                if (seq > 0 && seq <= count)
                {
                    for (k = 0; k < IB_NAMES; k++)
                        if (name_len[k] > 0)
                            av_store(names,
                                     (seq - 1) * IB_NAMES + k,
                                     newSVpvn(name[k], name_len[k]));
                    seen = seq;
                }
                for (k = 0; k < IB_NAMES; k++)
                    name_len[k] = 0;
                seq = 0;
                continue;
            }

            k = -1;
            if (item == isc_info_sql_alias)
                k = IB_NAME_ALIAS;
            else if (item == isc_info_sql_field)
                k = IB_NAME_COLUMN;
            else if (item == isc_info_sql_relation)
                k = IB_NAME_TABLE;
            else if (item == isc_info_sql_relation_schema)
                k = IB_NAME_SCHEMA;
            else if (item != isc_info_sql_describe_vars
                     && item != isc_info_sql_sqlda_seq)
                break;              /* end, truncated or error */

            if (end - p < 2)
                break;
            len = (int) isc_vax_integer((char *) p, 2);
            p += 2;
            if (len < 0 || len > end - p)
                break;
            if (item == isc_info_sql_sqlda_seq)
                seq = (int) isc_vax_integer((char *) p, (short) len);
            else if (k >= 0)
            {
                name[k] = p;
                name_len[k] = len;
            }
            p += len;
        }

        if (seen == before)         /* no progress */
            break;
    }
    Safefree(buf);
}

/*
 * A name (IB_NAME_...) of select-list item i as a new SV, or NULL when there
 * is none: the table, column and schema of an expression, and the schema
 * before Firebird 6.0. The server is asked only for what the XSQLDA does not
 * tell: the schema, and a name as long as fits, which may have been cut.
 */
static SV *ib_st_name_io(imp_dbh_t *imp_dbh, imp_sth_t *imp_sth, int i,
                         int which, int input)
{
    const XSQLVAR *d;
    const char *name = NULL;
    int len = 0;

    if (input)
    {
        if (!imp_sth->in_sqlda)
            return NULL;
        d = imp_sth->in_desc ? &imp_sth->in_desc[i]
                             : &imp_sth->in_sqlda->sqlvar[i];
    }
    else
    {
        if (!imp_sth->out_sqlda || !imp_sth->out_desc)
            return NULL;
        d = OUT_DESC_P(imp_sth, i);
    }

    switch (which)
    {
        case IB_NAME_ALIAS:
            name = d->aliasname;
            len  = d->aliasname_length;
            break;
        case IB_NAME_COLUMN:
            name = d->sqlname;
            len  = d->sqlname_length;
            break;
        case IB_NAME_TABLE:
            name = d->relname;
            len  = d->relname_length;
            break;
    }

    if (imp_sth->stmt
        && (which == IB_NAME_SCHEMA ? ib_has_schemas(imp_dbh)
            : len >= IB_XSQLVAR_NAME_MAX && ib_ods(imp_dbh) >= 13))
    {
        SV **svp;

        if (!(input ? imp_sth->in_names : imp_sth->out_names))
            ib_st_load_names(imp_dbh, imp_sth, input);
        svp = av_fetch(input ? imp_sth->in_names : imp_sth->out_names,
                       i * IB_NAMES + which, 0);
        if (svp && SvOK(*svp))
            return newSVsv(*svp);
    }

    return len > 0 ? newSVpvn(name, len) : NULL;
}

#define ib_st_name(imp_dbh, imp_sth, i, which) \
    ib_st_name_io(imp_dbh, imp_sth, i, which, 0)

/*
 * Declared precision of a NUMERIC/DECIMAL select-list item that comes
 * straight from a table, view or selectable procedure column, read from
 * RDB$FIELDS.RDB$FIELD_PRECISION. Runs in the connection's transaction when
 * one is active (so uncommitted DDL is visible and nothing is committed),
 * otherwise in a short read-only transaction of its own, never through the
 * DBI layer: AutoCommit and open cursors are not affected.
 * Returns -1 when unknown (expression, no match, more than one different
 * match, any error); errors are not reported.
 * table, column and schema are the item's names or NULL. In Firebird 6.0+ table and domain
 * names (also the automatic RDB$n ones) are unique within a schema only.
 */
static int ib_declared_precision(imp_dbh_t *imp_dbh, SV *table, SV *column,
                                 SV *schema)
{
    static char tpb[] = { isc_tpb_version3, isc_tpb_read,
                          isc_tpb_read_committed, isc_tpb_rec_version,
                          isc_tpb_nowait };
    ISC_STATUS status[ISC_STATUS_LENGTH];
    isc_tr_handle tr = imp_dbh->tr;
    isc_stmt_handle stmt = 0;
    int own_tr = 0;
    int result = -1;
    ISC_SHORT prec = 0;
    ISC_SHORT ind = 0;
    XSQLDA out_da;                  /* room for one XSQLVAR */
    XSQLDA *out = &out_da;
    SV *sql;
    int schemas;

    if (!table || !column || !imp_dbh->db)
        return -1;

    schemas = ib_has_schemas(imp_dbh);

    sql = newSVpvs("SELECT F.RDB$FIELD_PRECISION FROM RDB$RELATION_FIELDS RF"
                   " JOIN RDB$FIELDS F ON F.RDB$FIELD_NAME = RF.RDB$FIELD_SOURCE");
    if (schemas)
        sv_catpvs(sql, " AND F.RDB$SCHEMA_NAME = RF.RDB$FIELD_SOURCE_SCHEMA_NAME");
    sv_catpvs(sql, " WHERE RF.RDB$RELATION_NAME = ");
    ib_sv_cat_literal(sql, SvPVX(table), (int) SvCUR(table));
    sv_catpvs(sql, " AND RF.RDB$FIELD_NAME = ");
    ib_sv_cat_literal(sql, SvPVX(column), (int) SvCUR(column));
    if (schemas && schema)
    {
        sv_catpvs(sql, " AND RF.RDB$SCHEMA_NAME = ");
        ib_sv_cat_literal(sql, SvPVX(schema), (int) SvCUR(schema));
    }
    sv_catpvs(sql, " UNION ALL SELECT F.RDB$FIELD_PRECISION"
                   " FROM RDB$PROCEDURE_PARAMETERS PP"
                   " JOIN RDB$FIELDS F ON F.RDB$FIELD_NAME = PP.RDB$FIELD_SOURCE");
    if (schemas)
        sv_catpvs(sql, " AND F.RDB$SCHEMA_NAME = PP.RDB$FIELD_SOURCE_SCHEMA_NAME");
    sv_catpvs(sql, " WHERE PP.RDB$PARAMETER_TYPE = 1 AND PP.RDB$PROCEDURE_NAME = ");
    ib_sv_cat_literal(sql, SvPVX(table), (int) SvCUR(table));
    sv_catpvs(sql, " AND PP.RDB$PARAMETER_NAME = ");
    ib_sv_cat_literal(sql, SvPVX(column), (int) SvCUR(column));
    if (schemas && schema)
    {
        sv_catpvs(sql, " AND PP.RDB$SCHEMA_NAME = ");
        ib_sv_cat_literal(sql, SvPVX(schema), (int) SvCUR(schema));
    }

    memset(&out_da, 0, sizeof(out_da));
    out->version = SQLDA_OK_VERSION;
    out->sqln = 1;

    if (!tr)
    {
        isc_start_transaction(status, &tr, 1, &(imp_dbh->db),
                              (unsigned short) sizeof(tpb), tpb);
        if (status[0] == 1 && status[1])
            goto done;
        own_tr = 1;
    }

    isc_dsql_alloc_statement2(status, &(imp_dbh->db), &stmt);
    if (status[0] == 1 && status[1])
        goto done;

    isc_dsql_prepare(status, &tr, &stmt, 0, SvPV_nolen(sql),
                     imp_dbh->sqldialect, out);
    if ((status[0] == 1 && status[1]) || out->sqld != 1)
        goto done;

    out->sqlvar[0].sqltype = SQL_SHORT | 1;
    out->sqlvar[0].sqlscale = 0;
    out->sqlvar[0].sqldata = (char *)&prec;
    out->sqlvar[0].sqlind = &ind;

    isc_dsql_execute(status, &tr, &stmt, 1, NULL);
    if (status[0] == 1 && status[1])
        goto done;

    while (isc_dsql_fetch(status, &stmt, 1, out) == 0)
    {
        if (ind != 0 || prec <= 0 || (result > 0 && result != prec))
        {
            result = -2;            /* unknown or ambiguous */
            break;
        }
        result = prec;
    }

done:
    if (stmt)
        isc_dsql_free_statement(status, &stmt, DSQL_drop);
    if (own_tr)
        isc_commit_transaction(status, &tr);
    SvREFCNT_dec(sql);

    return result > 0 ? result : -1;
}

/*
 * Name of the identity column of a table (Firebird 3.0+), or undef.
 * Same transaction handling as ib_declared_precision: nothing is committed
 * and open cursors are not affected. Errors (e.g. Firebird 2.5, which has
 * no RDB$IDENTITY_TYPE) give undef and are not reported.
 * Firebird 6.0+: without a schema (schema_len 0) the table is the one an
 * unqualified name refers to, in the first schema of the search path that
 * has it.
 */
SV *dbd_db_identity_column(imp_dbh_t *imp_dbh, const char *table, STRLEN len,
                           const char *schema, STRLEN schema_len)
{
    static char tpb[] = { isc_tpb_version3, isc_tpb_read,
                          isc_tpb_read_committed, isc_tpb_rec_version,
                          isc_tpb_nowait };
    ISC_STATUS status[ISC_STATUS_LENGTH];
    isc_tr_handle tr = imp_dbh->tr;
    isc_stmt_handle stmt = 0;
    int own_tr = 0;
    SV *result = &PL_sv_undef;
    char buf[sizeof(short) + 260];      /* VARCHAR(63) in up to 4 bytes/char */
    short ind = 0;
    XSQLDA out_da;
    XSQLDA *out = &out_da;
    SV *sql;

    if (!imp_dbh->db || len == 0)
        return newSV(0);

    sql = newSVpvs("SELECT TRIM(RDB$FIELD_NAME) FROM RDB$RELATION_FIELDS"
                   " WHERE RDB$IDENTITY_TYPE IS NOT NULL"
                   " AND RDB$RELATION_NAME = ");
    ib_sv_cat_literal(sql, table, (int) len);
    if (ib_has_schemas(imp_dbh))
    {
        sv_catpvs(sql, " AND RDB$SCHEMA_NAME = ");
        if (schema_len > 0)
            ib_sv_cat_literal(sql, schema, (int) schema_len);
        else
        {
#define FB_PATH_POS "POSITION('\"' || REPLACE(TRIM(R.RDB$SCHEMA_NAME), '\"', '\"\"')" \
                    " || '\"' IN RDB$GET_CONTEXT('SYSTEM', 'SEARCH_PATH'))"
            sv_catpvs(sql, "(SELECT FIRST 1 R.RDB$SCHEMA_NAME FROM RDB$RELATIONS R"
                           " WHERE " FB_PATH_POS " > 0 AND R.RDB$RELATION_NAME = ");
            ib_sv_cat_literal(sql, table, (int) len);
            sv_catpvs(sql, " ORDER BY " FB_PATH_POS ")");
#undef FB_PATH_POS
        }
    }

    memset(&out_da, 0, sizeof(out_da));
    out->version = SQLDA_OK_VERSION;
    out->sqln = 1;

    if (!tr)
    {
        isc_start_transaction(status, &tr, 1, &(imp_dbh->db),
                              (unsigned short) sizeof(tpb), tpb);
        if (status[0] == 1 && status[1])
            goto done;
        own_tr = 1;
    }

    isc_dsql_alloc_statement2(status, &(imp_dbh->db), &stmt);
    if (status[0] == 1 && status[1])
        goto done;

    isc_dsql_prepare(status, &tr, &stmt, 0, SvPV_nolen(sql),
                     imp_dbh->sqldialect, out);
    if ((status[0] == 1 && status[1]) || out->sqld != 1)
        goto done;

    out->sqlvar[0].sqltype = SQL_VARYING | 1;
    out->sqlvar[0].sqllen = (short) (sizeof(buf) - sizeof(short));
    out->sqlvar[0].sqldata = buf;
    out->sqlvar[0].sqlind = &ind;

    isc_dsql_execute(status, &tr, &stmt, 1, NULL);
    if (status[0] == 1 && status[1])
        goto done;

    if (isc_dsql_fetch(status, &stmt, 1, out) == 0 && ind == 0)
    {
        short l = *(short *) buf;
        if (l > 0 && l <= (short) (sizeof(buf) - sizeof(short)))
            result = newSVpvn(buf + sizeof(short), l);
    }

done:
    if (stmt)
        isc_dsql_free_statement(status, &stmt, DSQL_drop);
    if (own_tr)
        isc_commit_transaction(status, &tr);
    SvREFCNT_dec(sql);

    return result == &PL_sv_undef ? newSV(0) : result;
}

/* first keyword of a statement is one of the DML verbs */
static int ib_is_dml_text(const char *s)
{
    static const char *verbs[] = { "INSERT", "UPDATE", "DELETE", "MERGE", NULL };
    int i;

    while (*s && isSPACE(*s))
        s++;
    for (i = 0; verbs[i]; i++)
    {
        const char *v = verbs[i], *p = s;
        while (*v && *p && toUPPER(*p) == *v)
            v++, p++;
        if (!*v && !isALNUM(*p))
            return 1;
    }
    return 0;
}

/*
 * After an INSERT/UPDATE/DELETE/MERGE ... RETURNING: remember the integer
 * columns of the returned row as [table, column, value, schema] for
 * last_insert_id (schema: undef before Firebird 6.0).
 */
static void ib_keep_returning(imp_dbh_t *imp_dbh, imp_sth_t *imp_sth)
{
    AV *rows = newAV();
    int i;

    for (i = 0; i < imp_sth->out_sqlda->sqld; i++)
    {
        const XSQLVAR *d = OUT_DESC_P(imp_sth, i);
        const XSQLVAR *v = &imp_sth->out_sqlda->sqlvar[i];
        int t = d->sqltype & ~1;
        SV *value;
        SV *name;
        AV *row;
        int k;

        if (d->sqlscale != 0 || d->relname_length <= 0 || d->sqlname_length <= 0)
            continue;

        if ((v->sqltype & 1) && v->sqlind && *v->sqlind == -1)
            value = newSV(0);
        else if (t == SQL_SHORT)
            value = newSViv(*(ISC_SHORT *) v->sqldata);
        else if (t == SQL_LONG)
            value = newSViv(*(ISC_LONG *) v->sqldata);
#ifdef SQL_INT64
        else if (t == SQL_INT64)
        {
            char s[24];
            snprintf(s, sizeof(s), "%lld", (long long) *(ISC_INT64 *) v->sqldata);
            value = newSVpv(s, 0);
        }
#endif
        else if (t == SQL_INT128 && (v->sqltype & ~1) == SQL_VARYING)
            value = newSVpvn(v->sqldata + sizeof(short), *(short *) v->sqldata);
        else
            continue;

        row = newAV();
        for (k = 0; k < 4; k++)
        {
            static const int which[] = { IB_NAME_TABLE, IB_NAME_COLUMN, -1,
                                         IB_NAME_SCHEMA };
            name = which[k] < 0 ? value
                                : ib_st_name(imp_dbh, imp_sth, i, which[k]);
            av_push(row, name ? name : newSV(0));
        }
        av_push(rows, newRV_noinc((SV *) row));
    }

    if (imp_dbh->last_returning)
        SvREFCNT_dec(imp_dbh->last_returning);
    imp_dbh->last_returning = newRV_noinc((SV *) rows);
}


static int ib2sql_type(int ibtype)
{
    /* Firebird Internal (not external) types */
    switch(ibtype & ~1)
    {
        case SQL_TEXT:
            return DBI_SQL_CHAR;

        case SQL_LONG:
            return DBI_SQL_INTEGER;  /* integer */

        case SQL_SHORT:
            return DBI_SQL_SMALLINT; /* smallint */

        case SQL_FLOAT:
            return DBI_SQL_FLOAT;

        case SQL_DOUBLE:
            return DBI_SQL_DOUBLE;

        case SQL_TIMESTAMP:
            return DBI_SQL_TIMESTAMP;

        case SQL_TYPE_DATE:
            return DBI_SQL_DATE;

        case SQL_TYPE_TIME:
            return DBI_SQL_TIME;

        case SQL_VARYING:
            return DBI_SQL_VARCHAR;

#ifdef SQL_INT64
        case SQL_INT64:
            return DBI_SQL_BIGINT;
#endif

#ifdef SQL_BOOLEAN
        case SQL_BOOLEAN:
            return DBI_SQL_BOOLEAN;
#endif

        case SQL_TIMESTAMP_TZ:
        case SQL_TIMESTAMP_TZ_EX:
            return DBI_SQL_TIMESTAMP;

        case SQL_TIME_TZ:
        case SQL_TIME_TZ_EX:
            return DBI_SQL_TYPE_TIME;

        case SQL_ARRAY:
            return DBI_SQL_ARRAY;

        /* exact decimal values, fetched as strings */
        case SQL_INT128:
        case SQL_DEC16:
        case SQL_DEC34:
            return DBI_SQL_DECIMAL;
    }
    /* else map type into DBI reserved standard range */
    return -9000 - ibtype;
}

#if 0
/* from DBI (ANSI/ISO/ODBC) types to Firebird types */
static int ib_sql_type(imp_sth_t *imp_sth, char *name, int sql_type)
{
    /* XXX should detect DBI reserved standard type range here */
    switch (sql_type) {
    case DBI_SQL_NUMERIC:
    case DBI_SQL_DECIMAL:
    case DBI_SQL_INTEGER:
    case DBI_SQL_BIGINT:
    case DBI_SQL_TINYINT:
    case DBI_SQL_SMALLINT:
    case DBI_SQL_FLOAT:
    case DBI_SQL_REAL:
    case DBI_SQL_DOUBLE:
        return 481;
    case DBI_SQL_VARCHAR:
        return 449;
    case DBI_SQL_CHAR:
        return 453;

    case SQL_DATE:
    case SQL_TIME:
    case SQL_TIMESTAMP:
    default:
    if (DBIc_WARN(imp_sth) && imp_sth && name)
        warn("SQL type %d for '%s' is not fully supported, bound as SQL_VARCHAR instead");
    return ib_sql_type(imp_sth, name, DBI_SQL_VARCHAR);
    }
}
#endif

/*
 * Connection options passed on as DPB items. The tag numbers are part of the
 * wire protocol, so they are defined here when the client headers are older
 * than the server; a server that does not know an item ignores it.
 */
#ifndef isc_dpb_config
#define isc_dpb_config               87
#endif
#ifndef isc_dpb_session_time_zone
#define isc_dpb_session_time_zone    91
#endif
#ifndef isc_dpb_set_bind
#define isc_dpb_set_bind             93
#endif
#ifndef isc_dpb_decfloat_round
#define isc_dpb_decfloat_round       94
#endif
#ifndef isc_dpb_decfloat_traps
#define isc_dpb_decfloat_traps       95
#endif
#ifndef isc_dpb_parallel_workers
#define isc_dpb_parallel_workers     100
#endif
#ifndef isc_dpb_max_inline_blob_size
#define isc_dpb_max_inline_blob_size 104
#endif
#ifndef isc_dpb_search_path
#define isc_dpb_search_path          105
#endif

#define IB_DPB_OPT(name, code, is_int) { name, sizeof(name) - 1, code, is_int }

static const struct {
    const char *name;
    I32         len;
    char        code;
    char        is_int;
} ib_dpb_options[] = {
    IB_DPB_OPT("ib_session_time_zone",    isc_dpb_session_time_zone,    0),
    IB_DPB_OPT("ib_set_bind",             isc_dpb_set_bind,             0),
    IB_DPB_OPT("ib_decfloat_round",       isc_dpb_decfloat_round,       0),
    IB_DPB_OPT("ib_decfloat_traps",       isc_dpb_decfloat_traps,       0),
    IB_DPB_OPT("ib_parallel_workers",     isc_dpb_parallel_workers,     1),
    IB_DPB_OPT("ib_config",               isc_dpb_config,               0),
    IB_DPB_OPT("ib_max_inline_blob_size", isc_dpb_max_inline_blob_size, 1),
    IB_DPB_OPT("ib_search_path",          isc_dpb_search_path,          0)
};

#define IB_DPB_OPTIONS (sizeof(ib_dpb_options) / sizeof(ib_dpb_options[0]))

/* statement timeouts: fb_dsql_set_timeout() is in the Firebird 4+ client */
#if defined(FB_API_VER) && FB_API_VER >= 40
#define HAVE_FB_TIMEOUT 1
#endif

#define IB_NO_SCROLL_MSG "scrollable cursors need DBD::Firebird built with the headers of Firebird 4.0 or later"

/*
 * Scrollable cursors (fb_scrollable) need the object-oriented API, which a C
 * program reaches through fb_c_api.h. The Linux and macOS kits of Firebird
 * 5.0.2 and later have it; with older kits, and on Windows, whose kits lack
 * it, the copy in vendor_fb_c_api.h (from Firebird 5) is used. The bridge to
 * it, fb_get_statement_interface(), is in the Firebird 4.0 and later client.
 * The statement stays a legacy handle: fb_get_statement_interface() gives its
 * IStatement, openCursor() opens the cursor, and each row is copied from the
 * message buffer to the out_sqlda, so the usual conversion code reads it.
 */
#if !defined(IB_NO_FB_C_API) && defined(FB_API_VER) && FB_API_VER >= 40
#  if defined(__has_include)
#    if __has_include(<firebird/fb_c_api.h>)
#      include <firebird/fb_c_api.h>
#      define HAVE_FB_C_API 1
#    elif __has_include(<fb_c_api.h>)
#      include <fb_c_api.h>
#      define HAVE_FB_C_API 1
#    endif
#  endif
#  ifndef HAVE_FB_C_API
#    include "vendor_fb_c_api.h"
#    define HAVE_FB_C_API 1
#  endif
#endif

#ifdef HAVE_FB_C_API

/* the client library at run time is Firebird 4.0 or later (it may be older
   than the headers the driver was built with) */
static int ib_oo_client(void)
{
    static int ok = -1;
    if (ok < 0)
    {
        /* "LI-V6.3.7.3271 Firebird 4.0": isc_get_client_major_version()
           is the InterBase-compatible 6 for every Firebird client */
        char version[256] = "";
        const char *p;

        isc_get_client_version(version);
        p = strstr(version, "Firebird ");
        ok = p != NULL && atoi(p + 9) >= 4;
    }
    return ok;
}

static struct IMaster *ib_master(void)
{
    static struct IMaster *master = NULL;
    if (!master)
        master = fb_get_master_interface();
    return master;
}

/* an error in an IStatus: record it on the handle, as for a status vector */
static int ib_oo_error(SV *h, struct IStatus *st)
{
    ISC_STATUS status[ISC_STATUS_LENGTH];
    const intptr_t *e;
    int i = 0;

    if (!(IStatus_getState(st) & IStatus_STATE_ERRORS))
        return FALSE;

    e = IStatus_getErrors(st);
    while (e[i] != isc_arg_end && i < ISC_STATUS_LENGTH - 4)
    {
        int n = (e[i] == isc_arg_cstring) ? 3 : 2;
        int k;
        for (k = 0; k < n; k++, i++)
            status[i] = (ISC_STATUS) e[i];
    }
    status[i] = isc_arg_end;
    if (status[0] != isc_arg_gds)       /* never empty: ib_error_check */
    {
        status[0] = isc_arg_gds; status[1] = isc_random; status[2] = isc_arg_end;
    }
    ib_error_check(h, status);
    return TRUE;
}

/* the message layout of an XSQLDA: the server's, with the types the driver
   gave the XSQLVARs (binding a value may change one) */
static struct IMessageMetadata *ib_sqlda_meta(SV *sth, struct IStatus *st,
                                              struct IMessageMetadata *base,
                                              XSQLDA *sqlda)
{
    struct IMetadataBuilder *b;
    struct IMessageMetadata *meta;
    int i;

    b = IMessageMetadata_getBuilder(base, st);
    if (ib_oo_error(sth, st))
        return NULL;

    for (i = 0; i < sqlda->sqld; i++)
    {
        XSQLVAR *var = &sqlda->sqlvar[i];
        unsigned type = var->sqltype & ~1;

        IMetadataBuilder_setType(b, st, i, type);
        if (type != SQL_TEXT && type != SQL_VARYING)    /* else a charset */
            IMetadataBuilder_setSubType(b, st, i, var->sqlsubtype);
        IMetadataBuilder_setLength(b, st, i, var->sqllen);
        IMetadataBuilder_setScale(b, st, i, var->sqlscale);
        if (ib_oo_error(sth, st))
        {
            IMetadataBuilder_release(b);
            return NULL;
        }
    }

    meta = IMetadataBuilder_getMetadata(b, st);
    IMetadataBuilder_release(b);
    if (ib_oo_error(sth, st))
        return NULL;
    return meta;
}

/* the bytes of a value in a message, as in an XSQLVAR's sqldata */
static unsigned ib_var_bytes(XSQLVAR *var)
{
    return var->sqllen + (((var->sqltype & ~1) == SQL_VARYING) ? 2 : 0);
}

/* close the scrollable cursor, if open */
static void ib_scroll_close(SV *sth, imp_sth_t *imp_sth)
{
    if (imp_sth->scroll_rs)
    {
        struct IStatus *st = IMaster_getStatus(ib_master());
        struct IResultSet *rs = (struct IResultSet *) imp_sth->scroll_rs;

        /* an error (the transaction ended, which closed it) only leaves
           the interface to release */
        /* not IResultSet_close(): perl on Windows makes close() a macro */
        (rs->vtable->close)(rs, st);
        if (IStatus_getState(st) & IStatus_STATE_ERRORS)
            IResultSet_release(rs);
        IStatus_dispose(st);
        imp_sth->scroll_rs = NULL;
    }
    if (imp_sth->scroll_meta)
    {
        IMessageMetadata_release((struct IMessageMetadata *) imp_sth->scroll_meta);
        imp_sth->scroll_meta = NULL;
    }
    FREE_SETNULL(imp_sth->scroll_msg);
    imp_sth->scroll_op = IB_SCROLL_NEXT;
}

/* execute: open the statement as a scrollable cursor */
static int ib_scroll_open(SV *sth, imp_sth_t *imp_sth, imp_dbh_t *imp_dbh)
{
    ISC_STATUS status[ISC_STATUS_LENGTH];
    struct IStatus *st = IMaster_getStatus(ib_master());
    struct IStatement *stmt = NULL;
    struct ITransaction *tr = NULL;
    struct IMessageMetadata *base, *in_meta = NULL, *out_meta = NULL;
    unsigned char *in_msg = NULL;
    struct IResultSet *rs = NULL;
    int ok = FALSE, i;

    fb_get_statement_interface(status, &stmt, &(imp_sth->stmt));
    if (ib_error_check(sth, status))
        goto done;
    fb_get_transaction_interface(status, &tr, &(imp_dbh->tr));
    if (ib_error_check(sth, status))
        goto done;

    /* the parameters */
    base = IStatement_getInputMetadata(stmt, st);
    if (ib_oo_error(sth, st))
        goto done;
    if (imp_sth->in_sqlda && imp_sth->in_sqlda->sqld > 0)
    {
        in_meta = ib_sqlda_meta(sth, st, base, imp_sth->in_sqlda);
        IMessageMetadata_release(base);
        if (!in_meta)
            goto done;
        Newxz(in_msg, IMessageMetadata_getMessageLength(in_meta, st), unsigned char);
        for (i = 0; i < imp_sth->in_sqlda->sqld; i++)
        {
            XSQLVAR *var = &imp_sth->in_sqlda->sqlvar[i];
            short *null = (short *) (in_msg + IMessageMetadata_getNullOffset(in_meta, st, i));

            if (!var->sqlind || *(var->sqlind) == -1)
                *null = -1;
            else if (var->sqldata)      /* (none for "? IS NULL") */
                Copy(var->sqldata, in_msg + IMessageMetadata_getOffset(in_meta, st, i),
                     ib_var_bytes(var), char);
        }
    }
    else
        in_meta = base;

    /* the columns */
    base = IStatement_getOutputMetadata(stmt, st);
    if (ib_oo_error(sth, st))
        goto done;
    out_meta = ib_sqlda_meta(sth, st, base, imp_sth->out_sqlda);
    IMessageMetadata_release(base);
    if (!out_meta)
        goto done;

    rs = IStatement_openCursor(stmt, st, tr, in_meta, in_msg, out_meta,
                               IStatement_CURSOR_TYPE_SCROLLABLE);
    if (ib_oo_error(sth, st))
        goto done;

    imp_sth->scroll_rs   = rs;
    imp_sth->scroll_meta = out_meta;
    out_meta = NULL;
    Newxz(imp_sth->scroll_msg,
          IMessageMetadata_getMessageLength((struct IMessageMetadata *) imp_sth->scroll_meta, st),
          unsigned char);
    imp_sth->scroll_op = IB_SCROLL_NEXT;
    ok = TRUE;

done:
    if (in_msg)
        Safefree(in_msg);
    if (in_meta)
        IMessageMetadata_release(in_meta);
    if (out_meta)
        IMessageMetadata_release(out_meta);
    if (tr)
        ITransaction_release(tr);
    if (stmt)
        IStatement_release(stmt);
    IStatus_dispose(st);
    return ok;
}

/* fetch the row the cursor moves to into the out_sqlda: 0 a row, 100 none,
   -1 an error */
static int ib_scroll_fetch(SV *sth, imp_sth_t *imp_sth)
{
    struct IStatus *st = IMaster_getStatus(ib_master());
    struct IResultSet *rs = (struct IResultSet *) imp_sth->scroll_rs;
    struct IMessageMetadata *meta = (struct IMessageMetadata *) imp_sth->scroll_meta;
    unsigned char *msg = imp_sth->scroll_msg;
    int rc, i, result;

    switch (imp_sth->scroll_op)
    {
        case IB_SCROLL_PRIOR:    rc = IResultSet_fetchPrior(rs, st, msg); break;
        case IB_SCROLL_FIRST:    rc = IResultSet_fetchFirst(rs, st, msg); break;
        case IB_SCROLL_LAST:     rc = IResultSet_fetchLast(rs, st, msg); break;
        case IB_SCROLL_ABSOLUTE: rc = IResultSet_fetchAbsolute(rs, st, imp_sth->scroll_arg, msg); break;
        case IB_SCROLL_RELATIVE: rc = IResultSet_fetchRelative(rs, st, imp_sth->scroll_arg, msg); break;
        default:                 rc = IResultSet_fetchNext(rs, st, msg); break;
    }
    imp_sth->scroll_op = IB_SCROLL_NEXT;

    if (ib_oo_error(sth, st))
        result = -1;
    else if (rc != IStatus_RESULT_OK)
        result = 100;
    else
    {
        for (i = 0; i < imp_sth->out_sqlda->sqld; i++)
        {
            XSQLVAR *var = &imp_sth->out_sqlda->sqlvar[i];
            short null = *(short *) (msg + IMessageMetadata_getNullOffset(meta, st, i));

            if (var->sqlind)
                *(var->sqlind) = null ? -1 : 0;
            if (!null)
                Copy(msg + IMessageMetadata_getOffset(meta, st, i), var->sqldata,
                     ib_var_bytes(var), char);
        }
        result = 0;
    }
    IStatus_dispose(st);
    return result;
}


/*
 * Batches (execute_array): the rows of a DML statement go to the server
 * through an IBatch, many in one round trip (Firebird 4.0+). Each row is
 * bound with ib_fill_isqlda as for execute and copied into the batch
 * message. A batch runs in a savepoint: a server before 6.0 fails the whole
 * batch on a conversion error (after applying the rows before it), so then
 * the savepoint is rolled back and those rows are left to the caller, which
 * executes them one by one.
 */
#define IB_BATCH_TEXT_LEN   255                 /* a value coerced to text */
#define IB_BATCH_BUFFER     (16 * 1024 * 1024)  /* the batch buffer */
#define IB_BATCH_FLUSH      (8 * 1024 * 1024)   /* execute when this full */
#define IB_BATCH_SAVEPOINT  "DBD_FB_BATCH"
#define IB_BATCH_DETAILS    256     /* errors with a message (the most there can be) */

typedef struct {
    unsigned type, len, sub;
    int      scale;
    bool     coerced;
} ib_batch_field;

typedef struct {
    struct IStatus           *st;
    struct IStatement        *stmt;
    struct ITransaction      *tr;
    struct IBatch            *batch;
    struct IMessageMetadata  *meta;
    unsigned char            *msg;
    unsigned                 msg_len;
    ib_batch_field           *layout;       /* of the open batch */
    ib_batch_field           *row;          /* of the row being added */
    int                      *rows;         /* tuple index of each message */
    int                      count;
    int                      nfields;
    AV                       *status;
} ib_batch_run;

static int ib_fill_isqlda(SV *sth, imp_sth_t *imp_sth, SV *param, SV *value,
                          IV sql_type);

/* a parameter in a batch message: as bound, but a value coerced to text
   (a date given as a string) as VARCHAR(255), the same for every row */
static int ib_batch_field_of(imp_sth_t *imp_sth, int i, ib_batch_field *f)
{
    XSQLVAR *var = &imp_sth->in_sqlda->sqlvar[i];
    unsigned type = var->sqltype & ~1;
    unsigned desc = imp_sth->in_desc ? (imp_sth->in_desc[i].sqltype & ~1) : type;

    f->coerced = (type == SQL_TEXT && desc != SQL_TEXT);
    if (f->coerced)
    {
        if (var->sqllen > IB_BATCH_TEXT_LEN)
            return FALSE;
        f->type = SQL_VARYING; f->len = IB_BATCH_TEXT_LEN; f->sub = 0; f->scale = 0;
    }
    else
    {
        f->type = type; f->len = var->sqllen; f->sub = var->sqlsubtype;
        f->scale = var->sqlscale;
        /* not the length of the column: a server before 6.0 checks a value
           that it need not convert in the first row of a batch only, and
           stores longer or malformed ones of the other rows */
        if (type == SQL_VARYING)
            f->len++;
    }
    return TRUE;
}

/* the status vector of an IStatus; FALSE if it has no error */
static int ib_oo_status(struct IStatus *st, ISC_STATUS *status)
{
    const intptr_t *e;
    int i = 0;

    if (!(IStatus_getState(st) & IStatus_STATE_ERRORS))
        return FALSE;
    e = IStatus_getErrors(st);
    while (e[i] != isc_arg_end && i < ISC_STATUS_LENGTH - 4)
    {
        int n = (e[i] == isc_arg_cstring) ? 3 : 2, k;
        for (k = 0; k < n; k++, i++)
            status[i] = (ISC_STATUS) e[i];
    }
    status[i] = isc_arg_end;
    if (status[0] != isc_arg_gds)
    {
        status[0] = isc_arg_gds; status[1] = isc_random; status[2] = isc_arg_end;
    }
    return TRUE;
}

/* the tuple_status entry of an error: [err, errstr, state] */
static SV *ib_batch_error_sv(ISC_STATUS *status)
{
    AV *e = newAV();
    char *msg = ib_error_decode(status);

    av_push(e, newSViv(isc_sqlcode(status)));
    av_push(e, newSVpv(msg ? msg : "batch error", 0));
    av_push(e, newSVpvs("S1000"));
    return newRV_noinc((SV *) e);
}

/* move an error of the handle (from binding a value) to the tuple_status */
static SV *ib_batch_take_error(SV *sth, imp_sth_t *imp_sth)
{
    AV *e = newAV();

    av_push(e, newSVsv(DBIc_ERR(imp_sth)));
    av_push(e, newSVsv(DBIc_ERRSTR(imp_sth)));
    av_push(e, newSVpvs("S1000"));
    sv_setsv(DBIc_ERR(imp_sth), &PL_sv_undef);
    sv_setpvs(DBIc_ERRSTR(imp_sth), "");
    sv_setpvs(DBIc_STATE(imp_sth), "");
    return newRV_noinc((SV *) e);
}

static void ib_batch_close(ib_batch_run *r)
{
    if (r->batch)
    {
        (r->batch->vtable->close)(r->batch, r->st);    /* as IResultSet's */
        if (IStatus_getState(r->st) & IStatus_STATE_ERRORS)
            IBatch_release(r->batch);
        IStatus_init(r->st);
        r->batch = NULL;
    }
    if (r->meta)
    {
        IMessageMetadata_release(r->meta);
        r->meta = NULL;
    }
    FREE_SETNULL(r->msg);
    r->count = 0;
}

/* open a batch for the layout of r->row; FALSE (and imp_dbh->no_batch on a
   server without batches) if it cannot be done */
static int ib_batch_open(SV *sth, imp_sth_t *imp_sth, imp_dbh_t *imp_dbh,
                         ib_batch_run *r)
{
    struct IMessageMetadata *base;
    struct IMetadataBuilder *b;
    struct IXpbBuilder *pb;
    ISC_STATUS status[ISC_STATUS_LENGTH];
    int i;

    base = IStatement_getInputMetadata(r->stmt, r->st);
    if (IStatus_getState(r->st) & IStatus_STATE_ERRORS)
        return FALSE;
    b = IMessageMetadata_getBuilder(base, r->st);
    IMessageMetadata_release(base);
    if (IStatus_getState(r->st) & IStatus_STATE_ERRORS)
        return FALSE;
    for (i = 0; i < r->nfields; i++)
    {
        ib_batch_field *f = &r->row[i];
        IMetadataBuilder_setType(b, r->st, i, f->type);
        if (f->coerced)
            IMetadataBuilder_setCharSet(b, r->st, i, 0);
        else if (f->type != SQL_TEXT && f->type != SQL_VARYING)
            IMetadataBuilder_setSubType(b, r->st, i, f->sub);
        IMetadataBuilder_setLength(b, r->st, i, f->len);
        IMetadataBuilder_setScale(b, r->st, i, f->scale);
    }
    if (!(IStatus_getState(r->st) & IStatus_STATE_ERRORS))
        r->meta = IMetadataBuilder_getMetadata(b, r->st);
    IMetadataBuilder_release(b);
    if (IStatus_getState(r->st) & IStatus_STATE_ERRORS)
        return FALSE;

    pb = IUtil_getXpbBuilder(IMaster_getUtilInterface(ib_master()), r->st,
                             IXpbBuilder_BATCH, NULL, 0);
    IXpbBuilder_insertInt(pb, r->st, IBatch_TAG_MULTIERROR, 1);
    IXpbBuilder_insertInt(pb, r->st, IBatch_TAG_RECORD_COUNTS, 1);
    IXpbBuilder_insertInt(pb, r->st, IBatch_TAG_BUFFER_BYTES_SIZE, IB_BATCH_BUFFER);
    IXpbBuilder_insertInt(pb, r->st, IBatch_TAG_DETAILED_ERRORS, IB_BATCH_DETAILS);
    r->batch = IStatement_createBatch(r->stmt, r->st, r->meta,
                                      IXpbBuilder_getBufferLength(pb, r->st),
                                      IXpbBuilder_getBuffer(pb, r->st));
    IXpbBuilder_dispose(pb);
    if (ib_oo_status(r->st, status))
    {
        /* Firebird 3: "feature is not supported" */
        if (status[1] == isc_wish_list)
            imp_dbh->no_batch = TRUE;
        r->batch = NULL;
        IStatus_init(r->st);
        return FALSE;
    }

    r->msg_len = IMessageMetadata_getMessageLength(r->meta, r->st);
    Newxz(r->msg, r->msg_len, unsigned char);
    Copy(r->row, r->layout, r->nfields, ib_batch_field);
    r->count = 0;
    return TRUE;
}

static int ib_batch_savepoint(SV *sth, imp_dbh_t *imp_dbh, const char *sql)
{
    ISC_STATUS status[ISC_STATUS_LENGTH];

    isc_dsql_execute_immediate(status, &(imp_dbh->db), &(imp_dbh->tr), 0,
                               (char *) sql, imp_dbh->sqldialect, NULL);
    return !ib_error_check(sth, status);
}

/* execute the open batch and record a status for each of its rows; FALSE
   on an error that ends the whole call (set on the handle) */
static int ib_batch_flush(SV *sth, imp_sth_t *imp_sth, imp_dbh_t *imp_dbh,
                          ib_batch_run *r)
{
    struct IBatchCompletionState *cs;
    ISC_STATUS status[ISC_STATUS_LENGTH];
    int j;

    if (!r->batch)
        return TRUE;
    if (r->count == 0)
    {
        ib_batch_close(r);
        return TRUE;
    }

    if (!ib_batch_savepoint(sth, imp_dbh, "SAVEPOINT " IB_BATCH_SAVEPOINT))
        return FALSE;

    cs = IBatch_execute(r->batch, r->st, r->tr);
    if (ib_oo_status(r->st, status))
    {
        /* the whole batch failed: undo the rows it applied, the caller
           executes them one by one */
        IStatus_init(r->st);
        ib_batch_close(r);
        return ib_batch_savepoint(sth, imp_dbh,
                                  "ROLLBACK TO SAVEPOINT " IB_BATCH_SAVEPOINT);
    }

    for (j = 0; j < r->count; j++)
    {
        int state = IBatchCompletionState_getState(cs, r->st, j);
        SV *sv;

        if (state == IBatchCompletionState_EXECUTE_FAILED)
        {
            struct IStatus *es = IMaster_getStatus(ib_master());
            IBatchCompletionState_getStatus(cs, r->st, es, j);
            IStatus_init(r->st);
            /* no message: there are too many errors. The caller executes
               the row, which gives its error */
            sv = ib_oo_status(es, status) ? ib_batch_error_sv(status) : NULL;
            IStatus_dispose(es);
            if (!sv)
                continue;
        }
        else
            sv = newSViv(state >= 0 ? state : -1);  /* SUCCESS_NO_INFO: -1 */
        av_store(r->status, r->rows[j], sv);
    }
    IBatchCompletionState_dispose(cs);
    ib_batch_close(r);

    return ib_batch_savepoint(sth, imp_dbh,
                              "RELEASE SAVEPOINT " IB_BATCH_SAVEPOINT " ONLY");
}

#endif /* HAVE_FB_C_API */

/* can execute_array send this statement's rows in batches? */
int ib_batch_usable(SV *sth, imp_sth_t *imp_sth)
{
#ifdef HAVE_FB_C_API
    D_imp_dbh_from_sth;
    int i;

    if (imp_dbh->no_batch || !ib_oo_client()
        || !imp_sth->stmt || !imp_sth->in_sqlda
        || imp_sth->in_sqlda->sqld <= 0 || !imp_sth->in_desc
        || imp_sth->dml_returning || imp_sth->dml_cursor
        || imp_sth->auto_returning || imp_sth->timeout > 0)
        return FALSE;
    switch (imp_sth->type)
    {
        case isc_info_sql_stmt_insert:
        case isc_info_sql_stmt_update:
        case isc_info_sql_stmt_delete:
            break;
        default:
            return FALSE;
    }
    /* BLOBs and arrays are written before the statement runs */
    for (i = 0; i < imp_sth->in_sqlda->sqld; i++)
    {
        int t = imp_sth->in_desc[i].sqltype & ~1;
        if (t == SQL_BLOB || t == SQL_ARRAY)
            return FALSE;
    }
    return TRUE;
#else
    return FALSE;
#endif
}

/*
 * Execute the rows of tuples (an array of array refs) in batches. Returns
 * an array of the same length: the rows each changed, an error
 * [err, errstr, state], or undef for a row the caller must execute itself.
 * NULL on an error that stops it all (set on the handle).
 */
AV *ib_batch_execute(SV *sth, imp_sth_t *imp_sth, AV *tuples)
{
#ifdef HAVE_FB_C_API
    D_imp_dbh_from_sth;
    ISC_STATUS status[ISC_STATUS_LENGTH];
    ib_batch_run r;
    SSize_t k, n = av_len(tuples) + 1;
    int ok = TRUE, i;
    SV *param = sv_2mortal(newSViv(0));

    Zero(&r, 1, ib_batch_run);
    r.status  = newAV();
    av_extend(r.status, n > 0 ? n - 1 : 0);
    sv_2mortal((SV *) r.status);
    r.nfields = imp_sth->in_sqlda->sqld;

    if (!imp_dbh->tr && !ib_start_transaction(sth, imp_dbh))
        return NULL;

    r.st = IMaster_getStatus(ib_master());
    fb_get_statement_interface(status, &r.stmt, &(imp_sth->stmt));
    if (!ib_error_check(sth, status))
        fb_get_transaction_interface(status, &r.tr, &(imp_dbh->tr));
    if (ib_error_check(sth, status))
    {
        ok = FALSE;
        goto done;
    }
    Newx(r.layout, r.nfields, ib_batch_field);
    Newx(r.row, r.nfields, ib_batch_field);
    Newx(r.rows, n > 0 ? n : 1, int);

    for (k = 0; k < n && !imp_dbh->no_batch; k++)
    {
        SV **tp = av_fetch(tuples, k, 0);
        AV *t;
        int bound = TRUE, fits = TRUE;

        /* not an array of the right size: execute gives the error */
        if (!tp || !SvROK(*tp) || SvTYPE(SvRV(*tp)) != SVt_PVAV
            || av_len((AV *) SvRV(*tp)) + 1 != r.nfields)
            continue;
        t = (AV *) SvRV(*tp);

        for (i = 0; i < r.nfields && bound; i++)
        {
            SV **vp = av_fetch(t, i, 0);
            sv_setiv(param, i + 1);
            bound = ib_fill_isqlda(sth, imp_sth, param, vp ? *vp : &PL_sv_undef, 0);
        }
        if (!bound)
        {
            av_store(r.status, k, ib_batch_take_error(sth, imp_sth));
            continue;
        }
        Zero(r.row, r.nfields, ib_batch_field);     /* memcmp: no padding */
        for (i = 0; i < r.nfields && fits; i++)
            fits = ib_batch_field_of(imp_sth, i, &r.row[i]);
        if (!fits)
            continue;

        /* another layout, or the buffer is full: run what is there */
        if (r.batch
            && (memcmp(r.row, r.layout, r.nfields * sizeof(ib_batch_field))
                || (unsigned long) (r.count + 1) * r.msg_len > IB_BATCH_FLUSH))
        {
            if (!(ok = ib_batch_flush(sth, imp_sth, imp_dbh, &r)))
                break;
        }
        if (!r.batch && !ib_batch_open(sth, imp_sth, imp_dbh, &r))
        {
            if (imp_dbh->no_batch)
                break;
            continue;
        }

        Zero(r.msg, r.msg_len, unsigned char);
        for (i = 0; i < r.nfields; i++)
        {
            XSQLVAR *var = &imp_sth->in_sqlda->sqlvar[i];
            unsigned char *to = r.msg + IMessageMetadata_getOffset(r.meta, r.st, i);
            short *null = (short *) (r.msg + IMessageMetadata_getNullOffset(r.meta, r.st, i));

            if (!var->sqlind || *(var->sqlind) == -1)
                *null = -1;
            else if (!var->sqldata)
                ;                       /* "? IS NULL": only the indicator */
            else if (r.row[i].coerced)
            {
                *(ISC_USHORT *) to = (ISC_USHORT) var->sqllen;
                Copy(var->sqldata, to + 2, var->sqllen, char);
            }
            else
                Copy(var->sqldata, to, ib_var_bytes(var), char);
        }
        IBatch_add(r.batch, r.st, 1, r.msg);
        if (IStatus_getState(r.st) & IStatus_STATE_ERRORS)
        {
            IStatus_init(r.st);
            continue;
        }
        r.rows[r.count++] = (int) k;
    }

    if (ok)
        ok = ib_batch_flush(sth, imp_sth, imp_dbh, &r);

done:
    ib_batch_close(&r);
    if (r.tr)
        ITransaction_release(r.tr);
    if (r.stmt)
        IStatement_release(r.stmt);
    IStatus_dispose(r.st);
    Safefree(r.layout);
    Safefree(r.row);
    Safefree(r.rows);

    /* as after execute of a DML statement */
    if (ok && DBIc_has(imp_dbh, DBIcf_AutoCommit) && imp_dbh->tr)
        ok = ib_commit_transaction(sth, imp_dbh);

    if (!ok)
        return NULL;
    av_fill(r.status, n - 1);
    return r.status;
#else
    do_error(sth, 2, "batches: " IB_NO_SCROLL_MSG);
    return NULL;
#endif
}

/* $sth->func($where, $n, 'fb_scroll'): where the next fetch goes */
int ib_scroll_set(SV *sth, imp_sth_t *imp_sth, int op, int arg)
{
#ifdef HAVE_FB_C_API
    if (!imp_sth->scroll_rs || !DBIc_ACTIVE(imp_sth))
    {
        do_error(sth, 2, imp_sth->scrollable
            ? "fb_scroll: the statement has no open cursor (execute it first)"
            : "fb_scroll: the statement was not prepared with fb_scrollable");
        return FALSE;
    }
    imp_sth->scroll_op  = op;
    imp_sth->scroll_arg = arg;
    return TRUE;
#else
    do_error(sth, 2, "fb_scroll: " IB_NO_SCROLL_MSG);
    return FALSE;
#endif
}

/* fb_timeout value in milliseconds; undef or 0 is no timeout */
static unsigned long ib_timeout_value(SV *value)
{
    IV ms = (value && SvOK(value)) ? SvIV(value) : 0;

    if (ms < 0)
        croak("fb_timeout: the timeout must not be negative");
#ifndef HAVE_FB_TIMEOUT
    if (ms > 0)
        croak("fb_timeout needs a Firebird 4.0 or later client library");
#endif
    return (unsigned long) ms;
}

/* a connection option from the DSN, else from the connect() attributes */
static SV *ib_login_option(HV *dsn, SV *attr, const char *name, I32 len)
{
    SV **svp = hv_fetch(dsn, name, len, FALSE);

    if (!svp && attr && SvROK(attr) && SvTYPE(SvRV(attr)) == SVt_PVHV)
        svp = hv_fetch((HV *) SvRV(attr), name, len, FALSE);

    return (svp && SvOK(*svp)) ? *svp : NULL;
}

int dbd_db_login6(SV *dbh, imp_dbh_t *imp_dbh, char *dbname, char *uid,
                  char *pwd, SV *attr)
{
    dTHR;

    ISC_STATUS status[ISC_STATUS_LENGTH];

    HV *hv;
    SV *sv;
    SV **svp;  /* versatile scalar storage */

    unsigned short ib_dialect, ib_cache;
    bool ib_db_triggers = true;
    char *ib_role;
    char ISC_FAR *dpb_buffer, *dpb;
    int connect_timeout = 0;
    SV *dpb_opt[IB_DPB_OPTIONS];
    unsigned int i;

    char ISC_FAR *database;

    STRLEN len, db_len; /* for SvPV */

    char  dbkey_scope   = 0;
    short dpb_length    = 0;
    unsigned int buflen = 0;   /* buffer size is dynamic */
    imp_dbh->db         = 0L;
    imp_dbh->tr         = 0L;
    imp_dbh->tpb_buffer = NULL;
    imp_dbh->tpb_length = 0;
    imp_dbh->sth_ddl    = 0;

    imp_dbh->soft_commit = 0; /* use soft commit (isc_commit_retaining)? */

    imp_dbh->ib_enable_utf8 = FALSE;
    imp_dbh->ib_bignum = FALSE;
    imp_dbh->ib_dbi_metadata = FALSE;
    imp_dbh->ib_auto_returning = FALSE;
    imp_dbh->timeout = 0;
    imp_dbh->timeout_set = FALSE;
    imp_dbh->last_returning = NULL;
    imp_dbh->ods = 0;
    imp_dbh->tr_serial = 0;
    imp_dbh->open_blobs = 0;
    imp_dbh->blob_tr_serial = 0;

    /* default date/time formats
       +     *
     * Old API:  dateformat ........ %c
     *           timeformat ........ (none)
     *           timestampformat ... (none)
     *
     * v6 API:   dateformat ........ %x
     *           timeformat ........ %X
     *           timestampformat ... %c
     */
    Newxz(imp_dbh->dateformat, 3, char);
    strcpy(imp_dbh->dateformat, "%x");

    Newxz(imp_dbh->timeformat, 3, char);
    strcpy(imp_dbh->timeformat, "%X");

    Newxz(imp_dbh->timestampformat, 3, char);
    strcpy(imp_dbh->timestampformat, "%c");

    /* linked list */
    imp_dbh->first_sth = NULL;
    imp_dbh->last_sth  = NULL;
    imp_dbh->first_event = NULL;

    /* save the current context for thread/multiplicy safety */
#if defined(USE_THREADS) || defined(USE_ITHREADS) || defined(MULTIPLICITY)
    imp_dbh->context = PERL_GET_CONTEXT;
#endif

    /* Parse DSN and init values */
    sv = DBIc_IMP_DATA(imp_dbh);

    if (!sv || !SvROK(sv))
        return FALSE;

    hv = (HV*) SvRV(sv);
    if (SvTYPE(hv) != SVt_PVHV)
        return FALSE;

    if (uid != NULL) {
        DPB_PREP_STRING(buflen, uid);
    }

    if (pwd != NULL) {
        DPB_PREP_STRING(buflen, pwd);
    }

    /* does't go to DPB -> no buflen inc */
    if ((svp = hv_fetch(hv, "database", 8, FALSE)))
        database = SvPV(*svp, db_len);
    else database = NULL;


    /* role, cache, charset, sqldialect */

    if ((svp = hv_fetch(hv, "ib_dialect", 10, FALSE)))
        ib_dialect = (unsigned short) SvIV(*svp);
    else
        ib_dialect = DEFAULT_SQL_DIALECT;
    DPB_PREP_INTEGER(buflen);


    if ((svp = hv_fetch(hv, "ib_cache", 8, FALSE)))
    {
        ib_cache = (unsigned short) SvIV(*svp);
        DPB_PREP_INTEGER(buflen);
    }
    else
        ib_cache = 0;

    if ((svp = hv_fetch(hv, "ib_charset", 10, FALSE)))
    {
        char *p = SvPV(*svp, len);
        DPB_PREP_STRING_LEN(buflen, len);

        Newx(imp_dbh->ib_charset, len+1, char);
        strncpy(imp_dbh->ib_charset, p, len);
        *(imp_dbh->ib_charset + len) = '\0';
    }
    else {
        imp_dbh->ib_charset = NULL;
    }

    if ((svp = hv_fetch(hv, "ib_role", 7, FALSE)))
    {
        ib_role = SvPV(*svp, len);
        DPB_PREP_STRING_LEN(buflen, len);
    }
    else
        ib_role = NULL;

    if ((svp = hv_fetch(hv, "ib_dbkey_scope", 14, FALSE)))
    {
        dbkey_scope = (char)SvIV(*svp);
        if (dbkey_scope)
            DPB_PREP_INTEGER(buflen);
    }

    if ((svp = hv_fetch(hv, "timeout", 7, FALSE)))
    {
        int val = SvIV(*svp);
        if (val <= 0) croak("Positive timeout required");

        connect_timeout = val;
        DPB_PREP_INTEGER(buflen);
    }

    if ((sv = ib_login_option(hv, attr, "ib_db_triggers", 14)))
    {
        ib_db_triggers = SvTRUE(sv);
        if (!ib_db_triggers)
            DPB_PREP_BYTE(buflen);
    }

    for (i = 0; i < IB_DPB_OPTIONS; i++)
    {
        dpb_opt[i] = ib_login_option(hv, attr, ib_dpb_options[i].name,
                                     ib_dpb_options[i].len);
        if (!dpb_opt[i])
            continue;

        if (ib_dpb_options[i].is_int)
            DPB_PREP_INTEGER(buflen);
        else
        {
            (void) SvPV(dpb_opt[i], len);
            if (len > 255)
                croak("fb_%s: value too long (%lu bytes, at most 255)",
                      ib_dpb_options[i].name + 3, (unsigned long) len);
            DPB_PREP_STRING_LEN(buflen, len);
        }
    }

    /* add length of other parameters to needed buflen */
    buflen += 1; /* dbpversion */

    DBI_TRACE_imp_xxh(imp_dbh, 2, (DBIc_LOGPIO(imp_dbh), "dbd_db_login6\n"));

    /* Allocate DPB */
    Newx(dpb_buffer, buflen, char);

    /* Default SQL dialect for every statement  */
    imp_dbh->sqldialect = ib_dialect;

    /* Fill DPB */
    dpb = dpb_buffer;
    *dpb++ = isc_dpb_version1;

    DPB_FILL_STRING(dpb, isc_dpb_user_name, uid);

    DPB_FILL_STRING(dpb, isc_dpb_password, pwd);

    if (ib_cache)
    {
        /*
         * Safety check: Do not allocate a cache buffer greater than
         * 10000 pages, so we don't exhaust memory inadvertently.
         */
        if (ib_cache > 10000) ib_cache = 10000;
        DPB_FILL_INTEGER(dpb, isc_dpb_num_buffers, ib_cache);
    }

    DPB_FILL_INTEGER(dpb, isc_dpb_sql_dialect, ib_dialect);

    if (dbkey_scope)
    {
        DPB_FILL_INTEGER(dpb, isc_dpb_dbkey_scope, dbkey_scope);
    }

    if (imp_dbh->ib_charset)
    {
        DPB_FILL_STRING(dpb, isc_dpb_lc_ctype, imp_dbh->ib_charset);
    }

    if (ib_role)
    {
        DPB_FILL_STRING(dpb, isc_dpb_sql_role_name, ib_role);
    }

    if (connect_timeout)
    {
        DPB_FILL_INTEGER(dpb, isc_dpb_connect_timeout, connect_timeout);
    }

    if (!ib_db_triggers)
    {
        DPB_FILL_BYTE(dpb, isc_dpb_no_db_triggers, 1);
    }

    for (i = 0; i < IB_DPB_OPTIONS; i++)
    {
        if (!dpb_opt[i])
            continue;

        if (ib_dpb_options[i].is_int)
        {
            DPB_FILL_INTEGER(dpb, ib_dpb_options[i].code, SvIV(dpb_opt[i]));
        }
        else
        {
            char *p = SvPV(dpb_opt[i], len);
            DPB_FILL_STRING_LEN(dpb, ib_dpb_options[i].code, p, len);
        }
    }

    dpb_length = dpb - dpb_buffer;

    if ( dpb_length != buflen ) {
        fprintf(stderr, "# db_login6: %d != %d\n", dpb_length, buflen);
        fflush(stderr);
        abort();
    }

    DBI_TRACE_imp_xxh(imp_dbh, 3, (DBIc_LOGPIO(imp_dbh), "dbd_db_login6: attaching to database %s..\n", database));

    isc_attach_database(status,           /* status vector */
                        db_len,
                        database,         /* connect string */
                        &(imp_dbh->db),   /* ref to db handle */
                        dpb_length,       /* length of dpb */
                        dpb_buffer);      /* connect options */

    /* freeing database parameter buffer */
    Safefree(dpb_buffer);

    /* return false on failed attach */
    if (ib_error_check(dbh, status))
        return FALSE;

    imp_dbh->charset_bytes_per_char = NULL;

    DBI_TRACE_imp_xxh(imp_dbh, 3, (DBIc_LOGPIO(imp_dbh), "dbd_db_login6: success attaching.\n"));

    /* Tell DBI, that dbh->destroy should be called for this handle */
    DBIc_IMPSET_on(imp_dbh);

    /* Tell DBI, that dbh->disconnect should be called for this handle */
    DBIc_ACTIVE_on(imp_dbh);

    return TRUE;
}


int dbd_db_login(SV *dbh, imp_dbh_t *imp_dbh, char *dbname, char  *uid,
                 char *pwd)
{
    return dbd_db_login6(dbh, imp_dbh, dbname, uid, pwd, Nullsv);
}


int dbd_db_ping(SV *dbh)
{
    D_imp_dbh(dbh);
    ISC_STATUS status[ISC_STATUS_LENGTH];

    char buffer[100];
    char req[] = {
        isc_info_ods_version,
        isc_info_end
    };

    DBI_TRACE_imp_xxh(imp_dbh, 1, (DBIc_LOGPIO(imp_dbh), "dbd_db_ping\n"));

    if (!imp_dbh->db)
        return FALSE;

    /*
     * A failed ping only returns false: it does not set err, so it neither
     * dies under RaiseError nor warns under PrintError.
     */
#if defined(FB_API_VER) && FB_API_VER >= 25
    /* fb_ping: one round trip, no transaction, nothing to parse */
    if (fb_ping(status, &(imp_dbh->db)) == 0)
        return TRUE;

    /* a server or provider without fb_ping: ask for database info instead */
    if (status[1] != isc_unavailable && status[1] != isc_wish_list)
    {
        DBI_TRACE_imp_xxh(imp_dbh, 1, (DBIc_LOGPIO(imp_dbh),
            "dbd_db_ping: fb_ping failed, error %ld\n", (long) status[1]));
        return FALSE;
    }
#endif

    if (isc_database_info(status, &(imp_dbh->db), sizeof(req), req, sizeof(buffer), buffer))
    {
        DBI_TRACE_imp_xxh(imp_dbh, 1, (DBIc_LOGPIO(imp_dbh),
            "dbd_db_ping: isc_database_info failed, error %ld\n", (long) status[1]));
        return FALSE;
    }
    return TRUE;
}


/*
 * Event callbacks
 *
 * Firebird calls the function given to isc_que_events from a thread of its
 * own. The Perl interpreter belongs to the thread of the program, so no Perl
 * code can run there, and nothing of Perl's may be used. That function,
 * ib_event_ast, only notes the new counts, sets the flag that Perl looks at
 * between two operations, as a signal does, and wakes the thread of the
 * program should it sleep. The callback is called by ib_event_deliver, in
 * the thread of the program.
 *
 * isc_cancel_events is never called: Firebird takes a registration off its
 * list, and only then calls the function. A cancel in between frees what the
 * thread of Firebird still uses, and the program crashes. Instead the
 * registration is left without an owner, until its event comes, or the
 * connection ends, or the same events are registered again, which takes it
 * back.
 *
 * A registration is known to Firebird by a number, not by its address, so
 * that it can be freed at any time: a call that comes late finds nothing.
 */

typedef struct ib_reg_st
{
    struct ib_reg_st *next;
    UV              serial;
    isc_db_handle   db;
    void            *perl;              /* the interpreter */
    IB_EVENT        *owner;             /* NULL: nobody waits for it */
    int             fired;
    int             length;             /* of the two buffers */
    unsigned char   *block;             /* the counts it was made with */
    unsigned char   *result;            /* ... and the new ones */
    int             got;                /* bytes in result */
#ifdef WIN32
    DWORD           thread;
#elif defined(__linux__)
    pid_t           thread;
#else
    pthread_t       thread;
#endif
} IB_REG;

/* all of them, of all interpreters: guarded by the lock, which is never held
   during a call of Perl or Firebird */
static IB_REG *ib_regs = NULL;
static UV      ib_reg_serial = 0;

#ifdef WIN32

static CRITICAL_SECTION ib_reg_mutex;
static LONG volatile    ib_reg_mutex_state = 0;

void ib_event_boot(void)
{
    /* once for the process, whatever threads load the driver */
    if (InterlockedCompareExchange((LONG *) &ib_reg_mutex_state, 1, 0) == 0)
    {
        InitializeCriticalSection(&ib_reg_mutex);
        InterlockedExchange((LONG *) &ib_reg_mutex_state, 2);
    }
    while (InterlockedCompareExchange((LONG *) &ib_reg_mutex_state, 2, 2) != 2)
        Sleep(0);
}

#define ib_reg_lock()       EnterCriticalSection(&ib_reg_mutex)
#define ib_reg_unlock()     LeaveCriticalSection(&ib_reg_mutex)
#define ib_reg_lock_ast()   EnterCriticalSection(&ib_reg_mutex)

#else

static pthread_mutex_t ib_reg_mutex = PTHREAD_MUTEX_INITIALIZER;
static pid_t           ib_reg_pid = 0;

void ib_event_boot(void)
{
    if (!ib_reg_pid)
        ib_reg_pid = getpid();
}

static void ib_reg_lock(void)
{
    if (ib_reg_pid != getpid())
    {
        /* A forked child: the registrations are the parent's, and its
           Firebird thread may have held the lock */
        static const pthread_mutex_t unlocked = PTHREAD_MUTEX_INITIALIZER;
        ib_reg_mutex = unlocked;
        ib_regs      = NULL;
        ib_reg_pid   = getpid();
    }
    pthread_mutex_lock(&ib_reg_mutex);
}

#define ib_reg_unlock()     pthread_mutex_unlock(&ib_reg_mutex)
#define ib_reg_lock_ast()   pthread_mutex_lock(&ib_reg_mutex)

/*
 * The signal that ends a sleep() or another system call when an event comes.
 * SIGURG: without a handler it does nothing. It is not sent when the program
 * has a handler of its own for it.
 */
static void ib_event_signal(int sig)
{
    PERL_UNUSED_VAR(sig);
}

static void ib_event_signal_on(void)
{
    struct sigaction sa;

    if (sigaction(SIGURG, NULL, &sa) == 0 && !(sa.sa_flags & SA_SIGINFO)
        && sa.sa_handler == SIG_DFL)
    {
        memset(&sa, 0, sizeof(sa));
        sa.sa_handler = ib_event_signal;    /* (and no SA_RESTART) */
        sigemptyset(&sa.sa_mask);
        sigaction(SIGURG, &sa, NULL);
    }
}

#endif

#ifdef MULTIPLICITY
#  define IB_PERL           ((void *) PERL_GET_CONTEXT)
#  define IB_OF_PERL(p, v)  (((PerlInterpreter *) (p))->I##v)
#else
#  define IB_PERL           NULL
#  define IB_OF_PERL(p, v)  (PL_##v)
#endif

#ifdef WIN32
/* a number that is no signal on Windows (NUM05 in Perl, and NUM06 for
   DBD::FirebirdEmbedded) */
#  define IB_EVENT_SIGNAL   (sizeof(FB_BLOB_CLASS) > sizeof("DBD::Firebird") + 8 ? 6 : 5)
#endif

/* Have Perl deliver the event, called with the lock held, so the interpreter
   is there: see ib_event_perl_ends */
static void ib_event_wake(IB_REG *reg)
{
#ifdef WIN32
    IB_OF_PERL(reg->perl, psig_pend)[IB_EVENT_SIGNAL] = 1;
    IB_OF_PERL(reg->perl, sig_pending) = 1;
    /* Perl's sleep() looks for signals when a message comes. This one, of no
       timer, has no other effect */
    PostThreadMessage(reg->thread, WM_TIMER, 0, 0);
#else
    struct sigaction sa;

    IB_OF_PERL(reg->perl, sig_pending) = 1;
    if (sigaction(SIGURG, NULL, &sa) == 0 && !(sa.sa_flags & SA_SIGINFO)
        && sa.sa_handler == ib_event_signal)
    {
#  ifdef __linux__
        syscall(SYS_tgkill, getpid(), reg->thread, SIGURG);
#  else
        pthread_kill(reg->thread, SIGURG);
#  endif
    }
#endif
}

/* called by Firebird, in its thread */
static ISC_EVENT_CALLBACK ib_event_ast(void *arg,
#if defined(INCLUDE_TYPES_PUB_H) || defined(FIREBIRD_IMPL_TYPES_PUB_H)
ISC_USHORT length, const ISC_UCHAR *updated
#else
short length, char ISC_FAR *updated
#endif
)
{
    IB_REG *reg;

    ib_reg_lock_ast();
    for (reg = ib_regs; reg; reg = reg->next)
        if (reg->serial == PTR2UV(arg))
            break;
    if (reg && !reg->fired)
    {
        reg->got = 0;
        if (updated && length > 0 && length <= reg->length)
        {
            memcpy(reg->result, updated, length);
            reg->got = length;
        }
        reg->fired = 1;
        if (reg->owner)
            ib_event_wake(reg);
    }
    ib_reg_unlock();
    return (0);
}

static void ib_reg_free(IB_REG *reg)
{
    while (reg)
    {
        IB_REG *next = reg->next;
        Safefree(reg->block);
        Safefree(reg->result);
        Safefree(reg);
        reg = next;
    }
}

/* Take registrations off the list, for ib_reg_free: with the lock held. All
   of one connection, or those of this interpreter whose event came when
   nobody waited for it */
static IB_REG *ib_reg_take(isc_db_handle db)
{
    void    *perl = IB_PERL;
    IB_REG **p = &ib_regs, *taken = NULL;

    while (*p)
    {
        IB_REG *reg = *p;
        if (reg->perl == perl
            && (db ? reg->db == db : reg->fired && !reg->owner))
        {
            *p = reg->next;
            reg->next = taken;
            taken = reg;
        }
        else
            p = &reg->next;
    }
    return taken;
}

/* Ask Firebird for the next event, or take back a registration */
static int ib_event_queue(imp_dbh_t *imp_dbh, IB_EVENT *ev, ISC_STATUS *status)
{
    ISC_LONG id = 0;
    IB_REG  *reg, *old;
    UV       serial;

#ifndef WIN32
    ib_event_signal_on();
#endif
    Newxz(reg, 1, IB_REG);
    Newx(reg->block,  ev->epb_length, unsigned char);
    Newx(reg->result, ev->epb_length, unsigned char);
    Copy((unsigned char *) ev->event_buffer, reg->block, ev->epb_length, unsigned char);
    reg->length = ev->epb_length;
    reg->db     = imp_dbh->db;
    reg->perl   = IB_PERL;
    reg->owner  = ev;
#ifdef WIN32
    reg->thread = GetCurrentThreadId();
#elif defined(__linux__)
    reg->thread = (pid_t) syscall(SYS_gettid);
#else
    reg->thread = pthread_self();
#endif

    status[0] = status[1] = 0;
    ib_reg_lock();
    {
        IB_REG *unused = ib_reg_take(0);
        for (old = ib_regs; old; old = old->next)
            if (!old->owner && !old->fired && old->perl == reg->perl
                && old->db == reg->db && old->length == reg->length
                && memcmp(old->block, reg->block, reg->length) == 0)
                break;
        if (old)
        {
            old->owner  = ev;
            old->thread = reg->thread;
            reg->next   = unused;
        }
        else
        {
            if (++ib_reg_serial == 0)
                ++ib_reg_serial;
            reg->serial = ib_reg_serial;
            reg->next   = ib_regs;
            ib_regs     = reg;
            reg         = unused;
        }
        serial = ib_reg_serial;
    }
    ib_reg_unlock();
    ib_reg_free(reg);
    if (old)
        return TRUE;

    isc_que_events(status, &(imp_dbh->db), &id, ev->epb_length, ev->event_buffer,
                   (ISC_EVENT_CALLBACK) ib_event_ast, INT2PTR(void *, serial));
    if (status[0] == 1 && status[1])
    {
        IB_REG **p;
        reg = NULL;
        ib_reg_lock();
        for (p = &ib_regs; *p; p = &(*p)->next)
            if ((*p)->serial == serial)
            {
                reg = *p;
                *p = reg->next;
                reg->next = NULL;
                break;
            }
        ib_reg_unlock();
        ib_reg_free(reg);
        return FALSE;
    }
    return TRUE;
}

/* no more callbacks for this event handle */
void ib_event_stop(IB_EVENT *ev)
{
    IB_REG *reg;

    ev->state = INACTIVE;
    ib_reg_lock();
    for (reg = ib_regs; reg; reg = reg->next)
        if (reg->owner == ev)
            reg->owner = NULL;
    reg = ib_reg_take(0);
    ib_reg_unlock();
    ib_reg_free(reg);
}

static void ib_event_lost(IB_EVENT *ev, const char *why)
{
    ev->state = INACTIVE;
    warn("DBD::Firebird: no more event callbacks: %s\n", why);
}

/* The event of a handle came: call its callback and ask for the next one */
static void ib_event_call(IB_EVENT *ev, IB_REG *reg)
{
    dTHX;
    ISC_STATUS status[ISC_STATUS_LENGTH];
    ISC_ULONG  ecount[MAX_EVENTS];
    HV        *posted;
    int        i, go_on = 1;

    if (ev->state != ACTIVE || !ev->dbh || !ev->perl_cb)
        return;
    if (reg->got != ev->epb_length)
    {
        ib_event_lost(ev, "the connection was lost");
        return;
    }
    Copy(reg->result, (unsigned char *) ev->result_buffer, reg->got, unsigned char);
    isc_event_counts(ecount, ev->epb_length, ev->event_buffer, ev->result_buffer);

    ENTER;
    SAVETMPS;
    posted = newHV();
    sv_2mortal((SV *) posted);
    for (i = 0; i < ev->num; i++)
        if (ecount[i])
            (void) hv_store(posted, ev->names[i], strlen(ev->names[i]),
                            newSVuv(ecount[i]), 0);

    /* (none: a registration taken back, of events counted before) */
    if (HvKEYS(posted))
    {
        dSP;
        SV *ret, *err;

        /* the callback may drop the event handle, or disconnect */
        sv_2mortal(SvREFCNT_inc(ev->self));
        save_scalar(PL_errgv);          /* local $@ */
        ev->exec_cb = 1;

        PUSHSTACKi(PERLSI_SIGNAL);
        PUSHMARK(SP);
        XPUSHs(sv_2mortal(newRV_inc((SV *) posted)));
        PUTBACK;
        i = call_sv(ev->perl_cb, G_SCALAR | G_EVAL);
        SPAGAIN;
        ret = i > 0 ? POPs : &PL_sv_undef;
        go_on = SvTRUE(ret) ? 1 : 0;
        PUTBACK;
        POPSTACK;

        ev->exec_cb = 0;
        err = ERRSV;
        if (SvTRUE(err))
        {
            go_on = 0;
            warn("DBD::Firebird: the event callback died: %s", SvPV_nolen(err));
        }
    }

    if (!go_on)
        ev->state = INACTIVE;
    else if (ev->state == ACTIVE && ev->dbh
             && !ib_event_queue(ev->dbh, ev, status))
    {
        char *msg = ib_error_decode(status);
        ib_event_lost(ev, msg ? msg : "unknown error");
    }
    FREETMPS;
    LEAVE;
}

/* call the callbacks of the events that came */
static void ib_event_deliver(void)
{
    void *perl = IB_PERL;
    UV    last = 0;
    int   saved_errno = errno;

    for (;;)
    {
        IB_REG **p, **found = NULL, *reg = NULL;

        ib_reg_lock();
        if (!last)
            last = ib_reg_serial;
        /* The oldest first. Not those made meanwhile, so that the program
           goes on even when events come all the time */
        for (p = &ib_regs; *p; p = &(*p)->next)
            if ((*p)->fired && (*p)->owner && (*p)->perl == perl && (*p)->serial <= last
                && (!found || (*p)->serial < (*found)->serial))
                found = p;
        if (found)
        {
            reg = *found;
            *found = reg->next;
            reg->next = NULL;
        }
        ib_reg_unlock();
        if (!reg)
            break;
        {
            dTHX;
            ENTER;
            SAVEDESTRUCTOR(ib_reg_free, reg);
            ib_event_call(reg->owner, reg);
            LEAVE;
        }
    }
    errno = saved_errno;
}

/*
 * How Perl gets here: PL_signalhook is called between two operations when
 * PL_sig_pending is set. On Windows sleep() and others do without the hook,
 * so there it is the function that handles the signals.
 */

/* what was there before, for each interpreter. (The key has an address, as
   DBD::FirebirdEmbedded is another copy of this) */
static SV *ib_event_previous(pTHX_ int create)
{
    char  key[64];
    SV  **svp;

    sprintf(key, "DBD::Firebird/events/%p", (void *) &ib_regs);
    svp = hv_fetch(PL_modglobal, key, strlen(key), create);
    return svp ? *svp : NULL;
}

#ifdef WIN32

static Signal_t ib_event_hook(int sig)
{
    if (sig == IB_EVENT_SIGNAL)
        ib_event_deliver();
    else
    {
        dTHX;
        SV *previous = ib_event_previous(aTHX_ 0);
        if (previous)
            (*INT2PTR(Sighandler_t, SvIV(previous)))(sig);
    }
}

#  define IB_HOOK       PL_sighandlerp
#  define IB_HOOK_TYPE  Sighandler_t

#else

typedef void (*ib_hook_t)(pTHX);

/* an event that came while signals were handled, which cleared the flag */
static void ib_event_flag(pTHX_ void *unused)
{
    IB_REG *reg;
    void   *perl = IB_PERL;

    PERL_UNUSED_VAR(unused);
    ib_reg_lock();
    for (reg = ib_regs; reg; reg = reg->next)
        if (reg->fired && reg->owner && reg->perl == perl)
            PL_sig_pending = 1;
    ib_reg_unlock();
}

static void ib_event_hook(pTHX)
{
    SV *previous = ib_event_previous(aTHX_ 0);

    if (previous)
    {
        ENTER;                          /* (a signal handler may die) */
        SAVEDESTRUCTOR_X(ib_event_flag, NULL);
        (*INT2PTR(ib_hook_t, SvIV(previous)))(aTHX);
        LEAVE;
    }
    else
        PL_sig_pending = 0;
    ib_event_deliver();
}

#  define IB_HOOK       PL_signalhook
#  define IB_HOOK_TYPE  ib_hook_t

#endif

/* the interpreter ends */
static void ib_event_perl_ends(pTHX_ void *unused)
{
    void    *perl = IB_PERL;
    IB_REG **p, *ended = NULL;

    PERL_UNUSED_VAR(unused);
    ib_reg_lock();
    for (p = &ib_regs; *p; )
    {
        IB_REG *reg = *p;
        if (reg->perl == perl)
        {
            *p = reg->next;
            reg->next = ended;
            ended = reg;
        }
        else
            p = &reg->next;
    }
    ib_reg_unlock();
    ib_reg_free(ended);
}

static void ib_event_install(void)
{
    dTHX;
    SV *previous = ib_event_previous(aTHX_ 1);

    /* A new thread has a copy of PL_modglobal, the hook, and the list of
       call_atexit; the hook is missing there in old versions of Perl */
    if (!SvOK(previous))
    {
        sv_setiv(previous, PTR2IV(IB_HOOK));
        call_atexit(ib_event_perl_ends, NULL);
    }
    else if (SvIV(previous) != PTR2IV(IB_HOOK))
        return;
    IB_HOOK = (IB_HOOK_TYPE) ib_event_hook;
}

int ib_event_start(SV *dbh, imp_dbh_t *imp_dbh, IB_EVENT *ev)
{
    ISC_STATUS status[ISC_STATUS_LENGTH];

    ib_event_install();
    ev->state = ACTIVE;
    if (!ib_event_queue(imp_dbh, ev, status))
    {
        ev->state = INACTIVE;
        ib_error_check(dbh, status);
        return FALSE;
    }
    return TRUE;
}

void ib_event_link(imp_dbh_t *imp_dbh, IB_EVENT *ev)
{
    ev->dbh  = imp_dbh;
    ev->next = imp_dbh->first_event;
    imp_dbh->first_event = ev;
}

/* the event handle ends */
void ib_event_free(IB_EVENT *ev)
{
    int i;

    if (ev->dbh)
    {
        IB_EVENT **p;
        for (p = &(ev->dbh->first_event); *p; p = &(*p)->next)
            if (*p == ev)
            {
                *p = ev->next;
                break;
            }
        ev->dbh = NULL;
    }
    if (ev->perl_cb)
    {
        ib_event_stop(ev);
        SvREFCNT_dec(ev->perl_cb);
        ev->perl_cb = NULL;
    }
    if (ev->names)
    {
        for (i = 0; i < ev->num; i++)
            Safefree(ev->names[i]);
        Safefree(ev->names);
        ev->names = NULL;
    }
    if (ev->event_buffer)
        isc_free((void *) ev->event_buffer);
    if (ev->result_buffer)
        isc_free((void *) ev->result_buffer);
    ev->event_buffer = ev->result_buffer = NULL;
}

/* The connection ends, and its registrations with it. The event handles stay,
   but have no connection any more */
void ib_events_end(imp_dbh_t *imp_dbh)
{
    IB_EVENT *ev = imp_dbh->first_event;

    if (!ev && !ib_regs)
        return;
    while (ev)
    {
        IB_EVENT *next = ev->next;
        ib_event_stop(ev);
        ev->dbh  = NULL;
        ev->next = NULL;
        ev = next;
    }
    imp_dbh->first_event = NULL;
    if (imp_dbh->db)
    {
        IB_REG *reg;
        ib_reg_lock();
        reg = ib_reg_take(imp_dbh->db);
        ib_reg_unlock();
        ib_reg_free(reg);
    }
}


int dbd_db_disconnect(SV *dbh, imp_dbh_t *imp_dbh)
{
    dTHR;
    ISC_STATUS status[ISC_STATUS_LENGTH];

    DBI_TRACE_imp_xxh(imp_dbh, 2, (DBIc_LOGPIO(imp_dbh), "dbd_db_disconnect\n"));

    /* set the database handle to inactive */
    DBIc_ACTIVE_off(imp_dbh);

#ifdef HAVE_FB_C_API
    /* scrollable cursors still open: close them while the attachment is
       there (destroying the statement after the detach would crash) */
    {
        imp_sth_t *s;
        for (s = imp_dbh->first_sth; s != NULL; s = s->next_sth)
            ib_scroll_close(Nullsv, s);
    }
#endif

    /* always do a rollback if there's an open transaction.
     * Firebird requires to close open transactions before
     * detaching a database.
     */
    if (imp_dbh->tr)
    {
        /* rollback and close trans context */
        isc_rollback_transaction(status, &(imp_dbh->tr));
        if (ib_error_check(dbh, status))
            return FALSE;

        imp_dbh->tr = 0L;
    }

    FREE_SETNULL(imp_dbh->ib_charset);
    FREE_SETNULL(imp_dbh->tpb_buffer);
    FREE_SETNULL(imp_dbh->dateformat);
    FREE_SETNULL(imp_dbh->timeformat);
    FREE_SETNULL(imp_dbh->timestampformat);
    FREE_SETNULL(imp_dbh->charset_bytes_per_char);
    if (imp_dbh->last_returning)
    {
        SvREFCNT_dec(imp_dbh->last_returning);
        imp_dbh->last_returning = NULL;
    }

    ib_events_end(imp_dbh);

    /* detach database */
    isc_detach_database(status, &(imp_dbh->db));
    if (ib_error_check(dbh, status))
        return FALSE;

    return TRUE;
}


void dbd_db_destroy (SV *dbh, imp_dbh_t *imp_dbh)
{
    DBI_TRACE_imp_xxh(imp_dbh, 2, (DBIc_LOGPIO(imp_dbh), "dbd_db_destroy\n"));

    if (DBIc_ACTIVE(imp_dbh))
        dbd_db_disconnect(dbh, imp_dbh);

    /* event handles may outlive the database handle */
    ib_events_end(imp_dbh);

    /* Nothing in imp_dbh to be freed   */
    DBIc_IMPSET_off(imp_dbh);
}


int dbd_db_commit (SV *dbh, imp_dbh_t *imp_dbh)
{
    DBI_TRACE_imp_xxh(imp_dbh, 2, (DBIc_LOGPIO(imp_dbh), "dbd_db_commit\n"));

    /* no commit if AutoCommit on */
    if (DBIc_has(imp_dbh, DBIcf_AutoCommit))
        return FALSE;

    /* commit the transaction */
    if (!ib_commit_transaction(dbh, imp_dbh))
        return FALSE;

    DBI_TRACE_imp_xxh(imp_dbh, 3, (DBIc_LOGPIO(imp_dbh), "dbd_db_commit succeed.\n"));

    return TRUE;
}


int dbd_db_rollback(SV *dbh, imp_dbh_t *imp_dbh)
{
    DBI_TRACE_imp_xxh(imp_dbh, 2, (DBIc_LOGPIO(imp_dbh), "dbd_db_rollback\n"));

    /* no rollback if AutoCommit = on */
    if (DBIc_has(imp_dbh, DBIcf_AutoCommit) != FALSE)
        return FALSE;

    /* rollback the transaction */
    if (!ib_rollback_transaction(dbh, imp_dbh))
        return FALSE;

    DBI_TRACE_imp_xxh(imp_dbh, 3, (DBIc_LOGPIO(imp_dbh), "dbd_db_rollback succeed.\n"));

    return TRUE;
}


/*
 * Driver attributes are documented with the fb_ prefix; the old ib_ names
 * still work. Internally they are matched by their ib_ name, so an fb_ key
 * is rewritten into buf.
 */
#define IB_KEYBUF 64
static char *ib_attr_key(SV *keysv, STRLEN *kl, char *buf)
{
    char *key = SvPV(keysv, *kl);

    if (*kl > 3 && *kl < IB_KEYBUF && key[0] == 'f' && key[1] == 'b' && key[2] == '_')
    {
        Copy(key, buf, *kl + 1, char);
        buf[0] = 'i';
        buf[1] = 'b';
        return buf;
    }
    return key;
}

int dbd_db_STORE_attrib(SV *dbh, imp_dbh_t *imp_dbh, SV *keysv, SV *valuesv)
{
    STRLEN  kl;
    char keybuf[IB_KEYBUF];
    char *key   = ib_attr_key(keysv, &kl, keybuf);
    int  on     = SvTRUE(valuesv)? 1: 0;
    int  oldval;
    int  set_frmts = 0;

    DBI_TRACE_imp_xxh(imp_dbh, 2, (DBIc_LOGPIO(imp_dbh), "dbd_db_STORE - %s\n", key));

    /**************************************************************************/
    if ((kl==10) && strEQ(key, "AutoCommit"))
    {
        oldval = DBIc_has(imp_dbh, DBIcf_AutoCommit)? 1: 0;
        DBIc_set(imp_dbh, DBIcf_AutoCommit, on);

        DBI_TRACE_imp_xxh(imp_dbh, 3, (DBIc_LOGPIO(imp_dbh), "dbd_db_STORE: switch AutoCommit from %d to %d\n", oldval, on));

        if (oldval == FALSE && on)
        {
            /* AutoCommit set from 0 to 1, commit any outstanding changes */
            if (imp_dbh->tr)
            {
                if (!ib_commit_transaction(dbh, imp_dbh))
                    return FALSE;

                DBI_TRACE_imp_xxh(imp_dbh, 3, (DBIc_LOGPIO(imp_dbh), "dbd_db_STORE: commit open transaction\n"));
            }
        }

        return TRUE; /* handled */
    }
    /**************************************************************************/
    else if ((kl==13) && strEQ(key, "ib_softcommit"))
    {
        oldval = imp_dbh->soft_commit;

        DBI_TRACE_imp_xxh(imp_dbh, 3, (DBIc_LOGPIO(imp_dbh), "dbd_db_STORE: switch ib_softcommit from %d to %d\n", oldval, on));

        /* set new value */
        imp_dbh->soft_commit = on;

        /* switching softcommit from 1 to 0 -> make a hard commit */
        if (!on && oldval)
        {
            if (imp_dbh->tr)
            {
                if (!ib_commit_transaction(dbh, imp_dbh))
                    return FALSE;

                DBI_TRACE_imp_xxh(imp_dbh, 3, (DBIc_LOGPIO(imp_dbh), "dbd_db_STORE: commit open transaction\n"));
            }
        }
        return TRUE; /* handled */
    }
    else if ((kl==14) && strEQ(key, "ib_enable_utf8")) {
        if (on) {
            if (imp_dbh->ib_charset && strEQ(imp_dbh->ib_charset, "UTF8")) {
                imp_dbh->ib_enable_utf8 = TRUE;
                return TRUE;
            }
            else croak( "fb_enable_utf8 requires fb_charset=UTF8 in DSN (you gave %s)", imp_dbh->ib_charset ? imp_dbh->ib_charset : "<nothing>" );
        }
        else {
            imp_dbh->ib_enable_utf8 = FALSE;
            return TRUE;
        }
    }
    else if ((kl==9) && strEQ(key, "ib_bignum")) {
        if (on) {
            /* Math::BigFloat loads Math::BigInt; croaks if missing */
            load_module(PERL_LOADMOD_NOIMPORT, newSVpvs("Math::BigFloat"), NULL);
        }
        imp_dbh->ib_bignum = on ? TRUE : FALSE;
        return TRUE;
    }
    else if ((kl==15) && strEQ(key, "ib_dbi_metadata")) {
        imp_dbh->ib_dbi_metadata = on ? TRUE : FALSE;
        return TRUE;
    }
    else if ((kl==17) && strEQ(key, "ib_auto_returning")) {
        imp_dbh->ib_auto_returning = on ? TRUE : FALSE;
        return TRUE;
    }
    else if ((kl==10) && strEQ(key, "ib_timeout")) {
        imp_dbh->timeout     = ib_timeout_value(valuesv);
        imp_dbh->timeout_set = TRUE;
        return TRUE;
    }
    else if ((kl==11) && strEQ(key, "ib_time_all"))
        set_frmts = 1;

    /**************************************************************************/
    if (set_frmts || ((kl==13) && strEQ(key, "ib_dateformat")))
    {
        IB_SQLtimeformat(dbh, imp_dbh->dateformat, valuesv);
        if (!set_frmts) return TRUE;
    }
    if (set_frmts || ((kl==13) && strEQ(key, "ib_timeformat")))
    {
        IB_SQLtimeformat(dbh, imp_dbh->timeformat, valuesv);
        if (!set_frmts) return TRUE;
    }
    if (set_frmts || ((kl==18) && strEQ(key, "ib_timestampformat")))
    {
        IB_SQLtimeformat(dbh, imp_dbh->timestampformat, valuesv);
        if (!set_frmts) return TRUE;
    }
    /**************************************************************************/

    if (set_frmts) return TRUE;
    else return FALSE; /* not handled */
}


SV *dbd_db_FETCH_attrib(SV *dbh, imp_dbh_t *imp_dbh, SV *keysv)
{
    STRLEN  kl;
    char    keybuf[IB_KEYBUF];
    char *  key = ib_attr_key(keysv, &kl, keybuf);
    SV *    result = NULL;

    DBI_TRACE_imp_xxh(imp_dbh, 2, (DBIc_LOGPIO(imp_dbh), "dbd_db_FETCH - %s\n", key));

    if ((kl==10) && strEQ(key, "AutoCommit"))
        result = boolSV(DBIc_has(imp_dbh, DBIcf_AutoCommit));
    else if ((kl==13) && strEQ(key, "ib_softcommit"))
        result = boolSV(imp_dbh->soft_commit);
    else if ((kl==14) && strEQ(key, "ib_enable_utf8"))
        result = boolSV(imp_dbh->ib_enable_utf8);
    else if ((kl==9) && strEQ(key, "ib_bignum"))
        result = boolSV(imp_dbh->ib_bignum);
    else if ((kl==15) && strEQ(key, "ib_dbi_metadata"))
        result = boolSV(imp_dbh->ib_dbi_metadata);
    else if ((kl==17) && strEQ(key, "ib_auto_returning"))
        result = boolSV(imp_dbh->ib_auto_returning);
    else if ((kl==10) && strEQ(key, "ib_timeout"))
        result = imp_dbh->timeout_set ? newSVuv(imp_dbh->timeout) : newSV(0);
    else if ((kl==17) && strEQ(key, "ib_last_returning"))
        result = imp_dbh->last_returning
               ? newRV_inc(SvRV(imp_dbh->last_returning)) : newSV(0);
    else if ((kl==13) && strEQ(key, "ib_dateformat"))
        result = newSVpvn(imp_dbh->dateformat, strlen(imp_dbh->dateformat));
    else if ((kl==13) && strEQ(key, "ib_timeformat"))
        result = newSVpvn(imp_dbh->timeformat, strlen(imp_dbh->timeformat));
    else if ((kl==18) && strEQ(key, "ib_timestampformat"))
        result = newSVpvn(imp_dbh->timestampformat,
                          strlen(imp_dbh->timestampformat));
    else if ((kl==11) && strEQ(key, "ib_embedded"))
#ifdef EMBEDDED
        result = &PL_sv_yes;
#else
        result = &PL_sv_no;
#endif

    if (result == NULL)
        return Nullsv;
    else
    {
        if ((result == &PL_sv_yes) || (result == &PL_sv_no))
            return result;
        else
            return sv_2mortal(result);
    }
}


void dbd_preparse(SV *sth, imp_sth_t *imp_sth, char *statement)
{
    ISC_STATUS status[ISC_STATUS_LENGTH];

    DBI_TRACE_imp_xxh(imp_sth, 2, (DBIc_LOGPIO(imp_sth), "Enter dbd_preparse\n"));

    isc_dsql_describe_bind(status, &(imp_sth->stmt), 1, imp_sth->in_sqlda);

    if (ib_error_check(sth, status))
    {
        ib_cleanup_st_prepare(imp_sth);
        return;
    }

    /* realloc in_sqlda and rebind if not enough XSQLVAR for bind params */
    if (imp_sth->in_sqlda->sqld > imp_sth->in_sqlda->sqln)
    {
        IB_alloc_sqlda(imp_sth->in_sqlda, imp_sth->in_sqlda->sqld);
        if (imp_sth->in_sqlda == NULL)
        {
            do_error(sth, 1, "Fail to reallocate in_slqda");
            ib_cleanup_st_prepare(imp_sth);
            return;
        }
        else
        {
            isc_dsql_describe_bind(status, &(imp_sth->stmt), 1, imp_sth->in_sqlda);
            if (ib_error_check(sth, status))
            {
                ib_cleanup_st_prepare(imp_sth);
                return;
            }
        }
    }

    /* bind INT128 / DECFLOAT parameters as text */
    {
        int i;
        for (i = 0; i < imp_sth->in_sqlda->sqld; i++)
            if (ib_coerce_to_text(&imp_sth->in_sqlda->sqlvar[i]))
                DBI_TRACE_imp_xxh(imp_sth, 3, (DBIc_LOGPIO(imp_sth),
                    "dbd_preparse: param %d (INT128/DECFLOAT) bound as text\n", i + 1));
    }

    /* remember the parameter description; see ib_fill_isqlda */
    FREE_SETNULL(imp_sth->in_desc);
    if (imp_sth->in_sqlda->sqld > 0)
    {
        Newx(imp_sth->in_desc, imp_sth->in_sqlda->sqld, XSQLVAR);
        Copy(imp_sth->in_sqlda->sqlvar, imp_sth->in_desc,
             imp_sth->in_sqlda->sqld, XSQLVAR);
    }

    DBI_TRACE_imp_xxh(imp_sth, 3, (DBIc_LOGPIO(imp_sth), "dbd_preparse: describe_bind passed.\n"
                  "dbd_preparse: exit; in_sqlda: sqld: %d, sqln: %d.\n",
                      imp_sth->in_sqlda->sqld, imp_sth->in_sqlda->sqln));

    DBIc_NUM_PARAMS(imp_sth) = imp_sth->in_sqlda->sqld;
}


int dbd_st_prepare(SV *sth, imp_sth_t *imp_sth, char *statement, SV *attribs)
{
    D_imp_dbh_from_sth;
    ISC_STATUS  status[ISC_STATUS_LENGTH];
    int         i;
    short       dtype;
    static char stmt_info[1];
    char        info_buffer[20], count_item;
    XSQLVAR     *var;

    DBI_TRACE_imp_xxh(imp_sth, 2, (DBIc_LOGPIO(imp_sth), "Enter dbd_st_prepare\n"));

    if (!DBIc_ACTIVE(imp_dbh))
    {
        do_error(sth, -1, "Database disconnected");
        return FALSE;
    }

    /* init values */
    count_item = 0;
    imp_sth->count_item  = 0;
    imp_sth->affected    = -1;
    imp_sth->in_sqlda    = NULL;
    imp_sth->out_sqlda   = NULL;
    imp_sth->out_desc    = NULL;
    imp_sth->out_names   = NULL;
    imp_sth->in_names    = NULL;
    imp_sth->out_arrays  = NULL;
    imp_sth->in_arrays   = NULL;
    imp_sth->in_desc     = NULL;
    imp_sth->cursor_name = NULL;
    imp_sth->dml_returning  = FALSE;
    imp_sth->dml_cursor     = FALSE;
    imp_sth->returning_none = FALSE;
    imp_sth->auto_returning = FALSE;

    imp_sth->dateformat      = NULL;
    imp_sth->timestampformat = NULL;
    imp_sth->timeformat      = NULL;

    /* double linked list */
    imp_sth->prev_sth = NULL;
    imp_sth->next_sth = NULL;

    /* the statement timeout defaults to the database handle's */
    imp_sth->timeout     = imp_dbh->timeout;
    imp_sth->timeout_set = imp_dbh->timeout_set;
    imp_sth->blob_stream = FALSE;
    imp_sth->scrollable  = FALSE;
    imp_sth->scroll_rs   = NULL;
    imp_sth->scroll_meta = NULL;
    imp_sth->scroll_msg  = NULL;
    imp_sth->scroll_op   = IB_SCROLL_NEXT;

    /* prepare attributes come with ib_ names: DBD::Firebird::db::prepare
       renames fb_ ones */
    if (attribs)
    {
        SV **svp;

        if ((svp = DBD_ATTRIB_GET_SVP(attribs, "ib_timeout", 10)) != NULL)
        {
            imp_sth->timeout     = ib_timeout_value(*svp);
            imp_sth->timeout_set = TRUE;
        }

        if ((svp = DBD_ATTRIB_GET_SVP(attribs, "ib_blob_stream", 14)) != NULL)
            imp_sth->blob_stream = SvTRUE(*svp) ? TRUE : FALSE;

        if ((svp = DBD_ATTRIB_GET_SVP(attribs, "ib_scrollable", 13)) != NULL)
            imp_sth->scrollable = SvTRUE(*svp) ? TRUE : FALSE;

        if ((svp = DBD_ATTRIB_GET_SVP(attribs, "ib_time_all", 11)) != NULL)
        {
            IB_SQLtimeformat(sth, imp_sth->dateformat, *svp);
            IB_SQLtimeformat(sth, imp_sth->timestampformat, *svp);
            IB_SQLtimeformat(sth, imp_sth->timeformat, *svp);
        }


        if ((svp = DBD_ATTRIB_GET_SVP(attribs, "ib_dateformat", 13)) != NULL)
            IB_SQLtimeformat(sth, imp_sth->dateformat, *svp);

        if ((svp = DBD_ATTRIB_GET_SVP(attribs, "ib_timestampformat", 18)) != NULL)
            IB_SQLtimeformat(sth, imp_sth->timestampformat, *svp);

        if ((svp = DBD_ATTRIB_GET_SVP(attribs, "ib_timeformat", 13)) != NULL)
            IB_SQLtimeformat(sth, imp_sth->timeformat, *svp);

        /* set by DBD::Firebird::db::prepare when it added the RETURNING */
        if ((svp = DBD_ATTRIB_GET_SVP(attribs, "ib_auto_returning", 17)) != NULL
            && SvTRUE(*svp))
            imp_sth->auto_returning = TRUE;
    }


    /* allocate 1 XSQLVAR to in_sqlda */
    IB_alloc_sqlda(imp_sth->in_sqlda, 1);
    if (imp_sth->in_sqlda == NULL)
    {
        do_error(sth, 2, "Fail to allocate in_sqlda");
        return FALSE;
    }

    /* allocate 1 XSQLVAR to out_sqlda */
    IB_alloc_sqlda(imp_sth->out_sqlda, 1);
    if (imp_sth->out_sqlda == NULL)
    {
        do_error(sth, 2, "Fail to allocate out_sqlda");
        ib_cleanup_st_prepare(imp_sth);
        return FALSE;
    }

    /* init statement handle */
    isc_dsql_alloc_statement2(status, &(imp_dbh->db), &(imp_sth->stmt));
    if (ib_error_check(sth, status))
    {
        ib_cleanup_st_prepare(imp_sth);
        return FALSE;
    }

    DBI_TRACE_imp_xxh(imp_sth, 3, (DBIc_LOGPIO(imp_sth), "dbd_st_prepare: sqldialect: %d.\n", imp_dbh->sqldialect));

    if (!imp_dbh->tr)
    {
        /* start a new transaction using current TPB */
        if (!ib_start_transaction(sth, imp_dbh))
        {
            ib_cleanup_st_prepare(imp_sth);
            return FALSE;
        }
    }

    DBI_TRACE_imp_xxh(imp_sth, 3, (DBIc_LOGPIO(imp_sth), "dbd_st_prepare: statement: %s.\n", statement));

    isc_dsql_prepare(status, &(imp_dbh->tr), &(imp_sth->stmt), 0, statement,
                     imp_dbh->sqldialect, imp_sth->out_sqlda);

    if (ib_error_check(sth, status))
    {
        ib_cleanup_st_prepare(imp_sth);
        return FALSE;
    }

    DBI_TRACE_imp_xxh(imp_sth, 3, (DBIc_LOGPIO(imp_sth), "dbd_st_prepare: isc_dsql_prepare succeed..\n"));

    stmt_info[0] = isc_info_sql_stmt_type;
    isc_dsql_sql_info(status, &(imp_sth->stmt), sizeof (stmt_info), stmt_info,
                      sizeof (info_buffer), info_buffer);

    if (ib_error_check(sth, status))
    {
        ib_cleanup_st_prepare(imp_sth);
        return FALSE;
    }

    {
        short l = (short) isc_vax_integer((char *) info_buffer + 1, 2);
        imp_sth->type = isc_vax_integer((char *) info_buffer + 3, l);
    }

    /* sanity check of statement type */
    DBI_TRACE_imp_xxh(imp_sth, 3, (DBIc_LOGPIO(imp_sth), "dbd_st_prepare: statement type: %ld.\n", imp_sth->type));

    switch (imp_sth->type)
    {
        /* Implemented statement types. */
        case isc_info_sql_stmt_select:
        case isc_info_sql_stmt_select_for_upd:
            /*
             * Unfortunately, select count item doesn't work
             * in current versions of Firebird.
             * isql does it literally by fetching everything
             * and counting the number of rows it fetched.
             * Firebird doesn't seem to be able to estimate
             * the number of rows before the client app
             * fetches them all.
             */
             //count_item = isc_info_req_select_count;
             break;

        case isc_info_sql_stmt_insert:
            count_item = isc_info_req_insert_count;
            break;

        case isc_info_sql_stmt_update:
            count_item = isc_info_req_update_count;
            break;

        case isc_info_sql_stmt_delete:
            count_item = isc_info_req_delete_count;
            break;

        case isc_info_sql_stmt_ddl:
        case isc_info_sql_stmt_set_generator:
        case isc_info_sql_stmt_exec_procedure:
        case isc_info_sql_stmt_savepoint:
        case isc_info_sql_stmt_start_trans:
        case isc_info_sql_stmt_commit:
        case isc_info_sql_stmt_rollback:
            /* no count_item to gather */
            break;

        /*
         * Unimplemented statement types. Some may be implemented in the future.
         */
        case isc_info_sql_stmt_get_segment:
        case isc_info_sql_stmt_put_segment:
        default:
            do_error(sth, 10, "Statement type is not implemented in this version of DBD::Firebird");
            ib_cleanup_st_prepare(imp_sth);
            return FALSE;
            break;
    }

    if (imp_sth->scrollable)
    {
#ifdef HAVE_FB_C_API
        if (!ib_oo_client() || imp_sth->type != isc_info_sql_stmt_select)
        {
            do_error(sth, 2, ib_oo_client()
                ? "fb_scrollable needs a SELECT statement (without FOR UPDATE)"
                : "fb_scrollable needs a Firebird 4.0 or later client library");
            /* a prepared statement keeps its tables in use: drop it */
            ib_cleanup_st_prepare(imp_sth);
            return FALSE;
        }
#else
        do_error(sth, 2, "fb_scrollable: " IB_NO_SCROLL_MSG);
        ib_cleanup_st_prepare(imp_sth);
        return FALSE;
#endif
    }

    /* INSERT/UPDATE/DELETE/MERGE ... RETURNING of one row is executed like a
       procedure (isc_dsql_execute2); the row is kept for last_insert_id */
    imp_sth->dml_returning =
        imp_sth->type == isc_info_sql_stmt_exec_procedure && ib_is_dml_text(statement);

    /* Firebird 5.0+: a DML ... RETURNING that can return several rows is
       described as a SELECT and its rows are fetched through a cursor */
    imp_sth->dml_cursor =
        imp_sth->type == isc_info_sql_stmt_select && ib_is_dml_text(statement);

    if (!imp_sth->dml_returning)
        imp_sth->auto_returning = FALSE;
    if (imp_sth->auto_returning)
        count_item = isc_info_req_insert_count;   /* behaves like the INSERT */

    imp_sth->count_item = count_item;

    /* scan statement for '?', ':1' and/or ':foo' style placeholders    */
    /* realloc in_sqlda where needed */
    dbd_preparse(sth, imp_sth, statement);
    if (!imp_sth->in_sqlda)     /* it failed, and cleaned up */
        return FALSE;

    DBI_TRACE_imp_xxh(imp_sth, 3, (DBIc_LOGPIO(imp_sth), "dbd_st_prepare: dbd_describe passed.\n"
                            "out_sqlda: sqld: %d, sqln: %d.\n",
                            imp_sth->out_sqlda->sqld, imp_sth->out_sqlda->sqln));

    /* enough output parameter block ? */
    if (imp_sth->out_sqlda->sqld > imp_sth->out_sqlda->sqln)
    {
        DBI_TRACE_imp_xxh(imp_sth, 3, (DBIc_LOGPIO(imp_sth), "dbd_st_prepare: realloc out_sqlda..\n"));

        IB_alloc_sqlda(imp_sth->out_sqlda, imp_sth->out_sqlda->sqld);

        if (imp_sth->out_sqlda == NULL)
        {
            do_error(sth, IB_ALLOC_FAIL, "Fail to reallocate out_sqlda");
            ib_cleanup_st_prepare(imp_sth);
            return FALSE;
        }
        else
        {
            DBI_TRACE_imp_xxh(imp_sth, 3, (DBIc_LOGPIO(imp_sth), "dbd_st_prepare: calling isc_dsql_describe again..\n"));

            isc_dsql_describe(status, &(imp_sth->stmt), 1, imp_sth->out_sqlda);
            if (ib_error_check(sth, status))
            {
                ib_cleanup_st_prepare(imp_sth);
                return FALSE;
            }

            DBI_TRACE_imp_xxh(imp_sth, 3, (DBIc_LOGPIO(imp_sth), "dbd_st_prepare: success calling isc_dsql_describe.\n"));
        }
    }
    else if (imp_sth->out_sqlda->sqld == 0) /* not a select statement */
    {
        Safefree(imp_sth->out_sqlda);
        imp_sth->out_sqlda = NULL;
    }

    if (imp_sth->out_sqlda)
    {
        /* keep the server's description for the TYPE/SCALE/PRECISION
           attributes before changing any column to text */
        Newx(imp_sth->out_desc, imp_sth->out_sqlda->sqld, XSQLVAR);
        Copy(imp_sth->out_sqlda->sqlvar, imp_sth->out_desc,
             imp_sth->out_sqlda->sqld, XSQLVAR);

        for (i = 0, var = imp_sth->out_sqlda->sqlvar;
             i < imp_sth->out_sqlda->sqld;
             i++, var++)
        {
            /* fetch INT128 / DECFLOAT as text */
            ib_coerce_to_text(var);

            dtype = (var->sqltype & ~1);
            var->sqlind = NULL;

            DBI_TRACE_imp_xxh(imp_sth, 3, (DBIc_LOGPIO(imp_sth), "dbd_st_prepare: field type: %d.\n", dtype));

            /* Alloc space for sqldata */
            Newx(var->sqldata,
                 var->sqllen + (dtype == SQL_VARYING ? sizeof(short) : 0),
                 ISC_SCHAR);

            /* Nullable? */
            if (var->sqltype & 1)
                Newx(var->sqlind, 1, short);
        }
    }


    /* statment is valid -> insert into linked list (at begin) */
    imp_sth->next_sth = imp_dbh->first_sth;

    if (imp_dbh->first_sth == NULL)
        imp_dbh->last_sth = imp_sth;
    else
        imp_dbh->first_sth->prev_sth = imp_sth;

    imp_dbh->first_sth = imp_sth;

    DBI_TRACE_imp_xxh(imp_sth, 3, (DBIc_LOGPIO(imp_sth), "dbd_st_prepare: sth inserted into linked list.\n"));

    /* the columns are described already: make NUM_OF_FIELDS, NAME, TYPE,
       PRECISION, SCALE and NULLABLE available right after prepare */
    DBIc_NUM_FIELDS(imp_sth) = (imp_sth->out_sqlda && !imp_sth->auto_returning)
                               ? imp_sth->out_sqlda->sqld : 0;

    /* tell DBI that we have a real statement handle now */
    DBIc_IMPSET_on(imp_sth);
    return TRUE;
}

int dbd_st_finish_internal(SV *sth, imp_sth_t *imp_sth, int honour_auto_commit)
{
    D_imp_dbh_from_sth;
    ISC_STATUS status[ISC_STATUS_LENGTH];

    DBI_TRACE_imp_xxh(imp_sth, 2, (DBIc_LOGPIO(imp_sth), "dbd_st_finish\n"));

    if (!DBIc_ACTIVE(imp_sth)) /* already finished */
    {
        DBI_TRACE_imp_xxh(imp_sth, 3, (DBIc_LOGPIO(imp_sth), "dbd_st_finish: nothing to do (not active)\n"));
        return TRUE;
    }

#ifdef HAVE_FB_C_API
    if (imp_sth->scroll_rs)
        ib_scroll_close(sth, imp_sth);
    else
#endif
    /* Close the cursor, not drop the statement! */
    if (imp_sth->type != isc_info_sql_stmt_exec_procedure) {
        isc_dsql_free_statement(status, (isc_stmt_handle *)&(imp_sth->stmt), DSQL_close);

        /* Ignore errors when closing already closed cursor (sqlcode -501).
           May happen when closing "select * from sample" statement, which was
           closed by the server because of a "drop table sample" statement.
           There is no point to error-out here, since nothing bad has happened --
           the statement is closed, just without we knowing. There is no resource
           leak and the user can't and needs not do anything.
         */
        if ((status[0] == 1) && (status[1] > 0)) {
            long sqlcode = isc_sqlcode(status);

            if (sqlcode != -501) {
                if (ib_error_check(sth, status))
                    return FALSE;
            }
            else
            {
                DBI_TRACE_imp_xxh(imp_sth, 3, (DBIc_LOGPIO(imp_sth), "dbd_st_finish: ignoring error -501 from isc_dsql_free_statement.\n"));
            }
        }

        DBI_TRACE_imp_xxh(imp_sth, 3, (DBIc_LOGPIO(imp_sth), "dbd_st_finish: isc_dsql_free_statement passed.\n"));
    }

    /* set statement to inactive - must be before ib_commit_transaction 'cos
       commit can call dbd_st_finish function again */
    DBIc_ACTIVE_off(imp_sth);

    if ( imp_sth->param_values != NULL )
        hv_clear(imp_sth->param_values);

    /* if AutoCommit on */
    if (DBIc_has(imp_dbh, DBIcf_AutoCommit) && honour_auto_commit)
    {
        DBI_TRACE_imp_xxh(imp_sth, 4, (DBIc_LOGPIO(imp_sth), "dbd_st_finish: Trying to call ib_commit_transaction.\n"));

        if (!ib_commit_transaction(sth, imp_dbh))
        {
            DBI_TRACE_imp_xxh(imp_sth, 4, (DBIc_LOGPIO(imp_sth), "dbd_st_finish: Call ib_commit_transaction finished returned FALSE.\n"));
            return FALSE;
        }
        DBI_TRACE_imp_xxh(imp_sth, 4, (DBIc_LOGPIO(imp_sth), "dbd_st_finish: Call ib_commit_transaction succeeded.\n"));
    }

    return TRUE;
}

int dbd_st_finish(SV *sth, imp_sth_t *imp_sth)
{
    return dbd_st_finish_internal(sth, imp_sth, TRUE);
}


int dbd_st_execute(SV *sth, imp_sth_t *imp_sth)
{
    D_imp_dbh_from_sth;
    ISC_STATUS status[ISC_STATUS_LENGTH];
    int        result = -2;
    int        row_count = 0;
    int        failed;

    if (DBIc_ACTIVE(imp_sth))
        dbd_st_finish_internal( sth, imp_sth, TRUE);

    DBI_TRACE_imp_xxh(imp_sth, 2, (DBIc_LOGPIO(imp_sth), "dbd_st_execute\n"));

    if (DBIc_ACTIVE(imp_sth))
	dbd_st_finish_internal(sth, imp_sth, TRUE);

    /* the statement was dropped, e.g. by the commit after a DDL statement */
    if (!imp_sth->stmt)
    {
        do_error(sth, 2, STH_GONE_MSG);
        return result;
    }

    /* if not already done: start new transaction */
    if (!imp_dbh->tr)
        if (!ib_start_transaction(sth, imp_dbh))
            return result;

    DBI_TRACE_imp_xxh(imp_sth, 3, (DBIc_LOGPIO(imp_sth), "dbd_st_execute: statement type: %ld.\n", imp_sth->type));

    /* we count DDL statments */
    if (imp_sth->type == isc_info_sql_stmt_ddl)
        imp_dbh->sth_ddl++;

#ifdef HAVE_FB_TIMEOUT
    /* fb_timeout: the client sends it with the execute */
    if (imp_sth->timeout_set)
    {
        fb_dsql_set_timeout(status, &(imp_sth->stmt), (ISC_ULONG) imp_sth->timeout);
        if (ib_error_check(sth, status))
            return result;
    }
#endif


    /* exec procedure statement */
    if (imp_sth->type == isc_info_sql_stmt_exec_procedure)
    {
        DBI_TRACE_imp_xxh(imp_sth, 3, (DBIc_LOGPIO(imp_sth), "dbd_st_execute: calling isc_dsql_execute2 (exec procedure)..\n"));

        isc_dsql_execute2(status, &(imp_dbh->tr), &(imp_sth->stmt),
                          imp_dbh->sqldialect,
                          (imp_sth->in_sqlda && (imp_sth->in_sqlda->sqld > 0))?
                           imp_sth->in_sqlda: NULL,
                          (imp_sth->out_sqlda && (imp_sth->out_sqlda->sqld > 0))?
                           imp_sth->out_sqlda: NULL);

        if (ib_error_check(sth, status))
        {
            ib_cleanup_st_execute(imp_sth);

            /* as for a plain INSERT: end the transaction under AutoCommit */
            if (imp_sth->auto_returning
                && DBIc_has(imp_dbh, DBIcf_AutoCommit) && imp_dbh->tr)
                ib_commit_transaction(sth, imp_dbh);

            return result;
        }

        DBI_TRACE_imp_xxh(imp_sth, 3, (DBIc_LOGPIO(imp_sth), "dbd_st_execute: isc_dsql_execute2 succeed.\n"));

        if (imp_sth->dml_returning && imp_sth->out_sqlda)
            ib_keep_returning(imp_dbh, imp_sth);

        result = row_count = imp_sth->affected = 0;
        imp_sth->returning_none = FALSE;
    }
    else /* all other types of SQL statements */
    {
        DBI_TRACE_imp_xxh(imp_sth, 3, (DBIc_LOGPIO(imp_sth), "dbd_st_execute: calling isc_dsql_execute..\n"));

        /* check for valid in_sqlda */
        if (!imp_sth->in_sqlda)
        {
            do_error(sth, 2, STH_GONE_MSG);
            return result;
        }

#ifdef HAVE_FB_C_API
        if (imp_sth->scrollable)
            failed = !ib_scroll_open(sth, imp_sth, imp_dbh);
        else
#endif
        {
            isc_dsql_execute(status, &(imp_dbh->tr), &(imp_sth->stmt),
                             imp_dbh->sqldialect,
                             imp_sth->in_sqlda->sqld > 0 ? imp_sth->in_sqlda: NULL);
            failed = ib_error_check(sth, status);
        }

        if (failed)
        {
            ib_cleanup_st_execute(imp_sth);

            /* rollback any active transaction */
            if (DBIc_has(imp_dbh, DBIcf_AutoCommit) && imp_dbh->tr)
                ib_commit_transaction(sth, imp_dbh);

            return result;
        }

        DBI_TRACE_imp_xxh(imp_sth, 3, (DBIc_LOGPIO(imp_sth), "dbd_st_execute: isc_dsql_execute succeed.\n"));

        /* an INSERT without RETURNING: no id to report any more */
        if (imp_sth->type == isc_info_sql_stmt_insert && imp_dbh->last_returning)
        {
            SvREFCNT_dec(imp_dbh->last_returning);
            imp_dbh->last_returning = NULL;
        }
    }

    if (imp_sth->count_item)
    {
        //PerlIO_printf(PerlIO_stderr(), "calculating row count\n");
        row_count = ib_rows(sth, &(imp_sth->stmt), imp_sth->count_item);
        if (row_count <= -2)
            ib_cleanup_st_execute(imp_sth);
        else
            result = imp_sth->affected = row_count;
    }
    else if (imp_sth->dml_returning)
    {
        /* one row RETURNING: execute reports the rows changed (0 or 1);
           affected stays 0, it marks the row as not fetched yet */
        row_count = ib_rows_dml(sth, &(imp_sth->stmt));
        if (row_count <= -2)
        {
            ib_cleanup_st_execute(imp_sth);
            return -2;
        }
        result = row_count;

        /* nothing changed: no row (not the NULLs the server sends) */
        if (row_count == 0)
        {
            imp_sth->returning_none = TRUE;
            if (imp_dbh->last_returning)
            {
                SvREFCNT_dec(imp_dbh->last_returning);
                imp_dbh->last_returning = NULL;
            }
        }
    }
    else if (imp_sth->dml_cursor)
    {
        /* the server runs the whole statement when the cursor opens: the
           rows it changed are known now, before any fetch */
        row_count = ib_rows_dml(sth, &(imp_sth->stmt));
        if (row_count <= -2)
        {
            ib_cleanup_st_execute(imp_sth);
            return result;
        }
        result = imp_sth->affected = row_count < 0 ? 0 : row_count;

        /* last_insert_id comes from the rows fetched */
        if (imp_dbh->last_returning)
        {
            SvREFCNT_dec(imp_dbh->last_returning);
            imp_dbh->last_returning = NULL;
        }
    }
    else if (imp_sth->type == isc_info_sql_stmt_select)
        result = row_count = imp_sth->affected = 0;
    else
        result = -1;

    /* Jika AutoCommit On, commit_transaction() (bukan retaining),
     * dan reset imp_dbh->tr == 0L
     * For SELECT statement, commit_transaction() is called after fetch,
     * or within finish()
     */
    if (DBIc_has(imp_dbh, DBIcf_AutoCommit)
        && ((imp_sth->type != isc_info_sql_stmt_select
             && imp_sth->type != isc_info_sql_stmt_select_for_upd
             && imp_sth->type != isc_info_sql_stmt_exec_procedure)
            || imp_sth->auto_returning))
    {
        DBI_TRACE_imp_xxh(imp_sth, 3, (DBIc_LOGPIO(imp_sth), "dbd_st_execute: calling ib_commit_transaction..\n"));

        if (!ib_commit_transaction(sth, imp_dbh))
        {
            ib_cleanup_st_execute(imp_sth);
            return result;
        }

        DBI_TRACE_imp_xxh(imp_sth, 3, (DBIc_LOGPIO(imp_sth), "dbd_st_execute: ib_commit_transaction succeed.\n"));
    }

    /* Declare a unique cursor for this query */
    if (imp_sth->type == isc_info_sql_stmt_select_for_upd)
    {
        /* We free the cursor_name buffer in dbd_st_destroy. */
        if (!create_cursor_name(sth, imp_sth))
        {
            ib_cleanup_st_execute(imp_sth);
            return result;
        }
    }


    switch (imp_sth->type)
    {
        case isc_info_sql_stmt_select:
        case isc_info_sql_stmt_select_for_upd:
        case isc_info_sql_stmt_exec_procedure:
            if (imp_sth->auto_returning)
                break;      /* no row for the caller: like a plain INSERT */
            DBIc_NUM_FIELDS(imp_sth) = (imp_sth->out_sqlda)?
                                        imp_sth->out_sqlda->sqld: 0;
            DBIc_ACTIVE_on(imp_sth);
            break;
    }

    DBI_TRACE_imp_xxh(imp_sth, 3, (DBIc_LOGPIO(imp_sth), "dbd_st_execute: row count: %d.\n"
                            "dbd_st_execute: count_item: %d.\n",
                            row_count, imp_sth->count_item));

    return result;
}

unsigned get_charset_bytes_per_char(const ISC_SHORT subtype, SV *sth);

/* from out_sqlda to AV */
/*
 * One non-NULL value to Perl: a select-list item (i is its index) or an
 * element of an array (i < 0). BLOBs and arrays are handled by the caller.
 */
static void ib_sv_from_var(SV *sth, imp_sth_t *imp_sth, imp_dbh_t *imp_dbh,
                           SV *sv, XSQLVAR *var, int i, int chopBlanks)
{
    short dtype = var->sqltype & ~1;

    switch (dtype)
    {
#ifdef SQL_BOOLEAN
        case SQL_BOOLEAN:
            {
               FB_BOOLEAN b = (*((FB_BOOLEAN *) (var->sqldata)));
#ifdef sv_set_bool
               sv_set_bool(sv, b == FB_TRUE);
#else
#ifdef sv_setbool
               sv_setbool(sv, b == FB_TRUE);
#else
               sv_setiv(sv, (b == FB_TRUE) ? 1 : 0);
#endif
#endif
            }
            break;
#endif

        case SQL_SHORT:
            if (var->sqlscale) /* handle NUMERICs */
            {
                double numeric;

                numeric = ((double) (*(short *) var->sqldata)) /
                           pow(10.0, (double) -var->sqlscale);
                sv_setnv(sv, numeric);
            }
            else
                sv_setiv(sv, *(short *) (var->sqldata));
            break;

        case SQL_LONG:
            if (var->sqlscale) /* handle NUMERICs */
            {
                double numeric;

                numeric = ((double) (*(ISC_LONG *) var->sqldata)) /
                           pow(10.0, (double) -var->sqlscale);
                sv_setnv(sv, numeric);
            }
            else
                sv_setiv(sv, *(ISC_LONG *) (var->sqldata));
            break;
#ifdef SQL_INT64
        case SQL_INT64:
        /*
         * This seemed difficult at first to return
         * a 64-bit scaled numeric to Perl through the
         * SV interface.  But as luck would have it,
         * Perl treats strings and numerics identically.
         * I can return this numeric as a string and
         * nobody has a problem with it.
         */
        {
            static ISC_INT64 const scales[] = { 1LL,
                                                10LL,
                                                100LL,
                                                1000LL,
                                                10000LL,
                                                100000LL,
                                                1000000LL,
                                                10000000LL,
                                                100000000LL,
                                                1000000000LL,
                                                10000000000LL,
                                                100000000000LL,
                                                1000000000000LL,
                                                10000000000000LL,
                                                100000000000000LL,
                                                1000000000000000LL,
                                                10000000000000000LL,
                                                100000000000000000LL };
            ISC_INT64 i; /* significand */
            char buf[22]; /* NUMERIC(18,2) = -92233720368547758.08 + '\0' */

            i = *((ISC_INT64 *) (var->sqldata));

            /* We use the system snprintf(3) and system-specific
             * format codes. :(  On my perl, I was unable to
             * persuade sv_setpvf to handle INT64 values with
             * IVdf (and there is no I64f).
             *  - MJP 2010-03-25
             */
#if defined(_MSC_VER)        /* Microsoft C compiler/library */
#  define DBD_IB_INT64f "I64d"
#elif defined (__FreeBSD__)  /* FreeBSD */
#  define DBD_IB_INT64f "qd"
#else                        /* others: linux, various unices */
#  define DBD_IB_INT64f "lld"
#endif
            if (var->sqlscale == 0) {
                snprintf(buf, sizeof(buf), "%"DBD_IB_INT64f, i);
                sv_setpvn(sv, buf, strlen(buf));
            } else {
                bool sign = ( i < 0 );
                ISC_INT64 divisor, remainder;
                divisor   = scales[-var->sqlscale];
                if (sign) divisor = -divisor;
                remainder = (i%divisor);
                if (remainder < 0) remainder = -remainder;

                snprintf(buf+1, sizeof(buf)-1,
                        "%"DBD_IB_INT64f".%0*"DBD_IB_INT64f,
                        i/divisor, -var->sqlscale, remainder);
			DBI_TRACE_imp_xxh(imp_sth, 3, (DBIc_LOGPIO(imp_sth), "-------------->SQLINT64=%"DBD_IB_INT64f".%0*"DBD_IB_INT64f,i/divisor, -var->sqlscale, remainder ));

                if (sign) {
                    *buf = '-';
                    sv_setpvn(sv, buf, strlen(buf));
                }
                else {
                    sv_setpvn(sv, buf+1, strlen(buf+1));
                }
            }
        }
        break;
#endif

        case SQL_FLOAT:
            sv_setnv(sv, (double)(*(float *) (var->sqldata)));
            break;

        case SQL_DOUBLE:
            if (var->sqlscale) /* handle NUMERICs */
            {
                double d = *(double *)var->sqldata;
                short  q = -var->sqlscale;

                sv_setnv(sv, d > 0?
                         floor(d * pow(10.0, (double) q)) /
                               pow(10.0, (double) q):
                         ceil(d * pow(10.0, (double) q)) /
                               pow(10.0, (double) q));
            }
            else
                sv_setnv(sv, *(double *) (var->sqldata));
            break;

        case SQL_TEXT:
        /*
         * Thanks to DAM for pointing out that I
         * don't need to null-terminate this
         * buffer, and in fact it's a buffer
         * overrun if I do!
         */

            DBI_TRACE_imp_xxh(imp_sth, 3, (DBIc_LOGPIO(imp_sth), "Fill in TEXT type..\nLength: %d\n", var->sqllen));

            if (chopBlanks && (var->sqllen > 0))
            {
                short len = var->sqllen;
                char *p = (char*)(var->sqldata);
                while (len && (p[len-1] == ' ')) len--;
                sv_setpvn(sv, p, len);
                maybe_upgrade_to_utf8(imp_dbh, sv);
            }
            else
            {
                /* we need to shrink the string for multy-byte character
                   sets. the padding spaces are too many in this case
                   */
                unsigned bpc = get_charset_bytes_per_char(
                        var->sqlsubtype, sth);
                unsigned len = var->sqllen;
                sv_setpvn(sv, var->sqldata, len);
                maybe_upgrade_to_utf8(imp_dbh, sv);
                SvCUR_set(sv, len/bpc);
            }
            break;

        case SQL_VARYING:
        {
            DBD_VARY *vary = (DBD_VARY *) var->sqldata;
            sv_setpvn(sv, vary->vary_string, vary->vary_length);
            /* Note that sqllen for VARCHARs is the max length */
            if (i >= 0 && imp_dbh->ib_bignum && imp_sth->out_desc)
            {
                /* INT128 / DECFLOAT coerced to text, see
                   ib_coerce_to_text(); the original type is in
                   out_desc */
                XSQLVAR *orig = &imp_sth->out_desc[i];
                int otype = orig->sqltype & ~1;
                if (otype == SQL_INT128 || otype == SQL_DEC16
                    || otype == SQL_DEC34)
                {
                    ib_make_bignum(sv,
                        (otype == SQL_INT128 && orig->sqlscale == 0)
                            ? "Math::BigInt" : "Math::BigFloat");
                    break;
                }
            }
            maybe_upgrade_to_utf8(imp_dbh, sv);
            break;
        }


        /*
         * If user specifies a TimestampFormat, TimeFormat, or
         * DateFormat property of the Statement class, then that
         * string is the format string for strftime().
         *
         * If the user doesn't specify an XxxFormat, then format
         * is %c, defined in /usr/lib/locale/<locale>/LC_TIME/time,
         * where <locale> is the host's chosen locale.
         */
        case SQL_TIMESTAMP:
        case SQL_TYPE_DATE:
        case SQL_TYPE_TIME:
        {
            char     *format = NULL, buf[100];
            struct tm times;
            long int  fpsec = 0;

            switch (dtype)
            {
                case SQL_TIMESTAMP:
                    isc_decode_timestamp((ISC_TIMESTAMP *) var->sqldata, &times);
                    format = imp_sth->timestampformat ?
                        imp_sth->timestampformat :
                        imp_dbh->timestampformat;
                    fpsec = TIMESTAMP_FPSECS(var->sqldata);
                    break;

                case SQL_TYPE_DATE:
                    isc_decode_sql_date((ISC_DATE *) var->sqldata, &times);
                    format = imp_sth->dateformat ?
                        imp_sth->dateformat :
                        imp_dbh->dateformat;
                    break;

                case SQL_TYPE_TIME:
                    isc_decode_sql_time((ISC_TIME *) var->sqldata, &times);
                    format = imp_sth->timeformat ?
                        imp_sth->timeformat :
                        imp_dbh->timeformat;
                    fpsec = TIME_FPSECS(var->sqldata);
                    break;
            }

            DBI_TRACE_imp_xxh(imp_sth, 3, (DBIc_LOGPIO(imp_sth), "Decode passed.\n"));


            /* hardcoded output format.... */
            if (strEQ(format, "iso") || strEQ(format, "ISO"))
            {
                switch (dtype)
                {
                    case SQL_TIMESTAMP:
                        snprintf(buf, sizeof(buf), "%04d-%02d-%02d %02d:%02d:%02d.%04ld",
                                times.tm_year + 1900,
                                times.tm_mon  + 1,
                                times.tm_mday,
                                times.tm_hour,
                                times.tm_min,
                                times.tm_sec,
                                fpsec);
                        break;
                    case SQL_TYPE_DATE:
                        snprintf(buf, sizeof(buf), "%04d-%02d-%02d",
                                times.tm_year + 1900,
                                times.tm_mon  + 1,
                                times.tm_mday);
                        break;

                    case SQL_TYPE_TIME:
                        snprintf(buf, sizeof(buf), "%02d:%02d:%02d.%04ld",
                                times.tm_hour,
                                times.tm_min,
                                times.tm_sec,
                                fpsec);
                        break;
                }

                sv_setpvn(sv, buf, strlen(buf));
                break;
            }


            /* output as array like perl's localtime? */
            if (strEQ(format, "tm") || strEQ(format, "TM"))
            {
                AV *list = newAV();

                av_push(list, newSViv(times.tm_sec));
                av_push(list, newSViv(times.tm_min));
                av_push(list, newSViv(times.tm_hour));
                av_push(list, newSViv(times.tm_mday));
                av_push(list, newSViv(times.tm_mon));
                av_push(list, newSViv(times.tm_year));
                av_push(list, newSViv(times.tm_wday));
                av_push(list, newSViv(times.tm_yday));
                av_push(list, newSViv(times.tm_isdst));

                /* value returned is a reference to the array */
                sv_setsv(sv, sv_2mortal(newRV_noinc((SV *) list)));
                break;
            }

#ifndef WIN32
            /*
             * may be we must here copy additional fields needed on
             * some platforms for some strftime formats. copy from a
             * dummy struct passed to mktime(). calling mktime()
             * directly with &times is wrong.
             */

            /* struct tm has 9 fields plus may be some more */
            if (sizeof(struct tm) > (9*sizeof(int)))
            {
                struct tm dummy;
                Zero(&dummy, 1, struct tm);
                mktime(&dummy);
                memcpy(((char *)&times) + 9*sizeof(int),
                       ((char *)&dummy) + 9*sizeof(int),
                       sizeof(struct tm) - (9*sizeof(int)));
            }
#endif

            strftime(buf, sizeof(buf), format, &times);
            sv_setpvn(sv, buf, strlen(buf));
            break;
        }

        /*
         * Firebird 4.0+: TIME WITH TIME ZONE and TIMESTAMP WITH TIME ZONE
         *
         * These types store the value in UTC plus a timezone identifier.
         * The timezone identifier is either:
         *   - An offset zone ID (0..2878): displacement = time_zone - FB_TZ_ONE_DAY_OFFSET
         *   - FB_TZ_GMT_ZONE (65535): UTC, displacement = 0
         *   - A named zone ID (> 2878 and < 65535): requires ICU timezone DB to decode
         *
         * We apply the offset (if available) to convert UTC to local time,
         * and format the result with the timezone offset appended.
         * For named zones, we display UTC with offset "+00:00".
         *
         * The *_EX variants (SQL_TIMESTAMP_TZ_EX, SQL_TIME_TZ_EX) carry
         * an explicit signed-minute offset in the ext_offset field.
         */
        case SQL_TIMESTAMP_TZ:
        case SQL_TIMESTAMP_TZ_EX:
        case SQL_TIME_TZ:
        case SQL_TIME_TZ_EX:
        {
            char     *format = NULL, buf[128];
            struct tm times;
            long int  fpsec = 0;
            ISC_SHORT offset_minutes = 0;

            Zero(&times, 1, struct tm);

            switch (dtype)
            {
                case SQL_TIMESTAMP_TZ_EX:
                {
                    ISC_TIMESTAMP_TZ_EX *ts = (ISC_TIMESTAMP_TZ_EX *) var->sqldata;
                    isc_decode_timestamp(&ts->utc_timestamp, &times);
                    fpsec = ts->utc_timestamp.timestamp_time % ISC_TIME_SECONDS_PRECISION;
                    offset_minutes = ts->ext_offset;
                    break;
                }
                case SQL_TIMESTAMP_TZ:
                {
                    ISC_TIMESTAMP_TZ *ts = (ISC_TIMESTAMP_TZ *) var->sqldata;
                    isc_decode_timestamp(&ts->utc_timestamp, &times);
                    fpsec = ts->utc_timestamp.timestamp_time % ISC_TIME_SECONDS_PRECISION;
                    if (ts->time_zone == FB_TZ_GMT_ZONE)
                        offset_minutes = 0;
                    else if (ts->time_zone <= FB_TZ_MAX_OFFSET_ZONE)
                        offset_minutes = (ISC_SHORT)((int)ts->time_zone - FB_TZ_ONE_DAY_OFFSET);
                    /* else named zone: use UTC (offset_minutes stays 0) */
                    break;
                }
                case SQL_TIME_TZ_EX:
                {
                    ISC_TIME_TZ_EX *t = (ISC_TIME_TZ_EX *) var->sqldata;
                    isc_decode_sql_time(&t->utc_time, &times);
                    fpsec = t->utc_time % ISC_TIME_SECONDS_PRECISION;
                    offset_minutes = t->ext_offset;
                    break;
                }
                case SQL_TIME_TZ:
                {
                    ISC_TIME_TZ *t = (ISC_TIME_TZ *) var->sqldata;
                    isc_decode_sql_time(&t->utc_time, &times);
                    fpsec = t->utc_time % ISC_TIME_SECONDS_PRECISION;
                    if (t->time_zone == FB_TZ_GMT_ZONE)
                        offset_minutes = 0;
                    else if (t->time_zone <= FB_TZ_MAX_OFFSET_ZONE)
                        offset_minutes = (ISC_SHORT)((int)t->time_zone - FB_TZ_ONE_DAY_OFFSET);
                    /* else named zone: use UTC (offset_minutes stays 0) */
                    break;
                }
            }

            /* Apply timezone offset: convert UTC to local time.
             * Handle day boundary crossings by normalizing tm_mday,
             * tm_mon, and tm_year to account for month/year rollover. */
            {
#define FB_TZ_IS_LEAP_YEAR(y) (((y)%4==0 && (y)%100!=0) || (y)%400==0)
#define FB_TZ_DAYS_IN_MONTH(m, y) \
    ((m)==1 ? (FB_TZ_IS_LEAP_YEAR(y) ? 29 : 28) : \
    ((m)<7) ? (((m)%2==0) ? 31 : 30) : (((m)%2==0) ? 30 : 31))

                int total_min = times.tm_hour * 60 + times.tm_min + (int)offset_minutes;
                if (total_min < 0) {
                    total_min += 24 * 60;
                    times.tm_mday -= 1;
                    if (times.tm_mday < 1) {
                        times.tm_mon -= 1;
                        if (times.tm_mon < 0) {
                            times.tm_mon = 11;
                            times.tm_year -= 1;
                        }
                        times.tm_mday = FB_TZ_DAYS_IN_MONTH(
                            times.tm_mon, times.tm_year + 1900);
                    }
                } else if (total_min >= 24 * 60) {
                    total_min -= 24 * 60;
                    times.tm_mday += 1;
                    if (times.tm_mday >
                        FB_TZ_DAYS_IN_MONTH(times.tm_mon, times.tm_year + 1900))
                    {
                        times.tm_mday = 1;
                        times.tm_mon += 1;
                        if (times.tm_mon > 11) {
                            times.tm_mon = 0;
                            times.tm_year += 1;
                        }
                    }
                }
                times.tm_hour = total_min / 60;
                times.tm_min  = total_min % 60;
#undef FB_TZ_IS_LEAP_YEAR
#undef FB_TZ_DAYS_IN_MONTH
            }

            /* Determine format string */
            if (dtype == SQL_TIMESTAMP_TZ || dtype == SQL_TIMESTAMP_TZ_EX)
                format = imp_sth->timestampformat ?
                    imp_sth->timestampformat : imp_dbh->timestampformat;
            else
                format = imp_sth->timeformat ?
                    imp_sth->timeformat : imp_dbh->timeformat;

            DBI_TRACE_imp_xxh(imp_sth, 3, (DBIc_LOGPIO(imp_sth),
                "Decode TZ type passed, offset=%d minutes.\n", (int)offset_minutes));

            /* ISO format: YYYY-MM-DD HH:MM:SS.NNNN +HH:MM */
            if (!format || strEQ(format, "iso") || strEQ(format, "ISO"))
            {
                int abs_off = offset_minutes < 0 ? -offset_minutes : offset_minutes;
                char tz_str[10];
                snprintf(tz_str, sizeof(tz_str), " %c%02d:%02d",
                         offset_minutes < 0 ? '-' : '+',
                         abs_off / 60, abs_off % 60);

                if (dtype == SQL_TIMESTAMP_TZ || dtype == SQL_TIMESTAMP_TZ_EX)
                    snprintf(buf, sizeof(buf),
                             "%04d-%02d-%02d %02d:%02d:%02d.%04ld%s",
                             times.tm_year + 1900, times.tm_mon + 1,
                             times.tm_mday, times.tm_hour, times.tm_min,
                             times.tm_sec, fpsec, tz_str);
                else
                    snprintf(buf, sizeof(buf), "%02d:%02d:%02d.%04ld%s",
                             times.tm_hour, times.tm_min, times.tm_sec,
                             fpsec, tz_str);

                sv_setpvn(sv, buf, strlen(buf));
                break;
            }

            /* TM format: return as reference to array (like localtime()),
             * with two extra elements: fractional seconds and offset minutes */
            if (strEQ(format, "tm") || strEQ(format, "TM"))
            {
                AV *list = newAV();
                av_push(list, newSViv(times.tm_sec));
                av_push(list, newSViv(times.tm_min));
                av_push(list, newSViv(times.tm_hour));
                av_push(list, newSViv(times.tm_mday));
                av_push(list, newSViv(times.tm_mon));
                av_push(list, newSViv(times.tm_year));
                av_push(list, newSViv(times.tm_wday));
                av_push(list, newSViv(times.tm_yday));
                av_push(list, newSViv(times.tm_isdst));
                av_push(list, newSViv(fpsec));
                av_push(list, newSViv((IV)offset_minutes));
                sv_setsv(sv, sv_2mortal(newRV_noinc((SV *) list)));
                break;
            }

            /* strftime() format - no timezone info in output */
            strftime(buf, sizeof(buf), format, &times);
            sv_setpvn(sv, buf, strlen(buf));
            break;
        }

        default:
            sv_setpvn(sv, "** unknown **", 13);
    }
}

/* --- ARRAY columns ------------------------------------------------------- */

/* blr type codes (also RDB$FIELD_TYPE), not all in old client headers */
#define IB_BLR_SHORT        7
#define IB_BLR_LONG         8
#define IB_BLR_FLOAT        10
#define IB_BLR_D_FLOAT      11
#define IB_BLR_SQL_DATE     12
#define IB_BLR_SQL_TIME     13
#define IB_BLR_TEXT         14
#define IB_BLR_INT64        16
#define IB_BLR_BOOL         23
#define IB_BLR_DEC64        24
#define IB_BLR_DEC128       25
#define IB_BLR_INT128       26
#define IB_BLR_DOUBLE       27
#define IB_BLR_SQL_TIME_TZ  28
#define IB_BLR_TIMESTAMP_TZ 29
#define IB_BLR_TIMESTAMP    35
#define IB_BLR_VARYING      37
#define IB_BLR_CSTRING      40

#define IB_ARRAY_MAX_DIMS   16      /* Firebird's limit */
#define IB_ARRAY_TEXT_LEN   256     /* bytes for an element read as text
                                       (INT128, DECFLOAT) */
#define IB_MAX_BYTES_PER_CHAR 4     /* the server takes a text element's
                                       length as bytes of the connection
                                       character set, so as length / 4
                                       characters with UTF8 */

/* an ARRAY column, from RDB$RELATION_FIELDS, RDB$FIELDS and
   RDB$FIELD_DIMENSIONS */
typedef struct
{
    int      dtype;                 /* RDB$FIELD_TYPE: a blr type code */
    int      scale;
    int      length;                /* bytes of one element */
    int      charlen;               /* characters of a text element */
    int      charset;
    int      rid, fid;              /* RDB$RELATION_ID, RDB$FIELD_ID */
    int      dims;
    ISC_LONG lower[IB_ARRAY_MAX_DIMS], upper[IB_ARRAY_MAX_DIMS];
} ib_array_desc;

#define IB_ARRAY_COLS 10

/*
 * Look up the ARRAY column table.column (schema.table.column in Firebird
 * 6.0+, the first table of that name on the search path without a schema).
 * Same transaction handling as ib_declared_precision. Returns TRUE when
 * found; errors are not reported.
 */
static int ib_array_lookup(imp_dbh_t *imp_dbh, SV *table, SV *column,
                           SV *schema, ib_array_desc *d)
{
    static char tpb[] = { isc_tpb_version3, isc_tpb_read,
                          isc_tpb_read_committed, isc_tpb_rec_version,
                          isc_tpb_nowait };
    ISC_STATUS status[ISC_STATUS_LENGTH];
    isc_tr_handle tr = imp_dbh->tr;
    isc_stmt_handle stmt = 0;
    int own_tr = 0, rows = 0, k;
    ISC_LONG val[IB_ARRAY_COLS];
    ISC_SHORT ind[IB_ARRAY_COLS];
    XSQLDA *out;
    SV *sql;
    int schemas;

    if (!table || !column || !imp_dbh->db)
        return FALSE;

    schemas = ib_has_schemas(imp_dbh);

    sql = newSVpvs("SELECT F.RDB$FIELD_TYPE, F.RDB$FIELD_SCALE,"
                   " F.RDB$FIELD_LENGTH, F.RDB$CHARACTER_SET_ID,"
                   " F.RDB$DIMENSIONS, R.RDB$RELATION_ID, RF.RDB$FIELD_ID,"
                   " D.RDB$LOWER_BOUND, D.RDB$UPPER_BOUND,"
                   " F.RDB$CHARACTER_LENGTH"
                   " FROM RDB$RELATION_FIELDS RF"
                   " JOIN RDB$RELATIONS R"
                   " ON R.RDB$RELATION_NAME = RF.RDB$RELATION_NAME");
    if (schemas)
        sv_catpvs(sql, " AND R.RDB$SCHEMA_NAME = RF.RDB$SCHEMA_NAME");
    sv_catpvs(sql, " JOIN RDB$FIELDS F ON F.RDB$FIELD_NAME = RF.RDB$FIELD_SOURCE");
    if (schemas)
        sv_catpvs(sql, " AND F.RDB$SCHEMA_NAME = RF.RDB$FIELD_SOURCE_SCHEMA_NAME");
    sv_catpvs(sql, " JOIN RDB$FIELD_DIMENSIONS D ON D.RDB$FIELD_NAME = F.RDB$FIELD_NAME");
    if (schemas)
        sv_catpvs(sql, " AND D.RDB$SCHEMA_NAME = F.RDB$SCHEMA_NAME");
    sv_catpvs(sql, " WHERE RF.RDB$RELATION_NAME = ");
    ib_sv_cat_literal(sql, SvPVX(table), (int) SvCUR(table));
    sv_catpvs(sql, " AND RF.RDB$FIELD_NAME = ");
    ib_sv_cat_literal(sql, SvPVX(column), (int) SvCUR(column));
    if (schemas && schema)
    {
        sv_catpvs(sql, " AND RF.RDB$SCHEMA_NAME = ");
        ib_sv_cat_literal(sql, SvPVX(schema), (int) SvCUR(schema));
    }
    else if (schemas)
        sv_catpvs(sql, " AND RF.RDB$SCHEMA_NAME = (SELECT FIRST 1 S.NAME"
                       " FROM SYSTEM.RDB$SQL.PARSE_UNQUALIFIED_NAMES("
                       "RDB$GET_CONTEXT('SYSTEM', 'SEARCH_PATH')) S"
                       " JOIN RDB$RELATIONS R2 ON R2.RDB$SCHEMA_NAME = S.NAME"
                       " AND R2.RDB$RELATION_NAME = RF.RDB$RELATION_NAME)");
    sv_catpvs(sql, " ORDER BY D.RDB$DIMENSION");

    out = (XSQLDA *) safecalloc(XSQLDA_LENGTH(IB_ARRAY_COLS), 1);
    out->version = SQLDA_OK_VERSION;
    out->sqln = IB_ARRAY_COLS;

    if (!tr)
    {
        isc_start_transaction(status, &tr, 1, &(imp_dbh->db),
                              (unsigned short) sizeof(tpb), tpb);
        if (status[0] == 1 && status[1])
            goto done;
        own_tr = 1;
    }

    isc_dsql_alloc_statement2(status, &(imp_dbh->db), &stmt);
    if (status[0] == 1 && status[1])
        goto done;

    isc_dsql_prepare(status, &tr, &stmt, 0, SvPV_nolen(sql),
                     imp_dbh->sqldialect, out);
    if ((status[0] == 1 && status[1]) || out->sqld != IB_ARRAY_COLS)
        goto done;

    for (k = 0; k < IB_ARRAY_COLS; k++)
    {
        out->sqlvar[k].sqltype = SQL_LONG | 1;
        out->sqlvar[k].sqlscale = 0;
        out->sqlvar[k].sqllen = sizeof(ISC_LONG);
        out->sqlvar[k].sqldata = (char *) &val[k];
        out->sqlvar[k].sqlind = &ind[k];
    }

    isc_dsql_execute(status, &tr, &stmt, 1, NULL);
    if (status[0] == 1 && status[1])
        goto done;

    while (isc_dsql_fetch(status, &stmt, 1, out) == 0)
    {
        for (k = 0; k < IB_ARRAY_COLS; k++)
            if (ind[k])
                val[k] = 0;
        if (rows >= IB_ARRAY_MAX_DIMS)
        {
            rows = -1;
            break;
        }
        if (rows == 0)
        {
            d->dtype   = (int) val[0];
            d->scale   = (int) val[1];
            d->length  = (int) val[2];
            d->charset = (int) val[3];
            d->dims    = (int) val[4];
            d->rid     = (int) val[5];
            d->fid     = (int) val[6];
            d->charlen = ind[9] ? d->length : (int) val[9];
        }
        d->lower[rows] = val[7];
        d->upper[rows] = val[8];
        rows++;
    }

done:
    if (stmt)
        isc_dsql_free_statement(status, &stmt, DSQL_drop);
    if (own_tr)
        isc_commit_transaction(status, &tr);
    Safefree(out);
    SvREFCNT_dec(sql);

    return rows > 0 && rows == d->dims;
}

/*
 * The descriptor of the ARRAY select-list item (input: parameter) i,
 * looked up once per statement; NULL when it is not known.
 */
static const ib_array_desc *ib_array_desc_of(imp_dbh_t *imp_dbh,
                                             imp_sth_t *imp_sth, int i,
                                             int input)
{
    AV **cache = input ? &imp_sth->in_arrays : &imp_sth->out_arrays;
    SV **svp;
    SV *table, *column, *schema;
    ib_array_desc d;
    int found;

    if (!*cache)
        *cache = newAV();
    svp = av_fetch(*cache, i, 0);
    if (svp && SvPOK(*svp))
        return (const ib_array_desc *) SvPVX(*svp);

    table  = ib_st_name_io(imp_dbh, imp_sth, i, IB_NAME_TABLE, input);
    column = ib_st_name_io(imp_dbh, imp_sth, i, IB_NAME_COLUMN, input);
    schema = ib_st_name_io(imp_dbh, imp_sth, i, IB_NAME_SCHEMA, input);

    Zero(&d, 1, ib_array_desc);
    found = ib_array_lookup(imp_dbh, table, column, schema, &d);

    if (table)  SvREFCNT_dec(table);
    if (column) SvREFCNT_dec(column);
    if (schema) SvREFCNT_dec(schema);

    if (!found)
        return NULL;
    svp = av_store(*cache, i, newSVpvn((char *) &d, sizeof(d)));
    return svp ? (const ib_array_desc *) SvPVX(*svp) : NULL;
}

/* number of elements */
static double ib_array_count(const ib_array_desc *d)
{
    double n = 1;
    int k;

    for (k = 0; k < d->dims; k++)
        n *= (double) (d->upper[k] - d->lower[k] + 1);
    return n;
}

static int ib_sdl_literal(unsigned char *p, ISC_LONG v)
{
    if (v >= -128 && v <= 127)
    {
        p[0] = isc_sdl_tiny_integer;
        p[1] = (unsigned char) (v & 0xff);
        return 2;
    }
    if (v >= -32768 && v <= 32767)
    {
        p[0] = isc_sdl_short_integer;
        p[1] = (unsigned char) (v & 0xff);
        p[2] = (unsigned char) ((v >> 8) & 0xff);
        return 3;
    }
    p[0] = isc_sdl_long_integer;
    p[1] = (unsigned char) (v & 0xff);
    p[2] = (unsigned char) ((v >> 8) & 0xff);
    p[3] = (unsigned char) ((v >> 16) & 0xff);
    p[4] = (unsigned char) ((v >> 24) & 0xff);
    return 5;
}

#define IB_SDL_MAX (32 + IB_ARRAY_MAX_DIMS * 14)

/*
 * Slice description (SDL) of a whole array, its elements exchanged as eltype
 * (scale for integers, length for text). ids: name the column by relation
 * and field id, which writing needs; unlike names, ids are never cut and
 * need no schema. Returns the length.
 */
static int ib_array_sdl(const ib_array_desc *d, int eltype, int scale,
                        int ellen, int ids, unsigned char *buf)
{
    int n = 0, k;

    buf[n++] = isc_sdl_version1;
    buf[n++] = isc_sdl_struct;
    buf[n++] = 1;
    buf[n++] = (unsigned char) eltype;
    switch (eltype)
    {
        case IB_BLR_SHORT:
        case IB_BLR_LONG:
        case IB_BLR_INT64:
            buf[n++] = (unsigned char) (scale & 0xff);
            break;
        case IB_BLR_TEXT:
        case IB_BLR_VARYING:
            buf[n++] = (unsigned char) (ellen & 0xff);
            buf[n++] = (unsigned char) ((ellen >> 8) & 0xff);
            break;
    }
    if (ids)
    {
        buf[n++] = isc_sdl_rid;
        buf[n++] = (unsigned char) (d->rid & 0xff);
        buf[n++] = (unsigned char) ((d->rid >> 8) & 0xff);
        buf[n++] = isc_sdl_fid;
        buf[n++] = (unsigned char) (d->fid & 0xff);
        buf[n++] = (unsigned char) ((d->fid >> 8) & 0xff);
    }
    for (k = 0; k < d->dims; k++)
    {
        if (d->lower[k] == 1)
        {
            buf[n++] = isc_sdl_do1;
            buf[n++] = (unsigned char) k;
        }
        else
        {
            buf[n++] = isc_sdl_do2;
            buf[n++] = (unsigned char) k;
            n += ib_sdl_literal(buf + n, d->lower[k]);
        }
        n += ib_sdl_literal(buf + n, d->upper[k]);
    }
    buf[n++] = isc_sdl_element;
    buf[n++] = 1;
    buf[n++] = isc_sdl_scalar;
    buf[n++] = 0;
    buf[n++] = (unsigned char) d->dims;
    for (k = 0; k < d->dims; k++)
    {
        buf[n++] = isc_sdl_variable;
        buf[n++] = (unsigned char) k;
    }
    buf[n++] = isc_sdl_eoc;
    return n;
}

/*
 * How an element is read: the type it is asked for as, its length (text),
 * the bytes it takes in the slice and the XSQLVAR type it is converted as,
 * like a column of that type; 0 for a C string (text, and INT128 and
 * DECFLOAT, which the server converts to text).
 */
static void ib_array_element(const ib_array_desc *d, int *eltype, int *ellen,
                             int *size, int *sqltype)
{
    *ellen = 0;
    switch (d->dtype)
    {
        case IB_BLR_SHORT:
            *eltype = IB_BLR_SHORT; *size = 2; *sqltype = SQL_SHORT; break;
        case IB_BLR_LONG:
            *eltype = IB_BLR_LONG; *size = 4; *sqltype = SQL_LONG; break;
        case IB_BLR_INT64:
            *eltype = IB_BLR_INT64; *size = 8; *sqltype = SQL_INT64; break;
        case IB_BLR_FLOAT:
            *eltype = IB_BLR_FLOAT; *size = 4; *sqltype = SQL_FLOAT; break;
        case IB_BLR_DOUBLE:
        case IB_BLR_D_FLOAT:
            *eltype = IB_BLR_DOUBLE; *size = 8; *sqltype = SQL_DOUBLE; break;
        case IB_BLR_SQL_DATE:
            *eltype = IB_BLR_SQL_DATE; *size = 4; *sqltype = SQL_TYPE_DATE; break;
        case IB_BLR_SQL_TIME:
            *eltype = IB_BLR_SQL_TIME; *size = 4; *sqltype = SQL_TYPE_TIME; break;
        case IB_BLR_TIMESTAMP:
            *eltype = IB_BLR_TIMESTAMP; *size = 8; *sqltype = SQL_TIMESTAMP; break;
        case IB_BLR_TIMESTAMP_TZ:
            *eltype = IB_BLR_TIMESTAMP_TZ; *size = sizeof(ISC_TIMESTAMP_TZ);
            *sqltype = SQL_TIMESTAMP_TZ;
            break;
        case IB_BLR_SQL_TIME_TZ:
            *eltype = IB_BLR_SQL_TIME_TZ; *size = sizeof(ISC_TIME_TZ);
            *sqltype = SQL_TIME_TZ;
            break;
#ifdef SQL_BOOLEAN
        case IB_BLR_BOOL:
            *eltype = IB_BLR_BOOL; *size = 1; *sqltype = SQL_BOOLEAN; break;
#endif
        case IB_BLR_TEXT:           /* read as VARCHAR: padded to its
                                       length in characters */
        case IB_BLR_VARYING:
        case IB_BLR_CSTRING:
            *eltype = IB_BLR_VARYING;
            *ellen = d->charlen * IB_MAX_BYTES_PER_CHAR;
            if (*ellen > 32765 || *ellen <= 0)
                *ellen = 32765;
            *size = *ellen + 2; *sqltype = 0;
            break;
        default:
            *eltype = IB_BLR_VARYING; *ellen = IB_ARRAY_TEXT_LEN;
            *size = IB_ARRAY_TEXT_LEN + 2; *sqltype = 0;
    }
}

/* the elements of dimension dim (and those below it) as a new AV */
static AV *ib_array_build(SV *sth, imp_sth_t *imp_sth, imp_dbh_t *imp_dbh,
                          const ib_array_desc *d, int dim, char **p, int size,
                          XSQLVAR *ev, int chopBlanks)
{
    AV *av = newAV();
    ISC_LONG k, n = d->upper[dim] - d->lower[dim] + 1;

    if (n > 0)
        av_extend(av, n - 1);
    for (k = 0; k < n; k++)
    {
        SV *sv;

        if (dim + 1 < d->dims)
        {
            av_push(av, newRV_noinc((SV *) ib_array_build(sth, imp_sth,
                        imp_dbh, d, dim + 1, p, size, ev, chopBlanks)));
            continue;
        }

        sv = newSV(0);
        if (ev->sqltype)
        {
            ev->sqldata = *p;
            ib_sv_from_var(sth, imp_sth, imp_dbh, sv, ev, -1, chopBlanks);
        }
        else
        {
            const char *end = (const char *) memchr(*p, 0, size);

            sv_setpvn(sv, *p, end ? (STRLEN) (end - *p) : (STRLEN) size);
            if (imp_dbh->ib_bignum && (d->dtype == IB_BLR_INT128
                    || d->dtype == IB_BLR_DEC64 || d->dtype == IB_BLR_DEC128))
                ib_make_bignum(sv, (d->dtype == IB_BLR_INT128 && d->scale == 0)
                                   ? "Math::BigInt" : "Math::BigFloat");
            else
            {
                if (chopBlanks && d->dtype == IB_BLR_TEXT)
                {
                    STRLEN len = SvCUR(sv);
                    while (len && SvPVX(sv)[len - 1] == ' ')
                        len--;
                    SvCUR_set(sv, len);
                    *SvEND(sv) = '\0';
                }
                maybe_upgrade_to_utf8(imp_dbh, sv);
            }
        }
        av_push(av, sv);
        *p += size;
    }
    return av;
}

/* ARRAY select-list item i (its id is in var) to sv as nested array refs */
static int ib_array_fetch(SV *sth, imp_sth_t *imp_sth, imp_dbh_t *imp_dbh,
                          SV *sv, XSQLVAR *var, int i, int chopBlanks)
{
    ISC_STATUS status[ISC_STATUS_LENGTH];
    const ib_array_desc *d;
    unsigned char sdl[IB_SDL_MAX];
    int eltype, ellen, size, sqltype, sdl_len;
    double bytes;
    ISC_LONG got = 0;
    char *buf, *p;
    XSQLVAR ev;
    AV *av;

    d = ib_array_desc_of(imp_dbh, imp_sth, i, 0);
    if (!d)
    {
        do_error(sth, 2, "Cannot read the ARRAY column: its table and column are not known\n");
        return FALSE;
    }

    ib_array_element(d, &eltype, &ellen, &size, &sqltype);
    bytes = ib_array_count(d) * size;
    if (bytes > 2147483647.0)
    {
        do_error(sth, 2, "Cannot read the ARRAY column: it is too large\n");
        return FALSE;
    }
    sdl_len = ib_array_sdl(d, eltype, d->scale, ellen, 0, sdl);

    Newxz(buf, (size_t) bytes + 1, char);
    isc_get_slice(status, &(imp_dbh->db), &(imp_dbh->tr),
                  (ISC_QUAD *) var->sqldata, (short) sdl_len, (char *) sdl,
                  0, NULL, (ISC_LONG) bytes, buf, &got);
    if (ib_error_check(sth, status))
    {
        Safefree(buf);
        return FALSE;
    }

    Zero(&ev, 1, XSQLVAR);
    ev.sqltype    = sqltype;
    ev.sqlscale   = d->scale;
    ev.sqllen     = ellen;
    ev.sqlsubtype = d->charset;

    p = buf;
    av = ib_array_build(sth, imp_sth, imp_dbh, d, 0, &p, size, &ev, chopBlanks);
    Safefree(buf);

    sv_setsv(sv, sv_2mortal(newRV_noinc((SV *) av)));
    return TRUE;
}

/* what an element the bound value leaves out (or gives as undef) is stored
   as: what Firebird puts in the elements of a new array */
static const char *ib_array_zero(int dtype)
{
    switch (dtype)
    {
        case IB_BLR_TEXT:
        case IB_BLR_VARYING:
        case IB_BLR_CSTRING:      return "";
        case IB_BLR_BOOL:         return "FALSE";
        case IB_BLR_SQL_DATE:     return "1858-11-17";
        case IB_BLR_SQL_TIME:     return "00:00:00";
        case IB_BLR_TIMESTAMP:    return "1858-11-17 00:00:00";
        case IB_BLR_SQL_TIME_TZ:  return "00:00:00 +00:00";
        case IB_BLR_TIMESTAMP_TZ: return "1858-11-17 00:00:00 +00:00";
        default:                  return "0";
    }
}

/*
 * Walk the value bound to an ARRAY parameter, dimension dim: check its shape
 * and find its longest element (fill NULL), or copy the elements to *fill as
 * C strings of size bytes each.
 */
static int ib_array_walk(SV *sth, const ib_array_desc *d, int dim, SV *value,
                         STRLEN *maxlen, char **fill, STRLEN size)
{
    char err[ERRBUFSIZE];
    AV *av = NULL;
    ISC_LONG k, have = 0, n = d->upper[dim] - d->lower[dim] + 1;

    if (value && SvOK(value))
    {
        if (!SvROK(value) || SvTYPE(SvRV(value)) != SVt_PVAV)
        {
            snprintf(err, sizeof(err), "ARRAY parameter: dimension %d must be an array reference (or undef)", dim + 1);
            do_error(sth, 2, err);
            return FALSE;
        }
        av = (AV *) SvRV(value);
        have = (ISC_LONG) (av_len(av) + 1);
        if (have > n)
        {
            snprintf(err, sizeof(err), "ARRAY parameter: %ld elements in dimension %d, the column has %ld",
                     (long) have, dim + 1, (long) n);
            do_error(sth, 2, err);
            return FALSE;
        }
    }

    for (k = 0; k < n; k++)
    {
        SV **svp = (av && k < have) ? av_fetch(av, k, 0) : NULL;
        SV *e = svp ? *svp : NULL;
        const char *s;
        STRLEN len;

        if (dim + 1 < d->dims)
        {
            if (!ib_array_walk(sth, d, dim + 1, e, maxlen, fill, size))
                return FALSE;
            continue;
        }

        if (!e || !SvOK(e))
            s = ib_array_zero(d->dtype), len = strlen(s);
        else if (SvROK(e) && !SvAMAGIC(e))
        {
            snprintf(err, sizeof(err), "ARRAY parameter: an element of dimension %d is a reference, not a value", dim + 1);
            do_error(sth, 2, err);
            return FALSE;
        }
        else if (d->dtype == IB_BLR_BOOL)
            s = SvTRUE(e) ? "TRUE" : "FALSE", len = strlen(s);
        else
        {
            s = SvPV(e, len);
            if (memchr(s, 0, len))
            {
                do_error(sth, 2, "ARRAY parameter: an element contains a NUL character");
                return FALSE;
            }
        }

        if (fill)
        {
            Copy(s, *fill, len, char);
            (*fill)[len] = '\0';
            *fill += size;
        }
        else if (len > *maxlen)
            *maxlen = len;
    }
    return TRUE;
}

/*
 * Store the nested array refs bound to ARRAY parameter i as a new array and
 * put its id in ivar. The elements go as text, which the server converts
 * the way it converts a string bound to a column of the element's type.
 */
static int ib_array_write(SV *sth, imp_sth_t *imp_sth, XSQLVAR *ivar, int i,
                          SV *value)
{
    D_imp_dbh_from_sth;
    ISC_STATUS status[ISC_STATUS_LENGTH];
    const ib_array_desc *d;
    unsigned char sdl[IB_SDL_MAX];
    STRLEN maxlen = 0, size;
    double bytes;
    char *buf, *p;
    int sdl_len;

    if (!SvROK(value) || SvTYPE(SvRV(value)) != SVt_PVAV)
    {
        do_error(sth, 2, "An ARRAY parameter takes an array reference");
        return FALSE;
    }

    if (!imp_dbh->tr)
        if (!ib_start_transaction(sth, imp_dbh))
            return FALSE;

    d = ib_array_desc_of(imp_dbh, imp_sth, i, 1);
    if (!d)
    {
        do_error(sth, 2, "Cannot write the ARRAY parameter: its table and column are not known");
        return FALSE;
    }

    if (!ib_array_walk(sth, d, 0, value, &maxlen, NULL, 0))
        return FALSE;
    if (maxlen > 32000)
    {
        do_error(sth, 2, "ARRAY parameter: an element is longer than 32000 bytes");
        return FALSE;
    }
    size = maxlen + 2;
    bytes = ib_array_count(d) * (double) size;
    if (bytes > 2147483647.0)
    {
        do_error(sth, 2, "ARRAY parameter: the array is too large");
        return FALSE;
    }

    Newxz(buf, (size_t) bytes + 1, char);
    p = buf;
    ib_array_walk(sth, d, 0, value, &maxlen, &p, size);
    sdl_len = ib_array_sdl(d, IB_BLR_VARYING, 0, (int) maxlen, 1, sdl);

    if (!ivar->sqldata)
        Newxc(ivar->sqldata, 1, ISC_QUAD, ISC_SCHAR);
    Zero(ivar->sqldata, sizeof(ISC_QUAD), char);

    isc_put_slice(status, &(imp_dbh->db), &(imp_dbh->tr),
                  (ISC_QUAD *) ivar->sqldata, (short) sdl_len, (char *) sdl,
                  0, NULL, (ISC_LONG) bytes, buf);
    Safefree(buf);
    if (ib_error_check(sth, status))
        return FALSE;

    return TRUE;
}

AV *dbd_st_fetch(SV *sth, imp_sth_t *imp_sth)
{
    D_imp_dbh_from_sth;     /* declare imp_dbh from sth */
    ISC_STATUS  fetch = 0;
    ISC_STATUS  status[ISC_STATUS_LENGTH];
    int         chopBlanks; /* chopBlanks ?             */
    AV          *av;        /* array buffer             */
    SV          *sv, **svp; /* buffers */
    XSQLVAR     *var;       /* working pointer XSQLVAR  */
    int         i;          /* loop */
    short       dtype;

    DBI_TRACE_imp_xxh(imp_sth, 2, (DBIc_LOGPIO(imp_sth), "dbd_st_fetch\n"));

    if (!DBIc_ACTIVE(imp_sth))
    {
        do_error(sth, 0, "no statement executing (perhaps you need to call execute first)\n");
        return Nullav;
    }

    chopBlanks = DBIc_is(imp_sth, DBIcf_ChopBlanks);

    av = DBIS->get_fbav(imp_sth);
    svp = AvARRAY(av);

    /*
     * if it's an execute procedure, we've already got the
     * output from the isc_dsql_execute2() call in dbd_st_execute().
     */
#ifdef HAVE_FB_C_API
    if (imp_sth->scroll_rs)
    {
        /* a scrollable cursor stays open after its last row: it can move
           back; finish closes it (and commits under AutoCommit) */
        fetch = ib_scroll_fetch(sth, imp_sth);
        if (fetch != 0)
            return Nullav;
    }
    else
#endif
    if (imp_sth->type != isc_info_sql_stmt_exec_procedure)
    {
        fetch = isc_dsql_fetch(status, &(imp_sth->stmt), imp_dbh->sqldialect,
                               imp_sth->out_sqlda);

        if (ib_error_check(sth, status))
            return Nullav;

        /*
         * Code 100 means we've reached the end of the set
         * of rows that the SELECT will return.
         */

        DBI_TRACE_imp_xxh(imp_sth, 3, (DBIc_LOGPIO(imp_sth), "dbd_st_fetch: fetch result: %ld\n", fetch));

        if (imp_sth->affected < 0)
            imp_sth->affected = 0;

        if (fetch == 100)
        {
            /* close the cursor */
            isc_dsql_free_statement(status, &(imp_sth->stmt), DSQL_close);

            if (ib_error_check(sth, status))
                return Nullav;

            DBI_TRACE_imp_xxh(imp_sth, 3, (DBIc_LOGPIO(imp_sth), "isc_dsql_free_statement succeed.\n"));

            DBIc_ACTIVE_off(imp_sth); /* dbd_st_finish is no longer needed */

            /* if AutoCommit on XXX. what to return if fails? */
            if (DBIc_has(imp_dbh, DBIcf_AutoCommit))
            {
                if (!ib_commit_transaction(sth, imp_dbh))
                    return Nullav;

                DBI_TRACE_imp_xxh(imp_sth, 3, (DBIc_LOGPIO(imp_sth), "fetch ends: ib_commit_transaction succeed.\n"));
            }

            return Nullav;
        }
        else if (fetch != 0) /* something bad */
        {   do_error(sth, 0, "Fetch error");
            DBIc_ACTIVE_off(imp_sth);
            return Nullav;
        }
    } /* !exec_procedure */
    else
    {
        /* we only fetch one row for exec procedure (none for a RETURNING
           that changed nothing) */
        if (imp_sth->affected || imp_sth->returning_none)
            return Nullav;
    }

    var = imp_sth->out_sqlda->sqlvar;
    for (i = 0; i < imp_sth->out_sqlda->sqld; i++, var++)
    {
        sv = svp[i];
        dtype = var->sqltype & ~1;

        if ((var->sqltype & 1) && (*(var->sqlind) == -1))
        /* if nullable field */
        {
            /* isNULL (the field may hold a DBD::Firebird::Blob reference
               from the previous row: drop it properly) */
            if (SvROK(sv))
                sv_setsv(sv, &PL_sv_undef);
            else
                SvOK_off(sv);
        }
        else
        {
            /*
             * Got a non-null field.  Got to pass it back to the
             * application, which means some datatype dependant code.
             */
            switch (dtype)
            {
                case SQL_BLOB:
                {
                    isc_blob_handle blob_handle = 0;
                    int blob_stat;
                    char blob_info_buffer[32], *p,
                         blob_segment_buffer[BLOB_SEGMENT];
                    char blob_info_items[] =
                    {
                        isc_info_blob_type,
                        isc_info_blob_max_segment,
                        isc_info_blob_total_length
                    };
                    long max_segment = -1L, total_length = -1L, t;
                    unsigned short seg_length;
                    short blob_type = -1;

                    /* fb_blob_stream: a DBD::Firebird::Blob to read it
                       piece by piece, opened on its first read */
                    if (imp_sth->blob_stream)
                    {
                        ib_blob_set(sv, imp_dbh, (ISC_QUAD *) var->sqldata,
                                    var->sqlsubtype, 0);
                        break;
                    }

                    /* Open the Blob according to the Blob id. */
                    isc_open_blob2(status, &(imp_dbh->db), &(imp_dbh->tr),
                                   &blob_handle, (ISC_QUAD *) var->sqldata,
#if defined(INCLUDE_FB_TYPES_H) || defined(INCLUDE_TYPES_PUB_H) || defined(FIREBIRD_IMPL_TYPES_PUB_H)
                                   (ISC_USHORT) 0,
                                   (ISC_UCHAR *) NULL);
#else
                                   (short) 0,       /* no Blob filter */
                                   (char *) NULL);  /* no Blob filter */
#endif

                    if (ib_error_check(sth, status))
                        return FALSE;

                    /* query blob information to find out the segment size */
                    isc_blob_info(status, &blob_handle, sizeof(blob_info_items),
                                  blob_info_items, sizeof(blob_info_buffer),
                                  blob_info_buffer);

                    if (ib_error_check(sth, status))
                    {
                        isc_cancel_blob(status, &blob_handle);
                        return FALSE;
                    }

                    /* Get the information out of the info buffer. */
                    for (p = blob_info_buffer; *p != isc_info_end; )
                    {
                        short length;
                        char  datum = *p++;

                        length = (short) isc_vax_integer(p, 2);
                        p += 2;
                        switch (datum)
                        {
                          case isc_info_blob_max_segment:
                              max_segment = isc_vax_integer(p, length);
                              break;
                          case isc_info_blob_total_length:
                              total_length = isc_vax_integer(p, length);
                              break;
                          case isc_info_blob_type:
                              blob_type = isc_vax_integer(p, length);
                              break;
                          default:
                              croak("Unknown parameter %d", (int)datum);
                        }
                        p += length;
                    }

                    DBI_TRACE_imp_xxh(imp_sth, 3, (DBIc_LOGPIO(imp_sth),
                                  "dbd_st_fetch: BLOB info - max_segment: %ld, total_length: %ld, type: %d\n",
                                  max_segment, total_length, blob_type));

                    if (max_segment == -1L || total_length == -1L || blob_type == -1)
                    {
                        isc_cancel_blob(status, &blob_handle);
                        do_error(sth, 1, "Cannot determine Blob dimensions or type.");
                        return FALSE;
                        break;
                    }

                    /* if maximum segment size is zero, don't pass it to isc_get_segment()  */
                    if (max_segment == 0)
                    {
                        sv_setpv(sv, "");
                        isc_cancel_blob(status, &blob_handle);
                        if (ib_error_check(sth, status))
                            return FALSE;
                        break;
                    }

                    if ((DBIc_LongReadLen(imp_sth) < (unsigned long) total_length) &&
                        (! DBIc_is(imp_dbh, DBIcf_LongTruncOk)))
                    {
                        isc_close_blob(status, &blob_handle);
                        do_error(sth, 1, "Not enough LongReadLen buffer.");
                        return FALSE;
                        break;
                    }

                    /* Create a zero-length string. */
                    sv_setpv(sv, "");

                    t = total_length;
                    while (1)
                    {
                        blob_stat = isc_get_segment(status, &blob_handle,
                                                    &seg_length,
                                                    (short) BLOB_SEGMENT,
                                                    blob_segment_buffer);

                        if (status[1] == isc_segstr_eof)
                            break;

                        if (status[1] != isc_segment)
                            if (ib_error_check(sth, status))
                            {
                                isc_cancel_blob(status, &blob_handle);
                                return FALSE;
                            }

                        if (seg_length > DBIc_LongReadLen(imp_sth))
                             break;

    /*
     * As long as the fetch was successful, concatenate the segment we fetched
     * into the growing Perl scalar.
     */

                        sv_catpvn(sv, blob_segment_buffer, seg_length);
                        t -= seg_length;

                        if (t <= 0) break;
                        if (blob_stat == 100) break;
                    }

                    /* Clean up after ourselves. */
                    isc_close_blob(status, &blob_handle);
                    if (ib_error_check(sth, status))
                        return FALSE;

                    if ( blob_type == isc_blob_text
                            || var->sqlsubtype == isc_blob_text )
                        maybe_upgrade_to_utf8(imp_dbh, sv);

                    break;
                }

                case SQL_ARRAY:
                    if (!ib_array_fetch(sth, imp_sth, imp_dbh, sv, var, i,
                                        chopBlanks))
                        return Nullav;
                    break;

                default:
                    ib_sv_from_var(sth, imp_sth, imp_dbh, sv, var, i,
                                   chopBlanks);
            }

        /*
         * I use the column's alias name because in the absence
         * of an alias, it contains the column name anyway.
         * Only if the alias AND the column names are zero-length
         * do I want to use a generic "COLUMN%d" header.
         * This happens, for example, when the column is a
         * computed field and the query doesn't use an AS clause
         * to label the column.
         */
/*
            if (var->aliasname_length > 0)
            {
                sv_setpvn(sv, var->aliasname, var->aliasname_length));
            }
            else
            {
                char s[20];
                snprintf(s, sizeof(s), "COLUMN%d", i);
                sv_setpvn(sv, s, strlen(s));
            }
*/
        }
    }

    /* a DML cursor counted its rows at execute; its last row is the one
       last_insert_id reports */
    if (imp_sth->dml_cursor)
        ib_keep_returning(imp_dbh, imp_sth);
    else
        imp_sth->affected += 1;
    return av;
}



void dbd_st_destroy(SV *sth, imp_sth_t *imp_sth)
{
    D_imp_dbh_from_sth;
    ISC_STATUS  status[ISC_STATUS_LENGTH];

    DBI_TRACE_imp_xxh(imp_dbh, 2, (DBIc_LOGPIO(imp_dbh), "dbd_st_destroy\n"));

#ifdef HAVE_FB_C_API
    /* a scrollable cursor still open (the statement was not finished) */
    ib_scroll_close(sth, imp_sth);
#endif

    /* freeing cursor name */
    FREE_SETNULL(imp_sth->cursor_name);

    if ( imp_sth->param_values != NULL ) {
        hv_undef(imp_sth->param_values);
        imp_sth->param_values = NULL;
    }

    /* freeing in_sqlda */
    if (imp_sth->in_sqlda)
    {
        int i;
        XSQLVAR *var = imp_sth->in_sqlda->sqlvar;

        DBI_TRACE_imp_xxh(imp_dbh, 3, (DBIc_LOGPIO(imp_dbh), "dbd_st_destroy: found in_sqlda..\n"));

        for (i = 0; i < imp_sth->in_sqlda->sqld; i++, var++)
        {
            FREE_SETNULL(var->sqldata);
            FREE_SETNULL(var->sqlind);
        }

        DBI_TRACE_imp_xxh(imp_dbh, 3, (DBIc_LOGPIO(imp_dbh), "dbd_st_destroy: freeing in_sqlda..\n"));

        Safefree(imp_sth->in_sqlda);
        imp_sth->in_sqlda = NULL;
    }

    /* freeing out_sqlda */
    if (imp_sth->out_sqlda)
    {
        int i;
        XSQLVAR *var = imp_sth->out_sqlda->sqlvar;
        for (i = 0; i < imp_sth->out_sqlda->sqld; i++, var++)
        {
            FREE_SETNULL(var->sqldata);
            FREE_SETNULL(var->sqlind);
        }
        Safefree(imp_sth->out_sqlda);
        imp_sth->out_sqlda = NULL;
    }
    FREE_SETNULL(imp_sth->out_desc);
    FREE_SETNULL(imp_sth->in_desc);
    if (imp_sth->out_names)
    {
        SvREFCNT_dec((SV *) imp_sth->out_names);
        imp_sth->out_names   = NULL;
    }
    if (imp_sth->in_names)
    {
        SvREFCNT_dec((SV *) imp_sth->in_names);
        imp_sth->in_names    = NULL;
    }
    if (imp_sth->out_arrays)
    {
        SvREFCNT_dec((SV *) imp_sth->out_arrays);
        imp_sth->out_arrays  = NULL;
    }
    if (imp_sth->in_arrays)
    {
        SvREFCNT_dec((SV *) imp_sth->in_arrays);
        imp_sth->in_arrays   = NULL;
    }

    /* free all other resources */
    FREE_SETNULL(imp_sth->dateformat);
    FREE_SETNULL(imp_sth->timeformat);
    FREE_SETNULL(imp_sth->timestampformat);

    /* Drop the statement */
    if (imp_sth->stmt)
    {
        isc_dsql_free_statement(status, &(imp_sth->stmt), DSQL_drop);
        if (ib_error_check(sth, status))
        {
            DBI_TRACE_imp_xxh(imp_dbh, 3, (DBIc_LOGPIO(imp_dbh), "dbd_st_destroy: isc_dsql_free_statement failed.\n"));
        }
        else
            DBI_TRACE_imp_xxh(imp_dbh, 3, (DBIc_LOGPIO(imp_dbh), "dbd_st_destroy: isc_dsql_free_statement succeeded.\n"));

        imp_sth->stmt = 0L;
    }

    /* remove sth from linked list */

    /* handle prev element */
    if (imp_sth->prev_sth == NULL)
        imp_dbh->first_sth = imp_sth->next_sth;
    else
        imp_sth->prev_sth->next_sth = imp_sth->next_sth;

    /* handle next element*/
    if (imp_sth->next_sth == NULL)
        imp_dbh->last_sth = imp_sth->prev_sth;
    else
        imp_sth->next_sth->prev_sth = imp_sth->prev_sth;

    /* set next/prev to NULL */
    imp_sth->prev_sth = imp_sth->next_sth = NULL;

    DBI_TRACE_imp_xxh(imp_dbh, 3, (DBIc_LOGPIO(imp_dbh), "dbd_st_destroy: sth removed from linked list.\n"));


    /* let DBI know we've done it */
    if (sth) DBIc_IMPSET_off(imp_sth);
}


SV* dbd_st_FETCH_attrib(SV *sth, imp_sth_t *imp_sth, SV *keysv)
{
    STRLEN  kl;
    char    *key = SvPV(keysv, kl);
    int     i;
    SV      *result = NULL;
    /* Default to caching results for DBI dispatch quick_FETCH  */
    int cacheit = TRUE;
    D_imp_dbh_from_sth;
    int dbi_meta = imp_dbh->ib_dbi_metadata;

    DBI_TRACE_imp_xxh(imp_sth, 2, (DBIc_LOGPIO(imp_sth), "dbd_st_FETCH - %s\n", key));

    if (kl==13 && strEQ(key, "NUM_OF_PARAMS"))  /* handled by DBI */
        return Nullsv;

    i = DBIc_NUM_FIELDS(imp_sth);

    if (!imp_sth)
	return Nullsv;

    /**************************************************************************/
    if (kl==4 && strEQ(key, "TYPE"))
    {
        AV *av;

        if (!imp_sth->in_sqlda || !imp_sth->out_sqlda)
            return Nullsv;

        av = newAV();
        result = newRV_inc(sv_2mortal((SV*)av));
        while(--i >= 0)
            av_store(av, i, newSViv(dbi_meta
                     ? ib_dbi_type(OUT_DESC_P(imp_sth, i))
                     : ib2sql_type(OUT_DESC(imp_sth, i).sqltype)));
    }
    /**************************************************************************/
    else if (kl==5 && strEQ(key, "SCALE"))
    {
        AV *av;

        if (!imp_sth->in_sqlda || !imp_sth->out_sqlda)
            return Nullsv;

        av = newAV();
        result = newRV_inc(sv_2mortal((SV*)av));
        while(--i >= 0)
        {
            if (dbi_meta)
            {
                int s = ib_dbi_scale(OUT_DESC_P(imp_sth, i));
                av_store(av, i, s < 0 ? newSV(0) : newSViv(s));
            }
            else
                av_store(av, i, newSViv(OUT_DESC(imp_sth, i).sqlscale));
        }

    }
    /**************************************************************************/
    else if (kl==9 && strEQ(key, "PRECISION"))
    {
        AV *av;

        if (!imp_sth->in_sqlda || !imp_sth->out_sqlda)
            return Nullsv;

        av = newAV();
        result = newRV_inc(sv_2mortal((SV*)av));
        while(--i >= 0)
        {
            if (dbi_meta)
            {
                const XSQLVAR *d = OUT_DESC_P(imp_sth, i);
                int p = ib_dbi_precision(d);
                int t = d->sqltype & ~1;

                if (ib_is_exact_numeric(d) && (t == SQL_SHORT || t == SQL_LONG
#ifdef SQL_INT64
                    || t == SQL_INT64
#endif
                    || t == SQL_INT128 || t == SQL_DOUBLE))
                {
                    SV *table  = ib_st_name(imp_dbh, imp_sth, i, IB_NAME_TABLE);
                    SV *column = ib_st_name(imp_dbh, imp_sth, i, IB_NAME_COLUMN);
                    SV *schema = ib_st_name(imp_dbh, imp_sth, i, IB_NAME_SCHEMA);
                    int declared = ib_declared_precision(imp_dbh, table, column,
                                                         schema);
                    SvREFCNT_dec(table);
                    SvREFCNT_dec(column);
                    SvREFCNT_dec(schema);
                    if (declared > 0)
                        p = declared;
                }
                av_store(av, i, p < 0 ? newSV(0) : newSViv(p));
            }
            else
                av_store(av, i, newSViv(OUT_DESC(imp_sth, i).sqllen));
        }
    }
    /**************************************************************************/
    else if (kl==4 && strEQ(key, "NAME"))
    {
        AV *av;

        if (!imp_sth->in_sqlda || !imp_sth->out_sqlda)
            return Nullsv;

        av = newAV();
        result = newRV_inc(sv_2mortal((SV*)av));
        while(--i >= 0)
        {
            SV *name = ib_st_name(imp_dbh, imp_sth, i, IB_NAME_ALIAS);
            if (name)
                av_store(av, i, name);
            else
            {
                char s[20];
                snprintf(s, sizeof(s), "COLUMN%d", i);
                av_store(av, i, newSVpvn(s, strlen(s)));
            }
        }
    }
    /**************************************************************************/
    else if (kl==8 && strEQ(key, "NULLABLE"))
    {
        AV *av;

        if (!imp_sth->in_sqlda || !imp_sth->out_sqlda)
            return Nullsv;

        av = newAV();
        result = newRV_inc(sv_2mortal((SV*)av));
        while(--i >= 0)
            av_store(av, i, boolSV((imp_sth->out_sqlda->sqlvar[i].sqltype & 1) != 0));
    }
    /**************************************************************************/
    /* table and schema each column comes from, undef for an expression */
    else if (kl==8 && (strEQ(key, "fb_table") || strEQ(key, "ib_table")))
    {
        AV *av;

        if (!imp_sth->in_sqlda || !imp_sth->out_sqlda)
            return Nullsv;

        av = newAV();
        result = newRV_inc(sv_2mortal((SV*)av));
        while(--i >= 0)
        {
            SV *name = ib_st_name(imp_dbh, imp_sth, i, IB_NAME_TABLE);
            av_store(av, i, name ? name : newSV(0));
        }
    }
    else if (kl==9 && (strEQ(key, "fb_schema") || strEQ(key, "ib_schema")))
    {
        AV *av;

        if (!imp_sth->in_sqlda || !imp_sth->out_sqlda)
            return Nullsv;

        av = newAV();
        result = newRV_inc(sv_2mortal((SV*)av));
        while(--i >= 0)
        {
            SV *name = ib_st_name(imp_dbh, imp_sth, i, IB_NAME_SCHEMA);
            av_store(av, i, name ? name : newSV(0));
        }
    }
    /**************************************************************************/
    else if (kl==10 && strEQ(key, "CursorName"))
    {
        if (imp_sth->cursor_name == NULL)
            return Nullsv;
	result = newSVpv(imp_sth->cursor_name, strlen(imp_sth->cursor_name));
    }
    /**************************************************************************/
    else if (kl==11 && strEQ(key, "ParamValues"))
    {
        if (imp_sth->param_values == NULL)
            return Nullsv;
	result = newRV_inc((SV*)imp_sth->param_values);
    }
    /**************************************************************************/
    else if ((kl==10 && strEQ(key, "ib_timeout")) || (kl==10 && strEQ(key, "fb_timeout")))
    {
        cacheit = FALSE;    /* can change with STORE */
        result = imp_sth->timeout_set ? newSVuv(imp_sth->timeout) : newSV(0);
    }
    else if ((kl==13 && strEQ(key, "ib_scrollable")) || (kl==13 && strEQ(key, "fb_scrollable")))
        result = newSViv(imp_sth->scrollable ? 1 : 0);
    else if ((kl==14 && strEQ(key, "ib_blob_stream")) || (kl==14 && strEQ(key, "fb_blob_stream")))
    {
        cacheit = FALSE;    /* can change with STORE */
        result = newSViv(imp_sth->blob_stream ? 1 : 0);
    }
    else
        return Nullsv;

    if (cacheit)
    { /* cache for next time (via DBI quick_FETCH)  */
        SV **svp = hv_fetch((HV*)SvRV(sth), key, kl, 1);
        sv_free(*svp);
        *svp = result;
        (void)SvREFCNT_inc(result); /* so sv_2mortal won't free it  */
    }
    return sv_2mortal(result);
}


int dbd_st_STORE_attrib(SV *sth, imp_sth_t *imp_sth, SV *keysv, SV *valuesv)
{
    STRLEN  kl;
    char    *key = SvPV(keysv, kl);

    DBI_TRACE_imp_xxh(imp_sth, 2, (DBIc_LOGPIO(imp_sth), "dbd_st_STORE - %s\n", key));

    if ((kl==10 && strEQ(key, "ib_timeout")) || (kl==10 && strEQ(key, "fb_timeout")))
    {
        imp_sth->timeout     = ib_timeout_value(valuesv);
        imp_sth->timeout_set = TRUE;
        return TRUE;
    }

    if ((kl==14 && strEQ(key, "ib_blob_stream")) || (kl==14 && strEQ(key, "fb_blob_stream")))
    {
        imp_sth->blob_stream = SvTRUE(valuesv) ? TRUE : FALSE;
        return TRUE;
    }

    return FALSE;
}


int dbd_discon_all(SV *drh, imp_drh_t *imp_drh)
{
    dTHR;

    /* The disconnect_all concept is flawed and needs more work */
    if (!SvTRUE(perl_get_sv("DBI::PERL_ENDING", 0)))
    {
        sv_setiv(DBIc_ERR(imp_drh), (IV)1);
        sv_setpv(DBIc_ERRSTR(imp_drh), (char*)"disconnect_all not implemented");
        (void)DBIh_EVENT2(drh, ERROR_event, DBIc_ERR(imp_drh), DBIc_ERRSTR(imp_drh));
        return FALSE;
    }
    if (PL_perl_destruct_level)
        PL_perl_destruct_level = 0;
    return FALSE;
}


/*
 * Streaming BLOBs: DBD::Firebird::Blob objects.
 *
 * A reader comes from a fetch with fb_blob_stream and holds the BLOB id; it
 * opens the BLOB on its first read, in the database handle's transaction
 * (under AutoCommit one is started if the fetch already committed, and
 * committed again when its last BLOB is closed). A writer comes from
 * $dbh->func('fb_blob_create') and is bound as the value of a BLOB
 * parameter. A BLOB handle, and the id of a new BLOB, are only valid in the
 * transaction they were made in: tr_serial tells which one.
 *
 * Errors are recorded on the handle h given; the XS methods use the dbh.
 */

FB_BLOB *ib_blob_set(SV *sv, imp_dbh_t *imp_dbh, const ISC_QUAD *id,
                     short subtype, int writer)
{
    FB_BLOB *b;

    Newxz(b, 1, FB_BLOB);
    b->dbh       = newRV_inc((SV *) DBIc_MY_H(imp_dbh));
    b->handle    = 0;
    if (id)
        b->id    = *id;
    b->subtype   = subtype;
    b->writer    = writer ? TRUE : FALSE;
    b->state     = FB_BLOB_NEW;
    b->eof       = FALSE;
    b->length    = writer ? 0 : -1;
    b->ncarry    = 0;
    b->tr_serial = imp_dbh->tr_serial;

    sv_setref_pv(sv, FB_BLOB_CLASS, (void *) b);
    return b;
}


/* the BLOB's transaction is still the current one */
int ib_blob_live(FB_BLOB *b, imp_dbh_t *imp_dbh)
{
    return imp_dbh->db && imp_dbh->tr && b->tr_serial == imp_dbh->tr_serial;
}


/* close (or with cancel, drop) an open BLOB handle; TRUE if all went well */
int ib_blob_close(SV *h, FB_BLOB *b, imp_dbh_t *imp_dbh, int cancel)
{
    ISC_STATUS status[ISC_STATUS_LENGTH];

    if (b->state != FB_BLOB_OPEN)
    {
        b->state = FB_BLOB_CLOSED;
        return TRUE;
    }

    b->state = FB_BLOB_CLOSED;

    /* the transaction ended: the client library has dropped the handle */
    if (!ib_blob_live(b, imp_dbh))
    {
        b->handle = 0;
        if (cancel)
            return TRUE;
        do_error(h, 1, "The BLOB's transaction has ended");
        return FALSE;
    }

    if (cancel)
        isc_cancel_blob(status, &(b->handle));
    else
        isc_close_blob(status, &(b->handle));
    b->handle = 0;

    if (imp_dbh->open_blobs > 0)
        imp_dbh->open_blobs--;

    if (!cancel && ib_error_check(h, status))
        return FALSE;

    /* a reader started this transaction under AutoCommit: end it with the
       last of its BLOBs, unless a statement is running in it now */
    if (!b->writer && imp_dbh->open_blobs == 0
        && imp_dbh->blob_tr_serial == imp_dbh->tr_serial
        && DBIc_has(imp_dbh, DBIcf_AutoCommit)
        && DBIc_ACTIVE_KIDS(imp_dbh) == 0)
    {
        imp_dbh->blob_tr_serial = 0;
        if (!ib_commit_transaction(h, imp_dbh))
            return cancel ? TRUE : FALSE;
    }

    return TRUE;
}


/* open a reader */
static int ib_blob_open(SV *h, FB_BLOB *b, imp_dbh_t *imp_dbh)
{
    ISC_STATUS status[ISC_STATUS_LENGTH];
    char items[] = { isc_info_blob_total_length };
    char res[32], *p;

    if (!imp_dbh->db)
    {
        do_error(h, 1, "The database handle is not connected");
        return FALSE;
    }

    if (!imp_dbh->tr)
    {
        if (!ib_start_transaction(h, imp_dbh))
            return FALSE;
        if (DBIc_has(imp_dbh, DBIcf_AutoCommit))
            imp_dbh->blob_tr_serial = imp_dbh->tr_serial;
    }

    b->handle = 0;
    isc_open_blob2(status, &(imp_dbh->db), &(imp_dbh->tr), &(b->handle),
                   &(b->id), 0, NULL);
    if (ib_error_check(h, status))
    {
        b->handle = 0;
        return FALSE;
    }

    b->state     = FB_BLOB_OPEN;
    b->tr_serial = imp_dbh->tr_serial;
    imp_dbh->open_blobs++;

    /* the length, for $blob->length */
    isc_blob_info(status, &(b->handle), sizeof(items), items,
                  sizeof(res), res);
    if (status[0] == 1 && status[1] == 0)
    {
        for (p = res; p < res + sizeof(res) - 3 && *p != isc_info_end; )
        {
            char  item = *p++;
            short len  = (short) isc_vax_integer(p, 2);

            p += 2;
            if (len < 0 || p + len > res + sizeof(res))
                break;
            if (item == isc_info_blob_total_length)
                b->length = isc_vax_integer(p, len);
            p += len;
        }
    }

    return TRUE;
}


/* a new BLOB, written with ib_blob_put; NULL on error */
SV *ib_blob_create(SV *h, imp_dbh_t *imp_dbh)
{
    ISC_STATUS status[ISC_STATUS_LENGTH];
    SV      *sv;
    FB_BLOB *b;

    if (!imp_dbh->db)
    {
        do_error(h, 1, "The database handle is not connected");
        return NULL;
    }

    if (!imp_dbh->tr && !ib_start_transaction(h, imp_dbh))
        return NULL;

    sv = newSV(0);
    b  = ib_blob_set(sv, imp_dbh, NULL, 0, 1);

    isc_create_blob2(status, &(imp_dbh->db), &(imp_dbh->tr), &(b->handle),
                     &(b->id), 0, NULL);
    if (ib_error_check(h, status))
    {
        b->handle = 0;
        b->state  = FB_BLOB_CLOSED;
        SvREFCNT_dec(sv);
        return NULL;
    }

    b->state = FB_BLOB_OPEN;
    imp_dbh->open_blobs++;
    return sv;
}


/* write data to a writer */
int ib_blob_put(SV *h, FB_BLOB *b, imp_dbh_t *imp_dbh, SV *data)
{
    ISC_STATUS status[ISC_STATUS_LENGTH];
    STRLEN len;
    char   *p;

    if (!b->writer)
    {
        do_error(h, 1, "This BLOB was fetched: it can only be read");
        return FALSE;
    }
    if (b->state != FB_BLOB_OPEN)
    {
        do_error(h, 1, "The BLOB is closed");
        return FALSE;
    }
    if (!ib_blob_live(b, imp_dbh))
    {
        do_error(h, 1, "The BLOB's transaction has ended");
        return FALSE;
    }

    p = SvPV(data, len);
    while (len > 0)
    {
        unsigned short seg = len > 32768 ? 32768 : (unsigned short) len;

        isc_put_segment(status, &(b->handle), seg, p);
        if (ib_error_check(h, status))
            return FALSE;
        p        += seg;
        len      -= seg;
        b->length += seg;
    }
    return TRUE;
}


/* bytes of an incomplete UTF-8 character at the end of p[0..len) */
static int ib_utf8_tail(const unsigned char *p, STRLEN len)
{
    int i;

    for (i = 1; i <= 3 && (STRLEN) i <= len; i++)
    {
        unsigned char c = p[len - i];
        int need;

        if ((c & 0xC0) == 0x80)
            continue;                   /* continuation byte */
        if      ((c & 0xE0) == 0xC0) need = 2;
        else if ((c & 0xF0) == 0xE0) need = 3;
        else if ((c & 0xF8) == 0xF0) need = 4;
        else return 0;                  /* ASCII or invalid: complete */
        return need > i ? i : 0;
    }
    return 0;
}


/* read up to want bytes from a reader: a new SV, undef at the end, NULL on
   error */
SV *ib_blob_get(SV *h, FB_BLOB *b, imp_dbh_t *imp_dbh, STRLEN want)
{
    ISC_STATUS status[ISC_STATUS_LENGTH];
    SV     *sv;
    char   *buf;
    STRLEN got;
    int    utf8 = b->subtype == isc_blob_text && imp_dbh->ib_enable_utf8;

    if (b->writer)
    {
        do_error(h, 1, "This BLOB is being written: it cannot be read");
        return NULL;
    }
    if (b->eof)
        return newSV(0);
    if (b->state == FB_BLOB_CLOSED)
    {
        do_error(h, 1, "The BLOB is closed");
        return NULL;
    }
    if (b->state == FB_BLOB_NEW && !ib_blob_open(h, b, imp_dbh))
        return NULL;
    if (!ib_blob_live(b, imp_dbh))
    {
        do_error(h, 1, "The BLOB's transaction has ended");
        return NULL;
    }

    if (want == 0)
        return newSVpvn("", 0);
    /* a whole character fits even in a short read */
    if (utf8 && want < 4)
        want = 4;

    sv  = newSV(want + 4);
    SvPOK_only(sv);
    buf = SvPVX(sv);

    got = b->ncarry;
    if (got)
        Copy(b->carry, buf, got, char);
    b->ncarry = 0;

    while (got < want)
    {
        unsigned short seg_len = 0;
        STRLEN chunk = want - got;

        if (chunk > 65535)
            chunk = 65535;

        isc_get_segment(status, &(b->handle), &seg_len,
                        (unsigned short) chunk, buf + got);

        if (status[1] == isc_segstr_eof)
        {
            b->eof = TRUE;
            break;
        }
        if (status[1] && status[1] != isc_segment)
        {
            ib_error_check(h, status);
            SvREFCNT_dec(sv);
            return NULL;
        }
        got += seg_len;
    }

    /* keep the start of a character split by this read for the next one */
    if (utf8 && !b->eof)
    {
        int tail = ib_utf8_tail((unsigned char *) buf, got);

        if (tail)
        {
            got -= tail;
            Copy(buf + got, b->carry, tail, char);
            b->ncarry = tail;
        }
    }

    buf[got] = '\0';
    SvCUR_set(sv, got);

    if (b->eof && !ib_blob_close(h, b, imp_dbh, 0))
    {
        SvREFCNT_dec(sv);
        return NULL;
    }

    if (got == 0 && b->eof)
    {
        SvREFCNT_dec(sv);
        return newSV(0);
    }

    if (utf8)
        maybe_upgrade_to_utf8(imp_dbh, sv);
    return sv;
}


/* total length of a reader (opens it), bytes written to a writer */
SV *ib_blob_length(SV *h, FB_BLOB *b, imp_dbh_t *imp_dbh)
{
    if (!b->writer && b->state == FB_BLOB_NEW && !b->eof
        && !ib_blob_open(h, b, imp_dbh))
        return NULL;
    if (b->length < 0)
        return newSV(0);
    return newSViv((IV) b->length);
}


/* a DBD::Firebird::Blob bound to a BLOB parameter: pass its id */
static int ib_blob_bind(SV *sth, imp_sth_t *imp_sth, XSQLVAR *var, SV *value)
{
    D_imp_dbh_from_sth;
    FB_BLOB   *b = INT2PTR(FB_BLOB *, SvIV(SvRV(value)));
    imp_dbh_t *blob_dbh = (imp_dbh_t *) DBIh_COM(b->dbh);

    if (blob_dbh != imp_dbh)
    {
        do_error(sth, 2, "The BLOB belongs to another database handle");
        return FALSE;
    }

    if (b->writer)
    {
        if (!ib_blob_live(b, imp_dbh))
        {
            b->state  = FB_BLOB_CLOSED;
            b->handle = 0;
            do_error(sth, 2,
                "The BLOB was created in a transaction that has ended");
            return FALSE;
        }
        if (b->state == FB_BLOB_OPEN && !ib_blob_close(sth, b, imp_dbh, 0))
            return FALSE;
    }

    if (var->sqldata == NULL)
        Newxc(var->sqldata, 1, ISC_QUAD, ISC_SCHAR);
    Copy(&(b->id), var->sqldata, 1, ISC_QUAD);
    return TRUE;
}


int ib_blob_write(SV *sth, imp_sth_t *imp_sth, XSQLVAR *var, SV *value)
{
    D_imp_dbh_from_sth;
    isc_blob_handle handle = 0;
    ISC_STATUS      status[ISC_STATUS_LENGTH];
    STRLEN          total_length;
    char            *p, *seg, *string;
    int             is_text_blob, seg_len;

    DBI_TRACE_imp_xxh(imp_sth, 2, (DBIc_LOGPIO(imp_sth), "ib_blob_write\n"));

    /* we need a transaction  */
    if (!imp_dbh->tr)
        if (!ib_start_transaction(sth, imp_dbh))
            return FALSE;

    /* alloc mem for blob id */
    if (var->sqldata == NULL)
        Newxc(var->sqldata, 1, ISC_QUAD, ISC_SCHAR);

    /* try to create blob handle */
    isc_create_blob2(status, &(imp_dbh->db), &(imp_dbh->tr), &handle,
                     (ISC_QUAD *)(var->sqldata), 0, NULL);
    if (ib_error_check(sth, status))
        return FALSE;

    is_text_blob = (var->sqlsubtype == isc_bpb_type_stream)? 1: 0; /* SUBTYPE TEXT */

    /* get length, pointer to data */
    string = SvPV(value, total_length);

    /* write it segment by segment */
    seg_len = BLOB_SEGMENT;
    p = string;
    while (total_length > 0)
    {
        DBI_TRACE_imp_xxh(imp_sth, 3, (DBIc_LOGPIO(imp_sth), "ib_blob_write: %lld bytes left\n", (long long)total_length));

        /* set new segment start pointer */
        seg = p;

        if (is_text_blob)
        {
            seg_len = 0;
            while ((seg_len < BLOB_SEGMENT) && (total_length > 0))
            {
                total_length--;
                p++;
                seg_len++;

                if (*(p-1) == '\n') break;
            }
        }
        else
        {
            /* no text blob, set seg len to max possible */
            if (total_length < BLOB_SEGMENT)
                seg_len = total_length;

            /* update segment pointer */
            p += seg_len;
            total_length -= seg_len;
        }

        isc_put_segment(status, &handle, (unsigned short) seg_len, seg);
        if (ib_error_check(sth, status))
        {
            isc_cancel_blob(status, &handle);
            return FALSE;
        }

        DBI_TRACE_imp_xxh(imp_sth, 3, (DBIc_LOGPIO(imp_sth), "ib_blob_write: %d bytes written\n", seg_len));

    }

    /* close blob, check for error */
    isc_close_blob(status, &handle);
    if (ib_error_check(sth, status))
        return FALSE;

    return TRUE;
}


/* fill in_sqlda with bind parameters */
static int ib_fill_isqlda(SV *sth, imp_sth_t *imp_sth, SV *param, SV *value,
                          IV sql_type)
{
    STRLEN     len;
    XSQLVAR    *ivar;
    int        retval;
    int        dtype;
    int        i = (int)SvIV(param) - 1;

    retval = TRUE;
    ivar = &(imp_sth->in_sqlda->sqlvar[i]);

    DBI_TRACE_imp_xxh(imp_sth, 2, (DBIc_LOGPIO(imp_sth), "enter ib_fill_isqlda. processing %d XSQLVAR"
                            "   Type %ld"
                            " ivar->sqltype=%d\n",
                            i + 1,
                            (long) sql_type,
                            ivar->sqltype));

    DBI_TRACE_imp_xxh(imp_sth, 3, (DBIc_LOGPIO(imp_sth), "ib_fill_isqlda: XSQLDA len: %d\n",
                  imp_sth->in_sqlda->sqln));

    /* NULL indicator */
    if (!(ivar->sqlind))
        Newx(ivar->sqlind, 1, ISC_SHORT);

    /* *(ivar->sqlind) = ivar->sqltype & 1 ? 0 : 1; */

    *(ivar->sqlind) = 0; /* default assume non-NULL */

    /* it should be safe not to free here. test it */
#if 0
    if (ivar->sqldata)
    {
        DBI_TRACE_imp_xxh(imp_sth, 3, (DBIc_LOGPIO(imp_sth), "ib_fill_isqlda: Freeing sqldata\n"));
        DBI_TRACE_imp_xxh(imp_sth, 4, (DBIc_LOGPIO(imp_sth), "ib_fill_isqlda: Freeing sqldata, sqltype is %d\n", ivar->sqltype));

        Safefree(ivar->sqldata);
        ivar->sqldata = (char *)NULL;
    }
#endif

    if (!SvOK(value)) /* user passed an undef */
    {
        if (ivar->sqltype & 1) /* Field is NULLable */
        {
            /*
            * The user has passed 'undef' for this scalar parameter and we use
            * this to indicate that the parameter should have a NULL state.
            */
            *(ivar->sqlind) = -1; /* NULL */

            /*
            * Hence no need to fill in sqldata for this sqlvar, because it's
            * NULL anyway.Skip to next loop iteration.
            */
            return retval;
        }
        else
        {
            /*
            * User passed an undef to a field that is not nullable.
            */
            char err[ERRBUFSIZE];
            snprintf(err, sizeof(err), "You have not provided a value for non-nullable parameter #%d.", i);
            do_error(sth, 1, err);
            retval = FALSE;
            return retval;
        }
    }

    do {
        char *p;
        STRLEN len;

        if ( imp_sth->param_values == NULL )
            imp_sth->param_values = newHV();

        p = SvPV(param, len);
        (void)hv_store( imp_sth->param_values, p, len, newSVsv(value), 0 );
    } while (0);

    /*
     * A previous bind may have coerced this XSQLVAR (e.g. a DATE bound from a
     * string becomes SQL_TEXT): start again from the server's description,
     * dropping a data buffer that was sized for the coerced type.
     * (This replaces the old "sqlsubtype = 0x77" marker, which Firebird 6
     * rejects as an unknown character set: "text subtype 119 not located".)
     */
    if (imp_sth->in_desc)
    {
        XSQLVAR *desc = &(imp_sth->in_desc[i]);

        if (ivar->sqltype != desc->sqltype || ivar->sqllen != desc->sqllen)
        {
            FREE_SETNULL(ivar->sqldata);
            ivar->sqltype = desc->sqltype;
            ivar->sqllen  = desc->sqllen;
        }
        ivar->sqlsubtype = desc->sqlsubtype;
        ivar->sqlscale   = desc->sqlscale;
    }

    /* data type minus nullable flag */
    dtype = ivar->sqltype & ~1;

    switch (dtype)
    {
        /**********************************************************************/
        case SQL_VARYING:
            DBI_TRACE_imp_xxh(imp_sth, 1, (DBIc_LOGPIO(imp_sth), "ib_fill_isqlda: SQL_VARYING\n"));
        {
            char *string;
            STRLEN len;

            string = SvPV(value, len);

            if (len > ivar->sqllen) {
                char err[ERRBUFSIZE];
                snprintf(err, sizeof(err), "String truncation (SQL_VARYING): attempted to bind %lu octets to column sized %lu",
                        (long unsigned)len, (long unsigned)(sizeof(char) * (ivar->sqllen)));
                do_error(sth, 2, err);
                retval = FALSE;
                break;
            }

            if (!(ivar->sqldata))
                Newxz(ivar->sqldata, ivar->sqllen + sizeof(short), char);

            *((short *)ivar->sqldata) = len;
            Copy(string, ivar->sqldata + sizeof(short), len, char);
            break;
        }
        /**********************************************************************/
        case SQL_TEXT:
            DBI_TRACE_imp_xxh(imp_sth, 1, (DBIc_LOGPIO(imp_sth), "ib_fill_isqlda: SQL_TEXT\n"));
        {
            char *string;
            STRLEN len;

            string = SvPV(value, len);

            if (len > ivar->sqllen) {
                char err[ERRBUFSIZE];
                snprintf(err, sizeof(err), "String truncation (SQL_TEXT): attempted to bind %lu octets to column sized %lu",
                        (long unsigned)len, (long unsigned)(sizeof(char) * (ivar->sqllen)));
                do_error(sth, 2, err);
                retval = FALSE;
                break;
            }

            if (!(ivar->sqldata))
                Newxc(ivar->sqldata, ivar->sqllen, char, ISC_SCHAR);

            /* Pad the entire field with blanks */
            PoisonWith(ivar->sqldata, ivar->sqllen, char, ' ');
            Copy(string, ivar->sqldata, len, char);
            break;
        }

        /**********************************************************************/
        case SQL_SHORT:
        case SQL_LONG:
             DBI_TRACE_imp_xxh(imp_sth, 1, (DBIc_LOGPIO(imp_sth), "ib_fill_isqlda: SQL_SHORT/SQL_LONG\n"));

        {
            char format[64];
            long p, q, r, result;
            char *svalue;

            /* we need a bit of mem */
            if (!(ivar->sqldata)) {
                Newxc(ivar->sqldata,
                      (dtype == SQL_SHORT ? sizeof(short) : sizeof(long)),
                      char,
                      ISC_SCHAR);
            }

            /* See case SQL_INT64 for commentary. */

            p = q = r = (long) 0;
            svalue = (char *)SvPV(value, len);

            /* with decimals? */
            if (-ivar->sqlscale)
            {
                /* numeric(?,?) */
                int  scale = (int) (pow(10.0, (double) -ivar->sqlscale));
                int  dscale;
                char *tmp;
                char *neg;

                snprintf(format, sizeof(format), "%%ld.%%%dld%%1ld", -ivar->sqlscale);

                /* negative -0.x hack */
                neg = strchr(svalue, '-');
                if (neg)
                {
                    svalue = neg + 1;
                    len = strlen(svalue);
                }

                if (!sscanf(svalue, format, &p, &q, &r))
                {
                    /* here we handle values such as .78 passed as string */
                    snprintf(format, sizeof(format), ".%%%dld%%1ld", -ivar->sqlscale);
                    if (!sscanf(svalue, format, &q, &r) && DBIc_WARN(imp_sth))
                        warn("problem parsing SQL_LONG type");
                }

                /* Round up if r is 5 or greater */
                if (r >= 5)
                {
                    q++;            /* round q up by one */
                    p += q / scale; /* round p up by one if q overflows */
                    q %= scale;     /* modulus if q overflows */
                }

                /* decimal scaling */
                tmp    = strchr(svalue, '.');
                dscale = (tmp)? -ivar->sqlscale - (len - (int) (tmp - svalue)) + 1: 0;
                if (dscale < 0) dscale = 0;

                /* final result */
                result = (long) (p * scale + q * (int) (pow(10.0, (double) dscale))) * (neg? -1: 1);
            }
            /******************************************************************/
            else
            {
                /* numeric(?,0): scan for one decimal and do rounding*/

                snprintf(format, sizeof(format), "%%ld.%%1ld");

                if (!sscanf(svalue, format, &p, &r))
                {
                    snprintf(format, sizeof(format), ".%%1ld");
                    if (!sscanf(svalue, format, &r) && DBIc_WARN(imp_sth))
                        warn("problem parsing SQL_LONG type");
                }

                /* rounding */
                if (r >= 5)
                {
                    if (p < 0) p--; else p++;
                }

                /* the final result */
                result = (long) p;
            }

            /* result in short or long? */
            if (dtype == SQL_SHORT)
                *(ISC_SHORT *) (ivar->sqldata) = (ISC_SHORT) result;
            else
                *(ISC_LONG *) (ivar->sqldata) = (ISC_LONG) result;

            break;
        }

        /**********************************************************************/
#ifdef SQL_BOOLEAN
        case SQL_BOOLEAN:
            DBI_TRACE_imp_xxh(imp_sth, 1, (DBIc_LOGPIO(imp_sth), "ib_fill_isqlda: SQL_BOOLEAN\n"));

        {
            if (!(ivar->sqldata))
                Newxc(ivar->sqldata, 1, FB_BOOLEAN, ISC_SCHAR);

            bool v = SvTRUE_NN(value);
            *(FB_BOOLEAN *) (ivar->sqldata) = (v ? FB_TRUE : FB_FALSE);

            break;
        }
#endif

        /**********************************************************************/
#ifdef SQL_INT64
        case SQL_INT64:
            DBI_TRACE_imp_xxh(imp_sth, 1, (DBIc_LOGPIO(imp_sth), "ib_fill_isqlda: SQL_INT64\n"));

        {
            char     *svalue;
            char     format[64];
            ISC_INT64 p, q, r;

            if (!(ivar->sqldata))
                Newxc(ivar->sqldata, 1, ISC_INT64, ISC_SCHAR);

            /*
             * Here I handle both whole and scaled numerics.
             * The trick is to avoid converting the Perl scalar
             * to an IEEE floating value, because this would
             * introduce exactness errors in the conversion from
             * base-10 to base-2.
             *
             * I create a pattern for scanf() to read the whole
             * number portion (p), then a number of digits for
             * the scale (q), then one more digit (r) for the
             * round-up threshold.
             *
             * Note that sprintf replaces %% with a single %.
             * See the man page for sscanf() for more details
             * about how it interprets %Ld, %1Ld, etc.
             */

/*
 * Define INT64 sscanf formats for various platforms
 * using #defines eases the adding of a new platform (compiler/library)
 */

#if defined(_MSC_VER)        /* Microsoft C compiler/library */
#  define S_INT64_FULL        "%%I64d.%%%dI64d%%1I64d"
#  define S_INT64_NOSCALE     "%%I64d.%%1I64d"
#  define S_INT64_DEC_FULL    ".%%%dI64d%%1I64d"
#  define S_INT64_DEC_NOSCALE ".%%1I64d"
#elif defined (__FreeBSD__)  /* FreeBSD */
#  define S_INT64_FULL        "%%qd.%%%dqd%%1qd"
#  define S_INT64_NOSCALE     "%%qd.%%1qd"
#  define S_INT64_DEC_FULL    ".%%%dqd%%1qd"
#  define S_INT64_DEC_NOSCALE ".%%1qd"
#else                        /* others: linux, various unices */
#  define S_INT64_FULL        "%%lld.%%%dlld%%1lld"
#  define S_INT64_NOSCALE     "%%lld.%%1lld"
#  define S_INT64_DEC_FULL    ".%%%dlld%%1lld"
#  define S_INT64_DEC_NOSCALE ".%%1lld"
#endif

            p = q = r = (ISC_INT64) 0;
            svalue = (char *)SvPV(value, len);

            /* with decimals? */
            if (-ivar->sqlscale)
            {
                /* numeric(?,?) */
                int  scale = (int) (pow(10.0, (double) -ivar->sqlscale));
                int  dscale;
                char *tmp;
                char *neg;

                snprintf(format, sizeof(format), S_INT64_FULL, -ivar->sqlscale);

                /* negative -0.x hack */
                neg = strchr(svalue, '-');
                if (neg)
                {
                    svalue = neg + 1;
                    len = strlen(svalue);
                }

                if (!sscanf(svalue, format, &p, &q, &r))
                {
                    /* here we handle values such as .78 passed as string */
                    snprintf(format, sizeof(format), S_INT64_DEC_FULL, -ivar->sqlscale);
                    if (!sscanf(svalue, format, &q, &r) && DBIc_WARN(imp_sth))
                        warn("problem parsing SQL_INT64 type");
                }

                /* Round up if r is 5 or greater */
                if (r >= 5)
                {
                    q++;            /* round q up by one */
                    p += q / scale; /* round p up by one if q overflows */
                    q %= scale;     /* modulus if q overflows */
                }

                /* decimal scaling */
                tmp    = strchr(svalue, '.');
                dscale = (tmp)? -ivar->sqlscale - (len - (int) (tmp - svalue)) + 1: 0;
                if (dscale < 0) dscale = 0;

                /* final result */
                *(ISC_INT64 *) (ivar->sqldata) = (ISC_INT64) (p * scale + q * (int) (pow(10.0, (double) dscale))) * (neg? -1: 1);
            }
            /******************************************************************/
            else
            {
                /* numeric(?,0): scan for one decimal and do rounding*/

                snprintf(format, sizeof(format), S_INT64_NOSCALE);

                if (!sscanf(svalue, format, &p, &r))
                {
                    snprintf(format, sizeof(format), S_INT64_DEC_NOSCALE);
                    if (!sscanf(svalue, format, &r) && DBIc_WARN(imp_sth))
                        warn("problem parsing SQL_INT64 type");
                }

                /* rounding */
                if (r >= 5)
                {
                    if (p < 0) p--; else p++;
                }

                /* the final result */
                *(ISC_INT64 *) (ivar->sqldata) = (ISC_INT64) p;
            }

            break;
        }
#endif

        /**********************************************************************/
        case SQL_FLOAT:
            DBI_TRACE_imp_xxh(imp_sth, 1, (DBIc_LOGPIO(imp_sth), "ib_fill_isqlda: SQL_FLOAT\n"));

            if (!(ivar->sqldata))
                Newxc(ivar->sqldata, 1, float, ISC_SCHAR);
            *(float *) (ivar->sqldata) = (float) SvNV(value);

            break;

        /**********************************************************************/
        case SQL_DOUBLE:
            DBI_TRACE_imp_xxh(imp_sth, 1, (DBIc_LOGPIO(imp_sth), "ib_fill_isqlda: SQL_DOUBLE\n"));

            if (!(ivar->sqldata))
                Newxc(ivar->sqldata, 1, double, ISC_SCHAR);

            *(double *) (ivar->sqldata) = SvNV(value);

            break;

        /**********************************************************************/
        case SQL_TIMESTAMP:
        case SQL_TYPE_TIME:
        case SQL_TYPE_DATE:
            if (SvPOK(value) || SvTYPE(value) == SVt_PVMG)
            {
                /*
                 * Coerce the date literal into a CHAR string, so as
                 * to allow Firebird's internal date-string parsing
                 * to interpret the date.
                 */
                char *datestring = SvPV(value, len);

                ivar->sqltype = SQL_TEXT | (ivar->sqltype & 1);

                /* prevent overflow */
                if (len > 100) {
                    do_error(sth, 2, "DATE input parameter too long, but will try...\n");
                    len = 100;
                }

                ivar->sqlsubtype = 0;   /* character set NONE */
                ivar->sqllen = len;
                /*
                 * I should not allocate based on len, I should allocate
                 * a fixed length based on the max date/time string.
                 * For now let's just call it 100.  Okay, 101.
                 */
                if (!(ivar->sqldata))
                    Newx(ivar->sqldata, 101, ISC_SCHAR);
                Copy(datestring, ivar->sqldata, len, ISC_SCHAR);
                ivar->sqldata[len] = '\0';
            }
            else if (SvROK(value))
            {
                struct tm times;               /* unix time struct    */
                AV *list = (AV *) SvRV(value); /* AV with time items  */
                SV **svp = AvARRAY(list);      /* AV as a C array     */
                int items = av_len(list) + 1;  /* item count in array */

                /* check if we have enough items in the list */
                if (items < 5) /* we ignore wday, yday, isdst */
                {
                    do_error(sth, 2, "Cannot bind date/time value. Not enough"
                                     "items in localtime() style array");
                    retval = FALSE;
                    break;
                }

                /* fill in struct tm fields */
                times.tm_sec  = SvIV(svp[0]);
                times.tm_min  = SvIV(svp[1]);
                times.tm_hour = SvIV(svp[2]);
                times.tm_mday = SvIV(svp[3]);
                times.tm_mon  = SvIV(svp[4]);
                times.tm_year = SvIV(svp[5]);

                /* free ivar->sqldata (prior call wasn't necessary an localtimes
                 * style list) */
                if (ivar->sqldata)
                    Safefree(ivar->sqldata);

                /* encode for firebird/interbase, store value*/
                switch (dtype)
                {
                    case SQL_TIMESTAMP:
                    {
                        ISC_TIMESTAMP timestamp;
                        isc_encode_timestamp(&times, &timestamp);

                        Newxc(ivar->sqldata, 1, ISC_TIMESTAMP, ISC_SCHAR);

                        if (items >= 10)
                            TIMESTAMP_ADD_FPSECS(&timestamp, SvIV(svp[9]));

                        *(ISC_TIMESTAMP *) ivar->sqldata = timestamp;

                        break;
                    }

                    case SQL_TYPE_TIME:
                    {
                        ISC_TIME sql_time;
                        isc_encode_sql_time(&times, &sql_time);

                        Newxc(ivar->sqldata, 1, ISC_TIME, ISC_SCHAR);

                        if (items >= 10)
                            TIME_ADD_FPSECS(&sql_time, SvIV(svp[9]));

                        *(ISC_TIME *) ivar->sqldata = sql_time;

                        break;
                    }

                    case SQL_TYPE_DATE:
                    {
                        ISC_DATE sql_date;
                        isc_encode_sql_date(&times, &sql_date);

                        Newxc(ivar->sqldata, 1, ISC_DATE, ISC_SCHAR);
                        *(ISC_DATE *) ivar->sqldata = sql_date;

                        break;
                    }
                }
            }
            break;


        /**********************************************************************/
        /*
         * Firebird 4.0+: TIMESTAMP WITH TIME ZONE and TIME WITH TIME ZONE
         *
         * Binding is done by converting the column type to SQL_TEXT and
         * letting Firebird's server-side parser interpret the string literal.
         * Accepted string formats (examples):
         *   TIMESTAMP: '2020-02-03 20:00:00.0000 America/New_York'
         *              '2020-02-03 20:00:00.0000 -05:00'
         *   TIME:      '20:00:00.0000 America/New_York'
         *              '20:00:00.0000 -05:00'
         */
        case SQL_TIMESTAMP_TZ:
        case SQL_TIMESTAMP_TZ_EX:
        case SQL_TIME_TZ:
        case SQL_TIME_TZ_EX:
            DBI_TRACE_imp_xxh(imp_sth, 1, (DBIc_LOGPIO(imp_sth),
                "ib_fill_isqlda: SQL_TIMESTAMP_TZ/SQL_TIME_TZ\n"));

            if (SvPOK(value) || SvTYPE(value) == SVt_PVMG)
            {
                /*
                 * Coerce to CHAR string, letting Firebird parse the
                 * timezone literal (e.g. "2020-02-03 20:00:00 -05:00").
                 */
                char *datestring = SvPV(value, len);

                ivar->sqltype = SQL_TEXT | (ivar->sqltype & 1);

                /* prevent overflow: TZ strings can be longer than plain timestamps */
                if (len > MAX_DATETIME_CHAR_LEN) {
                    do_error(sth, 2, "TIMESTAMP/TIME WITH TIME ZONE input too long\n");
                    retval = FALSE;
                    break;
                }

                ivar->sqlsubtype = 0;   /* character set NONE */
                ivar->sqllen = len;
                if (!(ivar->sqldata))
                    Newx(ivar->sqldata, MAX_DATETIME_CHAR_LEN + 1, ISC_SCHAR);
                Copy(datestring, ivar->sqldata, len, ISC_SCHAR);
                ivar->sqldata[len] = '\0';
            }
            else
            {
                do_error(sth, 2,
                    "TIMESTAMP/TIME WITH TIME ZONE binding requires a string value "
                    "(e.g. '2020-02-03 20:00:00.0000 -05:00' or "
                    "'2020-02-03 20:00:00.0000 America/New_York')");
                retval = FALSE;
            }
            break;


        /**********************************************************************/
        case SQL_BLOB:
            DBI_TRACE_imp_xxh(imp_sth, 1, (DBIc_LOGPIO(imp_sth), "ib_fill_isqlda: SQL_BLOB\n"));

            /* SELECT's can't have a blob as in_sqlda. */
            if ((imp_sth->type == isc_info_sql_stmt_select) ||
                (imp_sth->type == isc_info_sql_stmt_select_for_upd))
            {
                do_error(sth, 2, "BLOB as an input param for SELECT is not allowed.\n");
                retval = FALSE;
                break;
            }
            else if (sv_isobject(value) && sv_derived_from(value, FB_BLOB_CLASS))
                /* a streamed BLOB: bind its id */
                retval = ib_blob_bind(sth, imp_sth, ivar, value);
            else
                /* we have an extra function for this */
                retval = ib_blob_write(sth, imp_sth, ivar, value);

            break;

        /**********************************************************************/
        case SQL_ARRAY:
            DBI_TRACE_imp_xxh(imp_sth, 1, (DBIc_LOGPIO(imp_sth), "ib_fill_isqlda: SQL_ARRAY\n"));
            retval = ib_array_write(sth, imp_sth, ivar, i, value);
            break;

        default:
            break;
    }


    DBI_TRACE_imp_xxh(imp_sth, 3, (DBIc_LOGPIO(imp_sth), "exiting ib_fill_isqlda: %d\n", retval));

    return retval;
}


int dbd_bind_ph(SV *sth, imp_sth_t *imp_sth, SV *param, SV *value,
                IV sql_type, SV *attribs, int is_inout, IV maxlen)
{
    DBI_TRACE_imp_xxh(imp_sth, 2, (DBIc_LOGPIO(imp_sth), "dbd_bind_ph\n"));

    if (SvTYPE(value) > SVt_PVLV)
        croak("Can't bind a non-scalar value (%s)", neatsvpv(value,0));

    /* is_inout for stored procedure is not implemented yet */
    if (is_inout)
        croak("Can't bind ``lvalue'' mode.");

    if (!imp_sth || !imp_sth->in_sqlda)
    {
        do_error(sth, 2, STH_GONE_MSG);
        return FALSE;
    }

    /* param is the number of parameter: 1, 2, 3, or ... */
    if ((int)SvIV(param) > imp_sth->in_sqlda->sqld)
        return TRUE;

    DBI_TRACE_imp_xxh(imp_sth, 3, (DBIc_LOGPIO(imp_sth), "Binding parameter: %d\n", (int)SvIV(param)));

    return ib_fill_isqlda(sth, imp_sth, param, value, sql_type);
}


int ib_start_transaction(SV *h, imp_dbh_t *imp_dbh)
{
    ISC_STATUS status[ISC_STATUS_LENGTH];

    if (imp_dbh->tr)
    {
        DBI_TRACE_imp_xxh(imp_dbh, 3, (DBIc_LOGPIO(imp_dbh), "ib_start_transaction: trans handle already started.\n"));
        return TRUE;
    }

    /* MUST initialized to 0, before it is used */
    imp_dbh->tr = 0L;

    isc_start_transaction(status, &(imp_dbh->tr), 1, &(imp_dbh->db),
                          imp_dbh->tpb_length, imp_dbh->tpb_buffer);

    if (ib_error_check(h, status))
        return FALSE;

    /* a new transaction: BLOB handles of the old one are gone */
    imp_dbh->tr_serial++;
    imp_dbh->open_blobs = 0;

    DBI_TRACE_imp_xxh(imp_dbh, 3, (DBIc_LOGPIO(imp_dbh), "ib_start_transaction: transaction started.\n"));

    return TRUE;
}


int ib_commit_transaction(SV *h, imp_dbh_t *imp_dbh)
{
    ISC_STATUS status[ISC_STATUS_LENGTH];

    DBI_TRACE_imp_xxh(imp_dbh, 4, (DBIc_LOGPIO(imp_dbh), 
        "ib_commit_transaction: DBIcf_AutoCommit = %lu, imp_dbh->sth_ddl = %u\n",
        (long unsigned)DBIc_has(imp_dbh, DBIcf_AutoCommit), imp_dbh->sth_ddl));

    if (!imp_dbh->tr)
    {
        DBI_TRACE_imp_xxh(imp_dbh, 3, (DBIc_LOGPIO(imp_dbh), 
            "ib_commit_transaction: transaction already NULL.\n"));
        /* In case we switched to use different TPB before we actually use */
        /* This transaction handle                                         */
        imp_dbh->sth_ddl = 0;

        return TRUE;
    }

    /* do commit */
    if ((imp_dbh->sth_ddl == 0) && (imp_dbh->soft_commit))
    {
        DBI_TRACE_imp_xxh(imp_dbh, 2, (DBIc_LOGPIO(imp_dbh), "try isc_commit_retaining\n"));

        /* commit but don't close transaction */
        isc_commit_retaining(status, &(imp_dbh->tr));

        if (ib_error_check(h, status))
            return FALSE;
    }
    else
    {
        /* close all open statement handles */
        /* if ((imp_dbh->sth_ddl > 0) || !(DBIc_has(imp_dbh, DBIcf_AutoCommit))) */
        /* remark: only necessary when we have DDL statement(s) */
        if (imp_dbh->sth_ddl > 0)
        {
            while (imp_dbh->first_sth != NULL)
            {
                /* finish and destroy sth */
                dbd_st_finish_internal((SV*)DBIc_MY_H(imp_dbh->first_sth), imp_dbh->first_sth, FALSE);
                dbd_st_destroy(NULL, imp_dbh->first_sth);
            }

            imp_dbh->sth_ddl = 0;
        }

        DBI_TRACE_imp_xxh(imp_dbh, 2, (DBIc_LOGPIO(imp_dbh), "try isc_commit_transaction\n"));


        /* commit and close transaction (sets handle to NULL) */
        isc_commit_transaction(status, &(imp_dbh->tr));

        if (ib_error_check(h, status))
            return FALSE;

        imp_dbh->tr = 0L;
    }

    DBI_TRACE_imp_xxh(imp_dbh, 2, (DBIc_LOGPIO(imp_dbh), "ib_commit_transaction succeed.\n"));

    return TRUE;
}

int ib_rollback_transaction(SV *h, imp_dbh_t *imp_dbh)
{
    ISC_STATUS status[ISC_STATUS_LENGTH];

    DBI_TRACE_imp_xxh(imp_dbh, 2, (DBIc_LOGPIO(imp_dbh), "ib_rollback_transaction\n"));


    if (!imp_dbh->tr)
    {
        DBI_TRACE_imp_xxh(imp_dbh, 3, (DBIc_LOGPIO(imp_dbh), "ib_rollback_transaction: transaction already NULL.\n"));

        imp_dbh->sth_ddl = 0;

        return TRUE;
    }

/* no isc_rollback_retaining in IB prior to 6 */
    if ((imp_dbh->sth_ddl == 0) && (imp_dbh->soft_commit))
    {
        DBI_TRACE_imp_xxh(imp_dbh, 2, (DBIc_LOGPIO(imp_dbh), "try isc_rollback_retaining\n"));

        /* rollback but don't close transaction */
        isc_rollback_retaining(status, &(imp_dbh->tr));

        if (ib_error_check(h, status))
            return FALSE;
    }
    else
    {
        /* after DDL: drop all statement handles, as the commit does */
        if (imp_dbh->sth_ddl > 0)
        {
            while (imp_dbh->first_sth != NULL)
            {
                /* finish and destroy sth */
                dbd_st_finish_internal((SV*)DBIc_MY_H(imp_dbh->first_sth), imp_dbh->first_sth, FALSE);
                dbd_st_destroy(NULL, imp_dbh->first_sth);
            }

            imp_dbh->sth_ddl = 0;
        }
        else
        {
            /* close the open cursors; the statements stay prepared and can
             * be executed again in the next transaction (RT#55244) */
            imp_sth_t *s;
            for (s = imp_dbh->first_sth; s != NULL; s = s->next_sth)
                if (DBIc_ACTIVE(s))
                    dbd_st_finish_internal((SV*)DBIc_MY_H(s), s, FALSE);
        }

        DBI_TRACE_imp_xxh(imp_dbh, 2, (DBIc_LOGPIO(imp_dbh), "try isc_rollback_transaction\n"));


        /* rollback and close transaction (sets handle to NULL) */
        isc_rollback_transaction(status, &(imp_dbh->tr));

        if (ib_error_check(h, status))
            return FALSE;

        imp_dbh->tr = 0L;
    }

    DBI_TRACE_imp_xxh(imp_dbh, 2, (DBIc_LOGPIO(imp_dbh), "ib_rollback_transaction succeed\n"));

    return TRUE;
}


int dbd_st_blob_read(SV *sth, imp_sth_t *imp_sth, int field,
    long offset, long len, SV *destrv, long destoffset)
{
    return FALSE;
}


int dbd_st_rows(SV* sth, imp_sth_t* imp_sth)
{
    /* spot common mistake of checking $h->rows just after ->execut
        if (imp_sth->affected < 0
        && DBIc_WARN(imp_sth)
        ) {
        warn("$h->rows count is incomplete before all rows fetched.\n");
        }
    */
    return imp_sth->affected;
}

long ib_rows(SV *xxh, isc_stmt_handle *h_stmt, char count_type)
{
    ISC_STATUS status[ISC_STATUS_LENGTH];
    short l;
    char count_is;
    char count_info[1], count_buffer[33];
    char *p;
    long row_count = -1;

    count_info[0] = isc_info_sql_records;
    if (isc_dsql_sql_info(status, h_stmt,
                      sizeof(count_info), count_info,
                      sizeof(count_buffer), count_buffer))
    {
        if (ib_error_check(xxh, status))
            return -2;      /* error */
    }
    for (p = count_buffer + 3; *p != isc_info_end;) {
        count_is = *p++;
        l = (short) isc_vax_integer(p, 2);
        p += 2;
        row_count = (long) isc_vax_integer(p, l);
        p += l;
        if (count_is == count_type)
            break;
    }
    return row_count;
}

/* rows inserted + updated + deleted by a statement (a MERGE does all
   three); -1 if the server does not say, -2 on error */
long ib_rows_dml(SV *xxh, isc_stmt_handle *h_stmt)
{
    ISC_STATUS status[ISC_STATUS_LENGTH];
    char info[] = { isc_info_sql_records };
    char buf[64], *p, *end = buf + sizeof(buf);
    long total = -1;

    isc_dsql_sql_info(status, h_stmt, sizeof(info), info, sizeof(buf), buf);
    if (ib_error_check(xxh, status))
        return -2;

    if (buf[0] != isc_info_sql_records)
        return -1;

    /* isc_info_sql_records, length (2), then the counts */
    for (p = buf + 3; p + 3 <= end && *p != isc_info_end; )
    {
        char  item = *p++;
        short len  = (short) isc_vax_integer(p, 2);

        p += 2;
        if (len < 0 || p + len > end)
            break;
        if (item == isc_info_req_insert_count
            || item == isc_info_req_update_count
            || item == isc_info_req_delete_count)
            total = (total < 0 ? 0 : total) + (long) isc_vax_integer(p, len);
        p += len;
    }
    return total;
}

/* how many bytes per character in this charset?
   information is retrieved from RDB$CHARACTER_SETS the first time it is
   needed and is cached for later
   */
unsigned get_charset_bytes_per_char(const ISC_SHORT subtype, SV *sth)
{
    unsigned char *p;
    D_imp_sth(sth);
    D_imp_dbh_from_sth;

    //warn("Q: How many bytes/char in CS %d?", subtype & 0xff);

    if ( (p = imp_dbh->charset_bytes_per_char) == NULL ) {
        XSQLDA *out = NULL;
        XSQLVAR *var;
        isc_stmt_handle stmt = 0;
        ISC_STATUS status[ISC_STATUS_LENGTH];
        char sql[] = "SELECT RDB$CHARACTER_SET_ID, RDB$BYTES_PER_CHARACTER FROM RDB$CHARACTER_SETS";
        int fetch_stat;
        unsigned i;

        Newxz( imp_dbh->charset_bytes_per_char, 256, unsigned char );
        p = imp_dbh->charset_bytes_per_char;

        IB_alloc_sqlda(out, 2);
        if (out == NULL)
        {
            do_error(sth, 2, "Failed to allocate out sqlda");
            goto cleanup;
        }
        isc_dsql_alloc_statement2(status, &(imp_dbh->db), &stmt);
        if (ib_error_check(sth, status))
            goto cleanup;

        isc_dsql_prepare(status, &(imp_dbh->tr), &stmt, 0, sql,
                         imp_dbh->sqldialect, out);
        if (ib_error_check(sth, status))
            goto cleanup;
        isc_dsql_describe(status, &stmt, SQLDA_OK_VERSION, out);
        if (ib_error_check(sth, status))
            goto cleanup;
        for (i=0, var = out->sqlvar; i < out->sqld; i++, var++)
        {
            unsigned dtype = (var->sqltype & ~1);
            switch(dtype)
            {
                case SQL_SHORT:
                    Newxc(var->sqldata, 1, ISC_SHORT, void);
                    break;
                default:
                    do_error(sth, 2, "Unexpected datatype");
                    goto cleanup;
                    break;
            }
            if (var->sqltype & 1)
            {
                /* allocate variable to hold NULL status */
                Newx(var->sqlind, 1, ISC_SHORT);
            }
        }

        isc_dsql_execute(status, &(imp_dbh->tr), &stmt, 1, NULL);
        if (ib_error_check(sth, status))
            goto cleanup;

        while ((fetch_stat =
                    isc_dsql_fetch(status, &stmt, 1, out)) == 0)
        {
            unsigned char cs_id = (unsigned char) *(ISC_SHORT *)(out->sqlvar[0].sqldata);
            unsigned char bpc = (unsigned char) *(ISC_SHORT *)(out->sqlvar[1].sqldata);
            p[cs_id] = bpc;
            //warn("CS %d has %d bytes/char", cs_id, bpc);
        }
cleanup:
        isc_dsql_free_statement(status, &stmt, DSQL_drop);

        Safefree(out->sqlvar[0].sqldata);
        Safefree(out->sqlvar[0].sqlind);
        Safefree(out->sqlvar[1].sqldata);
        Safefree(out->sqlvar[1].sqlind);
        Safefree(out);
    }

    //warn("A: %d", p[subtype & 0xff]);
    return p[ subtype & 0xff ];
}

/* end */
