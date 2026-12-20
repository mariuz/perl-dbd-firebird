/*

   Copyright (c) 2011  Marius Popa <mapopa@gmail.com>
   Copyright (c) 2010  Mike Pomraning <mjp@pilcrow.madison.wi.us>
   Copyright (c) 1999-2008  Edwin Pratomo
   Portions Copyright (c) 2001-2005  Daniel Ritz
   Copyright (c) 2025  Damyan Ivanov <dmn@debian.org>

   You may distribute under the terms of either the GNU General Public
   License or the Artistic License, as specified in the Perl README file.

*/

#include <DBIXS.h>              /* installed by the DBI module  */

/* make it compile with DBI < 1.20 */
#ifndef SQL_TYPE_DATE
#  define SQL_TYPE_DATE    91
#endif
#ifndef SQL_TYPE_TIME
#  define SQL_TYPE_TIME    92
#endif
#ifndef SQL_BLOB
#  define SQL_BLOB         30
#endif
#ifndef SQL_ARRAY
#  define SQL_ARRAY        50
#endif


static const int DBI_SQL_CHAR       = SQL_CHAR;
static const int DBI_SQL_NUMERIC    = SQL_NUMERIC;
static const int DBI_SQL_DECIMAL    = SQL_DECIMAL;
static const int DBI_SQL_INTEGER    = SQL_INTEGER;
static const int DBI_SQL_SMALLINT   = SQL_SMALLINT;
static const int DBI_SQL_BIGINT     = SQL_BIGINT;
static const int DBI_SQL_FLOAT      = SQL_FLOAT;
static const int DBI_SQL_REAL       = SQL_REAL;
static const int DBI_SQL_DOUBLE     = SQL_DOUBLE;
static const int DBI_SQL_DATE       = SQL_DATE;
static const int DBI_SQL_TIME       = SQL_TIME;
static const int DBI_SQL_TIMESTAMP  = SQL_TIMESTAMP;
static const int DBI_SQL_VARCHAR    = SQL_VARCHAR;
static const int DBI_SQL_TYPE_TIME  = SQL_TYPE_TIME;
static const int DBI_SQL_TYPE_DATE  = SQL_TYPE_DATE;
static const int DBI_SQL_ARRAY      = SQL_ARRAY;
static const int DBI_SQL_BLOB       = SQL_BLOB;
static const int DBI_SQL_BOOLEAN    = SQL_BOOLEAN;

/* standard SQL/ODBC type codes used by ib_dbi_metadata */
#ifndef SQL_LONGVARCHAR
#  define SQL_LONGVARCHAR  (-1)
#endif
#ifndef SQL_LONGVARBINARY
#  define SQL_LONGVARBINARY (-4)
#endif
#ifndef SQL_TYPE_TIMESTAMP
#  define SQL_TYPE_TIMESTAMP 93
#endif
#ifndef SQL_TYPE_TIME_WITH_TIMEZONE
#  define SQL_TYPE_TIME_WITH_TIMEZONE 94
#endif
#ifndef SQL_TYPE_TIMESTAMP_WITH_TIMEZONE
#  define SQL_TYPE_TIMESTAMP_WITH_TIMEZONE 95
#endif
static const int DBI_SQL_LONGVARCHAR   = SQL_LONGVARCHAR;
static const int DBI_SQL_LONGVARBINARY = SQL_LONGVARBINARY;
static const int DBI_SQL_TYPE_TIMESTAMP = SQL_TYPE_TIMESTAMP;
static const int DBI_SQL_TYPE_TIME_TZ  = SQL_TYPE_TIME_WITH_TIMEZONE;
static const int DBI_SQL_TYPE_TIMESTAMP_TZ = SQL_TYPE_TIMESTAMP_WITH_TIMEZONE;

/* conflicts */

#undef  SQL_CHAR
#undef  SQL_NUMERIC
#undef  SQL_DECIMAL
#undef  SQL_INTEGER
#undef  SQL_SMALLINT
#undef  SQL_BIGINT
#undef  SQL_FLOAT
#undef  SQL_REAL
#undef  SQL_DOUBLE
#undef  SQL_DATE
#undef  SQL_TIME
#undef  SQL_TIMESTAMP
#undef  SQL_VARCHAR
#undef  SQL_TYPE_TIME
#undef  SQL_TYPE_DATE
#undef  SQL_ARRAY
#undef  SQL_BLOB
#undef  SQL_BOOLEAN

#ifdef __CYGWIN__
    #define _WIN32
    #define __stdcall __attribute__((stdcall))
    #define __cdecl __attribute__((cdecl))
    #include <ibase.h>
    #undef _WIN32
#else
    #include <ibase.h>
#endif
#include <time.h>

/* defines */

/* Firebird API 20 */
#if !defined(FB_API_VER) || FB_API_VER < 20
typedef void (*ISC_EVENT_CALLBACK)();
#endif

/*
 * Firebird 4.0+ TIME/TIMESTAMP WITH TIME ZONE support.
 * SQL type constants and C structs are defined in Firebird 4.0+ headers.
 * For older Firebird client libraries, we define them ourselves so the
 * code compiles and is ready when connecting to a Firebird 4+ server
 * through an upgraded client.
 *
 * Timezone ID encoding (from Firebird source TimeZoneUtil.cpp):
 *   ONE_DAY_OFFSET = 24 * 60 - 1 = 1439
 *   Offset zones:  time_zone <= ONE_DAY_OFFSET * 2 (i.e., <= 2878)
 *                  displacement_minutes = time_zone - ONE_DAY_OFFSET
 *   Named zones:   time_zone > 2878 (region-based, requires ICU timezone DB)
 *   GMT_ZONE:      time_zone = 65535 (UTC, displacement = 0)
 */
#ifndef SQL_TIMESTAMP_TZ
#  define SQL_TIMESTAMP_TZ_EX  32748
#  define SQL_TIME_TZ_EX       32750
#  define SQL_TIMESTAMP_TZ     32754
#  define SQL_TIME_TZ          32756

/* Structs for TIME/TIMESTAMP WITH TIME ZONE (Firebird 4.0+) */
typedef struct {
    ISC_TIME   utc_time;
    ISC_USHORT time_zone;
} ISC_TIME_TZ;

typedef struct {
    ISC_TIME   utc_time;
    ISC_USHORT time_zone;
    ISC_SHORT  ext_offset;
} ISC_TIME_TZ_EX;

typedef struct {
    ISC_TIMESTAMP utc_timestamp;
    ISC_USHORT    time_zone;
} ISC_TIMESTAMP_TZ;

typedef struct {
    ISC_TIMESTAMP utc_timestamp;
    ISC_USHORT    time_zone;
    ISC_SHORT     ext_offset;
} ISC_TIMESTAMP_TZ_EX;

#endif /* SQL_TIMESTAMP_TZ */

/* Timezone decoding constants (from Firebird TimeZoneUtil.cpp) */
#define FB_TZ_ONE_DAY_OFFSET  1439  /* 24*60 - 1, base for offset zone IDs */
#define FB_TZ_GMT_ZONE        65535 /* ISC_USHORT max = UTC */
#define FB_TZ_MAX_OFFSET_ZONE 2878  /* ONE_DAY_OFFSET * 2 */

#ifndef SQLDA_CURRENT_VERSION
#  define SQLDA_OK_VERSION SQLDA_VERSION1
#else
#  define SQLDA_OK_VERSION SQLDA_CURRENT_VERSION
#endif

#define IB_ALLOC_FAIL   2
#define IB_FETCH_ERROR  1

/* Maximum length for date/time/timestamp string literals passed as bind parameters.
 * Must be at least 32 to accommodate "YYYY-MM-DD HH:MM:SS.NNNN +HH:MM" (32 chars)
 * plus a NUL terminator in a 101-byte buffer.
 */
#define MAX_DATETIME_CHAR_LEN 100

/*
 * Firebird 4.0+: INT128 (also used for NUMERIC/DECIMAL with precision
 * 19..38) and DECFLOAT(16) / DECFLOAT(34).  Defined here so that the driver
 * also builds with older client headers; values from Firebird's sqlda_pub.h.
 *
 * These columns and parameters are exchanged with the server as text (see
 * ib_coerce_to_text): Firebird converts exactly, and Perl has no native
 * 128-bit integer or decimal floating point type anyway.
 */
#ifndef SQL_INT128
#  define SQL_INT128 32752
#endif
#ifndef SQL_DEC16
#  define SQL_DEC16  32760
#endif
#ifndef SQL_DEC34
#  define SQL_DEC34  32762
#endif

/* longest text form: DECFLOAT(34) "-1.234567890123456789012345678901234E-6143"
 * is 42 characters, NUMERIC(38,38) "-0.<38 digits>" is 41 */
#define IB_NUMERIC_TEXT_LEN 64

/* i-th select-list item as described by the server (before coercion) */
#define OUT_DESC_P(imp_sth, i) \
    ((imp_sth)->out_desc ? &(imp_sth)->out_desc[i] : &(imp_sth)->out_sqlda->sqlvar[i])
#define OUT_DESC(imp_sth, i) (*OUT_DESC_P(imp_sth, i))

#ifndef ISC_STATUS_LENGTH
#  define ISC_STATUS_LENGTH 20
#endif

#ifndef SvPV_nolen
#  define SvPV_nolen(sv) SvPV(sv, na)
#endif

#define FREE_SETNULL(ptr) \
do {                      \
    if (ptr)              \
    {                     \
        Safefree(ptr);    \
        ptr = NULL;       \
    }                     \
} while (0)

#define DPB_FILL_BYTE(dpb, code, byte)  \
do {                                    \
    *dpb++ = code;                      \
    *dpb++ = 1;                         \
    *dpb++ = byte;                      \
} while (0)

#define DPB_FILL_INTEGER(dpb, code, integer)    \
do {                                            \
    ISC_LONG tmp = integer;                     \
    *dpb++ = code;                              \
    *dpb++ = sizeof(tmp);                                  \
    tmp = isc_vax_integer((char *) &tmp, sizeof(tmp));    \
    Copy(&tmp, dpb, 1, ISC_LONG);            \
    dpb += sizeof(tmp);                         \
} while (0)

#define DPB_FILL_STRING(dpb, code, string)  \
    DPB_FILL_STRING_LEN(dpb, code, string, strlen(string) )

#define DPB_FILL_STRING_LEN(dpb, code, string, len) \
do {                                                \
    if ( len > 255 )                                \
        croak("DPB string too long (%ld)", (size_t) len);     \
    *dpb++ = code;                                  \
    *dpb++ = len;                                   \
    strncpy(dpb, string, (size_t) len);             \
    dpb += len;                                     \
} while (0)

#define DPB_PREP_BYTE(buflen)       \
do {                                \
    /* code, length, data */        \
    buflen += 3;                    \
} while (0)

#define DPB_PREP_INTEGER(buflen)    \
do {                                \
    buflen += sizeof(ISC_LONG) + 2; \
} while (0)

#define DPB_PREP_STRING(buflen, string) \
    DPB_PREP_STRING_LEN(buflen, strlen(string))

#define DPB_PREP_STRING_LEN(buflen, len)    \
do {                                        \
    buflen += len + 2;                      \
} while (0)


#  define TIMESTAMP_FPSECS(value) \
   (long)(((ISC_TIMESTAMP *)value)->timestamp_time % ISC_TIME_SECONDS_PRECISION)
#  define TIMESTAMP_ADD_FPSECS(value, inc) \
   ((ISC_TIMESTAMP *)value)->timestamp_time += (inc % ISC_TIME_SECONDS_PRECISION)

#  define TIME_FPSECS(value) \
   (long)((*(ISC_TIME *)value) % ISC_TIME_SECONDS_PRECISION)
#  define TIME_ADD_FPSECS(value, inc) \
   (*(ISC_TIME *)value) += (inc % ISC_TIME_SECONDS_PRECISION)

#  define TIMESTAMP_TZ_FPSECS(value) \
   (long)(((ISC_TIMESTAMP_TZ *)value)->utc_timestamp.timestamp_time % ISC_TIME_SECONDS_PRECISION)
#  define TIME_TZ_FPSECS(value) \
   (long)(((ISC_TIME_TZ *)value)->utc_time % ISC_TIME_SECONDS_PRECISION)


#ifndef NO_TRACE_MSGS
#  define DBI_TRACE(level, args) \
do {                             \
    if (DBIS->debug >= level)    \
        PerlIO_printf args ;     \
} while (0)
#  define DBI_TRACE_imp_xxh(imp_xxh, level, args) \
do { \
    if (DBIc_TRACE_LEVEL(imp_xxh) >= level) \
        PerlIO_printf args;             \
} while (0)
#else
#  define DBI_TRACE(level, args) do {} while (0)
#  define DBI_TRACE_imp_xxh(imp_xxh, level, args) do {} while (0)
#endif

#define BLOB_SEGMENT        (256)
#define DEFAULT_SQL_DIALECT (3)
#define INPUT_XSQLDA        (1)
#define OUTPUT_XSQLDA       (0)
#define PLAN_BUFFER_LEN     2048

#define SUCCESS             (0)
#define FAILURE             (-1)

/*
 * Hardcoded limit on the length of a Blob that can be fetched into a scalar.
 * If you want to fetch Blobs that are bigger, write your own Perl
 */

#define MAX_EVENTS          15

typedef enum { ACTIVE, INACTIVE } IB_EVENT_STATE;

/****************/
/* data types   */
/****************/

/* An event handle. It is the string of the object's SV, and is only used by
   the thread of the program: see "Event callbacks" in dbdimp.c */
typedef struct ib_event_st
{
    imp_dbh_t       *dbh;               /* pointer to parent dbh, NULL once
                                           the connection has ended */
    SV              *self;              /* the object; a new thread has a copy
                                           of the string with another SV */
    struct ib_event_st *next;           /* event handles of the same dbh */
#if defined(INCLUDE_TYPES_PUB_H) || defined(FIREBIRD_IMPL_TYPES_PUB_H)
    ISC_UCHAR       *event_buffer;
    ISC_UCHAR       *result_buffer;
#else
    char ISC_FAR    *event_buffer;
    char ISC_FAR    *result_buffer;
#endif
    char ISC_FAR * ISC_FAR *names;      /* names of events of interest */
    unsigned short  num;                /* number of events of interest */
    short           epb_length;         /* length of event parameter buffer */
    SV              *perl_cb;           /* perl callback for this event */
    IB_EVENT_STATE  state;
    char            exec_cb;            /* the callback is running */
} IB_EVENT;

/* Define driver handle data structure */
struct imp_drh_st
{
    dbih_drc_t com;     /* MUST be first element in structure */
};

/* Define dbh implementor data structure */
struct imp_dbh_st
{
    dbih_dbc_t      com;                /* MUST be first element in structure */
    isc_db_handle   db;
    isc_tr_handle   tr;
    char ISC_FAR    *tpb_buffer;        /* transaction parameter buffer */
    unsigned short  tpb_length;         /* length of tpb_buffer */
    unsigned short  sqldialect;         /* default sql dialect */
    char            soft_commit;        /* use soft commit ? */
    char            *ib_charset;
    bool            ib_enable_utf8;
    bool            ib_bignum;          /* INT128/DECFLOAT as Math::Big* */
    bool            ib_dbi_metadata;    /* DBI-style TYPE/PRECISION/SCALE */
    bool            ib_auto_returning;  /* add RETURNING <identity> to INSERT */
    unsigned long   timeout;            /* fb_timeout: default statement
                                           timeout in ms for new statements */
    bool            timeout_set;        /* fb_timeout was set */
    int             ods;                /* on-disk structure (major), 0 = not
                                           asked yet: see ib_has_schemas */
    SV              *last_returning;   /* RV to AV of
                                           [table, column, value, schema]
                                           from the last INSERT/UPDATE/...
                                           RETURNING (for last_insert_id) */

    bool            no_batch;           /* the server has no batches
                                           (Firebird 3): execute_array runs
                                           statements one by one */
    unsigned int    sth_ddl;            /* number of open DDL statments */
    imp_sth_t       *first_sth;         /* pointer to first statement */
    imp_sth_t       *last_sth;          /* pointer to last statement */
    IB_EVENT        *first_event;       /* event handles */

#if defined(USE_THREADS) || defined(USE_ITHREADS) || defined(MULTIPLICITY)
    void            *context;           /* perl context for threads / multiplicity */
#endif

    /* per dbh default strftime() formats */
    char            *dateformat;
    char            *timestampformat;
    char            *timeformat;

    unsigned char   *charset_bytes_per_char;

    /* streaming BLOBs (DBD::Firebird::Blob) */
    unsigned long   tr_serial;          /* number of the current transaction:
                                           a BLOB handle is only valid in the
                                           transaction it was opened in */
    unsigned int    open_blobs;         /* BLOB handles open in it */
    unsigned long   blob_tr_serial;     /* transaction started by a BLOB
                                           reader under AutoCommit: committed
                                           when its last BLOB is closed */
};

/* Define sth implementor data structure */
struct imp_sth_st
{
    dbih_stc_t      com;                /* MUST be first element in structure */
    isc_stmt_handle stmt;
    XSQLDA          *out_sqlda;         /* for storing select-list items */
    XSQLDA          *in_sqlda;          /* for storing placeholder values */
    XSQLVAR         *out_desc;          /* select-list items as described by
                                           the server, before any coercion
                                           (used for TYPE, SCALE, PRECISION) */
    AV              *out_names;         /* full names of the select-list
                                           items, NULL until needed: see
                                           ib_st_name */
    AV              *in_names;          /* the same for the parameters */
    AV              *out_arrays;        /* descriptors of ARRAY select-list
                                           items, NULL until needed */
    AV              *in_arrays;         /* ... and of ARRAY parameters */
    XSQLVAR         *in_desc;           /* parameters as described by the
                                           server; binding a value may coerce
                                           an XSQLVAR (e.g. a date to text),
                                           the next bind starts from this */
    char            *cursor_name;
    long            type;               /* statement type */
    bool            dml_returning;      /* INSERT/UPDATE/DELETE/MERGE ...
                                           RETURNING (one row) */
    bool            returning_none;     /* one row RETURNING that changed no
                                           row: no row to fetch (the server
                                           sends one of NULLs before 5.0) */
    bool            dml_cursor;         /* INSERT/UPDATE/DELETE/MERGE ...
                                           RETURNING of several rows, fetched
                                           through a cursor (Firebird 5.0+) */
    bool            auto_returning;     /* RETURNING added by the driver
                                           (ib_auto_returning): the row is
                                           kept for last_insert_id only */
    unsigned long   timeout;            /* fb_timeout in ms, 0 = none */
    bool            timeout_set;        /* pass timeout on at execute */
    char            count_item;
    int             affected;           /* number of affected rows */

    char            *dateformat;
    char            *timestampformat;
    char            *timeformat;
    imp_sth_t       *prev_sth;                /* pointer to prev statement */
    imp_sth_t       *next_sth;                /* pointer to next statement */
    HV              *param_values;      /* For storing the ParamValues attribute */
    bool            blob_stream;        /* fb_blob_stream: fetch BLOB columns
                                           as DBD::Firebird::Blob objects */
    bool            scrollable;         /* fb_scrollable: a SELECT opened as
                                           a scrollable cursor */
    void            *scroll_rs;         /* its IResultSet, while open */
    void            *scroll_meta;       /* IMessageMetadata of its rows */
    unsigned char   *scroll_msg;        /* the buffer a row is fetched to */
    int             scroll_op;          /* the next fetch: IB_SCROLL_* */
    int             scroll_arg;         /* its position or offset */
};

/* where the next fetch of a scrollable cursor goes ($sth->func('fb_scroll')) */
enum { IB_SCROLL_NEXT, IB_SCROLL_PRIOR, IB_SCROLL_FIRST, IB_SCROLL_LAST,
       IB_SCROLL_ABSOLUTE, IB_SCROLL_RELATIVE };

/* a streaming BLOB: DBD::Firebird::Blob, from a fetch with fb_blob_stream
   (reader) or from $dbh->func('fb_blob_create') (writer) */
#define FB_BLOB_CLASS   "DBD::Firebird::Blob"

typedef enum { FB_BLOB_NEW, FB_BLOB_OPEN, FB_BLOB_CLOSED } FB_BLOB_STATE;

typedef struct
{
    SV              *dbh;               /* RV to the (outer) dbh */
    isc_blob_handle handle;
    ISC_QUAD        id;
    unsigned long   tr_serial;          /* transaction of the open handle (and
                                           of a writer's new BLOB id) */
    FB_BLOB_STATE   state;
    bool            writer;
    bool            eof;
    short           subtype;            /* of the column read from */
    ISC_LONG        length;             /* reader: total length (-1 unknown),
                                           writer: bytes written */
    unsigned char   carry[4];           /* reader, UTF-8 text: the start of a
                                           character split by a read */
    int             ncarry;
} FB_BLOB;


/* newer header file defines the struct already */
typedef struct dbd_vary
{
    short vary_length;
    char  vary_string [1];
} DBD_VARY;


/* These defines avoid name clashes for multiple statically linked DBD's */
#define dbd_init            ib_init
#define dbd_discon_all      ib_discon_all
#define dbd_db_login        ib_db_login
#define dbd_db_login6       ib_db_login6
#define dbd_db_do           ib_db_do
#define dbd_db_commit       ib_db_commit
#define dbd_db_rollback     ib_db_rollback
#define dbd_db_disconnect   ib_db_disconnect
#define dbd_db_destroy      ib_db_destroy
#define dbd_db_STORE_attrib ib_db_STORE_attrib
#define dbd_db_FETCH_attrib ib_db_FETCH_attrib
#define dbd_st_prepare      ib_st_prepare
#define dbd_st_rows         ib_st_rows
#define dbd_st_execute      ib_st_execute
#define dbd_st_fetch        ib_st_fetch
#define dbd_st_finish       ib_st_finish
#define dbd_st_destroy      ib_st_destroy
#define dbd_st_blob_read    ib_st_blob_read
#define dbd_st_STORE_attrib ib_st_STORE_attrib
#define dbd_st_FETCH_attrib ib_st_FETCH_attrib
#define dbd_bind_ph         ib_bind_ph

void    do_error _((SV *h, int rc, char *what));

void    ib_event_boot(void);
void    ib_event_link(imp_dbh_t *imp_dbh, IB_EVENT *ev);
int     ib_event_start(SV *dbh, imp_dbh_t *imp_dbh, IB_EVENT *ev);
void    ib_event_stop(IB_EVENT *ev);
void    ib_event_free(IB_EVENT *ev);
void    ib_events_end(imp_dbh_t *imp_dbh);

void    dbd_init     _((dbistate_t *dbistate));
void    dbd_preparse _((SV *sth, imp_sth_t *imp_sth, char *statement));
int     dbd_describe _((SV *sth, imp_sth_t *imp_sth));
int     dbd_db_ping   (SV *dbh);
SV *    dbd_db_identity_column(imp_dbh_t *imp_dbh, const char *table, STRLEN len,
                               const char *schema, STRLEN schema_len);

char* ib_error_decode(const ISC_STATUS *status);
int ib_error_check(SV *h, ISC_STATUS *status);

int ib_start_transaction   (SV *h, imp_dbh_t *imp_dbh);
int ib_commit_transaction  (SV *h, imp_dbh_t *imp_dbh);
int ib_rollback_transaction(SV *h, imp_dbh_t *imp_dbh);
long ib_rows(SV *xxh, isc_stmt_handle *h_stmt, char count_type);
long ib_rows_dml(SV *xxh, isc_stmt_handle *h_stmt);
void ib_cleanup_st_prepare (imp_sth_t *imp_sth);
int     ib_scroll_set(SV *sth, imp_sth_t *imp_sth, int op, int arg);
int     ib_batch_usable(SV *sth, imp_sth_t *imp_sth);
AV     *ib_batch_execute(SV *sth, imp_sth_t *imp_sth, AV *tuples);

FB_BLOB *ib_blob_set(SV *sv, imp_dbh_t *imp_dbh, const ISC_QUAD *id,
                     short subtype, int writer);
int  ib_blob_close(SV *h, FB_BLOB *b, imp_dbh_t *imp_dbh, int cancel);
int  ib_blob_live(FB_BLOB *b, imp_dbh_t *imp_dbh);
SV  *ib_blob_create(SV *h, imp_dbh_t *imp_dbh);
int  ib_blob_put(SV *h, FB_BLOB *b, imp_dbh_t *imp_dbh, SV *data);
SV  *ib_blob_get(SV *h, FB_BLOB *b, imp_dbh_t *imp_dbh, STRLEN want);
SV  *ib_blob_length(SV *h, FB_BLOB *b, imp_dbh_t *imp_dbh);
void maybe_upgrade_to_utf8(imp_dbh_t *imp_dbh, SV *sv);

SV* dbd_db_quote(SV* dbh, SV* str, SV* type);

/* end */
