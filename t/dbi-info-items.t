#!perl
#
#   Newer info items: fb_database_info (Firebird 2.0 - 5.0 items),
#   fb_tx_info (read consistency, dbpath, snapshot_number) and statement
#   info (fb_statement_info, detailed fb_plan).
#

use strict;
use warnings;

use Test::More;
use DBI;

use lib 't', '.';

use TestFirebird;
my $T = TestFirebird->new;

my ( $dbh, $error_str ) =
  $T->connect_to_database( { RaiseError => 1, PrintError => 0, AutoCommit => 0 } );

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

my @warnings;
$SIG{__WARN__} = sub { push @warnings, @_ };

# --- fb_database_info: older items still work ------------------------------
{
    my $info = $dbh->func( qw(page_size ods_version db_id), 'fb_database_info' );
    cmp_ok( $info->{page_size}, '>=', 1024, 'page_size' );
    cmp_ok( $info->{ods_version}, '>', 0, 'ods_version' );
    is( ref $info->{db_id}, 'HASH', 'db_id' );
}

# --- items every supported server knows --------------------------------------
{
    my $info = $dbh->func(
        qw(db_size_in_pages oldest_transaction oldest_active oldest_snapshot
          next_transaction),
        'fb_database_info'
    );
    cmp_ok( $info->{db_size_in_pages}, '>', 0, 'db_size_in_pages' );
    for my $k (qw(oldest_transaction oldest_active oldest_snapshot)) {
        cmp_ok( $info->{$k}, '<=', $info->{next_transaction}, "$k <= next_transaction" );
    }
}

# --- unknown names are ignored, many items in one call -----------------------
{
    my $info = $dbh->func( 'no_such_item', 'page_size', 'fb_database_info' );
    is_deeply( [ keys %$info ], ['page_size'], 'unknown item name ignored' );

    my @many = ( (qw(page_size ods_version next_transaction)) x 15 );
    $info = $dbh->func( [@many], 'fb_database_info' );
    ok( $info->{page_size} && $info->{next_transaction},
        '45 items in one call (array ref)' );
}

# --- Firebird 3.0 ---------------------------------------------------------------
SKIP: {
    skip 'Firebird 3.0 items', 2 if $major < 3;
    my $info = $dbh->func( qw(pages_used pages_free), 'fb_database_info' );
    cmp_ok( $info->{pages_used}, '>', 0, 'pages_used' );
    cmp_ok( $info->{pages_free}, '>=', 0, 'pages_free' );
}

# --- Firebird 4.0 ---------------------------------------------------------------
SKIP: {
    skip 'Firebird 4.0 items', 11 if $major < 4;

    $dbh->do('SET STATEMENT TIMEOUT 4321 MILLISECOND');
    $dbh->do('SET SESSION IDLE TIMEOUT 77 SECOND');

    my $info = $dbh->func(
        qw(creation_timestamp_tz username sqlrole conn_flags crypt_state
          replica_mode statement_timeout_att ses_idle_timeout_att
          protocol_version next_attachment db_guid wire_crypt),
        'fb_database_info'
    );
    like( $info->{creation_timestamp_tz},
        qr/^\d{4}-\d\d-\d\d \d\d:\d\d:\d\d\.\d{4} \+00:00$/,
        'creation_timestamp_tz in UTC' );
    is( $info->{username}, uc $T->{user}, 'username' );
    ok( defined $info->{sqlrole}, 'sqlrole' );
    is_deeply( [ sort keys %{ $info->{conn_flags} } ], [qw(compressed encrypted)],
        'conn_flags' );
    is_deeply( [ sort keys %{ $info->{crypt_state} } ], [qw(encrypted process)],
        'crypt_state' );
    is( $info->{replica_mode}, 'none', 'replica_mode' );
    is( $info->{statement_timeout_att}, 4321, 'statement_timeout_att (milliseconds)' );
    is( $info->{ses_idle_timeout_att}, 77, 'ses_idle_timeout_att (seconds)' );
    # an embedded (in-process) connection has no wire protocol
    my $remote = $dbh->func( 'db_id', 'fb_database_info' )->{db_id}{connection} eq 'remote';
    ok( $remote ? $info->{protocol_version} > 0 : !$info->{protocol_version},
        'protocol_version (' . ( $remote ? 'remote' : 'local' ) . ')' );
    cmp_ok( $info->{next_attachment}, '>', 0, 'next_attachment' );
    like( $info->{db_guid}, qr/^\{[0-9A-F-]{36}\}$/i, 'db_guid' );

    $dbh->do('SET STATEMENT TIMEOUT 0');
    $dbh->do('SET SESSION IDLE TIMEOUT 0');
}

# --- fb_tx_info ------------------------------------------------------------------
{
    $dbh->commit;
    $dbh->func( -isolation_level => 'snapshot', 'fb_set_tx_param' );
    $dbh->selectrow_array('SELECT 1 FROM RDB$DATABASE');
    my $info = $dbh->func('fb_tx_info');
    is( $info->{isolation}, 'snapshot (concurrency)', 'tx: snapshot' );
    cmp_ok( $info->{id}, '>', 0, 'tx: id' );
  SKIP: {
        skip 'dbpath needs Firebird 3.0', 1 if $major < 3;
        like( $info->{dbpath}, qr/\S/, 'tx: dbpath' );
    }
  SKIP: {
        skip 'snapshot_number needs Firebird 4.0', 1 if $major < 4;
        cmp_ok( $info->{snapshot_number}, '>', 0, 'tx: snapshot_number' );
    }

    for my $rc ( [ 'read_committed', 'record_version' ],
        [ 'read_committed', 'no_record_version' ] )
    {
        $dbh->commit;
        $dbh->func( -isolation_level => $rc, 'fb_set_tx_param' );
        $dbh->selectrow_array('SELECT 1 FROM RDB$DATABASE');
        $info = $dbh->func('fb_tx_info');
        is( ref $info->{isolation}, 'HASH', "tx: @$rc reported" );
        like( $info->{isolation}{read_committed},
            qr/^(rec_version|no_rec_version|read_consistency)$/,
            "tx: @$rc mode" );
    }
    $dbh->commit;
    $dbh->func( -isolation_level => 'snapshot', 'fb_set_tx_param' );
}

# --- statement info ---------------------------------------------------------------
{
    my $sth = $dbh->prepare(
        q{SELECT r.RDB$RELATION_NAME FROM RDB$RELATIONS r WHERE r.RDB$RELATION_ID > ?});

    like( $sth->func('fb_plan'), qr/^\s*PLAN /, 'fb_plan' );

    my $info = $sth->func('fb_statement_info');
    is( $info->{type}, 'select', 'statement type' );
    like( $info->{plan}, qr/^PLAN /, 'statement plan, no leading newline' );

    my $upd = $dbh->prepare('UPDATE RDB$DATABASE SET RDB$DESCRIPTION = NULL WHERE 1 = 0');
    is( $upd->func('fb_statement_info')->{type}, 'update', 'update statement type' );

  SKIP: {
        skip 'detailed plans need Firebird 3.0', 2 if $major < 3;
        like( $sth->func( 1, 'fb_plan' ), qr/Select Expression/, 'detailed fb_plan' );
        like( $info->{explain_plan}, qr/^Select Expression/, 'statement explain_plan' );
    }

  SKIP: {
        skip 'statement timeouts need Firebird 4.0', 2 if $major < 4;
        $sth->{fb_timeout} = 2500;
        $sth->execute(0);
        $sth->finish;
        $info = $sth->func('fb_statement_info');
        is( $info->{timeout_user}, 2500, 'timeout_user' );
        is( $info->{timeout_run},  2500, 'timeout_run' );
    }
}

is( join( '', @warnings ), '', 'no warnings' );

$dbh->rollback;
$dbh->disconnect;

done_testing();
