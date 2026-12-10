#!perl
#
#   The documented names are fb_*; the old ib_* names of DSN parameters,
#   attributes, private methods and catalog columns must keep working.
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

my $dsn = $T->{tdsn};
( my $ib_dsn = $dsn ) =~ s/\bfb_/ib_/g;

# --- DSN parameters and connect() attributes -------------------------------
{
    my $h = DBI->connect( $ib_dsn, $T->{user}, $T->{pass},
        { RaiseError => 1, PrintError => 0, ib_enable_utf8 => 1 } );
    ok( $h, 'connect with ib_ DSN parameters' );
    ok( $h->{fb_enable_utf8}, 'ib_enable_utf8 attribute, read as fb_' );
    ok( $h->{ib_enable_utf8}, 'ib_enable_utf8 attribute, read as ib_' );
    my $info = $h->func( 'db_sql_dialect', 'ib_database_info' );
    is( $info->{db_sql_dialect}, 3, 'ib_dialect from the DSN' );
    $h->disconnect;
}

SKIP: {
    # the fb_ name wins over the ib_ name
    my ($engine) = $dbh->selectrow_array(
        q{SELECT RDB$GET_CONTEXT('SYSTEM', 'ENGINE_VERSION') FROM RDB$DATABASE});
    skip 'session time zone needs Firebird 4', 1 unless $engine && $engine =~ /^(\d+)/ && $1 >= 4;
    my $h = DBI->connect( "$dsn;ib_session_time_zone=+01:00;fb_session_time_zone=+02:00",
        $T->{user}, $T->{pass}, { RaiseError => 1, PrintError => 0 } );
    my ($tz) = $h->selectrow_array(
        q{SELECT RDB$GET_CONTEXT('SYSTEM', 'SESSION_TIMEZONE') FROM RDB$DATABASE});
    is( $tz, '+02:00', 'fb_ DSN parameter wins over ib_' );
    $h->disconnect;
}

# --- database handle attributes ----------------------------------------------
for my $attr (qw(softcommit dbi_metadata auto_returning)) {
    local $dbh->{"ib_$attr"} = 1;
    ok( $dbh->{"fb_$attr"}, "ib_$attr set, fb_$attr reads it" );
    $dbh->{"fb_$attr"} = 0;
    ok( !$dbh->{"ib_$attr"}, "fb_$attr cleared, ib_$attr reads it" );
}

{
    $dbh->{ib_dateformat} = '%Y.%m.%d';
    is( $dbh->{fb_dateformat}, '%Y.%m.%d', 'ib_dateformat / fb_dateformat' );
    $dbh->{fb_time_all} = 'ISO';
    is( $dbh->{ib_timeformat}, 'ISO', 'fb_time_all sets ib_timeformat' );
}

is( $dbh->{ib_embedded} ? 1 : 0, $dbh->{fb_embedded} ? 1 : 0, 'ib_embedded / fb_embedded' );

# --- private methods -----------------------------------------------------------
{
    my $a = $dbh->func( 'ods_version', 'fb_database_info' );
    my $b = $dbh->func( 'ods_version', 'ib_database_info' );
    ok( $a->{ods_version}, 'fb_database_info' );
    is_deeply( $b, $a, 'ib_database_info, same result' );

    $dbh->begin_work;
    my $sth = $dbh->prepare('SELECT 1 FROM RDB$DATABASE');
    $sth->execute;
    ok( $dbh->func('fb_tx_info'), 'fb_tx_info' );
    ok( $dbh->func('ib_tx_info'), 'ib_tx_info' );
    like( $sth->func('fb_plan'), qr/PLAN/, 'fb_plan' );
    is( $sth->func('ib_plan'), $sth->func('fb_plan'), 'ib_plan, same plan' );
    $sth->finish;
    $dbh->commit;

    ok( $dbh->func( -isolation_level => 'read_committed', 'fb_set_tx_param' ), 'fb_set_tx_param' );
    ok( $dbh->func( -isolation_level => 'read_committed', 'ib_set_tx_param' ), 'ib_set_tx_param' );
    $dbh->func('fb_set_tx_param');
}

# --- prepare attributes -------------------------------------------------------
{
    my $sql = q{SELECT CAST('2026-12-10' AS DATE) FROM RDB$DATABASE};
    for my $p (qw(ib fb)) {
        my $sth = $dbh->prepare( $sql, { "${p}_dateformat" => '%d/%m/%Y' } );
        $sth->execute;
        my ($d) = $sth->fetchrow_array;
        is( $d, '10/12/2026', "${p}_dateformat as a prepare attribute" );
    }
    my $sth = $dbh->prepare( $sql,
        { ib_dateformat => '%Y', fb_dateformat => '%m' } );
    $sth->execute;
    my ($d) = $sth->fetchrow_array;
    is( $d, '12', 'fb_ prepare attribute wins over ib_' );
}

# --- catalog columns ----------------------------------------------------------
{
    my $table = find_new_table($dbh);
    $dbh->do("CREATE TABLE $table (ID INTEGER NOT NULL, C COMPUTED BY (ID + 1))");

    my $sth = $dbh->table_info( undef, undef, $table, 'TABLE' );
    my $r = $sth->fetchrow_hashref;
    $sth->finish;
    ok( exists $r->{FB_OWNER_NAME}, 'table_info: FB_OWNER_NAME' );
    is( $r->{IB_OWNER_NAME}, $r->{FB_OWNER_NAME}, 'table_info: IB_OWNER_NAME, same value' );

    my $cols = $dbh->column_info( undef, undef, $table, 'C' )->fetchall_arrayref( {} );
    like( $cols->[0]{FB_COMPUTED_SOURCE}, qr/ID \+ 1/, 'column_info: FB_COMPUTED_SOURCE' );
    is( $cols->[0]{IB_COMPUTED_SOURCE}, $cols->[0]{FB_COMPUTED_SOURCE},
        'column_info: IB_COMPUTED_SOURCE, same value' );
    my $names = $dbh->column_info( undef, undef, $table, 'C' )->{NAME};
    is( $names->[-1], 'IB_IDENTITY', 'column_info: IB_ columns at the end' );

    $dbh->do("DROP TABLE $table");
}

done_testing();
