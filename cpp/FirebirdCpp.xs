/*
 * DBD::FirebirdCpp::API - the calls of DBD::FirebirdCpp, on fb-cpp
 * (https://github.com/asfernandes/fb-cpp), a C++ wrapper of the OO API of
 * Firebird 3.0 and later.
 *
 * A prototype: attachments, transactions, statements and BLOBs. The values
 * of a row are converted here, in C++; the rest of the driver is in Perl,
 * shared with DBD::FirebirdFFI and DBD::FirebirdPP (DBD::Firebird::Driver).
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

struct Att
{
    std::unique_ptr<Attachment> att;
};

struct Tr
{
    Att *att;
    std::unique_ptr<Transaction> tr;
};

struct St
{
    Att *att;
    std::unique_ptr<Statement> st;
    bool pending = false;   /* execute fetched a row that fetch has not given */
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
static void database_error(const DatabaseException &e, long &code, std::string &state, std::string &message)
{
    std::vector<ISC_STATUS> v(e.getErrors().begin(), e.getErrors().end());
    v.push_back(isc_arg_end);
    const ISC_STATUS *status = v.data();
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
    if (message.empty())
        message = e.what();
    char st[8] = "";
    fb_sqlstate(st, status);
    state = *st ? st : "HY000";
    if (!code)
        code = e.getErrorCode() ? (long) e.getErrorCode() : -1;
}

/* run a call of fb-cpp; its exceptions become Perl errors. (The croak is
   outside the catch: a longjmp must not cross C++ frames with destructors.) */
#define TRY try {
#define CATCH                                                                  \
    }                                                                          \
    catch (const DatabaseException &e)                                         \
    {                                                                          \
        database_error(e, code, state, message);                               \
        failed = true;                                                         \
    }                                                                          \
    catch (const std::exception &e)                                            \
    {                                                                          \
        code = -1;                                                             \
        state = "HY000";                                                       \
        message = e.what();                                                    \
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

static void two_digits(char *p, unsigned v)
{
    p[0] = (char) ('0' + v / 10 % 10);
    p[1] = (char) ('0' + v % 10);
}

/* 2024-01-31, 12:34:56.7890, 2024-01-31 12:34:56.7890: as the XS driver */
static SV *date_sv(pTHX_ unsigned y, unsigned m, unsigned d)
{
    char buf[16];
    int n = snprintf(buf, sizeof buf, "%04u-", y);
    two_digits(buf + n, m);
    buf[n + 2] = '-';
    two_digits(buf + n + 3, d);
    return newSVpvn(buf, n + 5);
}

static SV *time_sv(pTHX_ unsigned h, unsigned mi, unsigned s, unsigned frac)
{
    char buf[16];
    two_digits(buf, h);
    buf[2] = ':';
    two_digits(buf + 3, mi);
    buf[5] = ':';
    two_digits(buf + 6, s);
    snprintf(buf + 8, 8, ".%04u", frac);
    return newSVpvn(buf, 13);
}

static std::string read_blob(Att *a, Tr *t, const BlobId &id)
{
    Blob blob{*a->att, *t->tr, id};
    std::string data;
    std::vector<std::byte> buf(65535);
    for (;;) {
        unsigned n = blob.read(std::span<std::byte>(buf.data(), buf.size()));
        if (!n)
            break;
        data.append(reinterpret_cast<const char *>(buf.data()), n);
    }
    blob.close();
    return data;
}

/* a column of the current row; a BLOB is read whole */
static SV *column_sv(pTHX_ St *s, Tr *t, unsigned i, const Descriptor &d, bool utf8)
{
    Statement &st = *s->st;
    if (st.isNull(i))
        return newSV(0);

    fb::IUtil *util = client().getUtil();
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

    case DescriptorAdjustedType::BOOLEAN:
        return newSViv(*reinterpret_cast<const std::uint8_t *>(data) ? 1 : 0);

    case DescriptorAdjustedType::STRING: {
        /* the adjusted type is VARCHAR: a length and the bytes */
        std::uint16_t len = *reinterpret_cast<const std::uint16_t *>(data);
        SV *sv = newSVpvn(reinterpret_cast<const char *>(data) + 2, len);
        if (utf8 && d.charSetId == 4)
            SvUTF8_on(sv);
        return sv;
    }

    case DescriptorAdjustedType::DATE: {
        unsigned y, m, dd;
        util->decodeDate(*reinterpret_cast<const ISC_DATE *>(data), &y, &m, &dd);
        return date_sv(aTHX_ y, m, dd);
    }

    case DescriptorAdjustedType::TIME: {
        unsigned h, mi, sec, frac;
        util->decodeTime(*reinterpret_cast<const ISC_TIME *>(data), &h, &mi, &sec, &frac);
        return time_sv(aTHX_ h, mi, sec, frac);
    }

    case DescriptorAdjustedType::TIMESTAMP: {
        const ISC_TIMESTAMP *ts = reinterpret_cast<const ISC_TIMESTAMP *>(data);
        unsigned y, m, dd, h, mi, sec, frac;
        util->decodeDate(ts->timestamp_date, &y, &m, &dd);
        util->decodeTime(ts->timestamp_time, &h, &mi, &sec, &frac);
        SV *sv = date_sv(aTHX_ y, m, dd);
        sv_catpvs(sv, " ");
        SV *t = time_sv(aTHX_ h, mi, sec, frac);
        sv_catsv(sv, t);
        SvREFCNT_dec(t);
        return sv;
    }

    case DescriptorAdjustedType::BLOB: {
        if (d.subType == 1 || d.subType == 0) {
            BlobId id;
            std::memcpy(&id.id, data, sizeof id.id);
            std::string bytes = read_blob(s->att, t, id);
            SV *sv = newSVpvn(bytes.data(), bytes.size());
            if (utf8 && d.subType == 1 && d.charSetId == 4)
                SvUTF8_on(sv);
            return sv;
        }
        break;
    }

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
    if (a) {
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
    if (t) {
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
    const auto &in = s->st->getInputDescriptors();
    /* the values as bytes first: no Perl call inside the try */
    std::vector<std::optional<std::string>> v(in.size());
    for (unsigned i = 0; i < in.size(); i++) {
        SV **svp = av_fetch(values, i, 0);
        if (svp && SvOK(*svp)) {
            /* the bytes: UTF-8 for a string of characters */
            STRLEN len;
            const char *p = SvPV(*svp, len);
            v[i] = std::string(p, len);
        }
    }
    RETVAL = 0;
    TRY
        Statement &st = *s->st;
        for (unsigned i = 0; i < in.size(); i++) {
            if (!v[i]) {
                st.setNull(i);
                continue;
            }
            switch (in[i].adjustedType) {
            case DescriptorAdjustedType::BLOB: {
                Blob blob{*s->att->att, *t->tr};
                blob.write(std::span<const std::byte>(
                    reinterpret_cast<const std::byte *>(v[i]->data()), v[i]->size()));
                blob.close();
                st.setBlobId(i, blob.getId());
                break;
            }
            case DescriptorAdjustedType::BOOLEAN: {
                const std::string &b = *v[i];
                st.setBool(i, !(b.empty() || b == "0" || b == "false" || b == "FALSE"));
                break;
            }
            default:
                st.setString(i, *v[i]);
            }
        }
        if (st.getOutputDescriptors().empty()
            && st.getType() != StatementType::SELECT && st.getType() != StatementType::SELECT_FOR_UPDATE) {
            /* no output message: so the remote client can defer the execute
               and send it with the next packet, as the ISC API does */
            impl::StatusWrapper status{client()};
            st.getStatementHandle()->execute(&status, t->tr->getHandle().get(), st.getInputMetadata().get(),
                st.getInputMessage().data(), nullptr, nullptr);
            RETVAL = 1;
        }
        else
            RETVAL = st.execute(*t->tr) ? 1 : 0;
        s->pending = RETVAL && (st.getType() == StatementType::SELECT
                                || st.getType() == StatementType::SELECT_FOR_UPDATE
                                || !st.getOutputDescriptors().empty());
    CATCH
  OUTPUT:
    RETVAL

SV *
fetch(self, tr, utf8)
    SV *self
    SV *tr
    int utf8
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
        else if (s->st->getType() == StatementType::SELECT
                 || s->st->getType() == StatementType::SELECT_FOR_UPDATE)
            row = s->st->fetchNext();
    CATCH
    if (!row)
        XSRETURN_UNDEF;
    const auto &out = s->st->getOutputDescriptors();
    AV *av = newAV();
    av_extend(av, out.size());
    try {
        for (unsigned i = 0; i < out.size(); i++)
            av_push(av, column_sv(aTHX_ s, t, i, out[i], utf8 != 0));
    }
    catch (const DatabaseException &e) {
        database_error(e, code, state, message);
        failed = true;
    }
    catch (const std::exception &e) {
        code = -1;
        state = "HY000";
        message = e.what();
        failed = true;
    }
    if (failed) {
        SvREFCNT_dec((SV *) av);
        throw_error(aTHX_ code, state, message);
    }
    RETVAL = newRV_noinc((SV *) av);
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
        auto rs = s->st->getResultSetHandle();
        if (rs) {
            impl::StatusWrapper status{client()};
            rs->close(&status);
            rs.release();
        }
    CATCH

IV
affected(self)
    SV *self
  CODE:
    /* the rows the last execute changed (or, for a SELECT, fetched) */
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
        bool select = s->st->getType() == StatementType::SELECT
            || s->st->getType() == StatementType::SELECT_FOR_UPDATE;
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
    if (s) {
        try {
            if (s->st && s->st->isValid())
                s->st->free();
        }
        catch (...) {
        }
        delete s;
        sv_setiv(SvRV(self), 0);
    }
