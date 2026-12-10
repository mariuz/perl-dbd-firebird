#!/usr/bin/perl
#
#   RT#101393: fb_set_tx_param under AutoCommit dropped every prepared
#   statement, and executing one of them then failed without an error.
#

use strict;
use warnings;

use Test::More;
use Test::Exception;
use lib 't', '.';

use TestFirebird;
my $T = TestFirebird->new;

my ( $dbh, $error_str ) =
  $T->connect_to_database( { RaiseError => 1, PrintError => 0, AutoCommit => 1 } );

if ($error_str) {
    BAIL_OUT("Unknown: $error_str!");
}

unless ( $dbh->isa('DBI::db') ) {
    plan skip_all => 'Connection to database failed, cannot continue testing';
}

my $table = find_new_table($dbh);
ok( $table, qq{Table is '$table'} );

$dbh->do(
    "CREATE TABLE $table (id VARCHAR(10) PRIMARY KEY, hash VARCHAR(10) UNIQUE)");
$dbh->do("INSERT INTO $table VALUES ('11111', '8888888888')");

sub hash_of {
    $dbh->selectrow_array( "SELECT hash FROM $table WHERE id = ?", undef, '11111' );
}

# --- the report: prepare, change the TPB, then execute ------------------------
my $upd = $dbh->prepare("UPDATE $table SET hash = ? WHERE id = ?");
my $sel = $dbh->prepare("SELECT hash FROM $table WHERE id = ?");

ok( $dbh->func(
        -lock_resolution => 'no_wait',
        -reserving => { $table => { lock => 'read', access => 'protected' } },
        'fb_set_tx_param'
    ),
    'fb_set_tx_param with a table reservation'
);

$dbh->begin_work;
is( $upd->execute( '12345', '11111' ), 1, 'prepared UPDATE still executes' );
$dbh->commit;
is( hash_of(), '12345', 'prepared UPDATE changed the row' );

$dbh->begin_work;
is( $dbh->do( "UPDATE $table SET hash = ? WHERE id = ?", undef, '23456', '11111' ),
    1, 'do() UPDATE' );
$dbh->commit;
is( hash_of(), '23456', 'do() UPDATE changed the row' );

$sel->execute('11111');
is( ( $sel->fetchrow_array )[0], '23456', 'prepared SELECT survives too' );
$sel->finish;

ok( $dbh->func('fb_set_tx_param'), 'back to the default TPB' );
is( $upd->execute( '34567', '11111' ), 1, 'prepared UPDATE after the reset' );
is( hash_of(), '34567', 'row changed' );

# the old alias still works the same way
ok( $dbh->func( -isolation_level => 'read_committed', 'ib_set_tx_param' ),
    'ib_set_tx_param' );
is( $upd->execute( '45678', '11111' ), 1, 'prepared UPDATE after ib_set_tx_param' );
$dbh->func('fb_set_tx_param');

# --- a statement dropped by a DDL commit reports an error ----------------------
{
    my $stale = $dbh->prepare("SELECT hash FROM $table WHERE id = ?");
    my $t2 = find_new_table($dbh);
    $dbh->do("CREATE TABLE $t2 (i INTEGER)");    # ends with a commit that drops it
    throws_ok { $stale->execute('11111') } qr/no longer valid/,
      'executing a dropped statement raises an error';

    local $stale->{RaiseError} = 0;
    ok( !defined $stale->execute('11111'), 'execute returns undef' );
    like( $stale->errstr, qr/no longer valid/, 'errstr says why' );
    $dbh->do("DROP TABLE $t2");
}

$dbh->do("DROP TABLE $table");
$dbh->disconnect;

done_testing();
