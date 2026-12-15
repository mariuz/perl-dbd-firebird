#!perl
#
#   Scrollable cursors: prepare with fb_scrollable, move with fb_scroll.
#   They need a driver built with fb_c_api.h (Firebird 5.0.2+ kit) and, over
#   the network, a Firebird 5.0 or later server.
#

use strict;
use warnings;

use Test::More;
use DBI;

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

my ($engine) = $dbh->selectrow_array(
    q{SELECT RDB$GET_CONTEXT('SYSTEM', 'ENGINE_VERSION') FROM RDB$DATABASE});
my ($major) = ( defined $engine ? $engine : '' ) =~ /^(\d+)\./;
$major ||= 0;

my $table = 'TEST_SCROLL';
eval { $dbh->do("DROP TABLE $table") };
$dbh->do(
    "CREATE TABLE $table (id INTEGER NOT NULL, name VARCHAR(20), d DATE, memo BLOB SUB_TYPE TEXT)");
my $ins = $dbh->prepare("INSERT INTO $table VALUES (?, ?, ?, ?)");
for my $i ( 1 .. 10 ) {
    $ins->execute( $i, $i == 6 ? undef : "row $i", sprintf( '2026-01-%02d', $i ),
        $i == 7 ? 'long text ' x 100 : undef );
}

my $sql = "SELECT id, name, d, memo FROM $table WHERE id > ? ORDER BY id";

# not a driver built with fb_c_api.h
$dbh->{LongReadLen} = 4096;
my $sth = eval { $dbh->prepare( $sql, { fb_scrollable => 1, fb_dateformat => '%Y-%m-%d' } ) };
if ( !$sth ) {
    like $@, qr/fb_c_api\.h/, 'no scrollable cursors in this build: says why';
    undef $ins;
    $dbh->do("DROP TABLE $table");
    done_testing;
    exit;
}
is $sth->{fb_scrollable}, 1, 'fb_scrollable';
is $sth->{ib_scrollable}, 1, 'ib_scrollable';

# remote scrolling needs Firebird 5.0
if ( !eval { $sth->execute(3); 1 } ) {
    my $error = $@;
    like $error, qr/not supported/, "Firebird $major: not supported";
    ok $major < 5, 'only before Firebird 5.0';
    ok !$sth->{Active}, 'no cursor';
    my $plain = $dbh->prepare($sql);
    $plain->execute(3);
    is scalar @{ $plain->fetchall_arrayref }, 7, 'the connection still works';
    undef $_ for $sth, $plain, $ins;    # prepared statements keep the table
    $dbh->do("DROP TABLE $table");
    done_testing;
    exit;
}

sub id_of { my ($row) = @_; $row ? $row->[0] : undef }
sub scroll { id_of( $sth->func( @_, 'fb_scroll' ) ) }

ok $sth->{Active}, 'executed';
is id_of( $sth->fetchrow_arrayref ), 4, 'fetch: the first row';
is scroll('last'),          10, 'last';
is scroll('prior'),         9,  'prior';
is scroll( 'absolute', 2 ), 5,  'absolute 2';
is scroll( 'relative', 3 ), 8,  'relative 3';
is scroll( 'relative', -2 ), 6, 'relative -2';
is scroll( 'absolute', -1 ), 10, 'absolute -1: the last row';
is scroll('first'),         4,  'first';
is scroll('next'),          5,  'next';
is id_of( $sth->func( 'FIRST', 'ib_scroll' ) ), 4, 'ib_scroll, a direction in upper case';

ok !defined $sth->func( 'prior', 'fb_scroll' ), 'prior of the first row: no row';
ok !$sth->err, '... and no error';
is id_of( $sth->fetchrow_arrayref ), 4, 'fetch after that: the first row';
ok !defined $sth->func( 'absolute', 99, 'fb_scroll' ), 'absolute 99: no row';
ok $sth->{Active}, 'the cursor stays open after the last row';
is scroll( 'absolute', 1 ), 4, '... and moves back';

# the values
my $row = $sth->func( 'absolute', 3, 'fb_scroll' );
is_deeply [ @$row[ 0 .. 2 ] ], [ 6, undef, '2026-01-06' ], 'NULL and DATE';
is $row->[3], undef, 'NULL BLOB';
$row = $sth->func( 'next', 'fb_scroll' );
is_deeply [ @$row[ 0 .. 1 ] ], [ 7, 'row 7' ], 'VARCHAR';
is $row->[3], 'long text ' x 100, 'BLOB';
my $h = do { $sth->func( 'last', 'fb_scroll' ); $sth->fetchrow_hashref };
ok !defined $h, 'fetchrow_hashref after the last row: none';

# all rows with plain fetches, then back
my @all;
$sth->func( 'first', 'fb_scroll' );
while ( my $r = $sth->fetchrow_arrayref ) { push @all, $r->[0] }
is_deeply \@all, [ 5 .. 10 ], 'plain fetches go on from where the cursor is';
is scroll('last'), 10, 'last after the end';

# bound columns
my ( $id, $name );
$sth->bind_columns( \( $id, $name, my $d, my $memo ) );
$sth->func( 'absolute', 4, 'fb_scroll' );
is_deeply [ $id, $name ], [ 7, 'row 7' ], 'bound columns';

$sth->finish;
ok !$sth->{Active}, 'finish closes it';
ok !eval { $sth->func( 'first', 'fb_scroll' ); 1 }, 'fb_scroll after finish fails';
like $@, qr/no open cursor/, '... with a message';

# again, with another parameter; a DATE parameter given as text
$sth->execute(8);
is scroll('last'), 10, 'execute again';
is scroll('first'), 9, '... other rows';
$sth = $dbh->prepare( "SELECT id FROM $table WHERE d >= ? ORDER BY id DESC",
    { fb_scrollable => 1 } );
$sth->execute('2026-01-09');
is scroll('last'), 9, 'a DATE parameter as text';
$sth->execute('2026-01-09');    # an open cursor: execute again closes it
is scroll('first'), 10, 'execute while open';
undef $sth;                     # destroyed while open

# under AutoCommit the transaction ends with finish
$sth = $dbh->prepare( "SELECT id FROM $table ORDER BY id", { fb_scrollable => 1 } );
$sth->execute;
scroll('last');
$sth->finish;
$dbh->do("UPDATE $table SET name = 'changed' WHERE id = 1");
is $dbh->selectrow_array("SELECT name FROM $table WHERE id = 1"), 'changed',
  'AutoCommit: other statements after finish';

# with AutoCommit off the cursor sees the transaction's changes
$dbh->{AutoCommit} = 0;
$dbh->do("INSERT INTO $table (id) VALUES (11)");
$sth->execute;
is scroll('last'), 11, 'AutoCommit off: the uncommitted row';
$sth->finish;
$dbh->rollback;
$dbh->{AutoCommit} = 1;

# errors
$sth = $dbh->prepare( "SELECT id FROM $table", { fb_scrollable => 1 } );
$sth->execute;
ok !eval { $sth->func( 'sideways', 'fb_scroll' ); 1 }, 'an unknown direction';
like $@, qr/unknown direction/, '... is an error';
ok !eval { $sth->func( 'absolute', 'fb_scroll' ); 1 }, 'absolute without a number';
like $@, qr/needs a number/, '... is an error';
$sth->finish;

my $plain = $dbh->prepare("SELECT id FROM $table");
$plain->execute;
ok !eval { $plain->func( 'last', 'fb_scroll' ); 1 }, 'fb_scroll without fb_scrollable';
like $@, qr/not prepared with fb_scrollable/, '... is an error';
$plain->finish;

ok !eval { $dbh->prepare( "UPDATE $table SET id = id", { fb_scrollable => 1 } ); 1 },
  'fb_scrollable on an UPDATE';
like $@, qr/needs a SELECT/, '... is an error';
ok !eval { $dbh->prepare( "SELECT id FROM $table FOR UPDATE", { fb_scrollable => 1 } ); 1 },
  'fb_scrollable with FOR UPDATE';

undef $_ for $sth, $plain, $ins;    # prepared statements keep the table
$dbh->do("DROP TABLE $table");
$dbh->disconnect;
done_testing;
