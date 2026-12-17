#
#   DBD::FirebirdFFI - DBI driver for Firebird through FFI::Platypus
#
#   Copyright (c) 2026 the DBD::Firebird authors
#
#   You may distribute under the terms of either the GNU General Public
#   License or the Artistic License, as specified in the Perl README file.
#

package DBD::FirebirdFFI;

use 5.010;
use strict;
use warnings;

use DBI 1.41 ();
use Config ();
use Carp ();

our $VERSION = '0.01';

our $drh;
our ( $err, $errstr, $sqlstate ) = ( 0, '', '' );

sub driver {
    return $drh if $drh;
    my ( $class, $attr ) = @_;

    DBD::FirebirdFFI::API::load();

    $drh = DBI::_new_drh(
        "${class}::dr",
        {   Name        => 'FirebirdFFI',
            Version     => $VERSION,
            Err         => \$err,
            Errstr      => \$errstr,
            State       => \$sqlstate,
            Attribution => "DBD::FirebirdFFI $VERSION (FFI::Platypus)",
        }
    );
    return $drh;
}

sub CLONE { undef $drh }

# ----------------------------------------------------------------------
# The client library through FFI::Platypus: the legacy ISC API, as the XS
# driver uses it.

package DBD::FirebirdFFI::API;

use strict;
use warnings;

our ( $ffi, $lib, $P, $PTR, $loaded );

# sizes of the C structures (XSQLDA, XSQLVAR, TEB) for this platform
our ( $VAR_SIZE, $DA_HEAD, $STATUS_LEN );

use constant {
    SQL_TEXT      => 452,
    SQL_VARYING   => 448,
    SQL_SHORT     => 500,
    SQL_LONG      => 496,
    SQL_FLOAT     => 482,
    SQL_DOUBLE    => 480,
    SQL_D_FLOAT   => 530,
    SQL_TIMESTAMP => 510,
    SQL_BLOB      => 520,
    SQL_ARRAY     => 540,
    SQL_QUAD      => 550,
    SQL_TYPE_TIME => 560,
    SQL_TYPE_DATE => 570,
    SQL_INT64     => 580,
    SQL_TIMESTAMP_TZ_EX => 32748,
    SQL_TIME_TZ_EX      => 32750,
    SQL_INT128          => 32752,
    SQL_TIMESTAMP_TZ    => 32754,
    SQL_TIME_TZ         => 32756,
    SQL_DEC16           => 32760,
    SQL_DEC34           => 32762,
    SQL_BOOLEAN         => 32764,
    SQL_NULL            => 32766,

    DSQL_close => 1,
    DSQL_drop  => 2,

    isc_info_end              => 1,
    isc_info_truncated        => 2,
    isc_info_sql_stmt_type    => 21,
    isc_info_sql_records      => 23,
    isc_info_req_select_count => 13,
    isc_info_req_insert_count => 14,
    isc_info_req_update_count => 15,
    isc_info_req_delete_count => 16,
    isc_info_ods_version      => 32,

    isc_info_sql_stmt_select         => 1,
    isc_info_sql_stmt_insert         => 2,
    isc_info_sql_stmt_update         => 3,
    isc_info_sql_stmt_delete         => 4,
    isc_info_sql_stmt_ddl            => 5,
    isc_info_sql_stmt_exec_procedure => 8,
    isc_info_sql_stmt_select_for_upd => 12,

    isc_dpb_version1      => 1,
    isc_dpb_user_name     => 28,
    isc_dpb_password      => 29,
    isc_dpb_lc_ctype      => 48,
    isc_dpb_sql_role_name => 60,
    isc_dpb_sql_dialect   => 63,

    isc_segment     => 335544366,    # isc_get_segment: part of a segment
    isc_segstr_eof  => 335544367,    # isc_get_segment: the end of the BLOB
};

# the functions: [ arguments, return type ]
my %FUNCS = (
    isc_attach_database         => [ [qw(opaque sint16 opaque opaque sint16 opaque)] ],
    isc_detach_database         => [ [qw(opaque opaque)] ],
    isc_start_multiple          => [ [qw(opaque opaque sint16 opaque)] ],
    isc_commit_transaction      => [ [qw(opaque opaque)] ],
    isc_rollback_transaction    => [ [qw(opaque opaque)] ],
    isc_dsql_allocate_statement => [ [qw(opaque opaque opaque)] ],
    isc_dsql_prepare            => [ [qw(opaque opaque opaque uint16 opaque uint16 opaque)] ],
    isc_dsql_describe           => [ [qw(opaque opaque uint16 opaque)] ],
    isc_dsql_describe_bind      => [ [qw(opaque opaque uint16 opaque)] ],
    isc_dsql_execute            => [ [qw(opaque opaque opaque uint16 opaque)] ],
    isc_dsql_execute2           => [ [qw(opaque opaque opaque uint16 opaque opaque)] ],
    isc_dsql_fetch              => [ [qw(opaque opaque uint16 opaque)] ],
    isc_dsql_free_statement     => [ [qw(opaque opaque uint16)] ],
    isc_dsql_sql_info           => [ [qw(opaque opaque sint16 opaque sint16 opaque)] ],
    isc_database_info           => [ [qw(opaque opaque sint16 opaque sint16 opaque)] ],
    isc_open_blob2              => [ [qw(opaque opaque opaque opaque opaque uint16 opaque)] ],
    isc_create_blob2            => [ [qw(opaque opaque opaque opaque opaque sint16 opaque)] ],
    isc_get_segment             => [ [qw(opaque opaque opaque uint16 opaque)] ],
    isc_put_segment             => [ [qw(opaque opaque uint16 opaque)] ],
    isc_close_blob              => [ [qw(opaque opaque)] ],
    fb_interpret                => [ [qw(opaque uint32 opaque)], 'sint32' ],
    isc_sqlcode                 => [ [qw(opaque)], 'sint32' ],
    fb_sqlstate                 => [ [qw(opaque opaque)], 'void' ],
    isc_get_client_version      => [ [qw(opaque)], 'void' ],
);

# where the client library is: DBD_FIREBIRDFFI_LIB, else FIREBIRD_HOME or
# FIREBIRD, else the system's places (FFI::CheckLib)
sub find_lib {
    return $ENV{DBD_FIREBIRDFFI_LIB} if $ENV{DBD_FIREBIRDFFI_LIB};

    require FFI::CheckLib;
    my @dirs;
    for my $home ( grep { defined && length } @ENV{qw(FIREBIRD_HOME FIREBIRD)} ) {
        push @dirs, grep { -d } "$home/lib", $home;
    }
    push @dirs, '/Library/Frameworks/Firebird.framework/Libraries'
        if $^O eq 'darwin';
    my ($found) = FFI::CheckLib::find_lib( lib => 'fbclient', libpath => \@dirs );
    return $found;
}

sub load {
    return 1 if $loaded;

    eval { require FFI::Platypus; FFI::Platypus->VERSION('1.00'); 1 }
        or Carp::croak("DBD::FirebirdFFI needs FFI::Platypus 1.00 or later: $@");
    require FFI::Platypus::Memory;
    require FFI::Platypus::Buffer;

    $lib = find_lib()
        or Carp::croak( 'DBD::FirebirdFFI: the Firebird client library (fbclient) was '
            . 'not found; set DBD_FIREBIRDFFI_LIB to its path' );

    $ffi = FFI::Platypus->new( api => 2, lib => [$lib] );
    no strict 'refs';
    for my $name ( sort keys %FUNCS ) {
        my ( $args, $ret ) = @{ $FUNCS{$name} };
        *{"DBD::FirebirdFFI::API::$name"} =
            $ffi->function( $name => $args => ( $ret || 'ssize_t' ) )->sub_ref;
    }

    # pointers: XSQLVAR is 4 shorts, 2 pointers, 4 x (short + char[32])
    $P   = $Config::Config{ptrsize};
    $PTR = $P == 8 ? 'Q' : 'L';
    $VAR_SIZE   = _align( 8 + 2 * $P + 4 * 34, $P );
    $DA_HEAD    = _align( 20, $P );
    $STATUS_LEN = 20 * $P;
    $loaded     = 1;
    return 1;
}

sub _align { my ( $n, $a ) = @_; return int( ( $n + $a - 1 ) / $a ) * $a }

# "LI-V6.3.4.1812 Firebird 5.0": the version after "Firebird "
# (isc_get_client_major_version() is the InterBase-compatible 6)
sub client_version {
    my $buf = alloc(256);
    isc_get_client_version($buf);
    ( my $v = peek( $buf, 256 ) ) =~ s/\0.*//s;
    mfree($buf);
    return $v =~ /Firebird (\d+\.\d+)/ ? $1 : undef;
}

# memory outside Perl, for what the client library keeps a pointer to
sub alloc { return FFI::Platypus::Memory::calloc( $_[0], 1 ) }
sub mfree { FFI::Platypus::Memory::free( $_[0] ) if $_[0] }
sub peek  { return FFI::Platypus::Buffer::buffer_to_scalar( $_[0], $_[1] ) }

sub poke {
    my ( $ptr, $bytes ) = @_;
    my ( $src, $size ) = FFI::Platypus::Buffer::scalar_to_buffer($bytes);
    FFI::Platypus::Memory::memcpy( $ptr, $src, $size ) if $size;
    return;
}

# the address of a Perl string's buffer (valid while it is not changed)
sub addr { my ($p) = FFI::Platypus::Buffer::scalar_to_buffer( $_[0] ); return $p }

# a status vector: [ message, sqlcode, sqlstate ] of the error in it
sub status_error {
    my ($status) = @_;

    my $msg = '';
    my $pv  = alloc($P);
    my $buf = alloc(1024);
    poke( $pv, pack( $PTR, $status ) );
    my @lines;
    while ( fb_interpret( $buf, 1024, $pv ) > 0 ) {
        my $line = peek( $buf, 1024 );
        $line =~ s/\0.*//s;
        push @lines, $line;
    }
    mfree($pv);
    my $code = isc_sqlcode($status);
    poke( $buf, "\0" x 8 );
    fb_sqlstate( $buf, $status );
    ( my $state = peek( $buf, 6 ) ) =~ s/\0.*//s;
    mfree($buf);

    $msg = join "\n-", @lines;
    return ( $msg, $code, $state || 'HY000' );
}

# little-endian integers of the info calls
sub vax_int {
    my ( $bytes ) = @_;
    my $n = length $bytes;
    return $n == 1 ? unpack( 'c', $bytes )
         : $n == 2 ? unpack( 's<', $bytes )
         : $n == 4 ? unpack( 'l<', $bytes )
         : $n == 8 ? unpack( 'q<', $bytes )
         : 0;
}

# ----------------------------------------------------------------------

package DBD::FirebirdFFI::dr;

use strict;
use warnings;

our $imp_data_size = 0;

# dbi:FirebirdFFI:db=...;host=...;port=...;ib_charset=...;ib_role=...
sub _parse_dsn {
    my ($dsn) = @_;
    my %p;
    if ( $dsn =~ /=/ ) {
        for ( split /;/, $dsn ) {
            my ( $k, $v ) = split /=/, $_, 2;
            next unless defined $k && length $k;
            $k = 'database' if $k eq 'db' || $k eq 'dbname';
            $p{$k} = $v;
        }
    }
    else {
        $p{database} = $dsn;
    }
    return \%p;
}

sub connect {
    my ( $drh, $dsn, $user, $pass, $attr ) = @_;
    $attr ||= {};

    my $p  = _parse_dsn($dsn);
    my $db = $p->{database};
    return $drh->set_err( -1, 'no database in the DSN', 'HY000' )
        unless defined $db && length $db;
    if ( defined $p->{host} && length $p->{host} ) {
        $db = $p->{host} . ( $p->{port} ? "/$p->{port}" : '' ) . ":$db";
    }

    $user = $ENV{ISC_USER}     unless defined $user && length $user;
    $pass = $ENV{ISC_PASSWORD} unless defined $pass && length $pass;
    my $charset = $p->{ib_charset} // $attr->{ib_charset};
    my $role    = $p->{ib_role}    // $attr->{ib_role};
    my $dialect = $p->{ib_dialect} // $attr->{ib_dialect} // 3;

    my $dpb = chr( DBD::FirebirdFFI::API::isc_dpb_version1() );
    my $add = sub {
        my ( $item, $value ) = @_;
        return unless defined $value && length $value;
        $dpb .= chr($item) . chr( length $value ) . $value;
    };
    $add->( DBD::FirebirdFFI::API::isc_dpb_user_name(),     $user );
    $add->( DBD::FirebirdFFI::API::isc_dpb_password(),      $pass );
    $add->( DBD::FirebirdFFI::API::isc_dpb_lc_ctype(),      $charset );
    $add->( DBD::FirebirdFFI::API::isc_dpb_sql_role_name(), $role );
    $dpb .= chr( DBD::FirebirdFFI::API::isc_dpb_sql_dialect() ) . chr(4) . pack( 'l<', $dialect );

    my $status = DBD::FirebirdFFI::API::alloc($DBD::FirebirdFFI::API::STATUS_LEN);
    my $dbp    = DBD::FirebirdFFI::API::alloc(4);
    my $trp    = DBD::FirebirdFFI::API::alloc(4);
    my $dbname = $db;
    utf8::encode($dbname) if utf8::is_utf8($dbname);

    if ( DBD::FirebirdFFI::API::isc_attach_database( $status, length $dbname, DBD::FirebirdFFI::API::addr($dbname), $dbp,
            length $dpb, DBD::FirebirdFFI::API::addr($dpb) ) )
    {
        my ( $msg, $code, $state ) = DBD::FirebirdFFI::API::status_error($status);
        DBD::FirebirdFFI::API::mfree($_) for $status, $dbp, $trp;
        return $drh->set_err( $code, $msg, $state );
    }

    my ( $outer, $dbh ) = DBI::_new_dbh( $drh, { Name => $dsn } );
    $dbh->{fbffi_status}  = $status;
    $dbh->{fbffi_db}      = $dbp;
    $dbh->{fbffi_tr}      = $trp;
    $dbh->{fbffi_dialect} = $dialect;
    $dbh->{fbffi_sths}    = {};
    $dbh->{ib_charset}    = $charset;
    $dbh->{ib_enable_utf8} =
        $attr->{ib_enable_utf8} && defined $charset && uc($charset) eq 'UTF8' ? 1 : 0;
    $dbh->{fb_dateformat}      = '%x';
    $dbh->{fb_timeformat}      = '%X';
    $dbh->{fb_timestampformat} = '%c';
    $dbh->STORE( Active => 1 );
    return $outer;
}

sub data_sources { return () }

sub disconnect_all { }

# ----------------------------------------------------------------------

package DBD::FirebirdFFI::db;

use strict;
use warnings;
use Scalar::Util ();

our $imp_data_size = 0;

# an error in the handle's status vector
sub _error {
    my ( $h, $status ) = @_;
    my ( $msg, $code, $state ) = DBD::FirebirdFFI::API::status_error($status);
    $h->set_err( $code, $msg, $state );
    return;
}

sub _tr_active {
    my ($dbh) = @_;
    return unpack( 'L', DBD::FirebirdFFI::API::peek( $dbh->{fbffi_tr}, 4 ) ) != 0;
}

sub _start_tx {
    my ( $dbh, $h ) = @_;
    return 1 if _tr_active($dbh);

    # a TEB: { db handle pointer, int tpb length, tpb pointer }
    my $teb = pack( $DBD::FirebirdFFI::API::PTR, $dbh->{fbffi_db} )
        . pack( 'l', 0 ) . ( "\0" x ( $DBD::FirebirdFFI::API::P - 4 ) )
        . pack( $DBD::FirebirdFFI::API::PTR, 0 );
    DBD::FirebirdFFI::API::isc_start_multiple( $dbh->{fbffi_status}, $dbh->{fbffi_tr}, 1, DBD::FirebirdFFI::API::addr($teb) )
        and return _error( $h || $dbh, $dbh->{fbffi_status} );
    return 1;
}

# the transaction ends: the open cursors with it
sub _end_tx {
    my ( $dbh, $h, $commit ) = @_;
    return 1 unless _tr_active($dbh);
    for my $sth ( values %{ $dbh->{fbffi_sths} } ) {
        next unless $sth && $sth->{fbffi_open};
        $sth->{fbffi_open} = 0;
        $sth->STORE( Active => 0 );
        DBD::FirebirdFFI::API::isc_dsql_free_statement( $dbh->{fbffi_status}, $sth->{fbffi_stmt},
            DBD::FirebirdFFI::API::DSQL_close() );
    }
    my $rc = $commit
        ? DBD::FirebirdFFI::API::isc_commit_transaction( $dbh->{fbffi_status}, $dbh->{fbffi_tr} )
        : DBD::FirebirdFFI::API::isc_rollback_transaction( $dbh->{fbffi_status}, $dbh->{fbffi_tr} );
    return $rc ? _error( $h || $dbh, $dbh->{fbffi_status} ) : 1;
}

# under AutoCommit: commit once no cursor is open
sub _auto_commit {
    my ( $dbh, $h ) = @_;
    return 1 unless $dbh->FETCH('AutoCommit');
    for my $sth ( values %{ $dbh->{fbffi_sths} } ) {
        return 1 if $sth && $sth->{fbffi_open};
    }
    return _end_tx( $dbh, $h, 1 );
}

sub commit {
    my ($dbh) = @_;
    if ( $dbh->FETCH('AutoCommit') ) {
        warn "commit ineffective with AutoCommit enabled" if $dbh->FETCH('Warn');
        return 1;
    }
    return _end_tx( $dbh, $dbh, 1 );
}

sub rollback {
    my ($dbh) = @_;
    if ( $dbh->FETCH('AutoCommit') ) {
        warn "rollback ineffective with AutoCommit enabled" if $dbh->FETCH('Warn');
        return 1;
    }
    return _end_tx( $dbh, $dbh, 0 );
}

sub prepare {
    my ( $dbh, $statement, $attr ) = @_;
    $attr ||= {};

    my ( $outer, $sth ) = DBI::_new_sth( $dbh, { Statement => $statement } );
    $sth->{fbffi_dbh} = $dbh;
    Scalar::Util::weaken( $sth->{fbffi_dbh} );
    for (qw(fb_dateformat fb_timeformat fb_timestampformat)) {
        ( my $ib = $_ ) =~ s/^fb_/ib_/;
        $sth->{$_} = $attr->{$_} // $attr->{$ib} // $dbh->{$_};
    }
    for my $k ( grep { !/^(?:ib|fb)_/ } keys %$attr ) {    # ChopBlanks ...
        $sth->STORE( $k, $attr->{$k} );
    }

    DBD::FirebirdFFI::st::_prepare( $sth, $dbh, $statement ) or return;
    $dbh->{fbffi_sths}{ Scalar::Util::refaddr($sth) } = $sth;
    Scalar::Util::weaken( $dbh->{fbffi_sths}{ Scalar::Util::refaddr($sth) } );
    return $outer;
}

sub ping {
    my ($dbh) = @_;
    return 0 unless $dbh->FETCH('Active');
    my $item = chr( DBD::FirebirdFFI::API::isc_info_ods_version() );
    my $buf  = "\0" x 32;
    return DBD::FirebirdFFI::API::isc_database_info( $dbh->{fbffi_status}, $dbh->{fbffi_db},
        1, DBD::FirebirdFFI::API::addr($item), 32, DBD::FirebirdFFI::API::addr($buf) ) ? 0 : 1;
}

sub disconnect {
    my ($dbh) = @_;
    return 1 unless $dbh->{fbffi_db};
    $dbh->STORE( Active => 0 );
    _end_tx( $dbh, $dbh, 0 );    # as the XS driver: roll back
    for my $sth ( values %{ $dbh->{fbffi_sths} } ) {
        DBD::FirebirdFFI::st::_drop($sth) if $sth;
    }
    my $rc = DBD::FirebirdFFI::API::isc_detach_database( $dbh->{fbffi_status}, $dbh->{fbffi_db} );
    my $ok = $rc ? _error( $dbh, $dbh->{fbffi_status} ) : 1;
    DBD::FirebirdFFI::API::mfree( delete $dbh->{$_} ) for qw(fbffi_db fbffi_tr fbffi_status);
    return $ok;
}

sub STORE {
    my ( $dbh, $attr, $value ) = @_;
    if ( $attr eq 'AutoCommit' ) {
        my $on = $value ? 1 : 0;
        if ( $on && !$dbh->{AutoCommit} && $dbh->{fbffi_db} ) {
            _end_tx( $dbh, $dbh, 1 ) or return;
        }
        $dbh->{AutoCommit} = $on;
        return 1;
    }
    if ( $attr =~ /^(?:ib|fb)_(\w+)/ ) {
        my $name = $1;
        $attr = "fb_$name" if $name =~ /^(?:date|time|timestamp)format$/;
        $dbh->{$attr} = $value;
        return 1;
    }
    return $dbh->SUPER::STORE( $attr, $value );
}

sub FETCH {
    my ( $dbh, $attr ) = @_;
    return $dbh->{AutoCommit} if $attr eq 'AutoCommit';
    if ( $attr =~ /^(?:ib|fb)_(\w+)/ ) {
        my $name = $1;
        $attr = "fb_$name" if $name =~ /^(?:date|time|timestamp)format$/;
        return $dbh->{$attr};
    }
    return $dbh->SUPER::FETCH($attr);
}

sub DESTROY {
    my ($dbh) = @_;
    $dbh->disconnect if $dbh->{fbffi_db};
}

# ----------------------------------------------------------------------

package DBD::FirebirdFFI::st;

use strict;
use warnings;
use POSIX ();

our $imp_data_size = 0;

my %STMT_IS_SELECT = map { $_ => 1 } DBD::FirebirdFFI::API::isc_info_sql_stmt_select(),
    DBD::FirebirdFFI::API::isc_info_sql_stmt_select_for_upd();

# DBI type codes
my %DBI_TYPE = (
    DBD::FirebirdFFI::API::SQL_TEXT()      => DBI::SQL_CHAR(),
    DBD::FirebirdFFI::API::SQL_VARYING()   => DBI::SQL_VARCHAR(),
    DBD::FirebirdFFI::API::SQL_SHORT()     => DBI::SQL_SMALLINT(),
    DBD::FirebirdFFI::API::SQL_LONG()      => DBI::SQL_INTEGER(),
    DBD::FirebirdFFI::API::SQL_INT64()     => DBI::SQL_BIGINT(),
    DBD::FirebirdFFI::API::SQL_FLOAT()     => DBI::SQL_REAL(),
    DBD::FirebirdFFI::API::SQL_DOUBLE()    => DBI::SQL_DOUBLE(),
    DBD::FirebirdFFI::API::SQL_D_FLOAT()   => DBI::SQL_DOUBLE(),
    DBD::FirebirdFFI::API::SQL_TIMESTAMP() => DBI::SQL_TYPE_TIMESTAMP(),
    DBD::FirebirdFFI::API::SQL_TYPE_DATE() => DBI::SQL_TYPE_DATE(),
    DBD::FirebirdFFI::API::SQL_TYPE_TIME() => DBI::SQL_TYPE_TIME(),
    DBD::FirebirdFFI::API::SQL_BLOB()      => DBI::SQL_LONGVARBINARY(),
    DBD::FirebirdFFI::API::SQL_BOOLEAN()   => DBI::SQL_BOOLEAN(),
);

# the types read as text, which the server formats: [ text length ]
my %AS_TEXT = (
    DBD::FirebirdFFI::API::SQL_INT128()          => 48,
    DBD::FirebirdFFI::API::SQL_DEC16()           => 32,
    DBD::FirebirdFFI::API::SQL_DEC34()           => 48,
    DBD::FirebirdFFI::API::SQL_TIMESTAMP_TZ()    => 72,
    DBD::FirebirdFFI::API::SQL_TIMESTAMP_TZ_EX() => 72,
    DBD::FirebirdFFI::API::SQL_TIME_TZ()         => 64,
    DBD::FirebirdFFI::API::SQL_TIME_TZ_EX()      => 64,
);

# bytes per character of the multi-byte character sets (RDB$CHARACTER_SETS)
my %BYTES_PER_CHAR = ( 3 => 3, 4 => 4, 5 => 2, 6 => 2, 44 => 2, 56 => 2, 57 => 2,
    67 => 2, 68 => 2, 69 => 4 );

sub _dbh { return $_[0]->{fbffi_dbh} }

sub _error { my ( $sth, $status ) = @_; return DBD::FirebirdFFI::db::_error( $sth, $status ) }

# an XSQLDA for n variables
sub _new_sqlda {
    my ($n) = @_;
    $n = 1 if $n < 1;
    my $len = $DBD::FirebirdFFI::API::DA_HEAD + $n * $DBD::FirebirdFFI::API::VAR_SIZE;
    my $da  = DBD::FirebirdFFI::API::alloc($len);
    DBD::FirebirdFFI::API::poke( $da, pack( 's', 1 ) );                     # SQLDA_VERSION1
    DBD::FirebirdFFI::API::poke( $da + 12, pack( 'l s', $len, $n ) );       # sqldabc, sqln
    return $da;
}

sub _sqld { return unpack( 's', DBD::FirebirdFFI::API::peek( $_[0] + 18, 2 ) ) }

# the description of variable i: type, scale, subtype, length, names
sub _describe_var {
    my ( $da, $i ) = @_;
    my $var = $da + $DBD::FirebirdFFI::API::DA_HEAD + $i * $DBD::FirebirdFFI::API::VAR_SIZE;
    my ( $type, $scale, $sub, $len ) = unpack( 's4', DBD::FirebirdFFI::API::peek( $var, 8 ) );
    my $names = DBD::FirebirdFFI::API::peek( $var + 8 + 2 * $DBD::FirebirdFFI::API::P, 4 * 34 );
    my ( $nl, $name, $rl, $rel, $ol, $own, $al, $alias ) = unpack( '(s a32)4', $names );
    return {
        var      => $var,
        type     => $type & ~1,
        nullable => $type & 1,
        scale    => $scale,
        subtype  => $sub,
        len      => $len,
        name     => substr( $name, 0, $nl ),
        relname  => substr( $rel, 0, $rl ),
        alias    => substr( $alias, 0, $al ),
    };
}

sub _set_var {
    my ( $v, $type, $sub, $len, $data, $ind ) = @_;
    DBD::FirebirdFFI::API::poke( $v->{var}, pack( 's s s s', $type, $v->{scale}, $sub, $len ) );
    DBD::FirebirdFFI::API::poke( $v->{var} + 8, pack( $DBD::FirebirdFFI::API::PTR x 2, $data, $ind ) );
}

sub _info {
    my ( $sth, $dbh, $items, $size ) = @_;
    my $buf = "\0" x $size;
    DBD::FirebirdFFI::API::isc_dsql_sql_info( $dbh->{fbffi_status}, $sth->{fbffi_stmt}, length $items,
        DBD::FirebirdFFI::API::addr($items), $size, DBD::FirebirdFFI::API::addr($buf) )
        and return _error( $sth, $dbh->{fbffi_status} );
    return $buf;
}

# parse an info buffer into { item => value }; isc_info_sql_records has
# sub-items, added up by kind
sub _parse_info {
    my ($buf) = @_;
    my %r;
    my $pos = 0;
    while ( $pos < length $buf ) {
        my $item = ord substr( $buf, $pos, 1 );
        last if $item == DBD::FirebirdFFI::API::isc_info_end() || $item == DBD::FirebirdFFI::API::isc_info_truncated();
        my $len = unpack( 's<', substr( $buf, $pos + 1, 2 ) );
        my $val = substr( $buf, $pos + 3, $len );
        if ( $item == DBD::FirebirdFFI::API::isc_info_sql_records() ) {
            my $p = 0;
            while ( $p < length $val ) {
                my $sub = ord substr( $val, $p, 1 );
                last if $sub == DBD::FirebirdFFI::API::isc_info_end();
                my $l = unpack( 's<', substr( $val, $p + 1, 2 ) );
                $r{"records_$sub"} = DBD::FirebirdFFI::API::vax_int( substr( $val, $p + 3, $l ) );
                $p += 3 + $l;
            }
        }
        else {
            $r{$item} = DBD::FirebirdFFI::API::vax_int($val);
        }
        $pos += 3 + $len;
    }
    return \%r;
}

sub _prepare {
    my ( $sth, $dbh, $statement ) = @_;

    DBD::FirebirdFFI::db::_start_tx( $dbh, $sth ) or return;

    my $st   = $dbh->{fbffi_status};
    my $stmt = DBD::FirebirdFFI::API::alloc(4);
    $sth->{fbffi_stmt} = $stmt;
    DBD::FirebirdFFI::API::isc_dsql_allocate_statement( $st, $dbh->{fbffi_db}, $stmt )
        and return _error( $sth, $st );

    my $sql = $statement;
    utf8::encode($sql) if utf8::is_utf8($sql);
    my $out = _new_sqlda(1);
    $sth->{fbffi_out} = $out;
    DBD::FirebirdFFI::API::isc_dsql_prepare( $st, $dbh->{fbffi_tr}, $stmt, length $sql, DBD::FirebirdFFI::API::addr($sql),
        $dbh->{fbffi_dialect}, $out )
        and return _error( $sth, $st );

    my $info = _info( $sth, $dbh, chr( DBD::FirebirdFFI::API::isc_info_sql_stmt_type() ), 16 ) // return;
    $sth->{fbffi_type} = _parse_info($info)->{ DBD::FirebirdFFI::API::isc_info_sql_stmt_type() } || 0;

    # the columns
    my $n = _sqld($out);
    if ( $n > 1 ) {
        DBD::FirebirdFFI::API::mfree($out);
        $out = $sth->{fbffi_out} = _new_sqlda($n);
        DBD::FirebirdFFI::API::isc_dsql_describe( $st, $stmt, 1, $out ) and return _error( $sth, $st );
    }
    _setup_columns( $sth, $out, $n );

    # the parameters
    my $in = _new_sqlda(1);
    $sth->{fbffi_in} = $in;
    DBD::FirebirdFFI::API::isc_dsql_describe_bind( $st, $stmt, 1, $in ) and return _error( $sth, $st );
    my $np = _sqld($in);
    if ( $np > 1 ) {
        DBD::FirebirdFFI::API::mfree($in);
        $in = $sth->{fbffi_in} = _new_sqlda($np);
        DBD::FirebirdFFI::API::isc_dsql_describe_bind( $st, $stmt, 1, $in ) and return _error( $sth, $st );
    }
    $sth->{fbffi_params} = [ map { _describe_var( $in, $_ ) } 0 .. $np - 1 ];
    $sth->{fbffi_bind}   = [];

    $sth->STORE( NUM_OF_PARAMS => $np );
    $sth->STORE( NUM_OF_FIELDS => $n ) if $n;
    return 1;
}

# one buffer for a row: each value at an aligned offset, then its indicator
sub _setup_columns {
    my ( $sth, $out, $n ) = @_;
    my @cols;
    my $size = 0;
    for my $i ( 0 .. $n - 1 ) {
        my $c = _describe_var( $out, $i );
        $c->{as} = $c->{type};
        $c->{bytes} = $c->{len};
        if ( $c->{type} == DBD::FirebirdFFI::API::SQL_TEXT() ) {
            my $cs = $c->{subtype} & 0xff;
            my $bpc = $BYTES_PER_CHAR{$cs};
            $c->{bpc}    = $bpc if $bpc && $bpc > 1;
            $c->{utf8cs} = 1    if $cs == 3 || $cs == 4;
        }
        if ( my $tlen = $AS_TEXT{ $c->{type} } ) {
            $c->{as} = DBD::FirebirdFFI::API::SQL_VARYING();
            $c->{bytes} = $tlen;
        }
        my $data_len = $c->{bytes} + ( $c->{as} == DBD::FirebirdFFI::API::SQL_VARYING() ? 2 : 0 );
        $c->{off}     = $size;
        $c->{ind_off} = DBD::FirebirdFFI::API::_align( $size + $data_len, 2 );
        $size = DBD::FirebirdFFI::API::_align( $c->{ind_off} + 2, 8 );
        push @cols, $c;
    }
    my $row = DBD::FirebirdFFI::API::alloc( $size || 8 );
    $sth->{fbffi_row}      = $row;
    $sth->{fbffi_row_size} = $size;
    for my $c (@cols) {
        _set_var( $c, ( $c->{as} | 1 ), ( $c->{as} == $c->{type} ? $c->{subtype} : 0 ),
            $c->{bytes}, $row + $c->{off}, $row + $c->{ind_off} );
    }
    $sth->{fbffi_cols} = \@cols;
    $sth->{NAME}       = [ map { length $_->{alias} ? $_->{alias} : $_->{name} } @cols ];
}

sub bind_param {
    my ( $sth, $param, $value, $attr ) = @_;
    return $sth->set_err( -1, "bind_param: parameter $param out of range", 'HY000' )
        if $param !~ /^\d+$/ || $param < 1 || $param > @{ $sth->{fbffi_params} };
    $sth->{fbffi_bind}[ $param - 1 ] = $value;
    return 1;
}

# bind the values: a text value for most, which the server converts
sub _bind_params {
    my ( $sth, $dbh ) = @_;
    my $params = $sth->{fbffi_params};
    my @vals   = @{ $sth->{fbffi_bind} };
    my $utf8   = $dbh->{ib_enable_utf8};

    # first the values in one Perl string, then their addresses
    my $buf = '';
    my @set;
    for my $i ( 0 .. $#$params ) {
        my $v   = $params->[$i];
        my $val = $vals[$i];
        my ( $type, $sub, $len, $bytes );
        if ( !defined $val ) {
            ( $type, $sub, $len, $bytes ) = ( $v->{type}, $v->{subtype}, $v->{len}, undef );
        }
        elsif ( $v->{type} == DBD::FirebirdFFI::API::SQL_BLOB() ) {
            my $quad = _write_blob( $sth, $dbh, $val, $v->{subtype} == 1 && $utf8 ) // return;
            ( $type, $sub, $len, $bytes ) = ( DBD::FirebirdFFI::API::SQL_BLOB(), $v->{subtype}, 8, $quad );
        }
        elsif ( $v->{type} == DBD::FirebirdFFI::API::SQL_BOOLEAN() ) {
            my $b = $val =~ /^(?:f|false|n|no|off|0+)?$/i ? 0 : 1;
            ( $type, $sub, $len, $bytes ) = ( DBD::FirebirdFFI::API::SQL_BOOLEAN(), 0, 1, chr $b );
        }
        else {
            $bytes = "$val";
            utf8::encode($bytes) if utf8::is_utf8($bytes);
            return $sth->set_err( -1, 'a value of more than 32767 bytes for parameter '
                    . ( $i + 1 ), 'HY000' )
                if length $bytes > 32767;
            my $is_text = $v->{type} == DBD::FirebirdFFI::API::SQL_TEXT() || $v->{type} == DBD::FirebirdFFI::API::SQL_VARYING();
            ( $type, $sub, $len ) = ( DBD::FirebirdFFI::API::SQL_TEXT(), $is_text ? $v->{subtype} : 0,
                length $bytes );
        }
        my $off = length $buf;
        $buf .= defined $bytes ? $bytes : '';
        $buf .= "\0" x ( DBD::FirebirdFFI::API::_align( length $buf, 8 ) - length $buf );
        my $ind_off = length $buf;
        $buf .= pack( 's', defined $bytes ? 0 : -1 ) . "\0" x 6;
        push @set, [ $v, $type, $sub, $len, $off, $ind_off ];
    }
    my $base = DBD::FirebirdFFI::API::addr($buf);
    for (@set) {
        my ( $v, $type, $sub, $len, $off, $ind_off ) = @$_;
        _set_var( $v, $type | 1, $sub, $len, $base + $off, $base + $ind_off );
    }
    return \$buf;    # the caller keeps it until the statement ran
}

sub execute {
    my ( $sth, @bind ) = @_;
    my $dbh = _dbh($sth) or return $sth->set_err( -1, 'the database handle is gone', 'HY000' );
    return $sth->set_err( -1, 'the statement was not prepared', 'HY000' )
        unless $sth->{fbffi_stmt};
    my $st = $dbh->{fbffi_status};

    if (@bind) {
        return $sth->set_err( -1, sprintf( 'execute: %d values for %d parameters',
                scalar @bind, scalar @{ $sth->{fbffi_params} } ), 'HY000' )
            if @bind != @{ $sth->{fbffi_params} };
        $sth->{fbffi_bind} = [@bind];
    }

    if ( $sth->{fbffi_open} ) {
        DBD::FirebirdFFI::API::isc_dsql_free_statement( $st, $sth->{fbffi_stmt}, DBD::FirebirdFFI::API::DSQL_close() );
        $sth->{fbffi_open} = 0;
        $sth->STORE( Active => 0 );
    }

    DBD::FirebirdFFI::db::_start_tx( $dbh, $sth ) or return;

    my $keep = @{ $sth->{fbffi_params} } ? ( _bind_params( $sth, $dbh ) // return ) : undef;
    my $in   = @{ $sth->{fbffi_params} } ? $sth->{fbffi_in} : 0;
    my $type = $sth->{fbffi_type};
    $sth->{fbffi_rows}    = 0;
    $sth->{fbffi_pending} = undef;

    if ( $STMT_IS_SELECT{$type} ) {
        DBD::FirebirdFFI::API::isc_dsql_execute( $st, $dbh->{fbffi_tr}, $sth->{fbffi_stmt},
            $dbh->{fbffi_dialect}, $in )
            and return _error( $sth, $st );
        $sth->{fbffi_open} = 1;
        $sth->STORE( Active => 1 );
        return '0E0';
    }

    my $out = @{ $sth->{fbffi_cols} } ? $sth->{fbffi_out} : 0;
    DBD::FirebirdFFI::API::isc_dsql_execute2( $st, $dbh->{fbffi_tr}, $sth->{fbffi_stmt},
        $dbh->{fbffi_dialect}, $in, $out )
        and return _error( $sth, $st );

    my $rows = -1;
    my $info = _info( $sth, $dbh, chr( DBD::FirebirdFFI::API::isc_info_sql_records() ), 64 );
    if ( defined $info ) {
        my $r = _parse_info($info);
        $rows = ( $r->{ 'records_' . DBD::FirebirdFFI::API::isc_info_req_insert_count() } || 0 )
              + ( $r->{ 'records_' . DBD::FirebirdFFI::API::isc_info_req_update_count() } || 0 )
              + ( $r->{ 'records_' . DBD::FirebirdFFI::API::isc_info_req_delete_count() } || 0 );
    }
    $sth->{fbffi_rows} = $rows;

    # EXECUTE PROCEDURE or RETURNING: the one row is already there
    if ($out) {
        $sth->{fbffi_pending} = _read_row( $sth, $dbh ) // return;
        $sth->STORE( Active => 1 );
    }
    else {
        DBD::FirebirdFFI::db::_auto_commit( $dbh, $sth ) or return;
    }
    return $rows == 0 ? '0E0' : $rows;
}

sub fetch {
    my ($sth) = @_;
    my $dbh = _dbh($sth) or return;

    if ( my $row = delete $sth->{fbffi_pending} ) {
        $sth->{fbffi_rows} = 1;
        $sth->STORE( Active => 0 );
        DBD::FirebirdFFI::db::_auto_commit( $dbh, $sth );
        return $sth->_set_fbav($row);
    }
    return unless $sth->{fbffi_open};

    my $rc = DBD::FirebirdFFI::API::isc_dsql_fetch( $dbh->{fbffi_status}, $sth->{fbffi_stmt},
        $dbh->{fbffi_dialect}, $sth->{fbffi_out} );
    if ( $rc == 100 ) {
        $sth->finish;
        return;
    }
    if ($rc) {
        my @err = DBD::FirebirdFFI::API::status_error( $dbh->{fbffi_status} );
        $sth->finish;    # (which clears the error)
        return $sth->set_err( $err[1], $err[0], $err[2] );
    }
    my $row = _read_row( $sth, $dbh );
    if ( !$row ) {
        my @err = ( $sth->err, $sth->errstr, $sth->state );
        $sth->finish;
        return $sth->set_err(@err);
    }
    $sth->{fbffi_rows}++;
    if ( $sth->FETCH('ChopBlanks') ) {
        s/ +\z// for grep { defined } @$row;
    }
    return $sth->_set_fbav($row);
}

*fetchrow_arrayref = \&fetch;

my %SCALED = map { $_ => 1 } DBD::FirebirdFFI::API::SQL_SHORT(), DBD::FirebirdFFI::API::SQL_LONG(), DBD::FirebirdFFI::API::SQL_INT64();
my %INT_FMT = ( DBD::FirebirdFFI::API::SQL_SHORT() => 's', DBD::FirebirdFFI::API::SQL_LONG() => 'l', DBD::FirebirdFFI::API::SQL_INT64() => 'q' );

sub _read_row {
    my ( $sth, $dbh ) = @_;
    my $raw  = DBD::FirebirdFFI::API::peek( $sth->{fbffi_row}, $sth->{fbffi_row_size} );
    my $utf8 = $dbh->{ib_enable_utf8};
    my @row;
    for my $c ( @{ $sth->{fbffi_cols} } ) {
        if ( unpack( 's', substr( $raw, $c->{ind_off}, 2 ) ) < 0 ) {
            push @row, undef;
            next;
        }
        my $t = $c->{as};
        my $v;
        if ( $t == DBD::FirebirdFFI::API::SQL_VARYING() ) {
            my $l = unpack( 's', substr( $raw, $c->{off}, 2 ) );
            $v = substr( $raw, $c->{off} + 2, $l );
            utf8::decode($v) if $utf8;
        }
        elsif ( $t == DBD::FirebirdFFI::API::SQL_TEXT() ) {
            $v = substr( $raw, $c->{off}, $c->{bytes} );
            if ( my $bpc = $c->{bpc} ) {
                # padded to bytes: cut to the declared length in characters
                my $chars = $c->{bytes} / $bpc;
                if ( $c->{utf8cs} ) {
                    utf8::decode($v);
                    $v = substr( $v, 0, $chars ) if length $v > $chars;
                    utf8::encode($v) unless $utf8;
                }
                else {
                    $v = substr( $v, 0, $chars );    # as the XS driver
                }
            }
            elsif ($utf8) {
                utf8::decode($v);
            }
        }
        elsif ( my $f = $INT_FMT{$t} ) {
            $v = unpack( $f, substr( $raw, $c->{off}, 8 ) );
            $v = _scaled( $v, $c->{scale} ) if $c->{scale} < 0;
        }
        elsif ( $t == DBD::FirebirdFFI::API::SQL_DOUBLE() || $t == DBD::FirebirdFFI::API::SQL_D_FLOAT() ) {
            $v = unpack( 'd', substr( $raw, $c->{off}, 8 ) );
        }
        elsif ( $t == DBD::FirebirdFFI::API::SQL_FLOAT() ) {
            $v = unpack( 'f', substr( $raw, $c->{off}, 4 ) );
        }
        elsif ( $t == DBD::FirebirdFFI::API::SQL_TIMESTAMP() ) {
            my ( $d, $tm ) = unpack( 'l L', substr( $raw, $c->{off}, 8 ) );
            $v = _strftime( $sth->{fb_timestampformat}, $d, $tm );
        }
        elsif ( $t == DBD::FirebirdFFI::API::SQL_TYPE_DATE() ) {
            # dates repeat: format each once per statement
            my $days = unpack( 'l', substr( $raw, $c->{off}, 4 ) );
            my $dates = $sth->{fbffi_dates} ||= {};
            %$dates = () if keys %$dates > 4096;
            $v = $dates->{$days} //= _strftime( $sth->{fb_dateformat}, $days, 0 );
        }
        elsif ( $t == DBD::FirebirdFFI::API::SQL_TYPE_TIME() ) {
            $v = _strftime( $sth->{fb_timeformat}, 0, unpack( 'L', substr( $raw, $c->{off}, 4 ) ) );
        }
        elsif ( $t == DBD::FirebirdFFI::API::SQL_BOOLEAN() ) {
            # as the XS driver: a boolean from Perl 5.36, else 1 or 0
            my $b = ord( substr( $raw, $c->{off}, 1 ) ) ? 1 : 0;
            $v = $] >= 5.036 ? !!$b : $b;
        }
        elsif ( $t == DBD::FirebirdFFI::API::SQL_BLOB() ) {
            $v = _read_blob( $sth, $dbh, substr( $raw, $c->{off}, 8 ),
                $c->{subtype} == 1 && $utf8 );
            return unless defined $v || !$sth->err;
        }
        push @row, $v;
    }
    return \@row;
}

# an integer with a scale: a decimal string with -scale digits
sub _scaled {
    my ( $n, $scale ) = @_;
    my $neg = $n < 0;
    my $s = $neg ? substr( "$n", 1 ) : "$n";
    my $digits = -$scale;
    $s = ( '0' x ( $digits + 1 - length $s ) ) . $s if length $s <= $digits;
    substr( $s, -$digits, 0 ) = '.';
    return ( $neg ? '-' : '' ) . $s;
}

# a Firebird date (days since 1858-11-17) and time (1/10000 s) formatted
sub _strftime {
    my ( $fmt, $days, $ticks ) = @_;
    my $jd = $days + 2400001;
    my $l  = $jd + 68569;
    my $n  = int( 4 * $l / 146097 );
    $l = $l - int( ( 146097 * $n + 3 ) / 4 );
    my $i = int( 4000 * ( $l + 1 ) / 1461001 );
    $l = $l - int( 1461 * $i / 4 ) + 31;
    my $j = int( 80 * $l / 2447 );
    my $d = $l - int( 2447 * $j / 80 );
    $l = int( $j / 11 );
    my $m = $j + 2 - 12 * $l;
    my $y = 100 * ( $n - 49 ) + $i + $l;

    my $secs = int( $ticks / 10000 );
    return POSIX::strftime( $fmt, $secs % 60, int( $secs / 60 ) % 60, int( $secs / 3600 ),
        $d, $m - 1, $y - 1900 );
}

sub _read_blob {
    my ( $sth, $dbh, $quad, $utf8 ) = @_;
    my $st  = $dbh->{fbffi_status};
    my $bh  = DBD::FirebirdFFI::API::alloc(4);
    my $max = $sth->FETCH('LongReadLen');

    if ( DBD::FirebirdFFI::API::isc_open_blob2( $st, $dbh->{fbffi_db}, $dbh->{fbffi_tr},
            $bh, DBD::FirebirdFFI::API::addr($quad), 0, 0 ) )
    {
        DBD::FirebirdFFI::API::mfree($bh);
        return _error( $sth, $st );
    }

    my $seg  = DBD::FirebirdFFI::API::alloc(65535);
    my $got  = DBD::FirebirdFFI::API::alloc(2);
    my $data = '';
    my $failed;
    while ( length $data <= $max ) {
        my $rc = DBD::FirebirdFFI::API::isc_get_segment( $st, $bh, $got, 65535, $seg );
        last if $rc == DBD::FirebirdFFI::API::isc_segstr_eof();
        if ( $rc && $rc != DBD::FirebirdFFI::API::isc_segment() ) {
            $failed = 1;
            last;
        }
        $data .= DBD::FirebirdFFI::API::peek( $seg,
            unpack( 'S', DBD::FirebirdFFI::API::peek( $got, 2 ) ) );
    }
    DBD::FirebirdFFI::API::mfree($_) for $seg, $got;
    if ($failed) {
        _error( $sth, $st );
        DBD::FirebirdFFI::API::isc_close_blob( $st, $bh );
        DBD::FirebirdFFI::API::mfree($bh);
        return;
    }
    DBD::FirebirdFFI::API::isc_close_blob( $st, $bh );
    DBD::FirebirdFFI::API::mfree($bh);

    if ( length $data > $max ) {
        return $sth->set_err( -1, "Not enough LongReadLen buffer ($max bytes)", 'HY000' )
            unless $sth->FETCH('LongTruncOk');
        $data = substr( $data, 0, $max );
    }
    utf8::decode($data) if $utf8;
    return $data;
}

sub _write_blob {
    my ( $sth, $dbh, $value, $utf8 ) = @_;
    my $st    = $dbh->{fbffi_status};
    my $bh    = DBD::FirebirdFFI::API::alloc(4);
    my $quad  = "\0" x 8;
    my $bytes = "$value";
    utf8::encode($bytes) if utf8::is_utf8($bytes);

    if ( DBD::FirebirdFFI::API::isc_create_blob2( $st, $dbh->{fbffi_db}, $dbh->{fbffi_tr}, $bh,
            DBD::FirebirdFFI::API::addr($quad), 0, 0 ) )
    {
        DBD::FirebirdFFI::API::mfree($bh);
        return _error( $sth, $st );
    }
    for ( my $pos = 0; $pos < length $bytes; $pos += 32768 ) {
        my $part = substr( $bytes, $pos, 32768 );
        if ( DBD::FirebirdFFI::API::isc_put_segment( $st, $bh, length $part, DBD::FirebirdFFI::API::addr($part) ) ) {
            DBD::FirebirdFFI::API::mfree($bh);
            return _error( $sth, $st );
        }
    }
    my $rc = DBD::FirebirdFFI::API::isc_close_blob( $st, $bh );
    DBD::FirebirdFFI::API::mfree($bh);
    return $rc ? _error( $sth, $st ) : $quad;
}

sub rows { my ($sth) = @_; return $sth->{fbffi_rows} // -1 }

sub finish {
    my ($sth) = @_;
    my $dbh = _dbh($sth);
    delete $sth->{fbffi_pending};
    if ( $sth->{fbffi_open} && $dbh && $dbh->{fbffi_db} ) {
        DBD::FirebirdFFI::API::isc_dsql_free_statement( $dbh->{fbffi_status}, $sth->{fbffi_stmt},
            DBD::FirebirdFFI::API::DSQL_close() );
    }
    $sth->{fbffi_open} = 0;
    $sth->STORE( Active => 0 );
    DBD::FirebirdFFI::db::_auto_commit( $dbh, $sth ) if $dbh && $dbh->{fbffi_db};
    return 1;
}

sub FETCH {
    my ( $sth, $attr ) = @_;
    my $cols = $sth->{fbffi_cols} || [];
    if ( $attr eq 'TYPE' ) {
        return [ map {
            $_->{type} == DBD::FirebirdFFI::API::SQL_BLOB() && $_->{subtype} == 1
                ? DBI::SQL_LONGVARCHAR()
                : ( $SCALED{ $_->{type} } && $_->{scale} < 0 )
                ? DBI::SQL_NUMERIC()
                : ( $DBI_TYPE{ $_->{type} } // DBI::SQL_UNKNOWN_TYPE() )
        } @$cols ];
    }
    return [ map { $_->{nullable} ? 1 : 0 } @$cols ] if $attr eq 'NULLABLE';
    return [ map { $_->{len} } @$cols ]              if $attr eq 'PRECISION';
    return [ map { $_->{scale} } @$cols ]            if $attr eq 'SCALE';
    return $sth->{NAME}                              if $attr eq 'NAME';
    return $sth->{$attr} if $attr =~ /^(?:fb|ib)_/;
    return $sth->SUPER::FETCH($attr);
}

sub STORE {
    my ( $sth, $attr, $value ) = @_;
    if ( $attr =~ /^(?:fb|ib)_(\w+)/ ) {
        my $name = $1;
        $attr = "fb_$name" if $name =~ /^(?:date|time|timestamp)format$/;
        delete $sth->{fbffi_dates} if $name eq 'dateformat';
        $sth->{$attr} = $value;
        return 1;
    }
    return $sth->SUPER::STORE( $attr, $value );
}

# free the statement on the server and the memory of its descriptors
sub _drop {
    my ($sth) = @_;
    my $dbh = $sth->{fbffi_dbh};
    if ( $sth->{fbffi_stmt} && $dbh && $dbh->{fbffi_db} ) {
        DBD::FirebirdFFI::API::isc_dsql_free_statement( $dbh->{fbffi_status}, $sth->{fbffi_stmt},
            DBD::FirebirdFFI::API::DSQL_drop() );
    }
    DBD::FirebirdFFI::API::mfree( delete $sth->{$_} ) for qw(fbffi_stmt fbffi_in fbffi_out fbffi_row);
    $sth->{fbffi_open} = 0;
}

sub DESTROY {
    my ($sth) = @_;
    my $dbh = $sth->{fbffi_dbh};
    delete $dbh->{fbffi_sths}{ Scalar::Util::refaddr($sth) } if $dbh;
    _drop($sth);
}

1;

__END__

=head1 NAME

DBD::FirebirdFFI - DBI driver for Firebird through FFI (prototype)

=head1 SYNOPSIS

  use DBI;

  my $dbh = DBI->connect(
      'dbi:FirebirdFFI:db=/var/lib/firebird/data/test.fdb;host=localhost;ib_charset=UTF8',
      'SYSDBA', 'masterkey', { RaiseError => 1, ib_enable_utf8 => 1 } );

  my $sth = $dbh->prepare('SELECT id, name FROM people WHERE id > ?');
  $sth->execute(10);
  while ( my $row = $sth->fetchrow_arrayref ) { ... }

=head1 DESCRIPTION

B<This is a prototype.> DBD::FirebirdFFI is a second backend for
L<DBD::Firebird>: it calls the Firebird client library (F<libfbclient> or
F<fbclient.dll>) at run time through L<FFI::Platypus>, so it needs neither a
C compiler nor the Firebird headers, only the client library and
FFI::Platypus. It uses the same calls as the XS driver (the ISC API:
C<isc_attach_database>, C<isc_dsql_*>, BLOB segments).

It covers the core of DBI: C<connect> with the DSN attributes C<db>,
C<host>, C<port>, C<ib_charset>, C<ib_role> and C<ib_dialect>;
C<AutoCommit>, C<commit>, C<rollback> and C<begin_work>; C<prepare>,
C<execute> with parameters, the C<fetch> methods, C<rows>; C<NAME>,
C<TYPE>, C<NULLABLE>, C<PRECISION>, C<SCALE>; C<ping>; BLOBs read and
written as strings (C<LongReadLen>, C<LongTruncOk>); C<ib_enable_utf8>;
C<ChopBlanks>; the C<fb_dateformat>, C<fb_timeformat> and
C<fb_timestampformat> attributes (with the XS driver's defaults, C<%x>,
C<%X> and C<%c>).

Parameter values go to the server as text, which converts them to the
column's type (BLOB and BOOLEAN parameters as such). INT128, DECFLOAT and
the time zone types are read as text, formatted by the server.

Not yet: the catalog methods (C<table_info> and friends), C<last_insert_id>,
the C<ib_*> and C<fb_*> methods (events, the services API, transaction
parameters), C<execute_array> in batches, scrollable cursors, ARRAY
columns. See F<ROADMAP.md>, section 9.

=head1 THE CLIENT LIBRARY

The driver looks for it in this order: the C<DBD_FIREBIRDFFI_LIB>
environment variable (the path of the library file); the F<lib> directory
under C<FIREBIRD_HOME> or C<FIREBIRD>; the system's places, as
L<FFI::CheckLib> finds them (C<PATH> on Windows).

=head1 SPEED

Each call to the client library costs more through FFI than from C, and
the values are converted in Perl. F<eg/ffi-bench.pl> compares the two
drivers; see F<ROADMAP.md> for its results.

=head1 SEE ALSO

L<DBD::Firebird>, L<FFI::Platypus>

=cut
