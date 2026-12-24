/*
 * DBD::FirebirdCpp::API - the calls of DBD::FirebirdCpp, on fb-cpp
 * (https://github.com/asfernandes/fb-cpp), a C++ wrapper of the OO API of
 * Firebird 3.0 and later.
 *
 * Attachments, transactions, statements and BLOBs. The values of a row are
 * read here, in C++; the rest of the driver is in Perl, shared with the
 * other drivers (DBD::Firebird::Driver).
 *
 * You may distribute under the terms of either the GNU General Public
 * License or the Artistic License, as specified in the Perl README file.
 */

#include <cstdint>
#include <cstdio>
#include <cstring>
#include <memory>
#include <optional>
#include <string>
#include <vector>
#include <unistd.h>

/* MakeMaker defines VERSION and XS_VERSION, names that fb-cpp also has */
#pragma push_macro("VERSION")
#pragma push_macro("XS_VERSION")
#undef VERSION
#undef XS_VERSION
#include "fb-cpp/fb-cpp.h"
#pragma pop_macro("XS_VERSION")
#pragma pop_macro("VERSION")
#include <ibase.h>

extern "C" {
#define PERL_NO_GET_CONTEXT
#include "EXTERN.h"
#include "perl.h"
#include "XSUB.h"
}

/* perl.h defines some names that the C++ library also has */
#undef do_open
#undef do_close

namespace fb = Firebird;
using namespace fbcpp;

/* ---- the client: one for the process ---- */

static Client &client()
{
    static Client c{fb::fb_get_master_interface()};
    return c;
}

/* ---- the objects behind the Perl handles ---- */

/* The objects of a connection belong to the process that made it: in a
   forked child they are left alone (not detached, rolled back or freed),
   which would end the parent's connection. */
struct Att
{
    std::unique_ptr<Attachment> att;
    pid_t pid = getpid();
    bool mine() const { return pid == getpid(); }
};

struct Tr
{
    Att *att;
    std::unique_ptr<Transaction> tr;
    pid_t pid = getpid();
};

/* a parameter in the input message of the driver */
struct Param
{
    unsigned type;          /* SQL_VARYING, or SQL_BLOB, SQL_BOOLEAN, SQL_ARRAY as they are */
    unsigned offset, null_offset, length;
};

/* A statement. Its parameters go to the server as text, which the server
   converts, as with the other drivers (fb-cpp converts text itself, and
   takes less: " 4" for an INTEGER, '17:14' for a TIME): an input message of
   the driver's own. Its cursor is the driver's too, which fetches into
   fb-cpp's output message, where fb-cpp reads the values. */
struct St
{
    Att *att;
    std::unique_ptr<Statement> st;
    bool pending = false;       /* execute fetched a row that fetch has not given */
    bool scrollable = false;
    fb::IMessageMetadata *in_meta = nullptr;
    std::vector<unsigned char> in_msg;
    std::vector<Param> params;
    fb::IResultSet *rs = nullptr;
    pid_t pid = getpid();

    void release_cursor()
    {
        if (rs)
            rs->release();
        rs = nullptr;
    }

    ~St()
    {
        release_cursor();
        if (in_meta)
            in_meta->release();
    }
};

template <typename T> static SV *wrap(pTHX_ T *p, const char *cls)
{
    SV *sv = newSV(0);
    sv_setref_pv(sv, cls, (void *) p);
    return sv;
}

template <typename T> static T *unwrap(pTHX_ SV *sv, const char *cls)
{
    if (!SvROK(sv) || !sv_derived_from(sv, cls))
        croak("not a %s", cls);
    T *p = INT2PTR(T *, SvIV(SvRV(sv)));
    if (!p)
        croak("%s: already freed", cls);
    return p;
}

/* ---- errors: a DBD::FirebirdCpp::API::Error with code, state, message ---- */

static void throw_error(pTHX_ long code, const std::string &state, const std::string &message)
{
    HV *hv = newHV();
    (void) hv_stores(hv, "code", newSViv(code));
    (void) hv_stores(hv, "state", newSVpvn(state.data(), state.size()));
    (void) hv_stores(hv, "message", newSVpvn(message.data(), message.size()));
    SV *err = sv_bless(newRV_noinc((SV *) hv), gv_stashpv("DBD::FirebirdCpp::API::Error", GV_ADD));
    croak_sv(sv_2mortal(err));
}

/* an error of Firebird as the XS driver gives it: the SQLCODE, its text
   and the lines of the status vector, and the SQLSTATE */
static void status_error(const ISC_STATUS *status, long &code, std::string &state, std::string &message)
{
    char msg[1024];
    message.clear();
    code = isc_sqlcode(status);
    if (code) {
        isc_sql_interprete((short) code, msg, sizeof msg);
        message = msg;
    }
    const ISC_STATUS *pv = status;
    while (fb_interpret(msg, sizeof msg, &pv) > 0) {
        if (!message.empty())
            message += "\n-";
        message += msg;
    }
    char st[8] = "";
    fb_sqlstate(st, status);
    state = *st ? st : "HY000";
}

static void database_error(const DatabaseException &e, long &code, std::string &state, std::string &message)
{
    std::vector<ISC_STATUS> v(e.getErrors().begin(), e.getErrors().end());
    v.push_back(isc_arg_end);
    status_error(v.data(), code, state, message);
    if (message.empty())
        message = e.what();
    if (!code)
        code = e.getErrorCode() ? (long) e.getErrorCode() : -1;
}

/* an exception of fb-cpp as code, state and message */
static void exception_error(long &code, std::string &state, std::string &message)
{
    try {
        throw;
    }
    catch (const DatabaseException &e) {
        database_error(e, code, state, message);
    }
    catch (const std::exception &e) {
        code = -1;
        state = "HY000";
        message = e.what();
    }
}

/* run a call of fb-cpp; its exceptions become Perl errors. (The croak is
   outside the catch: a longjmp must not cross C++ frames with destructors.) */
#define TRY try {
#define CATCH                                                                  \
    }                                                                          \
    catch (...)                                                                \
    {                                                                          \
        exception_error(code, state, message);                                 \
        failed = true;                                                         \
    }                                                                          \
    if (failed)                                                                \
        throw_error(aTHX_ code, state, message);

#define DECLARE_ERROR                                                          \
    long code = 0;                                                             \
    std::string state, message;                                                \
    bool failed = false;

static std::vector<std::uint8_t> bytes_of(pTHX_ SV *sv)
{
    std::vector<std::uint8_t> v;
    if (SvOK(sv)) {
        STRLEN len;
        const char *p = SvPVbyte(sv, len);
        v.assign(p, p + len);
    }
    return v;
}

static std::string string_of(pTHX_ SV *sv)
{
    STRLEN len;
    const char *p = SvPVbyte(sv, len);
    return std::string(p, len);
}

/* ---- descriptions of columns and parameters ---- */

static SV *describe(pTHX_ const std::vector<Descriptor> &descriptors)
{
    AV *av = newAV();
    for (const auto &d : descriptors) {
        HV *hv = newHV();
        (void) hv_stores(hv, "name", newSVpvn(d.name.data(), d.name.size()));
        (void) hv_stores(hv, "relation", newSVpvn(d.relation.data(), d.relation.size()));
        (void) hv_stores(hv, "alias", newSVpvn(d.alias.data(), d.alias.size()));
        (void) hv_stores(hv, "owner", newSVpvn(d.owner.data(), d.owner.size()));
        (void) hv_stores(hv, "type", newSViv((IV) d.originalType));
        (void) hv_stores(hv, "subtype", newSViv(d.subType));
        (void) hv_stores(hv, "scale", newSViv(d.scale));
        (void) hv_stores(hv, "length", newSVuv(d.length));
        (void) hv_stores(hv, "nullable", newSViv(d.isNullable ? 1 : 0));
        (void) hv_stores(hv, "charset", newSVuv(d.charSetId));
        av_push(av, newRV_noinc((SV *) hv));
    }
    return newRV_noinc((SV *) av);
}

/* ---- values of a row ---- */

/* a BLOB, up to max bytes (the driver reads LongReadLen + 1: more is too much) */
static std::string read_blob(Att *a, Tr *t, const BlobId &id, size_t max)
{
    Blob blob{*a->att, *t->tr, id};
    std::string data;
    std::vector<std::byte> buf(65535);
    while (data.size() < max) {
        size_t want = max - data.size() < buf.size() ? max - data.size() : buf.size();
        unsigned n = blob.read(std::span<std::byte>(buf.data(), want));
        if (!n)
            break;
        data.append(reinterpret_cast<const char *>(buf.data()), n);
    }
    blob.close();
    return data;
}

/* text as characters, when it is UTF-8 and the program asked for them */
static SV *text_sv(pTHX_ const char *p, STRLEN len, bool utf8)
{
    SV *sv = newSVpvn(p, len);
    if (utf8 && !is_utf8_invariant_string((const U8 *) p, len) && is_utf8_string((const U8 *) p, len))
        SvUTF8_on(sv);
    return sv;
}

static SV *pair_sv(pTHX_ SV *a, SV *b, SV *c = nullptr)
{
    AV *av = newAV();
    av_push(av, a);
    av_push(av, b);
    if (c)
        av_push(av, c);
    return newRV_noinc((SV *) av);
}

/* How a row is read: the options of the statement handle */
struct Fetch
{
    bool utf8;          /* text as characters (ib_enable_utf8) */
    size_t blob_max;    /* the bytes of a BLOB to read: LongReadLen + 1 */
};

/* a column of the current row, as the Perl side of the driver finishes it
   (DBD::Firebird::Driver): a date as its days since 1858-11-17, a time as
   1/10000 s, a timestamp as [ days, time ], the time zone types with the
   zone, NUMERIC as text with all its decimals, a BLOB as its bytes */
static SV *column_sv(pTHX_ St *s, Tr *t, unsigned i, const Descriptor &d, const Fetch &f)
{
    Statement &st = *s->st;
    if (st.isNull(i))
        return newSV(0);

    const std::byte *data = st.getOutputMessage().data() + d.offset;

    switch (d.adjustedType) {
    case DescriptorAdjustedType::INT16:
    case DescriptorAdjustedType::INT32:
    case DescriptorAdjustedType::INT64:
        if (d.scale == 0) {
            std::int64_t v = d.adjustedType == DescriptorAdjustedType::INT16
                ? *reinterpret_cast<const std::int16_t *>(data)
                : d.adjustedType == DescriptorAdjustedType::INT32
                    ? *reinterpret_cast<const std::int32_t *>(data)
                    : *reinterpret_cast<const std::int64_t *>(data);
            return newSViv((IV) v);
        }
        else {
            /* NUMERIC(p, s): the digits with all s decimals, as the XS driver */
            std::int64_t v = d.adjustedType == DescriptorAdjustedType::INT16
                ? *reinterpret_cast<const std::int16_t *>(data)
                : d.adjustedType == DescriptorAdjustedType::INT32
                    ? *reinterpret_cast<const std::int32_t *>(data)
                    : *reinterpret_cast<const std::int64_t *>(data);
            int scale = -d.scale;
            bool neg = v < 0;
            unsigned long long u = neg ? 0ULL - (unsigned long long) v : (unsigned long long) v;
            char digits[32];
            int n = snprintf(digits, sizeof digits, "%0*llu", scale + 1, u);
            std::string out;
            if (neg)
                out += '-';
            out.append(digits, n - scale);
            out += '.';
            out.append(digits + n - scale, scale);
            return newSVpvn(out.data(), out.size());
        }

    case DescriptorAdjustedType::FLOAT:
        return newSVnv(*reinterpret_cast<const float *>(data));

    case DescriptorAdjustedType::DOUBLE:
        return newSVnv(*reinterpret_cast<const double *>(data));

    case DescriptorAdjustedType::BOOLEAN: {
        bool b = *reinterpret_cast<const std::uint8_t *>(data) != 0;
#if PERL_REVISION > 5 || PERL_REVISION == 5 && PERL_VERSION >= 36
        return newSVsv(boolSV(b));    /* a boolean, as the other drivers */
#else
        return newSViv(b ? 1 : 0);
#endif
    }

    case DescriptorAdjustedType::STRING: {
        /* the adjusted type is VARCHAR: a length and the bytes. (CHAR in a
           character set of several bytes is cut to its characters in Perl.) */
        std::uint16_t len = *reinterpret_cast<const std::uint16_t *>(data);
        return text_sv(aTHX_ reinterpret_cast<const char *>(data) + 2, len, f.utf8);
    }

    case DescriptorAdjustedType::DATE:
        return newSViv(*reinterpret_cast<const ISC_DATE *>(data));

    case DescriptorAdjustedType::TIME:
        return newSVuv(*reinterpret_cast<const ISC_TIME *>(data));

    case DescriptorAdjustedType::TIMESTAMP: {
        const ISC_TIMESTAMP *ts = reinterpret_cast<const ISC_TIMESTAMP *>(data);
        return pair_sv(aTHX_ newSViv(ts->timestamp_date), newSVuv(ts->timestamp_time));
    }

    case DescriptorAdjustedType::TIME_TZ: {
        const ISC_TIME_TZ *tz = reinterpret_cast<const ISC_TIME_TZ *>(data);
        return pair_sv(aTHX_ newSVuv(tz->utc_time), newSVuv(tz->time_zone));
    }

    case DescriptorAdjustedType::TIMESTAMP_TZ: {
        const ISC_TIMESTAMP_TZ *tz = reinterpret_cast<const ISC_TIMESTAMP_TZ *>(data);
        return pair_sv(aTHX_ newSViv(tz->utc_timestamp.timestamp_date),
            newSVuv(tz->utc_timestamp.timestamp_time), newSVuv(tz->time_zone));
    }

    case DescriptorAdjustedType::BLOB: {
        BlobId id;
        std::memcpy(&id.id, data, sizeof id.id);
        std::string bytes = read_blob(s->att, t, id, f.blob_max);
        return text_sv(aTHX_ bytes.data(), bytes.size(), f.utf8 && d.subType == 1);
    }

    case DescriptorAdjustedType::ARRAY:
        return newSV(0);    /* (not read yet) */

    default: {
        /* INT128, DECFLOAT, the time zones: fb-cpp makes the text */
        auto v = st.getString(i);
        if (v)
            return newSVpvn(v->data(), v->size());
        return newSV(0);
    }
    }
    return newSV(0);
}

/* the values of a row of parameters, as bytes: read before any call of
   fb-cpp, so that no Perl call is inside a try */
typedef std::vector<std::optional<std::string>> Values;

static Values values_of(pTHX_ AV *av, size_t n)
{
    Values v(n);
    for (size_t i = 0; i < n; i++) {
        SV **svp = av_fetch(av, i, 0);
        if (svp && SvOK(*svp)) {
            /* the bytes: UTF-8 for a string of characters */
            STRLEN len;
            const char *p = SvPV(*svp, len);
            v[i] = std::string(p, len);
        }
    }
    return v;
}

/* the bytes of a value of a parameter sent as text, which the server converts */
static const unsigned TEXT_LENGTH = 255;

/* the input message of the driver: the parameters as text (VARCHAR), but a
   BLOB, a BOOLEAN and an ARRAY as they are; text in its character set */
static void text_params(St *s)
{
    impl::StatusWrapper status{client()};
    auto handle = s->st->getStatementHandle();
    fb::IMessageMetadata *orig = handle->getInputMetadata(&status);
    fb::IMetadataBuilder *b = nullptr;
    try {
        unsigned n = orig->getCount(&status);
        b = orig->getBuilder(&status);
        for (unsigned i = 0; i < n; i++) {
            unsigned type = orig->getType(&status, i);
            if (type == SQL_BLOB || type == SQL_BOOLEAN || type == SQL_ARRAY)
                continue;
            b->setType(&status, i, SQL_VARYING);
            if (type == SQL_VARYING) {
                /* not the length of the column: a server before 6.0 checks a
                   value that it need not convert in the first row of a batch
                   only, and stores longer ones of the other rows (as
                   DBD::FirebirdPP) */
                b->setLength(&status, i, orig->getLength(&status, i) + 1);
            }
            else if (type != SQL_TEXT) {
                b->setLength(&status, i, TEXT_LENGTH);
                b->setCharSet(&status, i, 0);    /* NONE */
                b->setScale(&status, i, 0);
                b->setSubType(&status, i, 0);
            }
        }
        s->in_meta = b->getMetadata(&status);
        b->release();
        b = nullptr;
        orig->release();
        orig = nullptr;
        for (unsigned i = 0; i < n; i++)
            s->params.push_back(Param{s->in_meta->getType(&status, i), s->in_meta->getOffset(&status, i),
                s->in_meta->getNullOffset(&status, i), s->in_meta->getLength(&status, i)});
        s->in_msg.assign(s->in_meta->getMessageLength(&status), 0);
    }
    catch (...) {
        if (b)
            b->release();
        if (orig)
            orig->release();
        throw;
    }
}

/* the values into the input message of the driver */
static void set_text_params(St *s, Tr *t, const Values &v)
{
    unsigned char *msg = s->in_msg.data();
    for (unsigned i = 0; i < s->params.size(); i++) {
        const Param &p = s->params[i];
        if (!v[i]) {
            *reinterpret_cast<ISC_SHORT *>(msg + p.null_offset) = -1;
            continue;
        }
        *reinterpret_cast<ISC_SHORT *>(msg + p.null_offset) = 0;
        const std::string &value = *v[i];
        switch (p.type) {
        case SQL_BLOB: {
            Blob blob{*s->att->att, *t->tr};
            blob.write(std::span<const std::byte>(reinterpret_cast<const std::byte *>(value.data()), value.size()));
            blob.close();
            std::memcpy(msg + p.offset, &blob.getId().id, sizeof(ISC_QUAD));
            break;
        }
        case SQL_BOOLEAN:
            msg[p.offset] = !(value.empty() || value == "0") ? 1 : 0;
            break;
        case SQL_VARYING:
            if (value.size() > p.length)
                throw FbCppException("a value of more than " + std::to_string(p.length)
                    + " bytes for parameter " + std::to_string(i + 1));
            *reinterpret_cast<std::uint16_t *>(msg + p.offset) = (std::uint16_t) value.size();
            std::memcpy(msg + p.offset + 2, value.data(), value.size());
            break;
        default:
            throw FbCppException("parameter " + std::to_string(i + 1) + ": its type is not supported");
        }
    }
}

/* the current row as a reference to an array, or the error */
static SV *row_rv(pTHX_ St *s, Tr *t, const Fetch &f)
{
    DECLARE_ERROR
    const auto &out = s->st->getOutputDescriptors();
    AV *av = newAV();
    av_extend(av, out.size());
    try {
        for (unsigned i = 0; i < out.size(); i++)
            av_push(av, column_sv(aTHX_ s, t, i, out[i], f));
    }
    catch (...) {
        exception_error(code, state, message);
        failed = true;
    }
    if (failed) {
        SvREFCNT_dec((SV *) av);
        throw_error(aTHX_ code, state, message);
    }
    return newRV_noinc((SV *) av);
}

static bool is_select(Statement &st)
{
    return st.getType() == StatementType::SELECT || st.getType() == StatementType::SELECT_FOR_UPDATE;
}

/* A batch: IBatch directly, for its completion state. (fb-cpp's
   BatchCompletionState::getStatus copies the status vector of an IStatus
   that it then disposes of: the strings of the errors are freed.) The rows
   go as text in the driver's input message, as with execute, and the server
   converts them. */
struct RowResult
{
    long count = 0;
    bool done = false;  /* false: the row is not in the batch (run it alone) */
    bool failed = false;
    long code = 0;
    std::string state, message;
};

static const unsigned BATCH_BUFFER = 16 << 20;   /* the server's buffer for a batch */
static const unsigned BATCH_FLUSH = 8 << 20;     /* execute when there is this much */

static void execute_sql(St *s, Tr *t, const char *sql)
{
    impl::StatusWrapper status{client()};
    s->att->att->getHandle()->execute(&status, t->tr->getHandle().get(), 0, sql, SQL_DIALECT_V6,
        nullptr, nullptr, nullptr, nullptr);
}

/* A batch runs in a savepoint: a server before 6.0 fails the whole batch
   on a conversion error (after applying the rows before it); then the
   savepoint is rolled back and its rows are left to run alone. */
static void run_batch(St *s, Tr *t, const std::vector<Values> &rows, std::vector<RowResult> &result)
{
    fb::IUtil *util = client().getUtil();
    impl::StatusWrapper status{client()};
    size_t most = s->in_msg.empty() ? rows.size() : BATCH_FLUSH / s->in_msg.size();
    if (!most)
        most = 1;

    for (size_t from = 0; from < rows.size(); from += most) {
        size_t to = from + most < rows.size() ? from + most : rows.size();
        fb::IXpbBuilder *xpb = util->getXpbBuilder(&status, fb::IXpbBuilder::BATCH, nullptr, 0);
        xpb->insertInt(&status, fb::IBatch::TAG_MULTIERROR, 1);
        xpb->insertInt(&status, fb::IBatch::TAG_RECORD_COUNTS, 1);
        xpb->insertInt(&status, fb::IBatch::TAG_BUFFER_BYTES_SIZE, BATCH_BUFFER);
        xpb->insertInt(&status, fb::IBatch::TAG_DETAILED_ERRORS, 256);    /* (the most there can be) */
        fb::IBatch *batch = s->st->getStatementHandle()->createBatch(
            &status, s->in_meta, xpb->getBufferLength(&status), xpb->getBuffer(&status));
        xpb->dispose();

        std::vector<size_t> added;  /* the rows in the batch, in order */
        fb::IBatchCompletionState *cs = nullptr;
        bool savepoint = false;
        try {
            for (size_t k = from; k < to; k++) {
                RowResult &r = result[k];
                try {
                    set_text_params(s, t, rows[k]);
                }
                catch (...) {
                    exception_error(r.code, r.state, r.message);
                    r.done = r.failed = true;
                    continue;
                }
                batch->add(&status, 1, s->in_msg.data());
                added.push_back(k);
            }
            if (!added.empty()) {
                execute_sql(s, t, "SAVEPOINT DBD_FB_BATCH");
                savepoint = true;
                try {
                    cs = batch->execute(&status, t->tr->getHandle().get());
                }
                catch (const DatabaseException &) {
                    savepoint = false;
                    execute_sql(s, t, "ROLLBACK TO SAVEPOINT DBD_FB_BATCH");
                    batch->release();
                    batch = nullptr;
                    continue;
                }
                auto row_status = client().newStatus();
                unsigned failures = 0;
                for (size_t j = 0; j < added.size(); j++) {
                    RowResult &r = result[added[j]];
                    int state = cs->getState(&status, (unsigned) j);
                    if (state == fb::IBatchCompletionState::EXECUTE_FAILED) {
                        /* the server has the messages of the first errors
                           only (DETAILED_ERRORS): the others run alone */
                        if (++failures > 256)
                            continue;
                        row_status->init();
                        cs->getStatus(&status, row_status.get(), (unsigned) j);
                        if (!(row_status->getState() & fb::IStatus::STATE_ERRORS))
                            continue;
                        r.done = r.failed = true;
                        /* read while the strings of the status are there */
                        status_error(row_status->getErrors(), r.code, r.state, r.message);
                    }
                    else {
                        r.done = true;
                        r.count = state == fb::IBatchCompletionState::SUCCESS_NO_INFO ? -1 : state;
                    }
                }
                cs->dispose();
                cs = nullptr;
                savepoint = false;
                execute_sql(s, t, "RELEASE SAVEPOINT DBD_FB_BATCH ONLY");
            }
        }
        catch (...) {
            if (cs)
                cs->dispose();
            if (batch)
                batch->release();
            if (savepoint) {
                /* not half a batch: its rows are left to run alone */
                try {
                    execute_sql(s, t, "ROLLBACK TO SAVEPOINT DBD_FB_BATCH");
                }
                catch (...) {
                }
            }
            throw;
        }
        batch->release();
    }
}

MODULE = DBD::FirebirdCpp    PACKAGE = DBD::FirebirdCpp::API

PROTOTYPES: DISABLE

SV *
attach(database, user, password, role, charset, dialect, dpb, create)
    SV *database
    SV *user
    SV *password
    SV *role
    SV *charset
    int dialect
    SV *dpb
    int create
  CODE:
    DECLARE_ERROR
    Att *a = new Att;
    TRY
        AttachmentOptions o;
        if (SvOK(user))
            o.setUserName(string_of(aTHX_ user));
        if (SvOK(password))
            o.setPassword(string_of(aTHX_ password));
        if (SvOK(role))
            o.setRole(string_of(aTHX_ role));
        if (SvOK(charset))
            o.setConnectionCharSet(string_of(aTHX_ charset));
        o.setSqlDialect((std::uint32_t) dialect);
        o.setDpb(bytes_of(aTHX_ dpb));
        o.setCreateDatabase(create != 0);
        a->att = std::make_unique<Attachment>(client(), string_of(aTHX_ database), o);
    CATCH
    RETVAL = wrap(aTHX_ a, "DBD::FirebirdCpp::API::Att");
  OUTPUT:
    RETVAL

SV *
version()
  CODE:
    RETVAL = newSVpvf("fb-cpp, Firebird client %d.%d",
        (int) (client().getUtil()->getClientVersion() >> 8),
        (int) (client().getUtil()->getClientVersion() & 0xff));
  OUTPUT:
    RETVAL

MODULE = DBD::FirebirdCpp    PACKAGE = DBD::FirebirdCpp::API::Att

void
detach(self)
    SV *self
  CODE:
    DECLARE_ERROR
    Att *a = unwrap<Att>(aTHX_ self, "DBD::FirebirdCpp::API::Att");
    TRY
        if (a->att && a->att->isValid())
            a->att->disconnect();
    CATCH

void
drop(self)
    SV *self
  CODE:
    DECLARE_ERROR
    Att *a = unwrap<Att>(aTHX_ self, "DBD::FirebirdCpp::API::Att");
    TRY
        a->att->dropDatabase();
    CATCH

SV *
info(self, items, size)
    SV *self
    SV *items
    unsigned size
  CODE:
    DECLARE_ERROR
    Att *a = unwrap<Att>(aTHX_ self, "DBD::FirebirdCpp::API::Att");
    std::vector<unsigned char> buf(size);
    std::vector<std::uint8_t> in = bytes_of(aTHX_ items);
    TRY
        impl::StatusWrapper status{client()};
        a->att->getHandle()->getInfo(&status, (unsigned) in.size(), in.data(), size, buf.data());
    CATCH
    RETVAL = newSVpvn((const char *) buf.data(), size);
  OUTPUT:
    RETVAL

int
cancel(self, option)
    SV *self
    int option
  CODE:
    /* from a signal handler: no exception, just whether it went */
    Att *a = unwrap<Att>(aTHX_ self, "DBD::FirebirdCpp::API::Att");
    RETVAL = 0;
    try {
        impl::StatusWrapper status{client()};
        a->att->getHandle()->cancelOperation(&status, option);
        RETVAL = 1;
    }
    catch (...) {
    }
  OUTPUT:
    RETVAL

void
DESTROY(self)
    SV *self
  CODE:
    Att *a = INT2PTR(Att *, SvIV(SvRV(self)));
    if (a && !a->mine()) {
        (void) a->att.release();
        delete a;
        sv_setiv(SvRV(self), 0);
    }
    else if (a) {
        try {
            if (a->att && a->att->isValid())
                a->att->disconnect();
        }
        catch (...) {
        }
        delete a;
        sv_setiv(SvRV(self), 0);
    }

MODULE = DBD::FirebirdCpp    PACKAGE = DBD::FirebirdCpp::API::Tr

SV *
start(cls, att, tpb)
    SV *cls
    SV *att
    SV *tpb
  CODE:
    DECLARE_ERROR
    Att *a = unwrap<Att>(aTHX_ att, "DBD::FirebirdCpp::API::Att");
    Tr *t = new Tr;
    t->att = a;
    TRY
        TransactionOptions o;
        o.setTpb(bytes_of(aTHX_ tpb));
        t->tr = std::make_unique<Transaction>(*a->att, o);
    CATCH
    RETVAL = wrap(aTHX_ t, "DBD::FirebirdCpp::API::Tr");
  OUTPUT:
    RETVAL

void
commit(self, retaining)
    SV *self
    int retaining
  CODE:
    DECLARE_ERROR
    Tr *t = unwrap<Tr>(aTHX_ self, "DBD::FirebirdCpp::API::Tr");
    TRY
        if (retaining)
            t->tr->commitRetaining();
        else
            t->tr->commit();
    CATCH

void
rollback(self, retaining)
    SV *self
    int retaining
  CODE:
    DECLARE_ERROR
    Tr *t = unwrap<Tr>(aTHX_ self, "DBD::FirebirdCpp::API::Tr");
    TRY
        if (retaining)
            t->tr->rollbackRetaining();
        else
            t->tr->rollback();
    CATCH

void
prepare2(self)
    SV *self
  CODE:
    DECLARE_ERROR
    Tr *t = unwrap<Tr>(aTHX_ self, "DBD::FirebirdCpp::API::Tr");
    TRY
        t->tr->prepare();
    CATCH

int
active(self)
    SV *self
  CODE:
    Tr *t = unwrap<Tr>(aTHX_ self, "DBD::FirebirdCpp::API::Tr");
    RETVAL = t->tr && t->tr->isValid() && t->tr->getState() == TransactionState::ACTIVE;
  OUTPUT:
    RETVAL

SV *
info(self, items, size)
    SV *self
    SV *items
    unsigned size
  CODE:
    DECLARE_ERROR
    Tr *t = unwrap<Tr>(aTHX_ self, "DBD::FirebirdCpp::API::Tr");
    std::vector<unsigned char> buf(size);
    std::vector<std::uint8_t> in = bytes_of(aTHX_ items);
    TRY
        impl::StatusWrapper status{client()};
        t->tr->getHandle()->getInfo(&status, (unsigned) in.size(), in.data(), size, buf.data());
    CATCH
    RETVAL = newSVpvn((const char *) buf.data(), size);
  OUTPUT:
    RETVAL

void
DESTROY(self)
    SV *self
  CODE:
    Tr *t = INT2PTR(Tr *, SvIV(SvRV(self)));
    if (t && t->pid != getpid()) {
        (void) t->tr.release();
        delete t;
        sv_setiv(SvRV(self), 0);
    }
    else if (t) {
        try {
            if (t->tr && t->tr->isValid() && t->tr->getState() == TransactionState::ACTIVE)
                t->tr->rollback();
        }
        catch (...) {
        }
        delete t;
        sv_setiv(SvRV(self), 0);
    }

MODULE = DBD::FirebirdCpp    PACKAGE = DBD::FirebirdCpp::API::St

SV *
prepare(cls, att, tr, sql, dialect, scrollable)
    SV *cls
    SV *att
    SV *tr
    SV *sql
    unsigned dialect
    int scrollable
  CODE:
    DECLARE_ERROR
    Att *a = unwrap<Att>(aTHX_ att, "DBD::FirebirdCpp::API::Att");
    Tr *t = unwrap<Tr>(aTHX_ tr, "DBD::FirebirdCpp::API::Tr");
    St *s = new St;
    s->att = a;
    TRY
        StatementOptions o;
        o.setDialect(dialect);
        if (scrollable)
            o.setCursorType(CursorType::SCROLLABLE);
        s->st = std::make_unique<Statement>(*a->att, *t->tr, string_of(aTHX_ sql), o);
        s->scrollable = scrollable != 0;
        text_params(s);
    CATCH
    if (failed)
        delete s;
    RETVAL = wrap(aTHX_ s, "DBD::FirebirdCpp::API::St");
  OUTPUT:
    RETVAL

int
type(self)
    SV *self
  CODE:
    St *s = unwrap<St>(aTHX_ self, "DBD::FirebirdCpp::API::St");
    RETVAL = (int) s->st->getType();
  OUTPUT:
    RETVAL

SV *
columns(self)
    SV *self
  CODE:
    St *s = unwrap<St>(aTHX_ self, "DBD::FirebirdCpp::API::St");
    RETVAL = describe(aTHX_ s->st->getOutputDescriptors());
  OUTPUT:
    RETVAL

SV *
params(self)
    SV *self
  CODE:
    St *s = unwrap<St>(aTHX_ self, "DBD::FirebirdCpp::API::St");
    RETVAL = describe(aTHX_ s->st->getInputDescriptors());
  OUTPUT:
    RETVAL

int
execute(self, tr, values)
    SV *self
    SV *tr
    AV *values
  CODE:
    DECLARE_ERROR
    St *s = unwrap<St>(aTHX_ self, "DBD::FirebirdCpp::API::St");
    Tr *t = unwrap<Tr>(aTHX_ tr, "DBD::FirebirdCpp::API::Tr");
    Values v = values_of(aTHX_ values, s->st->getInputDescriptors().size());
    RETVAL = 0;
    s->release_cursor();
    s->pending = false;
    TRY
        Statement &st = *s->st;
        set_text_params(s, t, v);
        impl::StatusWrapper status{client()};
        auto handle = st.getStatementHandle();
        if (is_select(st)) {
            s->rs = handle->openCursor(&status, t->tr->getHandle().get(), s->in_meta, s->in_msg.data(),
                st.getOutputMetadata().get(), s->scrollable ? fb::IStatement::CURSOR_TYPE_SCROLLABLE : 0);
        }
        else {
            /* EXECUTE PROCEDURE, a RETURNING: the row into the output message.
               (Without one, the remote client can defer the execute and send
               it with the next packet, as the ISC API does.) */
            bool row = !st.getOutputDescriptors().empty();
            handle->execute(&status, t->tr->getHandle().get(), s->in_meta, s->in_msg.data(),
                row ? st.getOutputMetadata().get() : nullptr, row ? st.getOutputMessage().data() : nullptr);
            s->pending = row;
        }
        RETVAL = 1;
    CATCH
  OUTPUT:
    RETVAL

SV *
fetch(self, tr, utf8, blob_max)
    SV *self
    SV *tr
    int utf8
    UV blob_max
  CODE:
    DECLARE_ERROR
    St *s = unwrap<St>(aTHX_ self, "DBD::FirebirdCpp::API::St");
    Tr *t = unwrap<Tr>(aTHX_ tr, "DBD::FirebirdCpp::API::Tr");
    bool row = false;
    TRY
        if (s->pending) {
            s->pending = false;
            row = true;
        }
        else if (s->rs) {
            impl::StatusWrapper status{client()};
            row = s->rs->fetchNext(&status, s->st->getOutputMessage().data()) == fb::IStatus::RESULT_OK;
        }
    CATCH
    if (!row)
        XSRETURN_UNDEF;
    RETVAL = row_rv(aTHX_ s, t, Fetch{utf8 != 0, (size_t) blob_max});
  OUTPUT:
    RETVAL

SV *
scroll(self, tr, op, n, utf8, blob_max)
    SV *self
    SV *tr
    int op
    int n
    int utf8
    UV blob_max
  CODE:
    /* a scrollable cursor: next 0, prior 1, first 2, last 3, absolute 4,
       relative 5 (as fb_scroll) */
    DECLARE_ERROR
    St *s = unwrap<St>(aTHX_ self, "DBD::FirebirdCpp::API::St");
    Tr *t = unwrap<Tr>(aTHX_ tr, "DBD::FirebirdCpp::API::Tr");
    bool row = false;
    TRY
        if (!s->rs)
            throw FbCppException("fb_scroll: no open cursor");
        impl::StatusWrapper status{client()};
        void *out = s->st->getOutputMessage().data();
        int r;
        switch (op) {
        case 0: r = s->rs->fetchNext(&status, out); break;
        case 1: r = s->rs->fetchPrior(&status, out); break;
        case 2: r = s->rs->fetchFirst(&status, out); break;
        case 3: r = s->rs->fetchLast(&status, out); break;
        case 4: r = s->rs->fetchAbsolute(&status, n, out); break;
        case 5: r = s->rs->fetchRelative(&status, n, out); break;
        default: throw FbCppException("fb_scroll: unknown direction");
        }
        row = r == fb::IStatus::RESULT_OK;
    CATCH
    if (!row)
        XSRETURN_UNDEF;
    RETVAL = row_rv(aTHX_ s, t, Fetch{utf8 != 0, (size_t) blob_max});
  OUTPUT:
    RETVAL

SV *
batch(self, tr, rows)
    SV *self
    SV *tr
    AV *rows
  CODE:
    /* the rows through IBatch: for each, the count of rows it changed, an
       array [ code, message, state ], or undef: not done, to run alone */
    DECLARE_ERROR
    St *s = unwrap<St>(aTHX_ self, "DBD::FirebirdCpp::API::St");
    Tr *t = unwrap<Tr>(aTHX_ tr, "DBD::FirebirdCpp::API::Tr");
    size_t np = s->st->getInputDescriptors().size();
    std::vector<Values> v;
    std::vector<size_t> index;  /* the rows of the right size */
    for (SSize_t k = 0; k <= av_len(rows); k++) {
        SV **svp = av_fetch(rows, k, 0);
        if (svp && SvROK(*svp) && SvTYPE(SvRV(*svp)) == SVt_PVAV && (size_t) (av_len((AV *) SvRV(*svp)) + 1) == np) {
            v.push_back(values_of(aTHX_ (AV *) SvRV(*svp), np));
            index.push_back(k);
        }
    }
    std::vector<RowResult> result(v.size());
    TRY
        run_batch(s, t, v, result);
    CATCH
    AV *out = newAV();
    av_fill(out, av_len(rows));
    for (size_t j = 0; j < index.size(); j++) {
        const RowResult &r = result[j];
        SV *sv;
        if (!r.done)
            continue;
        if (r.failed) {
            AV *e = newAV();
            av_push(e, newSViv(r.code));
            av_push(e, newSVpvn(r.message.data(), r.message.size()));
            av_push(e, newSVpvn(r.state.data(), r.state.size()));
            sv = newRV_noinc((SV *) e);
        }
        else
            sv = newSViv(r.count);
        av_store(out, index[j], sv);
    }
    RETVAL = newRV_noinc((SV *) out);
  OUTPUT:
    RETVAL

void
close(self)
    SV *self
  CODE:
    DECLARE_ERROR
    St *s = unwrap<St>(aTHX_ self, "DBD::FirebirdCpp::API::St");
    s->pending = false;
    TRY
        if (s->rs) {
            impl::StatusWrapper status{client()};
            s->rs->close(&status);    /* (which releases it) */
            s->rs = nullptr;
        }
    CATCH
    s->release_cursor();

IV
affected(self, dml)
    SV *self
    int dml
  CODE:
    /* the rows the last execute changed (or, for a SELECT, fetched; with
       dml the rows a SELECT changed: a RETURNING of several rows) */
    DECLARE_ERROR
    St *s = unwrap<St>(aTHX_ self, "DBD::FirebirdCpp::API::St");
    const unsigned char items[] = { isc_info_sql_records, isc_info_end };
    unsigned char buf[64];
    RETVAL = 0;
    TRY
        impl::StatusWrapper status{client()};
        s->st->getStatementHandle()->getInfo(&status, sizeof items, items, sizeof buf, buf);
    CATCH
    if (buf[0] == isc_info_sql_records) {
        bool select = !dml && (s->st->getType() == StatementType::SELECT
            || s->st->getType() == StatementType::SELECT_FOR_UPDATE);
        unsigned len = buf[1] | buf[2] << 8;
        for (unsigned p = 3; p + 3 <= 3 + len && p + 3 <= sizeof buf && buf[p] != isc_info_end;) {
            unsigned item = buf[p], n = buf[p + 1] | buf[p + 2] << 8;
            if (p + 3 + n > sizeof buf)
                break;
            IV v = 0;
            for (unsigned i = 0; i < n && i < 4; i++)
                v |= (IV) buf[p + 3 + i] << (8 * i);
            if (select ? item == isc_info_req_select_count
                       : item == isc_info_req_insert_count || item == isc_info_req_update_count
                             || item == isc_info_req_delete_count)
                RETVAL += v;
            p += 3 + n;
        }
    }
  OUTPUT:
    RETVAL

SV *
info(self, items, size)
    SV *self
    SV *items
    unsigned size
  CODE:
    DECLARE_ERROR
    St *s = unwrap<St>(aTHX_ self, "DBD::FirebirdCpp::API::St");
    std::vector<unsigned char> buf(size);
    std::vector<std::uint8_t> in = bytes_of(aTHX_ items);
    TRY
        impl::StatusWrapper status{client()};
        s->st->getStatementHandle()->getInfo(&status, (unsigned) in.size(), in.data(), size, buf.data());
    CATCH
    RETVAL = newSVpvn((const char *) buf.data(), size);
  OUTPUT:
    RETVAL

void
set_timeout(self, ms)
    SV *self
    unsigned ms
  CODE:
    /* fb_timeout: Firebird 4.0 */
    DECLARE_ERROR
    St *s = unwrap<St>(aTHX_ self, "DBD::FirebirdCpp::API::St");
    TRY
        impl::StatusWrapper status{client()};
        s->st->getStatementHandle()->setTimeout(&status, ms);
    CATCH

void
set_cursor_name(self, name)
    SV *self
    SV *name
  CODE:
    /* for UPDATE ... WHERE CURRENT OF */
    DECLARE_ERROR
    St *s = unwrap<St>(aTHX_ self, "DBD::FirebirdCpp::API::St");
    std::string n = string_of(aTHX_ name);
    TRY
        impl::StatusWrapper status{client()};
        s->st->getStatementHandle()->setCursorName(&status, n.c_str());
    CATCH

SV *
plan(self)
    SV *self
  CODE:
    DECLARE_ERROR
    St *s = unwrap<St>(aTHX_ self, "DBD::FirebirdCpp::API::St");
    std::string p;
    TRY
        p = s->st->getLegacyPlan();
    CATCH
    RETVAL = newSVpvn(p.data(), p.size());
  OUTPUT:
    RETVAL

void
DESTROY(self)
    SV *self
  CODE:
    St *s = INT2PTR(St *, SvIV(SvRV(self)));
    if (s && s->pid != getpid()) {
        (void) s->st.release();
        s->rs = nullptr;
        s->in_meta = nullptr;
        delete s;
        sv_setiv(SvRV(self), 0);
    }
    else if (s) {
        s->release_cursor();
        try {
            if (s->st && s->st->isValid())
                s->st->free();
        }
        catch (...) {
        }
        delete s;
        sv_setiv(SvRV(self), 0);
    }
