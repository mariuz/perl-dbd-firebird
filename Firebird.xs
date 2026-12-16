/*

   Copyright (c) 2011  Stefan Suciu <stefbv70@gmail.com>
   Copyright (c) 2011, 2025  Damyan Ivanov <dmn@debian.org>
   Copyright (c) 1999-2008  Edwin Pratomo
   Portions Copyright (c) 2001-2005  Daniel Ritz

   You may distribute under the terms of either the GNU General Public
   License or the Artistic License, as specified in the Perl README file.

*/
/* vim: set noai ts=4 et sw=4: */

#include "Firebird.h"

DBISTATE_DECLARE;

/*
 * Cancel the operation running on the connection, from a signal handler or
 * another thread: the running call fails with isc_cancelled. Needs a Firebird
 * 2.5 or later client and server. h is the handle that reports errors.
 */
static int _fb_cancel(SV *h, imp_dbh_t *imp_dbh)
{
#if defined(FB_API_VER) && FB_API_VER >= 25
    ISC_STATUS status[ISC_STATUS_LENGTH];

    if (!imp_dbh->db)
        return 0;

    fb_cancel_operation(status, &(imp_dbh->db), fb_cancel_raise);

    /* nothing running: not an error, but nothing was cancelled either */
    if (status[0] == 1 && status[1] == isc_nothing_to_cancel)
        return 0;

    return ib_error_check(h, status) ? 0 : 1;
#else
    do_error(h, 1, "cancel needs a Firebird 2.5 or later client library");
    return 0;
#endif
}

/*
 * Helpers for the info calls (fb_database_info, fb_tx_info,
 * fb_statement_info).
 */

/* little-endian integer of 1..8 bytes, as info replies encode them */
static SV *_fb_info_int(const char *p, int len)
{
    ISC_INT64 v = 0;
    int i;

    if (len <= 0)
        return newSViv(0);
    if (len > 8)
        len = 8;
    for (i = len - 1; i >= 0; i--)
        v = (v << 8) | (unsigned char) p[i];
    /* sign-extend */
    if (len < 8 && ((unsigned char) p[len - 1] & 0x80))
        v -= ((ISC_INT64) 1) << (8 * len);
#if IVSIZE >= 8
    return newSViv((IV) v);
#else
    if (v >= IV_MIN && v <= IV_MAX)
        return newSViv((IV) v);
    return newSVnv((NV) v);
#endif
}

/* an ISC_TIMESTAMP (UTC) from an info reply as "YYYY-MM-DD HH:MM:SS.NNNN +00:00" */
static SV *_fb_info_utc_timestamp(const char *p)
{
    ISC_TIMESTAMP ts;
    struct tm times;
    char buf[64];

    ts.timestamp_date = isc_vax_integer((ISC_SCHAR *) p, 4);
    ts.timestamp_time = isc_vax_integer((ISC_SCHAR *) p + 4, 4);
    Zero(&times, 1, struct tm);
    isc_decode_timestamp(&ts, &times);
    snprintf(buf, sizeof(buf), "%04d-%02d-%02d %02d:%02d:%02d.%04ld +00:00",
             times.tm_year + 1900, times.tm_mon + 1, times.tm_mday,
             times.tm_hour, times.tm_min, times.tm_sec,
             (long) (ts.timestamp_time % 10000));
    return newSVpv(buf, 0);
}

/*
 * Database info items from Firebird 2.0 onwards. They are given as numbers:
 * newer client headers declare them in an enum, so #ifdef cannot test for
 * them, and a server that does not know an item answers isc_info_error for
 * it, which fb_database_info skips.
 */
enum {
    FB_DBI_INT,         /* integer */
    FB_DBI_STR,         /* string of the item's length */
    FB_DBI_UTC_TS,      /* ISC_TIMESTAMP in UTC (+ time zone id, ignored) */
    FB_DBI_CONN_FLAGS,  /* { compressed, encrypted } */
    FB_DBI_CRYPT_STATE, /* { encrypted, process } */
    FB_DBI_REPLICA      /* none / read_only / read_write */
};

typedef struct {
    const char    *name;
    unsigned char  code;
    int            type;
} fb_db_info_item;

static const fb_db_info_item fb_db_info_items[] = {
    { "db_size_in_pages",       64, FB_DBI_INT },
    { "oldest_transaction",    104, FB_DBI_INT },
    { "oldest_active",         105, FB_DBI_INT },
    { "oldest_snapshot",       106, FB_DBI_INT },
    { "next_transaction",      107, FB_DBI_INT },
    { "pages_used",            124, FB_DBI_INT },   /* FB 3.0 */
    { "pages_free",            125, FB_DBI_INT },
    { "ses_idle_timeout_db",   129, FB_DBI_INT },   /* FB 4.0 */
    { "ses_idle_timeout_att",  130, FB_DBI_INT },
    { "ses_idle_timeout_run",  131, FB_DBI_INT },
    { "conn_flags",            132, FB_DBI_CONN_FLAGS },
    { "crypt_state",           134, FB_DBI_CRYPT_STATE },
    { "statement_timeout_db",  135, FB_DBI_INT },
    { "statement_timeout_att", 136, FB_DBI_INT },
    { "protocol_version",      137, FB_DBI_INT },
    { "crypt_plugin",          138, FB_DBI_STR },
    { "creation_timestamp_tz", 139, FB_DBI_UTC_TS },
    { "wire_crypt",            140, FB_DBI_STR },
    { "next_attachment",       142, FB_DBI_INT },
    { "next_statement",        143, FB_DBI_INT },
    { "db_guid",               144, FB_DBI_STR },
    { "replica_mode",          146, FB_DBI_REPLICA },
    { "username",              147, FB_DBI_STR },
    { "sqlrole",               148, FB_DBI_STR },
    { "parallel_workers",      149, FB_DBI_INT },   /* FB 5.0 */
    { "wire_out_packets",      150, FB_DBI_INT },
    { "wire_in_packets",       151, FB_DBI_INT },
    { "wire_out_bytes",        152, FB_DBI_INT },
    { "wire_in_bytes",         153, FB_DBI_INT },
    { "wire_snd_packets",      154, FB_DBI_INT },
    { "wire_rcv_packets",      155, FB_DBI_INT },
    { "wire_snd_bytes",        156, FB_DBI_INT },
    { "wire_rcv_bytes",        157, FB_DBI_INT },
    { "wire_roundtrips",       158, FB_DBI_INT },
    { "max_blob_cache_size",   159, FB_DBI_INT },
    { "max_inline_blob_size",  160, FB_DBI_INT },
    { NULL, 0, 0 }
};

static const fb_db_info_item *_fb_db_info_by_name(const char *name)
{
    const fb_db_info_item *it;
    for (it = fb_db_info_items; it->name; it++)
        if (strEQ(it->name, name))
            return it;
    return NULL;
}

static const fb_db_info_item *_fb_db_info_by_code(unsigned char code)
{
    const fb_db_info_item *it;
    for (it = fb_db_info_items; it->name; it++)
        if (it->code == code)
            return it;
    return NULL;
}

static SV *_fb_db_info_value(const fb_db_info_item *it, const char *p, int len)
{
    switch (it->type)
    {
        case FB_DBI_STR:
            return newSVpvn(p, len);
        case FB_DBI_UTC_TS:
            return len >= 8 ? _fb_info_utc_timestamp(p) : newSV(0);
        case FB_DBI_CONN_FLAGS:
        case FB_DBI_CRYPT_STATE:
        {
            HV *hv = newHV();
            IV flags = len > 0 ? (IV) isc_vax_integer((ISC_SCHAR *) p, (short) (len > 4 ? 4 : len)) : 0;
            if (it->type == FB_DBI_CONN_FLAGS) {
                (void)hv_store(hv, "compressed", 10, newSViv((flags & 0x01) ? 1 : 0), 0);
                (void)hv_store(hv, "encrypted",   9, newSViv((flags & 0x02) ? 1 : 0), 0);
            } else {
                (void)hv_store(hv, "encrypted",   9, newSViv((flags & 0x01) ? 1 : 0), 0);
                (void)hv_store(hv, "process",     7, newSViv((flags & 0x02) ? 1 : 0), 0);
            }
            return newRV_noinc((SV *) hv);
        }
        case FB_DBI_REPLICA:
        {
            IV mode = len > 0 ? (IV) isc_vax_integer((ISC_SCHAR *) p, (short) (len > 4 ? 4 : len)) : 0;
            return newSVpv(mode == 1 ? "read_only" : mode == 2 ? "read_write" : "none", 0);
        }
        default:
            return _fb_info_int(p, len);
    }
}

/*
 * Walk an info reply: returns 1 if it is complete, 0 if the server
 * truncated it (the buffer was too small).
 */
static int _fb_info_complete(const char *buf, int buflen)
{
    const char *p = buf, *end = buf + buflen;

    while (p < end)
    {
        unsigned char item = (unsigned char) *p++;
        int len;

        if (item == isc_info_end)
            return 1;
        if (item == isc_info_truncated)
            return 0;
        if (p + 2 > end)
            return 0;
        len = (int) isc_vax_integer((ISC_SCHAR *) p, 2);
        p += 2 + len;
    }
    return 0;
}

#ifndef isc_info_sql_explain_plan
#define isc_info_sql_explain_plan 26
#endif

/*
 * isc_dsql_sql_info for one item; returns a newly allocated buffer with the
 * item's value (Safefree it) and its length, or NULL if the server does not
 * know the item. Grows the buffer while the reply is truncated. On an API
 * error it records the error on sth, sets *err and returns NULL.
 */
static char *_fb_sql_info_item(SV *sth, imp_sth_t *imp_sth, char item, int *out_len, int *err)
{
    ISC_STATUS status[ISC_STATUS_LENGTH];
    char req[2];
    int  buflen = 1024;
    char *buf;

    *err = 0;
    *out_len = 0;
    req[0] = item;
    req[1] = isc_info_end;

    for (;;)
    {
        Newxz(buf, buflen, char);
        isc_dsql_sql_info(status, &(imp_sth->stmt), sizeof(req), req,
                          (short) buflen, buf);
        if (ib_error_check(sth, status))
        {
            Safefree(buf);
            *err = 1;
            return NULL;
        }
        if (buf[0] == isc_info_truncated
            || (buf[0] == item && !_fb_info_complete(buf, buflen)))
        {
            Safefree(buf);
            if (buflen >= 32767)
                return NULL;
            buflen = buflen * 4 > 32767 ? 32767 : buflen * 4;
            continue;
        }
        break;
    }

    if (buf[0] != item)
    {
        /* isc_info_error or an empty reply: the server doesn't know it */
        Safefree(buf);
        return NULL;
    }

    {
        int   len = (int) isc_vax_integer(buf + 1, 2);
        char *val;
        Newx(val, len + 1, char);
        Copy(buf + 3, val, len, char);
        val[len] = '\0';
        Safefree(buf);
        *out_len = len;
        return val;
    }
}

static int _cancel_callback(SV *dbh, IB_EVENT *ev)
{
    ISC_STATUS status[ISC_STATUS_LENGTH];
    D_imp_dbh(dbh);

    int ret = 0;
    if (ev->exec_cb)
        croak("Can't be called from inside a callback");
    if (ev->perl_cb) {
        ev->state = INACTIVE;
        SvREFCNT_dec(ev->perl_cb);
        ev->perl_cb = (SV*)NULL;
        isc_cancel_events(status, &(imp_dbh->db), &(ev->id));
        if (ib_error_check(dbh, status))
            ret = 0;
        else
            ret = 1;
    } else
        croak("No callback found for this event handle. Have you called ib_register_callback?");
    return ret;
}

static int _call_perlsub(IB_EVENT ISC_FAR *ev, short length,
#if defined(INCLUDE_TYPES_PUB_H) || defined(FIREBIRD_IMPL_TYPES_PUB_H)
const ISC_UCHAR *updated
#else
char ISC_FAR *updated
#endif
)
{
    int retval = 1;
#if defined(USE_THREADS) || defined(USE_ITHREADS) || defined(MULTIPLICITY)
    /* save context, set context from dbh */
    void *context = PERL_GET_CONTEXT;
    PERL_SET_CONTEXT(ev->dbh->context);
    {
#else
    void *context = PERL_GET_CONTEXT;
    PerlInterpreter *cb_perl = perl_alloc();
    PERL_SET_CONTEXT(cb_perl);
    {
#endif
        dSP;
        int i, count;
        SV **svp;
        HV *posted_events = newHV();
        ISC_ULONG ecount[15];
#if defined(INCLUDE_TYPES_PUB_H) || defined(FIREBIRD_IMPL_TYPES_PUB_H)
        ISC_UCHAR *result = ev->result_buffer;
#else
        char ISC_FAR *result = ev->result_buffer;
#endif

        while (length--)
            *result++ = *updated++;
        isc_event_counts(ecount, ev->epb_length, ev->event_buffer,
                         ev->result_buffer);
        for (i = 0; i < ev->num; i++)
        {
            if (ecount[i])
            {
                svp = hv_store(posted_events, *(ev->names + i), strlen(*(ev->names + i)),
                               newSViv(ecount[i]), 0);
                if (svp == NULL)
                    croak("Bad: key '%s' not stored", *(ev->names + i));
            }
        }
        ENTER;
        SAVETMPS;
        PUSHMARK(SP);
        XPUSHs(sv_2mortal(newRV_noinc((SV*)posted_events)));
        PUTBACK;
        count = perl_call_sv(ev->perl_cb, G_SCALAR);
        SPAGAIN;
        if (count > 0)
            retval = POPi;
        PUTBACK;
        FREETMPS;
        LEAVE;
#if defined(USE_THREADS) || defined(USE_ITHREADS) || defined(MULTIPLICITY)
    }

    /* restore old context*/
    PERL_SET_CONTEXT(context);
#else
    }
    PERL_SET_CONTEXT(context);
    perl_free(cb_perl);
#endif
    return retval;
}

/* callback function for events, called by Firebird */
/* static isc_callback _async_callback(IB_EVENT ISC_FAR *ev, short length, char ISC_FAR *updated) */
static ISC_EVENT_CALLBACK _async_callback(IB_EVENT ISC_FAR *ev,
#if defined(INCLUDE_TYPES_PUB_H) || defined(FIREBIRD_IMPL_TYPES_PUB_H)
ISC_USHORT length, const ISC_UCHAR *updated
#else
short length, char ISC_FAR *updated
#endif
)
{
    ISC_STATUS status[ISC_STATUS_LENGTH];

    switch (ev->state) {
    case INACTIVE:
        break;
    case ACTIVE:
        ev->exec_cb = 1;
        if (_call_perlsub(ev, length, updated) == 0) {
            ev->state = INACTIVE;
            ev->exec_cb = 0;
            break;
        }
        ev->exec_cb = 0;
        isc_que_events(
            status,
            &(ev->dbh->db),
            &(ev->id),
            ev->epb_length,
            ev->event_buffer,
            (ISC_EVENT_CALLBACK)_async_callback,
            ev
        );
    }
    return (0);
}


/*
 * DBD::Firebird::Blob methods: the object, and the error reporting DBI
 * would do for a dispatched method (RaiseError / PrintError of the dbh).
 */
static FB_BLOB *_fb_blob(SV *self)
{
    if (!sv_isobject(self) || !sv_derived_from(self, FB_BLOB_CLASS))
        croak("Not a " FB_BLOB_CLASS " object");
    return INT2PTR(FB_BLOB *, SvIV(SvRV(self)));
}

static void _fb_blob_failed(imp_dbh_t *imp_dbh, const char *method)
{
    const char *errstr = SvPV_nolen(DBIc_ERRSTR(imp_dbh));

    if (DBIc_has(imp_dbh, DBIcf_RaiseError))
        croak(FB_BLOB_CLASS "::%s failed: %s", method, errstr);
    if (DBIc_has(imp_dbh, DBIcf_PrintError))
        warn(FB_BLOB_CLASS "::%s failed: %s", method, errstr);
}

/* clear the dbh's error before a method, as DBI does */
static void _fb_blob_clear_err(imp_dbh_t *imp_dbh)
{
    sv_setsv(DBIc_ERR(imp_dbh), &PL_sv_undef);
    sv_setsv(DBIc_ERRSTR(imp_dbh), &PL_sv_undef);
    sv_setpvn(DBIc_STATE(imp_dbh), "", 0);
}


MODULE = DBD::Firebird     PACKAGE = DBD::Firebird

#ifndef FB_API_VER
#define FB_API_VER 0
#endif

BOOT:
    HV *stash = gv_stashpv( "DBD::Firebird", TRUE );
    newCONSTSUB( stash, "fb_api_ver", newSViv(FB_API_VER) );
    newCONSTSUB( stash, "client_major_version", newSViv( isc_get_client_major_version() ) );
    newCONSTSUB( stash, "client_minor_version", newSViv( isc_get_client_minor_version() ) );
    {
        char version_string[1024];
        isc_get_client_version(version_string);
        int len = strlen(version_string);
        if (len > 1023)
            die("Version string buffer overflow detected");
        SV *ver = newSVpv(version_string, len);
        newCONSTSUB( stash, "client_version", ver );
    }

INCLUDE: Firebird.xsi

MODULE = DBD::Firebird     PACKAGE = DBD::Firebird

 # Services API, for DBD::Firebird::Service, which makes the parameter
 # buffers and reads the replies. The handle is passed as its bytes: its type
 # depends on the client library. Errors are thrown.

SV *
_service_attach(name, spb)
    SV *    name
    SV *    spb
    CODE:
{
    ISC_STATUS status[ISC_STATUS_LENGTH];
    isc_svc_handle svc = 0;
    STRLEN name_len, spb_len;
    char *n = SvPV(name, name_len);
    char *p = SvPV(spb, spb_len);
    char *msg;

    if (name_len > 32767 || spb_len > 32767)
        croak("service parameters too long");
    isc_service_attach(status, (unsigned short) name_len, n, &svc,
                       (unsigned short) spb_len, p);
    if ((msg = ib_error_decode(status)) != NULL)
        croak("%s", msg);
    RETVAL = newSVpvn((char *) &svc, sizeof(svc));
}
    OUTPUT:
    RETVAL

void
_service_detach(handle)
    SV *    handle
    CODE:
{
    ISC_STATUS status[ISC_STATUS_LENGTH];
    isc_svc_handle svc;
    STRLEN len;
    char *h = SvPV(handle, len);
    char *msg;

    if (len != sizeof(svc))
        croak("not a service handle");
    Copy(h, (char *) &svc, sizeof(svc), char);
    isc_service_detach(status, &svc);
    if ((msg = ib_error_decode(status)) != NULL)
        croak("%s", msg);
}

void
_service_start(handle, spb)
    SV *    handle
    SV *    spb
    CODE:
{
    ISC_STATUS status[ISC_STATUS_LENGTH];
    isc_svc_handle svc;
    STRLEN len, spb_len;
    char *h = SvPV(handle, len);
    char *p = SvPV(spb, spb_len);
    char *msg;

    if (len != sizeof(svc))
        croak("not a service handle");
    if (spb_len > 65535)
        croak("service parameters too long");
    Copy(h, (char *) &svc, sizeof(svc), char);
    isc_service_start(status, &svc, NULL, (unsigned short) spb_len, p);
    if ((msg = ib_error_decode(status)) != NULL)
        croak("%s", msg);
}

SV *
_service_query(handle, send, items, size)
    SV *    handle
    SV *    send
    SV *    items
    int     size
    CODE:
{
    ISC_STATUS status[ISC_STATUS_LENGTH];
    isc_svc_handle svc;
    STRLEN len, send_len, items_len;
    char *h = SvPV(handle, len);
    char *s = SvPV(send, send_len);
    char *i = SvPV(items, items_len);
    char *msg;

    if (len != sizeof(svc))
        croak("not a service handle");
    if (send_len > 65535 || items_len > 255 || size < 16 || size > 65535)
        croak("service query: bad size");
    Copy(h, (char *) &svc, sizeof(svc), char);

    RETVAL = newSV(size + 1);
    SvPOK_on(RETVAL);
    Zero(SvPVX(RETVAL), size + 1, char);
    SvCUR_set(RETVAL, size);

    isc_service_query(status, &svc, NULL,
                      (unsigned short) send_len, send_len ? s : NULL,
                      (unsigned short) items_len, i,
                      (unsigned short) size, SvPVX(RETVAL));
    if ((msg = ib_error_decode(status)) != NULL)
    {
        SvREFCNT_dec(RETVAL);
        croak("%s", msg);
    }
}
    OUTPUT:
    RETVAL

MODULE = DBD::Firebird     PACKAGE = DBD::Firebird::db

void
_do(dbh, statement, attr=Nullsv)
    SV *        dbh
    SV *    statement
  PROTOTYPE: $$;$@
  CODE:
{
    D_imp_dbh(dbh);
    ISC_STATUS status[ISC_STATUS_LENGTH]; /* isc api status vector    */
    STRLEN     slen;
    int        retval;
    char       *sbuf = SvPV(statement, slen);

    DBI_TRACE_imp_xxh(imp_dbh, 1, (DBIc_LOGPIO(imp_dbh), "db::_do\n" "Executing : %s\n", sbuf));

    /* we need an open transaction */
    if (!imp_dbh->tr)
    {
        DBI_TRACE_imp_xxh(imp_dbh, 1, (DBIc_LOGPIO(imp_dbh), "starting new transaction..\n"));

        if (!ib_start_transaction(dbh, imp_dbh))
        {
            retval = -2;
            XST_mUNDEF(0);      /* <= -2 means error        */
            return;
        }

        DBI_TRACE_imp_xxh(imp_dbh, 1, (DBIc_LOGPIO(imp_dbh), "new transaction started.\n"));
    }

    /* we need to count the DDL statement whether in soft / hard commit */
#if 0
    /* only execute_immediate statment if NOT in soft commit mode */
    if (!(imp_dbh->soft_commit))
    {
        isc_dsql_execute_immediate(status, &(imp_dbh->db), &(imp_dbh->tr), 0,
                                   sbuf, imp_dbh->sqldialect, NULL);

        if (ib_error_check(dbh, status))
            retval = -2;
        else
            retval = -1 ;
    }
    else
#endif
    /* count DDL statements is necessary for ib_commit_transaction to work properly */
    {
        isc_stmt_handle stmt = 0L;        /* temp statment handle */
        static char     stmt_info[] = { isc_info_sql_stmt_type };
        char            info_buffer[20];  /* statment info buffer */

        retval = -2;

        do
        {
            char count_item = 0;

            /* init statement handle */
            if (isc_dsql_alloc_statement2(status, &(imp_dbh->db), &stmt))
                break;

            /* prepare statement */
            isc_dsql_prepare(status, &(imp_dbh->tr), &stmt, 0, sbuf,
                             imp_dbh->sqldialect, NULL);
            if (ib_error_check(dbh, status))
                break;

            /* get statement type */
            if (!isc_dsql_sql_info(status, &stmt, sizeof(stmt_info), stmt_info,
                              sizeof(info_buffer), info_buffer))
            {
                /* need to count DDL statments */
                short l = (short) isc_vax_integer((char *) info_buffer + 1, 2);
                ISC_LONG stmt_type = isc_vax_integer((char *) info_buffer + 3, l);

                switch (stmt_type) {
                    case isc_info_sql_stmt_ddl:
                        imp_dbh->sth_ddl++;
                        break;
                    case isc_info_sql_stmt_exec_procedure:
                        /* e.g. INSERT ... RETURNING through do(): the row
                           is not read here */
                        if (imp_dbh->last_returning)
                        {
                            SvREFCNT_dec(imp_dbh->last_returning);
                            imp_dbh->last_returning = NULL;
                        }
                        break;
                    case isc_info_sql_stmt_insert:
                        count_item = isc_info_req_insert_count;
                        /* no id for last_insert_id from this INSERT */
                        if (imp_dbh->last_returning)
                        {
                            SvREFCNT_dec(imp_dbh->last_returning);
                            imp_dbh->last_returning = NULL;
                        }
                        break;
                    case isc_info_sql_stmt_update:
                        count_item = isc_info_req_update_count;
                        break;
                    case isc_info_sql_stmt_delete:
                        count_item = isc_info_req_delete_count;
                        break;
                }

            }
            else
                break;

            /* exec the statement */
            isc_dsql_execute(status, &(imp_dbh->tr), &stmt, imp_dbh->sqldialect, NULL);
            if (!ib_error_check(dbh, status))
                retval = -1;

            if (count_item) {
                ISC_LONG rows = ib_rows(dbh, &stmt, count_item);
                if ( rows >= 0 )
                    retval = rows;
            }

        } while (0);

        /* close statement */
        if (stmt)
           isc_dsql_free_statement(status, &stmt, DSQL_drop);
    }

    /* for AutoCommit: commit */
    if (DBIc_has(imp_dbh, DBIcf_AutoCommit))
    {
        if (!ib_commit_transaction(dbh, imp_dbh))
            retval = -2;
    }

    if (retval < -1)
        XST_mUNDEF(0);
    else
        XST_mIV(0, retval); /* typically 1, rowcount or -1  */
}

SV *
_identity_column(dbh, table, schema = &PL_sv_undef)
    SV *    dbh
    SV *    table
    SV *    schema
    CODE:
{
    D_imp_dbh(dbh);
    STRLEN len, schema_len = 0;
    const char *t = SvPV(table, len);
    const char *s = SvOK(schema) ? SvPV(schema, schema_len) : "";
    RETVAL = dbd_db_identity_column(imp_dbh, t, len, s, schema_len);
}
    OUTPUT:
    RETVAL

void
_ping(dbh)
    SV *    dbh
    CODE:
{
    int ret;
    ret = dbd_db_ping(dbh);
    if (ret == 0)
        XST_mUNDEF(0);
    else
        XST_mIV(0, ret);
}

#ifndef fb_info_tra_dbpath
#define fb_info_tra_dbpath          11
#endif
#ifndef fb_info_tra_snapshot_number
#define fb_info_tra_snapshot_number 12
#endif
#ifndef isc_info_tra_read_consistency
#define isc_info_tra_read_consistency 2
#endif

HV*
ib_tx_info(dbh)
    SV* dbh
    ALIAS:
    fb_tx_info = 1
    PREINIT:
    char *p, *end;
    char *result = NULL;
    int result_length = 512;
    ISC_STATUS status[ISC_STATUS_LENGTH];
    CODE:
{
    D_imp_dbh(dbh);
    /* a server that does not know an item answers isc_info_error for it */
    char request[] = {
        isc_info_tra_id,
        isc_info_tra_oldest_interesting,
        isc_info_tra_oldest_active,
        isc_info_tra_oldest_snapshot,
        isc_info_tra_lock_timeout,
        isc_info_tra_isolation,
        isc_info_tra_access,
        fb_info_tra_dbpath,             /* FB 3.0 */
        fb_info_tra_snapshot_number,    /* FB 4.0 */
        isc_info_end
    };

    if (!imp_dbh->tr) {
        do_error(dbh, 2, "No active transaction");
        XSRETURN_UNDEF;
    }

    /* grow the buffer while the reply is truncated */
    for (;;)
    {
        Newxz(result, result_length, char);
        isc_transaction_info(status, &(imp_dbh->tr),
                             sizeof(request), request,
                             (short) result_length, result);
        if (ib_error_check(dbh, status)) {
            Safefree(result);
            XSRETURN_UNDEF;
        }
        if (_fb_info_complete(result, result_length) || result_length >= 32767)
            break;
        Safefree(result);
        result_length = result_length * 4 > 32767 ? 32767 : result_length * 4;
    }

    RETVAL = newHV();
    end = result + result_length;
    for (p = result; p + 3 <= end; )
    {
        unsigned char item = (unsigned char) *p++;
        int length;
        const char *keyname = NULL;

        if (item == isc_info_end || item == isc_info_truncated)
            break;
        length = (int) isc_vax_integer(p, 2);
        p += 2;
        if (p + length > end)
            break;

        switch (item)
        {
            case isc_info_tra_id:                keyname = "id";                 break;
            case isc_info_tra_oldest_interesting: keyname = "oldest_interesting"; break;
            case isc_info_tra_oldest_active:     keyname = "oldest_active";      break;
            case isc_info_tra_oldest_snapshot:   keyname = "oldest_snapshot";    break;
            case isc_info_tra_lock_timeout:      keyname = "lock_timeout";       break;
            case fb_info_tra_snapshot_number:    keyname = "snapshot_number";    break;

            case fb_info_tra_dbpath:
                (void)hv_store(RETVAL, "dbpath", 6, newSVpvn(p, length), 0);
                break;

            case isc_info_tra_isolation:
                if (length >= 1 && p[0] == isc_info_tra_consistency)
                    (void)hv_store(RETVAL, "isolation", 9, newSVpv("consistency", 0), 0);
                else if (length >= 1 && p[0] == isc_info_tra_concurrency)
                    (void)hv_store(RETVAL, "isolation", 9, newSVpv("snapshot (concurrency)", 0), 0);
                else if (length >= 1 && p[0] == isc_info_tra_read_committed)
                {
                    HV *reshv = newHV();
                    const char *rc = "rec_version";
                    if (length >= 2) {
                        if (p[1] == isc_info_tra_no_rec_version)
                            rc = "no_rec_version";
                        else if (p[1] == isc_info_tra_read_consistency)
                            rc = "read_consistency";
                    }
                    (void)hv_store(reshv, "read_committed", 14, newSVpv(rc, 0), 0);
                    (void)hv_store(RETVAL, "isolation", 9, newRV_noinc((SV *) reshv), 0);
                }
                break;

            case isc_info_tra_access:
                if (length >= 1)
                    (void)hv_store(RETVAL, "access", 6,
                        p[0] == isc_info_tra_readonly ? newSVpvn("readonly", 8)
                                                      : newSVpvn("readwrite", 9), 0);
                break;

            default: /* isc_info_error and unknown items */
                break;
        }

        if (keyname)
            (void)hv_store(RETVAL, keyname, strlen(keyname), _fb_info_int(p, length), 0);

        p += length;
    }
    Safefree(result);
}
    OUTPUT:
    RETVAL
    CLEANUP:
    SvREFCNT_dec(RETVAL);

int
ib_set_tx_param(dbh, ...)
    SV *dbh
    ALIAS:
    set_tx_param = 1
    fb_set_tx_param = 2
    PREINIT:
    STRLEN len;
    char   *tx_key, *tx_val, *tpb, *tmp_tpb;
    int    i, rc = 0;
    int    tpb_len;
    char   am_set = 0, il_set = 0, ls_set = 0;
    I32    j;
    AV     *av;
    HV     *hv;
    SV     *sv, *sv_value;
    HE     *he;

    CODE:
{
    D_imp_dbh(dbh);
#ifdef PERL_UNUSED_VAR
    PERL_UNUSED_VAR(ix); /* -Wall */
#endif
    /* if no params or first parameter = 0 or undef -> reset TPB to NULL */
    if (items < 3)
    {
        if ((items == 1) || !(SvTRUE(ST(1))))
        {
            tpb     = NULL;
            tmp_tpb = NULL;
            tpb_len = 0;
            goto do_set_tpb;
        }
    }

    /* we need to know the max. size of TBP, (buffer overflow problem) */
    /* mem usage: -access_mode:     max. 1 byte                        */
    /*            -isolation_level: max. 2 bytes                       */
    /*            -lock_resolution: max. 1 byte                        */
    /*            -reserving:       max. 4 bytes + strlen(tablename)   */
    tpb_len = 5; /* 4 + 1 for tpb_version                              */

    /* we need to add the length of each table name + 4 bytes */
    for (i = 1; i < items-1; i += 2)
    {
        sv_value = ST(i + 1);
        if (strEQ(SvPV_nolen(ST(i)), "-reserving"))
            if (SvROK(sv_value) && SvTYPE(SvRV(sv_value)) == SVt_PVHV)
            {
                hv = (HV *)SvRV(sv_value);
                hv_iterinit(hv);
                while ((he = hv_iternext(hv)))
                {
                    /* retrieve the size of table name(s) */
                    HePV(he, len);
                    tpb_len += len + 4;
                }
            }
    }

    /* alloc it */
	Newx(tmp_tpb, tpb_len, char);

    /* do set TPB values */
    tpb = tmp_tpb;
    *tpb++ = isc_tpb_version3;

    for (i = 1; i < items; i += 2)
    {
        tx_key   = SvPV_nolen(ST(i));
        sv_value = ST(i + 1);

        /* value specified? */
        if (i >= items - 1)
        {
            Safefree(tmp_tpb);
            croak("You must specify parameter => value pairs, but there's no value for %s", tx_key);
        }

        /**********************************************************************/
        if (strEQ(tx_key, "-access_mode"))
        {
            if (am_set)
            {
                warn("-access_mode already set; ignoring second try!");
                continue;
            }

            tx_val = SvPV_nolen(sv_value);
            if (strEQ(tx_val, "read_write"))
                *tpb++ = isc_tpb_write;
            else if (strEQ(tx_val, "read_only"))
                *tpb++ = isc_tpb_read;
            else
            {
                Safefree(tmp_tpb);
                croak("Unknown -access_mode value %s", tx_val);
            }

            am_set = 1; /* flag */
        }
        /**********************************************************************/
        else if (strEQ(tx_key, "-isolation_level"))
        {
            if (il_set)
            {
                warn("-isolation_level already set; ignoring second try!");
                continue;
            }

            if (SvROK(sv_value) && SvTYPE(SvRV(sv_value)) == SVt_PVAV)
            {
                av = (AV *)SvRV(sv_value);

                /* sanity check */
                for (j = 0; (j <= av_len(av)) && !rc; j++)
                {
                    sv = *av_fetch(av, j, FALSE);
                    if (strEQ(SvPV_nolen(sv), "read_committed"))
                    {
                        rc = 1;
                        *tpb++ = isc_tpb_read_committed;
                    }
                }

                if (!rc)
                {
                    Safefree(tmp_tpb);
                    croak("Invalid -isolation_level value");
                }

                for (j = 0; j <= av_len(av); j++)
                {
                    tx_val = SvPV_nolen(*(av_fetch(av, j, FALSE)));
                    if (strEQ(tx_val, "record_version"))
                    {
                        *tpb++ = isc_tpb_rec_version;
                        break;
                    }
                    else if (strEQ(tx_val, "no_record_version"))
                    {
                        *tpb++ = isc_tpb_no_rec_version;
                        break;
                    }
                    else if (!strEQ(tx_val, "read_committed"))
                    {
                        Safefree(tmp_tpb);
                        croak("Unknown -isolation_level value %s", tx_val);
                    }
                }
            }
            else
            {
                tx_val = SvPV_nolen(sv_value);
                if (strEQ(tx_val, "read_committed"))
                    *tpb++ = isc_tpb_read_committed;
                else if (strEQ(tx_val, "snapshot"))
                    *tpb++ = isc_tpb_concurrency;
                else if (strEQ(tx_val, "snapshot_table_stability"))
                    *tpb++ = isc_tpb_consistency;
                else
                {
                    Safefree(tmp_tpb);
                    croak("Unknown -isolation_level value %s", tx_val);
                }
            }

            il_set = 1; /* flag */
        }
        /**********************************************************************/
        else if (strEQ(tx_key, "-lock_resolution"))
        {
            if (ls_set)
            {
                warn("-lock_resolution already set; ignoring second try!");
                continue;
            }

            if (SvROK(sv_value) && SvTYPE(SvRV(sv_value)) == SVt_PVHV) {
#if defined(FB_API_VER) && FB_API_VER >= 20
                hv = (HV *)SvRV(sv_value);
                if (hv_exists(hv, "wait", 4)) {
                    *tpb++ = isc_tpb_wait;
                    sv = *hv_fetch(hv, "wait", 4, FALSE);
                    if (SvIOK(sv)) {
                        IV lock_timeout = SvIV(sv);
                        if (lock_timeout < 0) {
                            do_error(dbh, 2, "Wait timeout value must be positive integer");
                            XSRETURN_UNDEF;
                        } else if (lock_timeout > 0) {
                            *tpb++ = isc_tpb_lock_timeout;
                            *tpb++ = sizeof(ISC_LONG);      /* length = 4 bytes */
                            *(ISC_LONG*)tpb = lock_timeout; /* infinite timeout */
                            tpb += sizeof(ISC_LONG);
                        }
                    } else {
                        do_error(dbh, 2, "Wait timeout value must be positive integer");
                        XSRETURN_UNDEF;
                    }
                } else {
                    do_error(dbh, 2, "The only valid key is 'wait'");
                    XSRETURN_UNDEF;
                }
#else
                do_error(dbh, 2, "Hashref unsupported. Must be compiled with Firebird 2.0 client library");
                XSRETURN_UNDEF;
#endif
            } else {
                tx_val = SvPV_nolen(sv_value);
                if (strEQ(tx_val, "wait"))
                    *tpb++ = isc_tpb_wait;
                else if (strEQ(tx_val, "no_wait"))
                    *tpb++ = isc_tpb_nowait;
                else
                {
                    Safefree(tmp_tpb);
                    croak("Unknown transaction parameter %s", tx_val);
                }
            }
            ls_set = 1; /* flag */
        }
        /**********************************************************************/
        else if (strEQ(tx_key, "-reserving"))
        {
            if (SvROK(sv_value) && SvTYPE(SvRV(sv_value)) == SVt_PVHV)
            {
                char *table_name;
                HV *table_opts;
                hv = (HV *)SvRV(sv_value);
                hv_iterinit(hv);
                while ((he = hv_iternext(hv)))
                {
                    /* check val type */
                    if (SvROK(HeVAL(he)) && SvTYPE(SvRV(HeVAL(he))) == SVt_PVHV)
                    {
                        table_opts = (HV*)SvRV(HeVAL(he));

                        /*
                        if (hv_exists(table_opts, "access", 6))
                        {
                            comment: access is optional
                            sv = *hv_fetch(table_opts, "access", 6, FALSE);
                            if (strnEQ(SvPV_nolen(sv), "shared", 6))
                                *tpb++ = isc_tpb_shared;
                            else if (strnEQ(SvPV_nolen(sv), "protected", 9))
                                *tpb++ = isc_tpb_protected;
                            else
                            {
                                Safefree(tmp_tpb);
                                croak("Invalid -reserving access value");
                            }
                        }
                        */

                        if (hv_exists(table_opts, "lock", 4))
                        {
                            /* lock is required */
                            sv = *hv_fetch(table_opts, "lock", 4, FALSE);
                            if (strnEQ(SvPV_nolen(sv), "read", 4))
                               *tpb++ = isc_tpb_lock_read;
                            else if (strnEQ(SvPV_nolen(sv), "write", 5))
                               *tpb++ = isc_tpb_lock_write;
                            else
                            {
                              Safefree(tmp_tpb);
                              croak("Invalid -reserving lock value");
                            }
                        }
                        else /* lock */
                        {
                            Safefree(tmp_tpb);
                            croak("Lock value is required in -reserving");
                        }

                        /* add the table name to TPB */
                        table_name = HePV(he, len);
                        *tpb++ = len + 1;
                        {
                            unsigned int k;
                            for (k = 0; k < len; k++)
                                *tpb++ = toupper(*table_name++);
                        }
                        *tpb++ = 0;

                        if (hv_exists(table_opts, "access", 6))
                        {
                            /* access is optional */
                            sv = *hv_fetch(table_opts, "access", 6, FALSE);
                            if (strnEQ(SvPV_nolen(sv), "shared", 6))
                                *tpb++ = isc_tpb_shared;
                            else if (strnEQ(SvPV_nolen(sv), "protected", 9))
                                *tpb++ = isc_tpb_protected;
                            else
                            {
                                Safefree(tmp_tpb);
                                croak("Invalid -reserving access value");
                            }
                        }

                    } /* end hashref check*/
                    else
                    {
                        Safefree(tmp_tpb);
                        croak("Reservation for a given table must be hashref.");
                    }
                } /* end of while() */
            }
            else
            {
                Safefree(tmp_tpb);
                croak("Invalid -reserving value. Must be hashref.");
            }
        } /* end table reservation */
        else
        {
            Safefree(tmp_tpb);
            croak("Unknown transaction parameter %s", tx_key);
        }
    }

    /* an ugly label... */
    do_set_tpb:

    Safefree(imp_dbh->tpb_buffer);
    imp_dbh->tpb_buffer = tmp_tpb;
    imp_dbh->tpb_length = tpb - imp_dbh->tpb_buffer;

    /* for AutoCommit: end the current transaction so that the next one
     * starts with the new TPB. A retaining commit would keep the old
     * transaction, so switch it off for this commit. Do not count this as
     * DDL: that would destroy every prepared statement (RT#101393). */
    if (DBIc_has(imp_dbh, DBIcf_AutoCommit))
    {
        char soft_commit = imp_dbh->soft_commit;
        imp_dbh->soft_commit = 0;
        ib_commit_transaction(dbh, imp_dbh);
        imp_dbh->soft_commit = soft_commit;
    }
    RETVAL = 1;
}
    OUTPUT:
    RETVAL

#*******************************************************************************

# only for use within database_info!
#define DB_INFOBUF(name, len) \
if (strEQ(item, #name)) { \
    *p++ = (char) isc_info_##name; \
    res_len += len + 3; \
    item_buf_len++; \
    continue; \
}

#define DB_RESBUF_CASEHDR(name) \
case isc_info_##name:\
    keyname = #name;


HV *
ib_database_info(dbh, ...)
    SV *dbh
    ALIAS:
    fb_database_info = 1
    PREINIT:
    unsigned int i, count;
    char *item_buf, *p, *old_p, *res_end;
    char *res_buf;
    int   item_buf_len, res_len;
    AV    *av;
    ISC_STATUS status[ISC_STATUS_LENGTH];
    CODE:
{
    D_imp_dbh(dbh);

    /* process input params, count max. result buffer length */
    res_len = 0;
    item_buf_len = 0;

    /* array or array ref? */
    if (items == 2 && SvROK(ST(1)) && SvTYPE(SvRV(ST(1))) == SVt_PVAV)
    {
        av    = (AV *)SvRV(ST(1));
        count = av_len(av) + 1;
    }
    else
    {
        av    = NULL;
        count = items - 1;
    }

    /* one byte per item plus the end marker */
    Newx(item_buf, count + 1, char);
    p = item_buf;

    /* loop thru all elements */
    for (i = 0; i < count; i++)
    {
        char *item;

        /* fetch from array or array ref? */
        if (av)
            item = SvPV_nolen(*av_fetch(av, i, FALSE));
        else
            item = SvPV_nolen(ST(i + 1));

        /* database characteristics */
        DB_INFOBUF(allocation,        4);
        DB_INFOBUF(base_level,        2);
        DB_INFOBUF(db_id,           513);
        DB_INFOBUF(implementation,    3);
        DB_INFOBUF(no_reserve,        1);
        DB_INFOBUF(db_read_only,      1);
        DB_INFOBUF(ods_minor_version, 1);
        DB_INFOBUF(ods_version,       1);
        DB_INFOBUF(page_size,         4);
        DB_INFOBUF(version,         257);
        DB_INFOBUF(firebird_version,257);
        DB_INFOBUF(db_sql_dialect,    1);

        /* environmental characteristics */
        DB_INFOBUF(current_memory,    4);
        DB_INFOBUF(forced_writes,     1);
        DB_INFOBUF(max_memory,        4);
        DB_INFOBUF(num_buffers,       4);
        DB_INFOBUF(sweep_interval,    4);
        DB_INFOBUF(user_names,     1024); /* can be more, can be less */

        /* performance statistics */
        DB_INFOBUF(fetches, 4);
        DB_INFOBUF(marks,   4);
        DB_INFOBUF(reads,   4);
        DB_INFOBUF(writes,  4);
#if defined(FB_API_VER) && FB_API_VER >= 20
        /* FB 2.0 */
        DB_INFOBUF(active_tran_count, 4);
        DB_INFOBUF(creation_date,     sizeof(ISC_TIMESTAMP)); /* 2 x 4 bytes */
#endif
        /* newer items, by number (see fb_db_info_items) */
        {
            const fb_db_info_item *it = _fb_db_info_by_name(item);
            if (it)
            {
                *p++ = (char) it->code;
                res_len += (it->type == FB_DBI_STR ? 512 : 16) + 3;
                item_buf_len++;
                continue;
            }
        }
        /* database operation counts */
        /* XXX - not implemented (complicated: returns a descriptor for _each_
           table...how to fetch / store this??) but do we really need these? */
    }

    /* the end marker */
    *p++ = isc_info_end;
    item_buf_len++;

    /* allocate the result buffer; grow it while the reply is truncated */
    res_len += 256; /* add some safety...just in case */
    if (res_len > 32767)
        res_len = 32767;
    for (;;)
    {
        Newxz(res_buf, res_len, char);

        isc_database_info(status, &(imp_dbh->db), (short) item_buf_len, item_buf,
                          (short) res_len, res_buf);

        if (ib_error_check(dbh, status))
        {
            Safefree(res_buf);
            Safefree(item_buf);
            XSRETURN_UNDEF;
        }
        if (_fb_info_complete(res_buf, res_len) || res_len >= 32767)
            break;
        Safefree(res_buf);
        res_len = res_len * 4 > 32767 ? 32767 : res_len * 4;
    }
    Safefree(item_buf);

    /* fill hash with key/value pairs */
    RETVAL = newHV();
    res_end = res_buf + res_len;
    for (p = res_buf; p + 3 <= res_end && *p != isc_info_end
                      && *p != isc_info_truncated; )
    {
        char *keyname;
        unsigned char item = (unsigned char) *p++;
        int  length = isc_vax_integer (p, 2);
        p += 2;
        old_p = p;
        if (p + length > res_end)
            break;

        switch (item)
        {
            /******************************************************************/
            /* database characteristics */
            DB_RESBUF_CASEHDR(allocation)
                (void)hv_store(RETVAL, keyname, strlen(keyname),
                         newSViv(isc_vax_integer(p, (short) length)), 0);
                break;

            DB_RESBUF_CASEHDR(base_level)
                (void)hv_store(RETVAL, keyname, strlen(keyname),
                         newSViv(isc_vax_integer(++p, 1)), 0);
                break;

            DB_RESBUF_CASEHDR(db_id)
            {
                HV *reshv = newHV();
                ISC_LONG slen;

                (void)hv_store(reshv, "connection", 10,
                         (isc_vax_integer(p++, 1) == 2)?
                             newSVpv("local", 0):
                             newSVpv("remote", 0),
                         0);

                slen = isc_vax_integer(p++, 1);
                (void)hv_store(reshv, "database", 8, newSVpvn(p, slen), 0);
                p += slen;

                slen = isc_vax_integer(p++, 1);
                (void)hv_store(reshv, "site", 4, newSVpvn(p, slen), 0);

                (void)hv_store(RETVAL, keyname, strlen(keyname),
                         newRV_noinc((SV *) reshv), 0);
                break;
            }

            DB_RESBUF_CASEHDR(implementation)
            {
                HV *reshv = newHV();

                (void)hv_store(reshv, "implementation", 14,
                         newSViv(isc_vax_integer(++p, 1)), 0);

                (void)hv_store(reshv, "class", 5,
                         newSViv(isc_vax_integer(++p, 1)), 0);

                (void)hv_store(RETVAL, keyname, strlen(keyname),
                         newRV_noinc((SV *) reshv), 0);

                break;
            }

            DB_RESBUF_CASEHDR(no_reserve)
                (void)hv_store(RETVAL, keyname, strlen(keyname),
                         newSViv(isc_vax_integer(p, (short) length)), 0);
                break;
            DB_RESBUF_CASEHDR(db_read_only)
                (void)hv_store(RETVAL, keyname, strlen(keyname),
                         newSViv(isc_vax_integer(p, (short) length)), 0);
                break;
            DB_RESBUF_CASEHDR(ods_minor_version)
                (void)hv_store(RETVAL, keyname, strlen(keyname),
                         newSViv(isc_vax_integer(p, (short) length)), 0);
                break;

            DB_RESBUF_CASEHDR(ods_version)
                (void)hv_store(RETVAL, keyname, strlen(keyname),
                         newSViv(isc_vax_integer(p, (short) length)), 0);
                break;

            DB_RESBUF_CASEHDR(page_size)
                (void)hv_store(RETVAL, keyname, strlen(keyname),
                         newSViv(isc_vax_integer(p, (short) length)), 0);
                break;

            DB_RESBUF_CASEHDR(version)
            {
                ISC_LONG slen;
                slen = isc_vax_integer(++p, 1);
                (void)hv_store(RETVAL, keyname, strlen(keyname),
                         newSVpvn(++p, slen), 0);
                break;
            }
            DB_RESBUF_CASEHDR(firebird_version)
            {
                ISC_LONG slen;
                slen = isc_vax_integer(++p, 1);
                (void)hv_store(RETVAL, keyname, strlen(keyname),
                         newSVpvn(++p, slen), 0);
                break;
            }
#ifdef isc_dpb_sql_dialect
            DB_RESBUF_CASEHDR(db_sql_dialect)
                (void)hv_store(RETVAL, keyname, strlen(keyname),
                         newSViv(isc_vax_integer(p, (short) length)), 0);
                break;
#endif

            /******************************************************************/
            /* environmental characteristics */
            DB_RESBUF_CASEHDR(current_memory)
                (void)hv_store(RETVAL, keyname, strlen(keyname),
                         newSViv(isc_vax_integer(p, (short) length)), 0);
                break;

            DB_RESBUF_CASEHDR(forced_writes)
                (void)hv_store(RETVAL, keyname, strlen(keyname),
                         newSViv(isc_vax_integer(p, (short) length)), 0);
                break;

            DB_RESBUF_CASEHDR(max_memory)
                (void)hv_store(RETVAL, keyname, strlen(keyname),
                         newSViv(isc_vax_integer(p, (short) length)), 0);
                break;

            DB_RESBUF_CASEHDR(num_buffers)
                (void)hv_store(RETVAL, keyname, strlen(keyname),
                         newSViv(isc_vax_integer(p, (short) length)), 0);
                break;

            DB_RESBUF_CASEHDR(sweep_interval)
                (void)hv_store(RETVAL, keyname, strlen(keyname),
                         newSViv(isc_vax_integer(p, (short) length)), 0);
                break;

            DB_RESBUF_CASEHDR(user_names)
            {
                AV *avres;
                SV **svp;
                ISC_LONG slen;

                /* array already existing? no -> create */
                if (!hv_exists(RETVAL, "user_names", 10))
                {
                    avres = newAV();
                    (void)hv_store(RETVAL, "user_names", 10,
                             newRV_noinc((SV *) avres), 0);
                }
                else
                {
                    svp = hv_fetch(RETVAL, "user_names", 10, 0);
                    if (!svp || !SvROK(*svp))
                    {
                        Safefree(res_buf);
                        croak("Error fetching hash value");
                    }

                    avres = (AV *) SvRV(*svp);
                }

                /* add value to the array */
                slen = isc_vax_integer(p++, 1);
                av_push(avres, newSVpvn(p, slen));

                break;
            }

            /******************************************************************/
            /* performance statistics */
            DB_RESBUF_CASEHDR(fetches)
                (void)hv_store(RETVAL, keyname, strlen(keyname),
                         newSViv(isc_vax_integer(p, (short) length)), 0);
                break;

            DB_RESBUF_CASEHDR(marks)
                (void)hv_store(RETVAL, keyname, strlen(keyname),
                         newSViv(isc_vax_integer(p, (short) length)), 0);
                break;

            DB_RESBUF_CASEHDR(reads)
                (void)hv_store(RETVAL, keyname, strlen(keyname),
                         newSViv(isc_vax_integer(p, (short) length)), 0);
                break;

            DB_RESBUF_CASEHDR(writes)
                (void)hv_store(RETVAL, keyname, strlen(keyname),
                         newSViv(isc_vax_integer(p, (short) length)), 0);
                break;
#if defined(FB_API_VER) && FB_API_VER >= 20
            /* FB 2.0 */
            DB_RESBUF_CASEHDR(active_tran_count)
                (void)hv_store(RETVAL, keyname, strlen(keyname),
                        newSViv(isc_vax_integer(p, (short) length)), 0);
                break;

            DB_RESBUF_CASEHDR(creation_date)
            {
                struct tm times;
                ISC_TIMESTAMP cdatetime;
                char tbuf[100];
				Zero(tbuf, sizeof(tbuf), char);
                cdatetime.timestamp_date = isc_vax_integer(p, sizeof(ISC_DATE));
                cdatetime.timestamp_time = isc_vax_integer(p + sizeof(ISC_DATE), sizeof(ISC_TIME));
                isc_decode_timestamp(&cdatetime, &times);
                strftime(tbuf, sizeof(tbuf), "%c", &times);
                (void)hv_store(RETVAL, keyname, strlen(keyname),
                         newSVpvn(tbuf, strlen(tbuf)), 0);
                break;
            }
#endif

            default:
            {
                const fb_db_info_item *it = _fb_db_info_by_code(item);
                if (it)
                    (void)hv_store(RETVAL, it->name, strlen(it->name),
                             _fb_db_info_value(it, p, length), 0);
                break;
            }
        }

        p = old_p + length;
    }

    /* don't leak */
    Safefree(res_buf);
}
    OUTPUT:
    RETVAL

    CLEANUP:
    SvREFCNT_dec(RETVAL);

#undef DB_INFOBUF
#undef DB_RESBUF_CASEHDR

int
ib_drop_database(dbh)
    SV *dbh
    ALIAS:
    fb_drop_database = 1
    PREINIT:
    ISC_STATUS status[ISC_STATUS_LENGTH];
    CODE:
{
    D_imp_dbh(dbh);

    /* set the database handle to inactive */
    DBIc_ACTIVE_off(imp_dbh);

    /* rollback */
    if (imp_dbh->tr)
    {
        isc_rollback_transaction(status, &(imp_dbh->tr));
        if (ib_error_check(dbh, status))
            XSRETURN(FALSE);

        imp_dbh->tr = 0L;
    }

    FREE_SETNULL(imp_dbh->ib_charset);
    FREE_SETNULL(imp_dbh->tpb_buffer);
    FREE_SETNULL(imp_dbh->dateformat);
    FREE_SETNULL(imp_dbh->timeformat);
    FREE_SETNULL(imp_dbh->timestampformat);

    /* drop */
    isc_drop_database(status, &(imp_dbh->db));

    if (ib_error_check(dbh, status)) RETVAL = 0;
    else RETVAL = 1;
}
    OUTPUT:
    RETVAL

#*******************************************************************************

int
fb_prepare_transaction(dbh)
    SV *dbh
    CODE:
{
    ISC_STATUS status[ISC_STATUS_LENGTH];
    D_imp_dbh(dbh);

    RETVAL = 0;
    if (DBIc_has(imp_dbh, DBIcf_AutoCommit))
        do_error(dbh, 2, "fb_prepare_transaction: AutoCommit is on");
    else if (!imp_dbh->tr)
        do_error(dbh, 2, "fb_prepare_transaction: no transaction is active");
    else
    {
        /* the first phase of a two-phase commit: commit or rollback ends it */
        isc_prepare_transaction(status, &(imp_dbh->tr));
        RETVAL = !ib_error_check(dbh, status);
    }
}
    OUTPUT:
    RETVAL

#*******************************************************************************

int
fb_cancel(dbh)
    SV *dbh
    CODE:
{
    D_imp_dbh(dbh);
    RETVAL = _fb_cancel(dbh, imp_dbh);
}
    OUTPUT:
    RETVAL

#*******************************************************************************

SV *
fb_blob_create(dbh)
    SV *dbh
    ALIAS:
    ib_blob_create = 1
    CODE:
{
    D_imp_dbh(dbh);
    RETVAL = ib_blob_create(dbh, imp_dbh);
    if (RETVAL == NULL)
        XSRETURN_UNDEF;
}
    OUTPUT:
    RETVAL

#*******************************************************************************

SV *
ib_init_event(dbh, ...)
    SV *dbh
    ALIAS:
    fb_init_event = 1
    PREINIT:
    char *CLASS = "DBD::Firebird::Event";
    int i;
    IB_EVENT ev;
    D_imp_dbh(dbh);
    CODE:
{
    unsigned short cnt = items - 1;

    DBI_TRACE_imp_xxh(imp_dbh, 2, (DBIc_LOGPIO(imp_dbh), "Entering init_event(), %d items..\n", cnt));

    if (cnt > 0)
    {
        /* check for max number of events in a single call to event block allocation */
        if (cnt > MAX_EVENTS)
            croak("Max number of events exceeded.");

        /* init members */
        ev.dbh           = imp_dbh;
        ev.event_buffer  = NULL;
        ev.result_buffer = NULL;
        ev.id            = 0;
        ev.num           = cnt;
        ev.perl_cb       = NULL;
        ev.state         = INACTIVE;
        ev.exec_cb       = 0;

		Newx(ev.names, MAX_EVENTS, char *);

        for (i = 0; i < MAX_EVENTS; i++)
        {
            if (i < cnt) {
                /* dangerous!
                *(ev.names + i) = SvPV_nolen(ST(i + 1));
                */
				Newx(ev.names[i], SvCUR(ST(i + 1)) + 1, char);
                strcpy(ev.names[i], SvPV_nolen(ST(i + 1)));
            }
            else
                *(ev.names + i) = NULL;
        }

        ev.epb_length = (short) isc_event_block(
            &(ev.event_buffer),
            &(ev.result_buffer),
            cnt,
            *(ev.names +  0),
            *(ev.names +  1),
            *(ev.names +  2),
            *(ev.names +  3),
            *(ev.names +  4),
            *(ev.names +  5),
            *(ev.names +  6),
            *(ev.names +  7),
            *(ev.names +  8),
            *(ev.names +  9),
            *(ev.names + 10),
            *(ev.names + 11),
            *(ev.names + 12),
            *(ev.names + 13),
            *(ev.names + 14));
    }
    else
        croak("Names of the events in interest are not specified");
    {
        ISC_STATUS status[ISC_STATUS_LENGTH];
		ISC_ULONG ecount[15];
        isc_wait_for_event(status, &(imp_dbh->db), ev.epb_length, ev.event_buffer,
                       ev.result_buffer);
        if (ib_error_check(dbh, status))
            XSRETURN_UNDEF; //croak("error in isc_wait_for_event()");
        isc_event_counts(ecount, ev.epb_length, ev.event_buffer,
                       ev.result_buffer);
    }

    RETVAL = sv_bless(
        newRV_noinc(newSVpvn((char *)&ev, sizeof(ev))),
        gv_stashpvn(CLASS, strlen(CLASS), GV_ADD));

    DBI_TRACE_imp_xxh(imp_dbh, 2, (DBIc_LOGPIO(imp_dbh), "Leaving init_event()\n"));
}
    OUTPUT:
    RETVAL


int
ib_register_callback(dbh, ev_rv, perl_cb)
    SV *dbh
    SV *ev_rv
    SV *perl_cb
    ALIAS:
    fb_register_callback = 1
    PREINIT:
    IB_EVENT *ev = (IB_EVENT *)SvPV_nolen(SvRV(ev_rv));
    ISC_STATUS status[ISC_STATUS_LENGTH];
    D_imp_dbh(dbh);
    CODE:
{
    DBI_TRACE_imp_xxh(imp_dbh, 2, (DBIc_LOGPIO(imp_dbh), "Entering register_callback()..\n"));

    /* save the perl callback function */
    if (ev->perl_cb == (SV*)NULL)
        ev->perl_cb = newSVsv(perl_cb);
    else {
        if (_cancel_callback(dbh, ev))
            SvSetSV(ev->perl_cb, perl_cb);
        else
            XSRETURN_UNDEF;
    }
    /* set up the events */
    isc_que_events(
        status,
        &(imp_dbh->db),
        &(ev->id),
        ev->epb_length,
        ev->event_buffer,
        (ISC_EVENT_CALLBACK)_async_callback,
        ev);
    if (ib_error_check(dbh, status))
        XSRETURN_UNDEF;
    else
        RETVAL = 1;
    ev->state = ACTIVE;
}
    OUTPUT:
    RETVAL


int
ib_cancel_callback(dbh, ev_rv)
    SV *dbh
    SV *ev_rv
    ALIAS:
    fb_cancel_callback = 1
    PREINIT:
    IB_EVENT *ev = (IB_EVENT *) SvPV_nolen(SvRV(ev_rv));
    CODE:
    RETVAL = _cancel_callback(dbh, ev);
    OUTPUT:
    RETVAL


HV*
ib_wait_event(dbh, ev_rv)
    SV *dbh
    SV *ev_rv
    ALIAS:
    fb_wait_event = 1
    PREINIT:
    int i;
    SV **svp;
    ISC_STATUS status[ISC_STATUS_LENGTH];
    D_imp_dbh(dbh);
    IB_EVENT *ev = (IB_EVENT *)SvPV_nolen(SvRV(ev_rv));
    CODE:
{
    isc_wait_for_event(status, &(imp_dbh->db), ev->epb_length, ev->event_buffer,
                       ev->result_buffer);
    if (ib_error_check(dbh, status))
    {
        do_error(dbh, 2, "ib_wait_event() error");
        XSRETURN_UNDEF;
    }
    else
    {
	ISC_ULONG ecount[15];
        isc_event_counts(ecount, ev->epb_length, ev->event_buffer,
                         ev->result_buffer);
        RETVAL = newHV();
        for (i = 0; i < ev->num; i++)
        {
            if (ecount[i])
            {
                DBI_TRACE_imp_xxh(imp_dbh, 2, (DBIc_LOGPIO(imp_dbh), "Event %s caught %lu times.\n", *(ev->names + i), (long unsigned)ecount[i]));
                svp = hv_store(RETVAL, *(ev->names + i), strlen(*(ev->names + i)),
                               newSViv(ecount[i]), 0);
                if (svp == NULL)
                    croak("Bad: key '%s' not stored", *(ev->names + i));
            }
        }
    }
}
    OUTPUT:
    RETVAL

void
_create_database(params)
    HV *params
  CODE:
{
    ISC_STATUS status[ISC_STATUS_LENGTH]; /* isc api status vector    */
    char *str;
    size_t len;
    int page_size;
    SV  *sql, **sv;
    unsigned short dialect;
    isc_db_handle db = 0;
    isc_tr_handle tr = 0;

    sv = hv_fetch(params, "db_path", 7, FALSE);
    if ((sv == NULL) || !SvOK(*sv))
        croak("Missing db_path");

    sql = sv_2mortal( newSVpv( "CREATE DATABASE '", 0 ) );
    str = SvPV( *sv, len );
    sv_catpvn( sql, str, len );
    sv_catpvn( sql, "'", 1 );

    sv = hv_fetch( params, "user", 4, FALSE );
    if ( (sv != NULL) && SvOK(*sv) ) {
        str = SvPV( *sv, len );
        sv_catpvn( sql, " USER '", 7 );
        sv_catpvn( sql, str, len );
        sv_catpvn( sql, "'", 1 );
    }

    sv = hv_fetch( params, "password", 8, FALSE );
    if ( (sv != NULL) && SvOK(*sv) ) {
        str = SvPV( *sv, len );
        sv_catpvn( sql, " PASSWORD '", 11 );
        sv_catpvn( sql, str, len );
        sv_catpvn( sql, "'", 1 );
    }

    sv = hv_fetch( params, "page_size", 9, FALSE );
    if ( (sv != NULL) && SvOK(*sv) ) {
        page_size = SvIV(*sv);
        sv_catpvf( sql, " PAGE_SIZE %d", page_size );
    }

    sv = hv_fetch( params, "character_set", 13, FALSE );
    if ( (sv != NULL) && SvOK(*sv) ) {
        str = SvPV_nolen(*sv);
        sv_catpvf( sql, " DEFAULT CHARACTER SET %s", str );
    }

    sv = hv_fetch( params, "dialect", 7, FALSE );
    if ( (sv != NULL) && SvOK(*sv) ) {
        dialect = SvIV(*sv);
    }
    else {
        dialect = DEFAULT_SQL_DIALECT;
    }

    str = SvPV(sql, len);

    isc_dsql_execute_immediate(
        status,
        &db, &tr,
        len, str,
        dialect, NULL );

    if( (str = ib_error_decode(status)) != NULL ) {
        croak("%s", str);
    }

    // disconnect from the just created database
    isc_detach_database( status, &db );
    if ( (str = ib_error_decode(status)) != NULL ) {
        warn("%s", str);
    }
}

void
_gfix(params)
    HV *params
  CODE:
{
    ISC_STATUS status[ISC_STATUS_LENGTH]; /* isc api status vector    */
    char *db_path;
    size_t db_path_len;
    unsigned short buffers = 0;
    short forced_writes = -1;
    char *user = NULL, *pwd = NULL;
    size_t user_len, pwd_len;
    char ISC_FAR *dpb_buffer, *dpb;
    short buflen = 0;
    SV  **sv;
    isc_db_handle db = 0;
    char *str;

    sv = hv_fetch(params, "db_path", 7, FALSE);
    if ((sv == NULL) || !SvOK(*sv))
        croak("Missing db_path");

    db_path = SvPV(*sv, db_path_len);

    if (( (sv = hv_fetch(params, "user", 4, FALSE)) != NULL) && SvOK(*sv)) {
        user = SvPV(*sv, user_len);
        DPB_PREP_STRING_LEN(buflen, user_len);
    }

    if (( (sv = hv_fetch(params, "password", 8, FALSE)) != NULL) && SvOK(*sv)) {
        pwd = SvPV(*sv, pwd_len);
        DPB_PREP_STRING_LEN(buflen, pwd_len);
    }

    /* the actual interesting stuff -- database parameters */

    if (((sv = hv_fetch(params, "buffers", 7, FALSE)) != NULL) && SvOK(*sv))
    {
        buffers = (unsigned short) SvIV(*sv);
        DPB_PREP_INTEGER(buflen);
    }

    if (((sv = hv_fetch(params, "forced_writes", 13, FALSE)) != NULL) && SvOK(*sv))
    {
        forced_writes = SvTRUE(*sv) ? 1 : 0;
        DPB_PREP_INTEGER(buflen);
    }

    /* add length of other parameters to needed buflen */
    buflen += 1; /* dbpversion */

    /* Allocate DPB */
    Newx(dpb_buffer, buflen, char);

    /* Fill DPB */
    dpb = dpb_buffer;
    *dpb++ = isc_dpb_version1;

    if ( user != NULL ) {
        DPB_FILL_STRING_LEN(dpb, isc_dpb_user_name, user, user_len);
    }

    if ( pwd != NULL ) {
        DPB_FILL_STRING_LEN(dpb, isc_dpb_password, pwd, pwd_len);
    }

    if (buffers)
    {
        DPB_FILL_INTEGER(dpb, isc_dpb_num_buffers, buffers);
    }

    if (forced_writes >= 0)
    {
        DPB_FILL_INTEGER(dpb, isc_dpb_force_write, forced_writes);
    }

    if ( (dpb-dpb_buffer) != buflen ) {
        fprintf(stderr, "# gfix: DPB length mismatch: %ld != %d\n", dpb-dpb_buffer, buflen);
        fflush(stderr);
        abort();
    }

    isc_attach_database(status,           /* status vector */
                        db_path_len,
                        db_path,
                        &db,
                        buflen,
                        dpb_buffer);

    /* freeing database parameter buffer */
    Safefree(dpb_buffer);

    /* return false on failed attach */
    if ( ( str = ib_error_decode(status)) != NULL )
        croak("gfix: %s", str);

    // disconnect from the just created database
    isc_detach_database( status, &db );
    if ( (str = ib_error_decode(status)) != NULL ) {
        warn("gfix/detach: %s", str);
    }
}


MODULE = DBD::Firebird     PACKAGE = DBD::Firebird::Event
PROTOTYPES: DISABLE

void
DESTROY(ev_rv)
    SV *ev_rv
    PREINIT:
    IB_EVENT *evh = (IB_EVENT *)SvPV_nolen(SvRV(ev_rv));
    int i;
    ISC_STATUS status[ISC_STATUS_LENGTH];
    CODE:
{
    DBI_TRACE_imp_xxh(evh->dbh, 2, (DBIc_LOGPIO(evh->dbh), "Entering DBD::Firebird::Event::DESTROY..\n"));
#ifdef DBI_USE_THREADS
	if (PERL_GET_CONTEXT != evh->dbh->context) {
		DBI_TRACE_imp_xxh(evh->dbh, 2, (DBIc_LOGPIO(evh->dbh),
			"DBD::Firebird::Event::DESTROY ignored because owned by thread %p not current thread %p\n",
			evh->dbh->context, (PerlInterpreter *)PERL_GET_CONTEXT)
		);
		XSRETURN(0);
	}
#endif
    for (i = 0; i < evh->num; i++)
        if (*(evh->names + i))
            Safefree(*(evh->names + i));
    if (evh->names)
        Safefree(evh->names);
    if (evh->perl_cb) {
        SvREFCNT_dec(evh->perl_cb);
        isc_cancel_events(status, &(evh->dbh->db), &(evh->id));
    }
    if (evh->event_buffer)
#if defined(INCLUDE_TYPES_PUB_H) || defined(FIREBIRD_IMPL_TYPES_PUB_H)
        isc_free((ISC_SCHAR*)evh->event_buffer);
#else
        isc_free(evh->event_buffer);
#endif
    if (evh->result_buffer)
#if defined(INCLUDE_TYPES_PUB_H) || defined(FIREBIRD_IMPL_TYPES_PUB_H)
        isc_free((ISC_SCHAR*)evh->result_buffer);
#else
        isc_free(evh->result_buffer);
#endif
}


MODULE = DBD::Firebird     PACKAGE = DBD::Firebird::Blob
PROTOTYPES: DISABLE

SV *
read(self, len = 65536)
    SV *self
    IV len
    PREINIT:
    FB_BLOB   *b = _fb_blob(self);
    imp_dbh_t *imp_dbh = (imp_dbh_t *) DBIh_COM(b->dbh);
    CODE:
{
    _fb_blob_clear_err(imp_dbh);
    if (len < 0)
        croak("read: the length must not be negative");
    RETVAL = ib_blob_get(b->dbh, b, imp_dbh, (STRLEN) len);
    if (RETVAL == NULL)
    {
        _fb_blob_failed(imp_dbh, "read");
        XSRETURN_UNDEF;
    }
}
    OUTPUT:
    RETVAL

int
write(self, data)
    SV *self
    SV *data
    PREINIT:
    FB_BLOB   *b = _fb_blob(self);
    imp_dbh_t *imp_dbh = (imp_dbh_t *) DBIh_COM(b->dbh);
    CODE:
{
    _fb_blob_clear_err(imp_dbh);
    RETVAL = ib_blob_put(b->dbh, b, imp_dbh, data);
    if (!RETVAL)
    {
        _fb_blob_failed(imp_dbh, "write");
        XSRETURN_UNDEF;
    }
}
    OUTPUT:
    RETVAL

int
close(self)
    SV *self
    PREINIT:
    FB_BLOB   *b = _fb_blob(self);
    imp_dbh_t *imp_dbh = (imp_dbh_t *) DBIh_COM(b->dbh);
    CODE:
{
    _fb_blob_clear_err(imp_dbh);
    /* a reader that was never opened has nothing to close */
    RETVAL = ib_blob_close(b->dbh, b, imp_dbh, 0);
    if (!RETVAL)
    {
        _fb_blob_failed(imp_dbh, "close");
        XSRETURN_UNDEF;
    }
}
    OUTPUT:
    RETVAL

SV *
length(self)
    SV *self
    PREINIT:
    FB_BLOB   *b = _fb_blob(self);
    imp_dbh_t *imp_dbh = (imp_dbh_t *) DBIh_COM(b->dbh);
    CODE:
{
    _fb_blob_clear_err(imp_dbh);
    RETVAL = ib_blob_length(b->dbh, b, imp_dbh);
    if (RETVAL == NULL)
    {
        _fb_blob_failed(imp_dbh, "length");
        XSRETURN_UNDEF;
    }
}
    OUTPUT:
    RETVAL

int
subtype(self)
    SV *self
    CODE:
    RETVAL = _fb_blob(self)->subtype;
    OUTPUT:
    RETVAL

int
is_writer(self)
    SV *self
    CODE:
    RETVAL = _fb_blob(self)->writer ? 1 : 0;
    OUTPUT:
    RETVAL

void
DESTROY(self)
    SV *self
    PREINIT:
    FB_BLOB *b = INT2PTR(FB_BLOB *, SvIV(SvRV(self)));
    CODE:
{
    /* in global destruction the dbh may be gone: only free memory */
    if (!PL_dirty && b->state == FB_BLOB_OPEN && SvROK(b->dbh))
    {
        imp_dbh_t *imp_dbh = (imp_dbh_t *) DBIh_COM(b->dbh);

        /* a writer's BLOB that was never bound is dropped */
        ib_blob_close(b->dbh, b, imp_dbh, 1);
    }
    SvREFCNT_dec(b->dbh);
    Safefree(b);
}


MODULE = DBD::Firebird     PACKAGE = DBD::Firebird::st

int
_batch_usable(sth)
    SV *sth
    CODE:
{
    D_imp_sth(sth);
    RETVAL = ib_batch_usable(sth, imp_sth);
}
    OUTPUT:
    RETVAL

SV *
_batch_execute(sth, tuples)
    SV *sth
    SV *tuples
    CODE:
{
    D_imp_sth(sth);
    AV *status;

    if (!SvROK(tuples) || SvTYPE(SvRV(tuples)) != SVt_PVAV)
        croak("_batch_execute: an array reference of rows is needed");
    status = ib_batch_execute(sth, imp_sth, (AV *) SvRV(tuples));
    RETVAL = status ? newRV_inc((SV *) status) : &PL_sv_undef;
}
    OUTPUT:
    RETVAL

int
_scroll_set(sth, op, arg)
    SV *sth
    int op
    int arg
    CODE:
{
    D_imp_sth(sth);
    RETVAL = ib_scroll_set(sth, imp_sth, op, arg);
}
    OUTPUT:
    RETVAL

int
cancel(sth)
    SV *sth
    CODE:
{
    D_imp_sth(sth);
    D_imp_dbh_from_sth;
    RETVAL = _fb_cancel(sth, imp_dbh);
}
    OUTPUT:
    RETVAL

SV*
ib_plan(sth, detailed = 0)
    SV *sth
    int detailed
    ALIAS:
    fb_plan = 1
    CODE:
{
    D_imp_sth(sth);
    char *plan;
    int   len, err;

    if (!imp_sth->stmt)
        XSRETURN_UNDEF;

    /* the detailed (explained) plan needs Firebird 3.0 */
    plan = _fb_sql_info_item(sth, imp_sth,
               detailed ? isc_info_sql_explain_plan : isc_info_sql_get_plan,
               &len, &err);
    if (!plan)
        XSRETURN_UNDEF;

    RETVAL = newSVpvn(plan, len);
    sv_catpvn(RETVAL, "\n", 1);
    Safefree(plan);
}
    OUTPUT:
    RETVAL

#*******************************************************************************

HV*
fb_statement_info(sth)
    SV *sth
    CODE:
{
    D_imp_sth(sth);
    static const char *stmt_types[] = {
        NULL, "select", "insert", "update", "delete", "ddl", "get_segment",
        "put_segment", "exec_procedure", "start_trans", "commit", "rollback",
        "select_for_upd", "set_generator", "savepoint"
    };
    char *val;
    int   len, err;

    if (!imp_sth->stmt)
        XSRETURN_UNDEF;

    RETVAL = newHV();
    sv_2mortal((SV *) RETVAL);

    val = _fb_sql_info_item(sth, imp_sth, isc_info_sql_stmt_type, &len, &err);
    if (err)
        XSRETURN_UNDEF;
    if (val)
    {
        IV t = len > 0 ? (IV) isc_vax_integer(val, (short) len) : 0;
        if (t > 0 && t < (IV) (sizeof(stmt_types) / sizeof(stmt_types[0])))
            (void)hv_store(RETVAL, "type", 4, newSVpv(stmt_types[t], 0), 0);
        else
            (void)hv_store(RETVAL, "type", 4, newSViv(t), 0);
        Safefree(val);
    }

    val = _fb_sql_info_item(sth, imp_sth, isc_info_sql_get_plan, &len, &err);
    if (err)
        XSRETURN_UNDEF;
    if (val)
    {
        /* the server starts plans with a newline */
        char *s = val;
        while (len > 0 && *s == '\n') { s++; len--; }
        (void)hv_store(RETVAL, "plan", 4, newSVpvn(s, len), 0);
        Safefree(val);
    }

    /* the rest is ignored by servers that do not know it */
    {
        static const struct { char item; const char *key; int is_int; } more[] = {
            { 26, "explain_plan",       0 },   /* isc_info_sql_explain_plan, FB 3.0 */
            { 28, "timeout_user",       1 },   /* isc_info_sql_stmt_timeout_user, FB 4.0 */
            { 29, "timeout_run",        1 },   /* isc_info_sql_stmt_timeout_run */
            { 32, "exec_path_blr_text", 0 },   /* isc_info_sql_exec_path_blr_text */
        };
        unsigned int i;
        for (i = 0; i < sizeof(more) / sizeof(more[0]); i++)
        {
            val = _fb_sql_info_item(sth, imp_sth, more[i].item, &len, &err);
            if (err)
                XSRETURN_UNDEF;
            if (!val)
                continue;
            if (more[i].is_int)
                (void)hv_store(RETVAL, more[i].key, strlen(more[i].key),
                    _fb_info_int(val, len), 0);
            else
            {
                char *s = val;
                int   l = len;
                while (l > 0 && *s == '\n') { s++; l--; }
                (void)hv_store(RETVAL, more[i].key, strlen(more[i].key),
                    newSVpvn(s, l), 0);
            }
            Safefree(val);
        }
    }
    SvREFCNT_inc((SV *) RETVAL);
}
    OUTPUT:
    RETVAL
    CLEANUP:
    SvREFCNT_dec(RETVAL);
