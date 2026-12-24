#
#   DBD::FirebirdCpp - DBI driver for Firebird on fb-cpp, the C++ wrapper of
#   the OO API of Firebird
#
#   Copyright (c) 2026 the DBD::Firebird authors
#
#   You may distribute under the terms of either the GNU General Public
#   License or the Artistic License, as specified in the Perl README file.
#

package DBD::FirebirdCpp;

use 5.010;
use strict;
use warnings;

use Carp ();
use DBI 1.41 ();
use Scalar::Util ();

use DBD::Firebird::Driver ();

our $VERSION = '0.02';

require XSLoader;
XSLoader::load( 'DBD::FirebirdCpp', $VERSION );

our $drh;
our ( $err, $errstr, $sqlstate ) = ( 0, '', '' );

sub driver {
    return $drh if $drh;
    my ( $class, $attr ) = @_;
    $drh = DBI::_new_drh(
        "${class}::dr",
        {   Name        => 'FirebirdCpp',
            Version     => $VERSION,
            Err         => \$err,
            Errstr      => \$errstr,
            State       => \$sqlstate,
            Attribution => "DBD::FirebirdCpp $VERSION (fb-cpp)",
        }
    );
    return $drh;
}

sub CLONE { undef $drh }

# the version of the client library
sub client_version { return DBD::FirebirdCpp::API::version() }
sub _client { return DBD::FirebirdCpp::API::version() =~ /client (\d+)\.(\d+)/ ? ( $1, $2 ) : ( 0, 0 ) }
sub client_major_version { return ( _client() )[0] }
sub client_minor_version { return ( _client() )[1] }
sub fb_api_ver           { my ( $major, $minor ) = _client(); return 10 * $major + $minor }
sub event_callbacks      { return 0 }

# the class methods of DBD::Firebird; they croak on an error
sub create_database {
    my ( $class, $params ) = @_;
    Carp::croak("Usage: $class->create_database( { params...} )")
        unless @_ == 2 && ref $params eq 'HASH';
    Carp::croak("Required parameter 'db_path' not supplied") unless defined $params->{db_path};
    _attached( '', $params, 1,
        ( $params->{page_size} ? [ 4, pack 'V', $params->{page_size} ] : () ),
        ( defined $params->{character_set} ? [ 68, $params->{character_set} ] : () ),
        [ 65, pack 'V', $params->{dialect} || 3 ] );
    return;
}

sub gfix {
    my ( $class, $params ) = @_;
    Carp::croak("Usage: $class->gfix( { params...} )")
        unless @_ == 2 && ref $params eq 'HASH';
    Carp::croak('Missing db_path') unless defined $params->{db_path};
    _attached( 'gfix: ', $params, 0,
        ( $params->{buffers} ? [ 5, pack 'V', $params->{buffers} ] : () ),
        ( defined $params->{forced_writes}
            ? [ 24, pack 'V', $params->{forced_writes} ? 1 : 0 ] : () ) );
    return;
}

sub service { Carp::croak('DBD::FirebirdCpp has no services API yet') }

# a DPB of these items: [ item, bytes ]
sub _dpb { return join '', "\x01", map { pack 'C C/a*', @$_ } @_ }

# attach with these DPB items, which do the work, and detach
sub _attached {
    my ( $prefix, $params, $create, @dpb ) = @_;
    my ( $user, $password ) = map { _bytes($_) } @{$params}{qw(user password)};
    $user     = $ENV{ISC_USER}     unless defined $user;
    $password = $ENV{ISC_PASSWORD} unless defined $password;
    my $att = eval {
        DBD::FirebirdCpp::API::attach( _bytes( $params->{db_path} ), $user, $password, undef, undef,
            $params->{dialect} || 3, _dpb( [ 77, '' ], @dpb ), $create );
    };
    Carp::croak( $prefix . _message($@) ) unless $att;
    eval { $att->detach };
    return;
}

sub _bytes {
    my ($v) = @_;
    return undef unless defined $v;
    $v = "$v";
    utf8::encode($v) if utf8::is_utf8($v);
    return $v;
}

sub _message {
    my ($e) = @_;
    my $text = ref $e eq 'DBD::FirebirdCpp::API::Error' ? $e->{message} : "$e";
    $text =~ s/\s+\z//;
    return $text;
}

# run a call of the API; an error goes to $h, and the call returns nothing
sub _call {
    my ( $h, $code ) = @_;
    my @r = eval { local $SIG{__DIE__}; $code->() };
    return wantarray ? @r : $r[0] unless $@;
    return _set_error( $h, $@ );
}

sub _set_error {
    my ( $h, $e ) = @_;
    if ( ref $e eq 'DBD::FirebirdCpp::API::Error' ) {
        $h->set_err( $e->{code} || -1, _message($e), $e->{state} || 'HY000' );
    }
    else {
        $h->set_err( -1, _message($e), 'HY000' );
    }
    return;
}

# ----------------------------------------------------------------------

package DBD::FirebirdCpp::dr;

use strict;
use warnings;

our $imp_data_size = 0;

# connection options of the DSN or connect(): [ DPB item, is a number ]
my %DPB_OPTIONS = (
    ib_cache             => [ 5,   1 ],
    ib_dbkey_scope       => [ 13,  1 ],
    ib_session_time_zone => [ 91,  0 ],
    ib_set_bind          => [ 93,  0 ],
    ib_decfloat_round    => [ 94,  0 ],
    ib_decfloat_traps    => [ 95,  0 ],
    ib_parallel_workers  => [ 100, 1 ],
    ib_search_path       => [ 105, 0 ],
    ib_config            => [ 87,  0 ],
);

sub connect {
    my ( $drh, $dsn, $user, $pass, $attr ) = @_;
    $attr = DBD::Firebird::Common::_ib_names( $attr || {} );

    # the DSN as the XS driver reads it; its parameters by their ib_ names
    my $p = {};
    DBD::Firebird::Common->_OdbcParse( $dsn, $p, \@DBD::Firebird::Common::DSN_KEYS );
    $p = DBD::Firebird::Common::_ib_names($p);
    my $db = $p->{database} || $ENV{ISC_DATABASE};
    return $drh->set_err( -1, 'no database in the DSN', 'HY000' )
        unless defined $db && length $db;

    $user = $ENV{ISC_USER}     unless defined $user && length $user;
    $pass = $ENV{ISC_PASSWORD} unless defined $pass && length $pass;
    my $option  = sub { defined $p->{ $_[0] } ? $p->{ $_[0] } : $attr->{ $_[0] } };
    my $dialect = $option->('ib_dialect') || 3;
    Carp::croak('Positive timeout required')
        if defined $p->{timeout} && !( $p->{timeout} > 0 );

    my $bytes = \&DBD::FirebirdCpp::_bytes;
    my @dpb = (
        [ 77, '' ],    # the strings are UTF-8
        [ 71, pack 'V', $$ ],
        [ 74, $bytes->($0) ],
        ( $p->{timeout} ? [ 57, pack 'V', $p->{timeout} ] : () ),
    );
    for my $name ( sort keys %DPB_OPTIONS ) {
        my $value = $option->($name);
        next unless defined $value && length $value;
        my ( $item, $is_int ) = @{ $DPB_OPTIONS{$name} };
        $value =~ s/[\r\n;]+/\n/g if $name eq 'ib_config';
        $value = $is_int ? pack( 'V', $value ) : $bytes->($value);
        ( my $fb = $name ) =~ s/^ib_/fb_/;
        Carp::croak( sprintf '%s: value too long (%d bytes, at most 255)', $fb, length $value )
            if length $value > 255;
        push @dpb, [ $item, $value ];
    }
    my $triggers = $option->('ib_db_triggers');
    push @dpb, [ 72, "\1" ] if defined $triggers && !$triggers;

    my $charset = $option->('ib_charset');
    my $att = DBD::FirebirdCpp::_call( $drh, sub {
        DBD::FirebirdCpp::API::attach( $bytes->($db), $bytes->($user), $bytes->($pass),
            $bytes->( $option->('ib_role') ), $charset, $dialect, DBD::FirebirdCpp::_dpb(@dpb), 0 );
    } ) or return;

    my ($name) = $dsn =~ /(db=[^;]+)/;
    $name ||= "db=$db";
    my ( $outer, $dbh ) = DBI::_new_dbh( $drh, { Name => $name } );
    $dbh->{fbcpp_att}     = $att;
    $dbh->{fbcpp_dialect} = $dialect;
    $dbh->{fbcpp_sths}    = {};
    $dbh->{fbcpp_ddl}     = 0;
    $dbh->{fbcpp_cursors} = 0;
    $dbh->{ib_charset}    = $charset;
    $dbh->{fbdrv_tpb}     = '';    # from fb_set_tx_param
    $dbh->{$_} = 0 for qw(ib_enable_utf8 ib_bignum ib_softcommit ib_dbi_metadata ib_auto_returning);
    $dbh->{ib_embedded}        = '';
    $dbh->{ib_dateformat}      = '%x';
    $dbh->{ib_timeformat}      = '%X';
    $dbh->{ib_timestampformat} = '%c';
    $dbh->STORE( Active => 1 );
    return $outer;
}

sub data_sources { return () }

sub disconnect_all { }

# ----------------------------------------------------------------------

package DBD::FirebirdCpp::db;

use strict;
use warnings;
use Scalar::Util ();

# the methods shared with the other drivers
BEGIN { DBD::Firebird::Driver->install('DBD::FirebirdCpp') }

our $imp_data_size = 0;

sub _start_tx {
    my ( $dbh, $h ) = @_;
    return 1 if $dbh->{fbcpp_tr};
    my $tr = DBD::FirebirdCpp::_call( $h,
        sub { DBD::FirebirdCpp::API::Tr->start( $dbh->{fbcpp_att}, $dbh->{fbdrv_tpb} ) } )
        or return;
    $dbh->{fbcpp_tr} = $tr;
    $dbh->{fbdrv_tr_serial}++;
    $dbh->{fbdrv_open_blobs} = 0;
    return 1;
}

# the transaction ends: the open cursors with it, and after DDL also the
# prepared statements, which would keep their tables in use. fb_softcommit
# keeps the transaction (unless $hard).
sub _end_tx {
    my ( $dbh, $h, $commit, $hard ) = @_;
    my $ddl = $dbh->{fbcpp_ddl};
    $dbh->{fbcpp_ddl} = 0;
    my $tr = $dbh->{fbcpp_tr} or return 1;
    my $retain = $dbh->{ib_softcommit} && !$ddl && !$hard ? 1 : 0;
    unless ($retain) {
        for my $sth ( grep {defined} values %{ $dbh->{fbcpp_sths} } ) {
            if ($ddl) {
                DBD::FirebirdCpp::st::_drop($sth);
                $sth->STORE( Active => 0 );
            }
            elsif ( $sth->{fbcpp_open} ) {
                DBD::FirebirdCpp::st::_close_cursor( $sth, $dbh );
                $sth->STORE( Active => 0 );
            }
        }
    }
    my $ok = DBD::FirebirdCpp::_call( $h,
        sub { $commit ? $tr->commit($retain) : $tr->rollback($retain); 1 } );
    delete $dbh->{fbcpp_tr} if $ok && !$retain;
    return $ok;
}

# under AutoCommit: commit once no cursor is open (after DDL: at once)
sub _auto_commit {
    my ( $dbh, $h ) = @_;
    return 1 unless $dbh->{AutoCommit};
    return 1 if $dbh->{fbdrv_hold};    # a query of the driver within a statement
    return 1 if $dbh->{fbcpp_cursors} && !$dbh->{fbcpp_ddl} && !$dbh->{ib_softcommit};
    return _end_tx( $dbh, $h, 1 );
}

# for DBD::Firebird::Driver
sub _tr_active { return $_[0]{fbcpp_tr} ? 1 : 0 }

sub _info {
    my ( $dbh, $kind, $request, $size ) = @_;
    return DBD::FirebirdCpp::_call( $dbh, sub {
        my $att = $dbh->{fbcpp_att} or die "Database disconnected\n";
        return _info_call( $size, sub {
            return $kind eq 'database' ? $att->info( $request, $_[0] )
                : $dbh->{fbcpp_tr}->info( $request, $_[0] );
        } );
    } );
}

# call an info function with a growing size until the whole reply fits
sub _info_call {
    my ( $size, $call ) = @_;
    while (1) {
        my $items = DBD::Firebird::Driver::info_items( $call->($size) );
        return $items || [] if $items || $size >= 32767;
        $size = $size * 4 > 32767 ? 32767 : $size * 4;
    }
}

sub commit {
    my ($dbh) = @_;
    if ( $dbh->{AutoCommit} ) {
        warn "commit ineffective with AutoCommit enabled" if $dbh->FETCH('Warn');
        return 1;
    }
    return _end_tx( $dbh, $dbh, 1 );
}

sub rollback {
    my ($dbh) = @_;
    if ( $dbh->{AutoCommit} ) {
        warn "rollback ineffective with AutoCommit enabled" if $dbh->FETCH('Warn');
        return 1;
    }
    return _end_tx( $dbh, $dbh, 0 );
}

sub do {
    my ( $dbh, $statement, $attr, @params ) = @_;
    my $sth = $dbh->prepare( $statement, $attr ) or return undef;
    my $rv = $sth->execute(@params);
    return undef unless defined $rv;
    $sth->finish if $sth->FETCH('Active');    # (a RETURNING)
    return $rv;
}

sub prepare {
    my ( $dbh, $statement, $attr ) = @_;
    return $dbh->set_err( -1, 'Database disconnected', 'HY000' ) unless $dbh->{fbcpp_att};
    $attr = DBD::Firebird::Common::_ib_names( ref $attr eq 'HASH' ? $attr : {} );
    return $dbh->set_err( 2, 'fb_blob_stream: not in DBD::FirebirdCpp yet', 'HY000' )
        if $attr->{ib_blob_stream};

    my $sql = $statement;
    my $auto;
    if ( $dbh->{ib_auto_returning} && $statement =~ /^\s*INSERT\b/i ) {
        my $with = _auto_returning_sql( $dbh, $statement );
        ( $sql, $auto ) = ( $with, 1 ) if defined $with;
    }

    my ( $outer, $sth ) = DBI::_new_sth( $dbh, { Statement => $statement } );
    $sth->{fbcpp_auto}     = $auto;
    $sth->{ib_blob_stream} = 0;
    $sth->{ib_scrollable}  = $attr->{ib_scrollable} ? 1 : 0;
    $sth->{fbcpp_dbh}      = $dbh;
    Scalar::Util::weaken( $sth->{fbcpp_dbh} );
    for my $name (qw(ib_dateformat ib_timeformat ib_timestampformat)) {
        $sth->{$name} = $dbh->{$name};
        for my $value ( $attr->{ib_time_all}, $attr->{$name} ) {
            $sth->{$name} = $value if _is_format($value);
        }
    }
    $sth->{ib_timeout} =
        exists $attr->{ib_timeout} ? _timeout( $dbh, $attr->{ib_timeout} ) : $dbh->{ib_timeout};
    for my $k ( grep { !/^ib_/ } keys %$attr ) {    # ChopBlanks ...
        $sth->STORE( $k, $attr->{$k} );
    }

    DBD::FirebirdCpp::st::_prepare( $sth, $dbh, $sql ) or return;
    $dbh->{fbcpp_sths}{ Scalar::Util::refaddr($sth) } = $sth;
    Scalar::Util::weaken( $dbh->{fbcpp_sths}{ Scalar::Util::refaddr($sth) } );
    return $outer;
}

# fb_timeout in milliseconds
sub _timeout {
    my ( $dbh, $value ) = @_;
    my $ms = int( $value || 0 );
    Carp::croak('fb_timeout: the timeout must not be negative') if $ms < 0;
    Carp::croak('fb_timeout needs a server of Firebird 4.0 or later')
        if $ms > 0 && $dbh && $dbh->{fbcpp_att} && _ods($dbh) < 13;
    return $ms;
}

# the first phase of a two-phase commit: commit or rollback ends it
sub fb_prepare_transaction {
    my ($dbh) = @_;
    my $why = $dbh->{AutoCommit} ? 'AutoCommit is on'
        : !_tr_active($dbh) ? 'no transaction is active' : undef;
    if ($why) {
        $dbh->set_err( 2, "fb_prepare_transaction: $why", 'HY000' );
        return 0;
    }
    return DBD::FirebirdCpp::_call( $dbh, sub { $dbh->{fbcpp_tr}->prepare2; 1 } ) ? 1 : 0;
}

# cancel what runs on the connection (fb_cancel_raise), from a signal handler
sub _cancel {
    my ( $dbh, $h ) = @_;
    return 0 unless $dbh && $dbh->{fbcpp_att};
    return $dbh->{fbcpp_att}->cancel(3) ? 1 : 0;
}

sub fb_cancel { return _cancel( $_[0], $_[0] ) }

*ib_drop_database = \&fb_drop_database;
sub fb_drop_database {
    my ($dbh) = @_;
    return 0 unless $dbh->{fbcpp_att};
    $dbh->STORE( Active => 0 );
    _end_tx( $dbh, $dbh, 0, 1 ) or return 0;
    for my $sth ( grep {defined} values %{ $dbh->{fbcpp_sths} } ) {
        DBD::FirebirdCpp::st::_drop($sth);
    }
    DBD::FirebirdCpp::_call( $dbh, sub { $dbh->{fbcpp_att}->drop; 1 } ) or return 0;
    delete $dbh->{fbcpp_att};
    return 1;
}

# not here yet: events and BLOBs written piece by piece
for my $name (qw(fb_blob_create fb_init_event fb_wait_event fb_register_callback fb_cancel_callback)) {
    no strict 'refs';
    ( my $ib = $name ) =~ s/^fb_/ib_/;
    *$name = *$ib = sub { return $_[0]->set_err( 2, "$name: not in DBD::FirebirdCpp yet", 'HY000' ) };
}

sub ping {
    my ($dbh) = @_;
    return 0 unless $dbh->FETCH('Active') && $dbh->{fbcpp_att};
    return eval { $dbh->{fbcpp_att}->info( "\x{1b}\x{01}", 16 ); 1 } ? 1 : 0;    # isc_info_ods_version
}

sub disconnect {
    my ($dbh) = @_;
    return 1 unless $dbh->{fbcpp_att};
    $dbh->STORE( Active => 0 );
    _end_tx( $dbh, $dbh, 0, 1 );    # as the XS driver: roll back
    for my $sth ( grep {defined} values %{ $dbh->{fbcpp_sths} } ) {
        DBD::FirebirdCpp::st::_drop($sth);
    }
    delete $dbh->{fbcpp_tr};
    my $att = delete $dbh->{fbcpp_att};
    return DBD::FirebirdCpp::_call( $dbh, sub { $att->detach; 1 } );
}

sub STORE {
    my ( $dbh, $attr, $value ) = @_;
    if ( $attr eq 'AutoCommit' ) {
        my $on = $value ? 1 : 0;
        if ( $on && !$dbh->{AutoCommit} && $dbh->{fbcpp_att} ) {
            _end_tx( $dbh, $dbh, 1 ) or return;
        }
        $dbh->{AutoCommit} = $on;
        return 1;
    }
    if ( my $key = _attr_key($attr) ) {
        if ( $key eq 'ib_enable_utf8' ) {    # only with the UTF8 charset
            my $cs = $dbh->{ib_charset};
            if ( $value && !( defined $cs && uc $cs eq 'UTF8' ) ) {
                Carp::croak( 'fb_enable_utf8 requires fb_charset=UTF8 in DSN (you gave '
                        . ( defined $cs ? $cs : '<nothing>' ) . ')' );
            }
            $value = $value ? 1 : 0;
        }
        elsif ( $key eq 'ib_softcommit' ) {
            my $was = $dbh->{$key};
            $dbh->{$key} = $value ? 1 : 0;
            return $was && !$value ? _end_tx( $dbh, $dbh, 1 ) : 1;
        }
        elsif ( $key =~ /^ib_(?:bignum|dbi_metadata|auto_returning)\z/ ) {
            require Math::BigFloat if $value && $key eq 'ib_bignum';
            $value = $value ? 1 : 0;
        }
        elsif ( $key eq 'ib_timeout' ) {
            $value = _timeout( $dbh, $value );
        }
        elsif ( $key eq 'ib_time_all' ) {
            if ( _is_format($value) ) {
                $dbh->{$_} = $value for qw(ib_dateformat ib_timeformat ib_timestampformat);
            }
            return 1;
        }
        elsif ( $key =~ /format$/ ) {
            return 1 unless _is_format($value);
        }
        elsif ( $key eq 'ib_embedded' || $key eq 'ib_last_returning' ) {
            return 1;    # read only
        }
        $dbh->{$key} = $value;
        return 1;
    }
    return $dbh->SUPER::STORE( $attr, $value );
}

sub FETCH {
    my ( $dbh, $attr ) = @_;
    return $dbh->{AutoCommit} if $attr eq 'AutoCommit';
    if ( my $key = _attr_key($attr) ) {
        return $dbh->{$key};
    }
    return $dbh->SUPER::FETCH($attr);
}

sub DESTROY {
    my ($dbh) = @_;
    return if $dbh->FETCH('InactiveDestroy');    # a forked child's copy
    $dbh->disconnect if $dbh->{fbcpp_att};
}

# ----------------------------------------------------------------------

package DBD::FirebirdCpp::st;

use strict;
use warnings;

our $imp_data_size = 0;

use constant {
    SQL_TEXT         => 452,   SQL_VARYING         => 448,   SQL_SHORT     => 500,
    SQL_LONG         => 496,   SQL_INT64           => 580,   SQL_TIMESTAMP => 510,
    SQL_TYPE_DATE    => 570,   SQL_TYPE_TIME       => 560,   SQL_BLOB      => 520,
    SQL_ARRAY        => 540,   SQL_BOOLEAN         => 32764, SQL_INT128    => 32752,
    SQL_DEC16        => 32760, SQL_DEC34           => 32762, SQL_TIMESTAMP_TZ => 32754,
    SQL_TIME_TZ      => 32756, SQL_TIME_TZ_EX      => 32750, SQL_TIMESTAMP_TZ_EX => 32748,
};

# the statement types
use constant { stmt_select => 1, stmt_insert => 2, stmt_update => 3, stmt_delete => 4,
    stmt_ddl => 5, stmt_exec_procedure => 8, stmt_select_for_upd => 12 };

# the types that fb-cpp gives as text
my %AS_TEXT = ( SQL_INT128() => 1, SQL_DEC16() => 1, SQL_DEC34() => 1 );

# the types whose values Perl finishes (_values)
my %FINISH = map { $_ => 1 } SQL_TYPE_DATE, SQL_TYPE_TIME, SQL_TIMESTAMP, SQL_TIME_TZ,
    SQL_TIME_TZ_EX, SQL_TIMESTAMP_TZ, SQL_TIMESTAMP_TZ_EX, SQL_BLOB, keys %AS_TEXT;

# bytes per character of the multi-byte character sets (RDB$CHARACTER_SETS)
my %BYTES_PER_CHAR = ( 3 => 3, 4 => 4, 5 => 2, 6 => 2, 44 => 2, 56 => 2, 57 => 2,
    67 => 2, 68 => 2, 69 => 4 );

my $GONE = 'statement handle is no longer valid: prepared statements are dropped when a '
    . 'transaction that ran DDL ends; prepare it again';

# for DBD::Firebird::Driver
sub _dbh       { return $_[0]->{fbcpp_dbh} }
sub _columns   { return $_[0]->{fbcpp_cols} }
sub _statement { return $_[0]->{fbcpp_st} ? $_[0]->{fbcpp_type} : undef }

# one item of the statement info, or undef when the server does not know it
sub _sql_info_item {
    my ( $sth, $item ) = @_;
    my $st = $sth->{fbcpp_st} or return undef;
    my $items = DBD::FirebirdCpp::_call( $sth,
        sub { DBD::FirebirdCpp::db::_info_call( 1024, sub { $st->info( chr($item) . "\1", $_[0] ) } ) } )
        or return undef;
    return @$items && $items->[0][0] == $item ? $items->[0][1] : undef;
}

# the schemas of the columns (Firebird 6.0): not read yet
sub _load_names { return }

# the description of a column or parameter, as DBD::Firebird::Driver has it
# (and as Firebird describes it to the other drivers: the scale of a text
# BLOB is its character set)
sub _var {
    my ($d) = @_;
    return {
        type     => $d->{type},
        subtype  => $d->{subtype},
        scale    => $d->{type} == SQL_BLOB && $d->{subtype} == 1 ? $d->{charset} : $d->{scale},
        len      => $d->{length},
        name     => $d->{name},
        relname  => $d->{relation},
        alias    => $d->{alias},
        owner    => $d->{owner},
        nullable => $d->{nullable},
        charset  => $d->{charset},
        schema   => undef,
    };
}

sub _prepare {
    my ( $sth, $dbh, $statement ) = @_;
    DBD::FirebirdCpp::db::_start_tx( $dbh, $sth ) or return;
    utf8::encode($statement) if utf8::is_utf8($statement);
    my $st = DBD::FirebirdCpp::_call( $sth, sub {
        DBD::FirebirdCpp::API::St->prepare( $dbh->{fbcpp_att}, $dbh->{fbcpp_tr}, $statement,
            $dbh->{fbcpp_dialect}, $sth->{ib_scrollable} );
    } ) or return;
    my $type = $st->type;
    return $sth->set_err( 2, 'fb_scrollable needs a SELECT statement (without FOR UPDATE)', 'HY000' )
        if $sth->{ib_scrollable} && $type != stmt_select;
    $sth->{fbcpp_st}   = $st;
    $sth->{fbcpp_type} = $type;

    # INSERT/UPDATE/DELETE/MERGE ... RETURNING: of one row (run like a
    # procedure) or of several rows (a cursor, Firebird 5.0+)
    my $dml = $statement =~ /^\s*(?:INSERT|UPDATE|DELETE|MERGE)(?![A-Za-z0-9])/i;
    $sth->{fbcpp_returning}  = $dml && $type == stmt_exec_procedure;
    $sth->{fbcpp_dml_cursor} = $dml && $type == stmt_select;
    $sth->{fbcpp_auto} = 0 unless $sth->{fbcpp_returning};

    my $cols   = [ map { _var($_) } @{ $st->columns } ];
    my $params = [ map { _var($_) } @{ $st->params } ];

    # the columns whose values Perl finishes
    my @finish;
    for my $i ( 0 .. $#$cols ) {
        my $c = $cols->[$i];
        if ( $c->{type} == SQL_TEXT ) {
            my $charset = $c->{charset} & 0xff;
            $c->{bpc}    = $BYTES_PER_CHAR{$charset} or next;
            $c->{utf8cs} = $charset == 3 || $charset == 4;
        }
        elsif ( !$FINISH{ $c->{type} } ) { next }
        push @finish, $i;
    }

    if ( $type == stmt_select_for_upd ) {
        my $name = sprintf 'perl%016X', Scalar::Util::refaddr($sth);
        DBD::FirebirdCpp::_call( $sth, sub { $st->set_cursor_name($name); 1 } ) or return;
        $sth->{CursorName} = $name;
    }

    $sth->{NAME} = [ map { length $cols->[$_]{alias} ? $cols->[$_]{alias} : "COLUMN$_" } 0 .. $#$cols ];
    $sth->{fbcpp_cols}   = $cols;
    $sth->{fbcpp_finish} = \@finish;
    $sth->{fbcpp_params} = $params;
    $sth->{fbcpp_bind}   = [];
    $sth->{fbcpp_values} = {};
    $sth->STORE( NUM_OF_PARAMS => scalar @$params );
    $sth->STORE( NUM_OF_FIELDS => $sth->{fbcpp_auto} ? 0 : scalar @$cols );
    return 1;
}

sub bind_param {
    my ( $sth, $param, $value, $attr ) = @_;
    return $sth->set_err( -1, "bind_param: parameter $param out of range", 'HY000' )
        if $param !~ /^\d+$/ || $param < 1 || $param > @{ $sth->{fbcpp_params} };
    return _bind( $sth, $param - 1, $value );
}

# check a value as the XS driver does, and keep it (as bytes) for execute
sub _bind {
    my ( $sth, $i, $value ) = @_;
    my $p = $sth->{fbcpp_params}[$i];
    if ( !defined $value ) {
        return $sth->set_err( 1, "You have not provided a value for non-nullable parameter #$i.", 'HY000' )
            unless $p->{nullable};
        delete $sth->{fbcpp_values}{ $i + 1 };
        $sth->{fbcpp_bind}[$i] = undef;
        return 1;
    }
    my $type = $p->{type};
    return $sth->set_err( 2, 'ARRAY parameters: not in DBD::FirebirdCpp yet', 'HY000' )
        if $type == SQL_ARRAY;
    $sth->{fbcpp_values}{ $i + 1 } = $value;
    my $list = ref $value eq 'ARRAY';
    $value = _date_value( $type, $value );    # (a list as localtime() gives it)
    return $sth->set_err( 2, $DBD::Firebird::Driver::st::SHORT_DATE, 'HY000' )
        if $list && !defined $value;
    if ( $type == SQL_BOOLEAN ) {    # as Perl sees it, like the XS driver
        $value = $value ? 1 : 0;
    }
    else {
        my $bytes = "$value";
        utf8::encode($bytes) if utf8::is_utf8($bytes);
        my $max = $type == SQL_TEXT || $type == SQL_VARYING ? $p->{len} : $AS_TEXT{$type} ? 64 : undef;
        return $sth->set_err( 2, sprintf(
                'String truncation (%s): attempted to bind %d octets to column sized %d',
                $type == SQL_TEXT ? 'SQL_TEXT' : 'SQL_VARYING', length $bytes, $max ), 'HY000' )
            if defined $max && length $bytes > $max;
        $value = $bytes;
    }
    $sth->{fbcpp_bind}[$i] = $value;
    return 1;
}

sub execute {
    my ( $sth, @bind ) = @_;
    my $dbh = $sth->{fbcpp_dbh} or return $sth->set_err( -1, 'the database handle is gone', 'HY000' );
    if (@bind) {
        return $sth->set_err( -1, sprintf( 'execute: %d values for %d parameters',
                scalar @bind, scalar @{ $sth->{fbcpp_params} } ), 'HY000' )
            if @bind != @{ $sth->{fbcpp_params} };
        for my $i ( 0 .. $#bind ) {
            _bind( $sth, $i, $bind[$i] ) or return;
        }
    }
    if ( $sth->FETCH('Active') ) {
        my $values = $sth->{fbcpp_values};
        $sth->finish;
        $sth->{fbcpp_values} = $values;
    }
    my $st = $sth->{fbcpp_st};
    return $sth->set_err( 2, $GONE, 'HY000' ) unless $st && $dbh->{fbcpp_att};
    DBD::FirebirdCpp::db::_start_tx( $dbh, $sth ) or return;

    my $type   = $sth->{fbcpp_type};
    my $cols   = $sth->{fbcpp_cols};
    my $cursor = $type == stmt_select || $type == stmt_select_for_upd;
    $sth->{fbcpp_rows} = 0;
    $sth->{fbcpp_pending} = undef;
    $dbh->{fbcpp_ddl}++ if $type == stmt_ddl;

    # what fetch reads each row, read once
    $sth->{fbcpp_utf8} = $dbh->{ib_enable_utf8} ? 1 : 0;
    $sth->{fbcpp_blob_max} = $sth->FETCH('LongReadLen') + 1;

    my $tr = $dbh->{fbcpp_tr};
    my ( $row, $rows );
    my $ok = eval {
        local $SIG{__DIE__};
        $st->set_timeout( $sth->{ib_timeout} || 0 ) if $sth->{ib_timeout} || $sth->{fbcpp_timed};
        $sth->{fbcpp_timed} = $sth->{ib_timeout};
        $st->execute( $tr, $sth->{fbcpp_bind} );
        $rows = $sth->{fbcpp_returning} || $sth->{fbcpp_dml_cursor} ? $st->affected(1)
            : $type == stmt_insert || $type == stmt_update || $type == stmt_delete ? $st->affected(0) : -1;
        $row = $st->fetch( $tr, $sth->{fbcpp_utf8}, $sth->{fbcpp_blob_max} ) if !$cursor && @$cols;
        1;
    };
    if ( !$ok ) {
        my $error = $@;
        DBD::FirebirdCpp::db::_auto_commit( $dbh, $sth );
        return DBD::FirebirdCpp::_set_error( $sth, $error );
    }

    if ($cursor) {
        $sth->{fbcpp_open} = 1;
        $sth->{fbcpp_scroll_to} = undef;
        $dbh->{fbcpp_cursors}++;
        $sth->STORE( Active => 1 );
        return '0E0' unless $sth->{fbcpp_dml_cursor};
        $dbh->{ib_last_returning} = undef;
        $sth->{fbcpp_rows} = $rows < 0 ? 0 : $rows;
        return $sth->{fbcpp_rows} || '0E0';
    }

    # EXECUTE PROCEDURE or RETURNING: the one row is already there (a
    # RETURNING that changed nothing has none, not the NULLs the server sends)
    $dbh->{ib_last_returning} = undef
        if $type == stmt_insert || $sth->{fbcpp_returning} && !$rows;
    if (@$cols) {
        undef $row if $sth->{fbcpp_returning} && !$rows;
        if ($row) {
            _values( $sth, $dbh, $row ) or return;
            _keep_returning( $sth, $dbh, $row ) if $sth->{fbcpp_returning};
        }
        if ( !$sth->{fbcpp_auto} ) {
            $sth->{fbcpp_pending} = $row;
            $sth->STORE( Active => 1 );
            return $rows || '0E0';
        }
    }
    $sth->{fbcpp_rows} = $rows;
    DBD::FirebirdCpp::db::_auto_commit( $dbh, $sth ) or return;
    $sth->FETCH('Active');    # (again the last handle used, for $DBI::rows)
    return $rows || '0E0';
}

sub fetch {
    my ($sth) = @_;
    my $row;
    if ( $sth->{fbcpp_open} ) {
        my $dbh = $sth->{fbcpp_dbh} or return;
        if ( $sth->{ib_scrollable} ) {

            # where fb_scroll moves the cursor, or the next row; at the end
            # the cursor stays open, and can move back
            my ( $op, $n ) = @{ delete $sth->{fbcpp_scroll_to} || [ 0, 0 ] };
            $row = eval {
                $sth->{fbcpp_st}->scroll( $dbh->{fbcpp_tr}, $op, $n, $sth->{fbcpp_utf8}, $sth->{fbcpp_blob_max} );
            };
            unless ($row) {
                DBD::FirebirdCpp::_set_error( $sth, $@ ) if $@;
                return;
            }
            _values( $sth, $dbh, $row ) or return;
            $sth->{fbcpp_rows}++;
        }
        else {
            $row = eval { $sth->{fbcpp_st}->fetch( $dbh->{fbcpp_tr}, $sth->{fbcpp_utf8}, $sth->{fbcpp_blob_max} ) };
            if ( !$row ) {
                my $error = $@;
                $sth->finish;    # (which clears the error)
                DBD::FirebirdCpp::_set_error( $sth, $error ) if $error;
                return;
            }
            if ( @{ $sth->{fbcpp_finish} } && !_values( $sth, $dbh, $row ) ) {
                my @err = ( $sth->err, $sth->errstr, $sth->state );
                $sth->finish;
                return $sth->set_err(@err);
            }
            if   ( $sth->{fbcpp_dml_cursor} ) { _keep_returning( $sth, $dbh, $row ) }
            else                              { $sth->{fbcpp_rows}++ }
        }
    }
    else {    # the row of EXECUTE PROCEDURE or RETURNING
        $row = $sth->{fbcpp_pending};
        $sth->finish if $sth->FETCH('Active');
        return unless $row;
        $sth->{fbcpp_rows} = 1;
    }
    if ( $sth->FETCH('ChopBlanks') ) {
        s/ +\z// for grep { defined && !ref } @$row;
    }
    return $sth->_set_fbav($row);
}

*fetchrow_arrayref = \&fetch;

# make the values of the columns that need it those of the XS driver: the
# dates and times in their formats, CHAR in a character set of several bytes
# cut to its characters, LongReadLen, fb_bignum
sub _values {
    my ( $sth, $dbh, $row ) = @_;
    my $cols = $sth->{fbcpp_cols};
    for my $i ( @{ $sth->{fbcpp_finish} } ) {
        my $v = $row->[$i];
        next unless defined $v;
        my $c = $cols->[$i];
        my $t = $c->{type};
        if ( $t == SQL_TEXT ) {    # padded to bytes: cut to the declared characters
            my $chars = $c->{len} / $c->{bpc};
            if ( $c->{utf8cs} ) {
                my $decoded = utf8::is_utf8($v);
                utf8::decode($v) unless $decoded;
                $v = substr $v, 0, $chars if length $v > $chars;
                utf8::encode($v) unless $decoded;
            }
            else { $v = substr $v, 0, $chars }
        }
        elsif ( $t == SQL_TYPE_DATE ) {
            $v = DBD::Firebird::Common::_datetime( 'date', $sth->{ib_dateformat}, $v, 0 );
        }
        elsif ( $t == SQL_TYPE_TIME ) {
            $v = DBD::Firebird::Common::_datetime( 'time', $sth->{ib_timeformat}, 0, $v );
        }
        elsif ( $t == SQL_TIMESTAMP ) {
            $v = DBD::Firebird::Common::_datetime( 'timestamp', $sth->{ib_timestampformat}, @$v );
        }
        elsif ( $t == SQL_TIME_TZ || $t == SQL_TIME_TZ_EX ) {
            $v = _zoned( $sth, 'time', 0, @$v );
        }
        elsif ( $t == SQL_TIMESTAMP_TZ || $t == SQL_TIMESTAMP_TZ_EX ) {
            $v = _zoned( $sth, 'timestamp', @$v );
        }
        elsif ( $t == SQL_BLOB ) {    # (read up to LongReadLen + 1 bytes)
            my $max = $sth->{fbcpp_blob_max} - 1;
            my $chars = utf8::is_utf8($v);
            utf8::encode($v) if $chars;
            if ( length $v > $max ) {
                return $sth->set_err( -1, "Not enough LongReadLen buffer ($max bytes)", 'HY000' )
                    unless $sth->FETCH('LongTruncOk');
                $v = substr $v, 0, $max;
            }
            utf8::decode($v) if $chars;
        }
        else {    # INT128, DECFLOAT
            next unless $dbh->{ib_bignum};
            my $class = $t == SQL_INT128 && !$c->{scale} ? 'Math::BigInt' : 'Math::BigFloat';
            $v = $class->new($v);
        }
        $row->[$i] = $v;
    }
    return 1;
}

# a time in UTC with its zone: an offset + 1439 minutes, or the number of a
# named one (shown in UTC)
sub _zoned {
    my ( $sth, $kind, $days, $ticks, $zone, $offset ) = @_;
    $offset = $zone <= 2878 ? $zone - 1439 : 0 unless defined $offset;
    $ticks += $offset * 600_000;
    if    ( $ticks < 0 )            { $ticks += 864_000_000; $days-- }
    elsif ( $ticks >= 864_000_000 ) { $ticks -= 864_000_000; $days++ }
    return DBD::Firebird::Common::_datetime( $kind,
        $sth->{ $kind eq 'time' ? 'ib_timeformat' : 'ib_timestampformat' }, $days, $ticks, $offset );
}

sub rows {
    my ($sth) = @_;
    my $rows = $sth->{fbcpp_rows};
    return defined $rows ? $rows : -1;
}

sub _close_cursor {
    my ( $sth, $dbh ) = @_;
    return unless $sth->{fbcpp_open};
    $sth->{fbcpp_open} = 0;
    $dbh->{fbcpp_cursors}--;
    eval { $sth->{fbcpp_st}->close } if $dbh->{fbcpp_att};
    return;
}

# the statement is freed (DESTROY of the object)
sub _drop {
    my ($sth) = @_;
    my $dbh = $sth->{fbcpp_dbh};
    _close_cursor( $sth, $dbh ) if $dbh;
    delete $sth->{fbcpp_st};
    return;
}

sub finish {
    my ($sth) = @_;
    my $dbh = $sth->{fbcpp_dbh};
    $sth->{fbcpp_pending} = undef;
    $sth->{fbcpp_values}  = {};
    _close_cursor( $sth, $dbh ) if $dbh;
    $sth->STORE( Active => 0 );
    DBD::FirebirdCpp::db::_auto_commit( $dbh, $sth ) if $dbh && $dbh->{fbcpp_att};
    return 1;
}

sub FETCH {
    my ( $sth, $attr ) = @_;
    $attr =~ s/^fb_/ib_/;
    if ( my $code = $DBD::Firebird::Driver::st::ATTR{$attr} ) {
        my $dbh  = $sth->{fbcpp_dbh};
        my $cols = $sth->{fbcpp_auto} ? [] : $sth->{fbcpp_cols} || [];
        return $code->( $sth, $cols, $dbh && $dbh->{ib_dbi_metadata} );
    }
    if ( $attr eq 'ParamValues' ) {
        my $values = $sth->{fbcpp_values} || {};
        return %$values ? {%$values} : undef;
    }
    return $sth->{$attr} if $attr =~ /^(?:NAME|CursorName|ib_\w+)$/;
    return $sth->SUPER::FETCH($attr);
}

sub STORE {
    my ( $sth, $attr, $value ) = @_;
    if ( $attr =~ /^(?:fb|ib)_(\w+)/ ) {
        my $name = $1;
        return $sth->set_err( 2, 'fb_scrollable is an attribute for prepare', 'HY000' )
            if $name eq 'scrollable';
        return $sth->set_err( 2, 'fb_blob_stream: not in DBD::FirebirdCpp yet', 'HY000' )
            if $name eq 'blob_stream' && $value;
        $value = DBD::FirebirdCpp::db::_timeout( $sth->{fbcpp_dbh}, $value ) if $name eq 'timeout';
        $sth->{"ib_$name"} = $value;
        return 1;
    }
    return $sth->SUPER::STORE( $attr, $value );
}

sub cancel { return DBD::FirebirdCpp::db::_cancel( $_[0]{fbcpp_dbh}, $_[0] ) }

# fb_scroll: where the next fetch goes (an operation of Common's %SCROLL)
sub _scroll_set {
    my ( $sth, $op, $n ) = @_;
    return $sth->set_err( 2, $sth->{ib_scrollable}
        ? 'fb_scroll: the statement has no open cursor (execute it first)'
        : 'fb_scroll: the statement was not prepared with fb_scrollable', 'HY000' )
        unless $sth->{ib_scrollable} && $sth->{fbcpp_open};
    $sth->{fbcpp_scroll_to} = [ $op, $op >= 4 ? $n : 0 ];
    return 1;
}

# INSERT, UPDATE and DELETE with parameters and without BLOBs or arrays among
# them, nor RETURNING
sub _batch_usable {
    my ($sth) = @_;
    my $dbh = $sth->{fbcpp_dbh} or return 0;
    return 0 unless $sth->{fbcpp_st} && $dbh->{fbcpp_att};
    return 0 if $dbh->{fbcpp_no_batch} || @{ $sth->{fbcpp_cols} } || !@{ $sth->{fbcpp_params} };
    return 0 if $sth->{ib_timeout};
    my $type = $sth->{fbcpp_type};
    return 0 unless $type == stmt_insert || $type == stmt_update || $type == stmt_delete;
    return 0 if grep { $_->{type} == SQL_BLOB || $_->{type} == SQL_ARRAY } @{ $sth->{fbcpp_params} };
    return 1;
}

# the rows through IBatch: for each, its count, [ err, errstr, state ], or
# undef for a row to run alone. Each row is bound as for execute. A server
# older than 4.0 has no batches: all rows run alone, from then on.
sub _batch_execute {
    my ( $sth, $tuples ) = @_;
    my $dbh = $sth->{fbcpp_dbh};
    DBD::FirebirdCpp::db::_start_tx( $dbh, $sth ) or return;

    my @result;
    $#result = $#$tuples;
    my $np = @{ $sth->{fbcpp_params} };
    my ( @numbers, @rows );
    for my $k ( 0 .. $#$tuples ) {
        my $tuple = $tuples->[$k];
        next if ref $tuple ne 'ARRAY' || @$tuple != $np;    # execute gives the error
        my $bound = 1;
        for my $i ( 0 .. $np - 1 ) {
            $bound = _bind( $sth, $i, $tuple->[$i] ) or last;
        }
        if ( !$bound ) {
            $result[$k] = [ $sth->err, $sth->errstr, $sth->state ];
            $sth->set_err( undef, undef );
            next;
        }
        push @numbers, $k;
        push @rows, [ @{ $sth->{fbcpp_bind} } ];
    }
    $sth->{fbcpp_bind} = [];
    $sth->{fbcpp_values} = {};
    if (@rows) {
        my $done = eval { $sth->{fbcpp_st}->batch( $dbh->{fbcpp_tr}, \@rows ) };
        unless ($done) {
            $dbh->{fbcpp_no_batch} = 1;    # (no batches before Firebird 4.0)
            return [ map { $_ && ref $_ ? $_ : undef } @result ];
        }
        $result[ $numbers[$_] ] = $done->[$_] for 0 .. $#numbers;
    }

    # as after execute
    $dbh->{ib_last_returning} = undef if $sth->{fbcpp_type} == stmt_insert;
    DBD::FirebirdCpp::db::_auto_commit( $dbh, $sth ) or return;
    return \@result;
}

1;

__END__

=head1 NAME

DBD::FirebirdCpp - DBI driver for Firebird on fb-cpp, the C++ wrapper of the OO API

=head1 SYNOPSIS

  use DBI;

  my $dbh = DBI->connect( 'dbi:FirebirdCpp:db=/path/to/db.fdb;ib_charset=UTF8',
      $user, $password, { RaiseError => 1, AutoCommit => 1 } );

=head1 DESCRIPTION

DBD::FirebirdCpp is a driver of L<DBI> for Firebird on
L<fb-cpp|https://github.com/asfernandes/fb-cpp>, the C++ wrapper of the OO
API of Firebird 3.0 and later, which comes with this distribution. It is
built with L<DBD::Firebird> when a compiler of C++20 and the headers of
Firebird 4.0 or later are found (on Linux, the BSDs and macOS); it runs on
the client library of Firebird 3.0 and later.

The values of a row are read in C++; the rest is the Perl of the other
drivers (L<DBD::Firebird::Driver>): the DSN, the attributes, the catalog
methods and the C<fb_*> methods are those of L<DBD::Firebird>, and it gives
the same values and errors. C<execute_array> uses the batches of Firebird 4.0
(C<IBatch>), and C<fb_scrollable> the scrollable cursors of Firebird 5.0.

Not in it yet: events, the services API, ARRAY columns, BLOBs read or
written piece by piece (C<fb_blob_stream>, C<fb_blob_create>), the schemas
of the columns (Firebird 6.0), and the embedded engine.

=head1 SEE ALSO

L<DBD::Firebird>, L<DBD::FirebirdFFI>, L<DBD::FirebirdPP>, F<cpp/README.md>
in the distribution.

=head1 LICENSE

You may distribute under the terms of either the GNU General Public License
or the Artistic License, as specified in the Perl README file. fb-cpp is
under the MIT license (F<cpp/fb-cpp/LICENSE.md>).

=cut
