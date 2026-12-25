#!perl
#
#   Connection options passed on in the DPB: fb_session_time_zone,
#   fb_set_bind, fb_decfloat_round, fb_decfloat_traps, fb_parallel_workers,
#   fb_config, fb_max_inline_blob_size, fb_search_path. Each can be given in
#   the DSN or as a connect() attribute.
#

use strict;
use warnings;

use Test::More;
use DBI;

use lib 't', '.';

use TestFirebird;
my $T = TestFirebird->new;

my ( $dbh, $error_str ) = $T->connect_to_database( { RaiseError => 1, PrintError => 0 } );

if ($error_str) {
    BAIL_OUT("Unknown: $error_str!");
}

unless ( $dbh->isa('DBI::db') ) {
    plan skip_all => 'Connection to database failed, cannot continue testing';
}

my ($engine) = $dbh->selectrow_array(
    q{SELECT RDB$GET_CONTEXT('SYSTEM', 'ENGINE_VERSION') FROM RDB$DATABASE});
my ($major) = ( defined $engine ? $engine : '' ) =~ /^(\d+)\./;
$major ||= 0;
$dbh->disconnect;

my $dsn = $T->{tdsn};

sub opt_connect {
    my ( $extra, $attr ) = @_;
    return DBI->connect( $dsn . $extra, $T->{user}, $T->{pass},
        { RaiseError => 1, PrintError => 0, %{ $attr || {} } } );
}

# a SYSTEM context variable, or undef if the server does not know it
sub ctx {
    my ( $dbh, $name ) = @_;
    my $v = eval {
        $dbh->selectrow_array(
            "SELECT RDB\$GET_CONTEXT('SYSTEM', '$name') FROM RDB\$DATABASE");
    };
    return $v;
}

# connect with one option, give the handle to $check
sub with_option {
    my ( $name, $extra, $attr, $check ) = @_;
    my $h = eval { opt_connect( $extra, $attr ) };
    ok( $h, "$name: connect" ) or diag($@);
    SKIP: {
        skip "$name: no connection", 1 unless $h;
        $check->($h);
        $h->disconnect;
    }
}

# --- options a server does not know are ignored ----------------------------
with_option( 'all options', ';fb_session_time_zone=+02:00;fb_parallel_workers=1',
    { fb_decfloat_round => 'HALF_UP', fb_max_inline_blob_size => 1000 },
    sub { ok( $_[0]->ping, 'all options: usable connection' ) } );

# --- fb_session_time_zone (FB4) ----------------------------------------------
SKIP: {
    skip 'session time zone needs Firebird 4', 6 if $major < 4;

    with_option( 'fb_session_time_zone in DSN', ';fb_session_time_zone=Europe/Bucharest', undef,
        sub { is( ctx( $_[0], 'SESSION_TIMEZONE' ), 'Europe/Bucharest', 'session time zone from DSN' ) } );

    with_option( 'fb_session_time_zone attribute', '', { fb_session_time_zone => '+05:30' },
        sub { is( ctx( $_[0], 'SESSION_TIMEZONE' ), '+05:30', 'session time zone from attribute' ) } );

    my $h = eval { opt_connect( ';fb_session_time_zone=Nowhere/Land' ) };
    ok( !$h, 'unknown time zone: connect fails' );
    ok( $@, 'unknown time zone: error raised' );
}

# --- fb_set_bind (FB4) -------------------------------------------------------
SKIP: {
    skip 'SET BIND needs Firebird 4', 6 if $major < 4;

    my $sql = 'SELECT CAST(1 AS INT128), CAST(1.5 AS DECFLOAT(16)) FROM RDB$DATABASE';

    with_option( 'fb_set_bind in DSN', ';fb_set_bind=INT128 TO VARCHAR', undef, sub {
        my $sth = $_[0]->prepare($sql);
        is( $sth->{TYPE}[0], DBI::SQL_VARCHAR(), 'INT128 bound as VARCHAR' );
    } );

    with_option( 'fb_set_bind attribute', '',
        { fb_set_bind => 'INT128 TO VARCHAR; DECFLOAT TO DOUBLE PRECISION' }, sub {
        my $sth = $_[0]->prepare($sql);
        is_deeply( [ @{ $sth->{TYPE} } ], [ DBI::SQL_VARCHAR(), DBI::SQL_DOUBLE() ],
            'two binds separated by ;' );
        $sth->execute;
        my @row = $sth->fetchrow_array;
        is_deeply( \@row, [ 1, 1.5 ], 'values of the bound columns' );
    } );

    my $h = eval { opt_connect( '', { fb_set_bind => 'FOO TO BAR' } ) };
    ok( !$h, 'bad SET BIND: connect fails' );
}

# --- fb_decfloat_round / fb_decfloat_traps (FB4; visible from FB5) ---------
with_option( 'decfloat options', ';fb_decfloat_round=HALF_EVEN',
    { fb_decfloat_traps => 'Division_by_zero' }, sub {
    SKIP: {
        my $round = ctx( $_[0], 'DECFLOAT_ROUND' );
        skip 'DECFLOAT_ROUND context variable needs Firebird 5', 2 unless defined $round;
        is( $round, 'HALF_EVEN', 'decfloat round' );
        is( ctx( $_[0], 'DECFLOAT_TRAPS' ), 'Division_by_zero', 'decfloat traps' );
    }
} );

# --- fb_parallel_workers (FB5) -----------------------------------------------
with_option( 'fb_parallel_workers', ';fb_parallel_workers=1', undef, sub {
    SKIP: {
        my $w = ctx( $_[0], 'PARALLEL_WORKERS' );
        skip 'PARALLEL_WORKERS context variable needs Firebird 5', 1 unless defined $w;
        is( $w, 1, 'parallel workers' );
    }
} );

# --- fb_config (FB3) ---------------------------------------------------------
# WIRE_COMPRESSED is NULL on an embedded connection: there is no wire
sub wire_compressed {
    my ( $h, $name ) = @_;
    SKIP: {
        skip $T->dbd . ' has no compression yet', 1 if $T->is_pp || $T->is_rust;
        my $c = ctx( $h, 'WIRE_COMPRESSED' );
        skip 'embedded connection, no wire', 1 unless defined $c;
        # the client of the Firebird macOS package looks for
        # libz.dylib.1.dylib, which does not exist, and goes on uncompressed
        skip 'the macOS client library cannot load zlib', 1
          if $^O eq 'darwin' && $c eq 'FALSE';
        is( $c, 'TRUE', $name );
    }
}

with_option( 'fb_config in DSN', ';fb_config=WireCompression=true', undef,
    sub { wire_compressed( $_[0], 'WireCompression from DSN' ) } );

with_option( 'fb_config attribute', '',
    { fb_config => "ConnectionTimeout = 30\nWireCompression = true" },
    sub { wire_compressed( $_[0], 'two settings from attribute' ) } );

# --- fb_max_inline_blob_size (FB5) -------------------------------------------
with_option( 'fb_max_inline_blob_size', '', { fb_max_inline_blob_size => 0 }, sub {
    my $h = shift;
    $h->{LongReadLen} = 100;
    my ($v) = $h->selectrow_array(
        q{SELECT CAST('inline' AS BLOB SUB_TYPE TEXT) FROM RDB$DATABASE});
    is( $v, 'inline', 'blob read with inline blobs off' );
} );

# --- fb_search_path (FB6) ----------------------------------------------------
SKIP: {
    skip 'schemas need Firebird 6', 2 if $major < 6;
    with_option( 'fb_search_path', ';fb_search_path=SYSTEM, PUBLIC', undef,
        sub { is( ctx( $_[0], 'SEARCH_PATH' ), '"SYSTEM", "PUBLIC"', 'search path' ) } );
}

# --- values longer than a DPB item can hold --------------------------------
SKIP: {
    skip 'DBD::FirebirdPP has no such limit', 2 if $T->is_pp;
    my $h = eval { opt_connect( '', { fb_config => 'x' x 300 } ) };
    ok( !$h, 'too long value: connect fails' );
    like( $@, qr/fb_config: value too long/, 'too long value: error message' );
}

# --- fb_db_triggers as a connect() attribute -------------------------------
with_option( 'fb_db_triggers attribute', '', { fb_db_triggers => 0 },
    sub { ok( $_[0]->ping, 'connected without database triggers' ) } );

done_testing();
