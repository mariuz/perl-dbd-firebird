#!perl
#
#   Scrollable cursors: prepare with fb_scrollable, move with fb_scroll.
#   They need a driver built with the headers of Firebird 4.0 or later (but
#   DBD::FirebirdPP) and, over the network, a Firebird 5.0 or later server.
#

use strict;
use warnings;

use Test::More;
use DBI;

use lib 't', '.';

use TestFirebird;
my $T = TestFirebird->new;
$T->needs('scroll');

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

# not a driver built with Firebird 4.0+ headers, or an older client
$dbh->{LongReadLen} = 4096;
my $sth = eval { $dbh->prepare( $sql, { fb_scrollable => 1, fb_dateformat => '%Y-%m-%d' } ) };
if ( !$sth ) {
    like $@, qr/Firebird 4\.0 or later/, 'no scrollable cursors in this build: says why';
    undef $ins;
    $dbh->do("DROP TABLE $table");
    done_testing;
    exit;
}
is $sth->{fb_scrollable}, 1, 'fb_scrollable';
is $sth->{ib_scrollable}, 1, 'ib_scrollable';

sub id_of { my ($row) = @_; $row ? $row->[0] : undef }
sub scroll { id_of( $sth->func( @_, 'fb_scroll' ) ) }

# remote scrolling needs a Firebird 5.0 server: with a 5.0 client library
# execute fails, with a 4.0 one the first move
my ( $error, $last );
if ( eval { $sth->execute(3); 1 } ) {
    ok $sth->{Active}, 'executed';
    is id_of( $sth->fetchrow_arrayref ), 4, 'fetch: the first row';
    $error = $@ unless eval { $last = scroll('last'); 1 };
}
else {
    $error = $@;
    ok !$sth->{Active}, 'no cursor';
}
if ($error) {
    like $error, qr/not supported/, "Firebird $major: not supported";
    ok $major < 5, 'only before Firebird 5.0';
    $sth->finish;
    my $plain = $dbh->prepare($sql);
    $plain->execute(3);
    is scalar @{ $plain->fetchall_arrayref }, 7, 'the connection still works';
    undef $_ for $sth, $plain, $ins;    # prepared statements keep the table
    $dbh->do("DROP TABLE $table");
    done_testing;
    exit;
}

is $last,                   10, 'last';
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

# two at a time; they can be executed again after commit, which closes them
{
    my @two = map { $dbh->prepare( "SELECT id FROM $table ORDER BY id $_", { fb_scrollable => 1 } ) }
      'ASC', 'DESC';
    $_->execute for @two;
    is_deeply [ map { id_of( $_->func( 'last', 'fb_scroll' ) ) } @two, @two ], [ 10, 1, 10, 1 ],
      'two cursors';
    $dbh->commit;
    $two[0]->execute;
    is id_of( $two[0]->func( 'last', 'fb_scroll' ) ), 10, 'execute after commit';
    $two[0]->finish;
    $dbh->commit;
    $dbh->{AutoCommit} = 1;
}

# every type of column, and of parameter, as a plain cursor has them
{
    my $all = q{SELECT id, CAST(id AS SMALLINT), CAST(id AS BIGINT) * 10000000000,
        CAST(id AS NUMERIC(9,2)) / 4, CAST(-id AS NUMERIC(18,4)), CAST(id AS NUMERIC(38,3)),
        CAST(id AS DECFLOAT(16)) / 8, CAST(id AS DECFLOAT(34)) / 8,
        CAST(id AS FLOAT) / 4, CAST(id AS DOUBLE PRECISION) / 8, id > 5,
        CAST(name AS CHAR(12)), name, '', d, CAST('12:34:56.7890' AS TIME),
        CAST('2026-02-03 04:05:06.7000' AS TIMESTAMP),
        CAST('12:34:56 +02:00' AS TIME WITH TIME ZONE),
        CAST('2026-02-03 04:05:06 +02:00' AS TIMESTAMP WITH TIME ZONE),
        memo, CAST(NULL AS INTEGER) FROM } . $table . q{
        WHERE id < CAST(? AS NUMERIC(9,2)) AND name >= ? AND name <> CAST(? AS VARCHAR(10))
        AND d < ? AND (id > ? OR ? IS NULL) AND CAST(? AS BOOLEAN) ORDER BY id};
    my @values = ( '9.50', 'row', '', '2026-01-09', 2, 1, 1 );
    my @rows;
    for my $scrollable ( 0, 1 ) {
        my $s = $dbh->prepare( $all, { fb_scrollable => $scrollable } );
        $s->execute(@values);
        push @rows, $s->fetchall_arrayref;
        $s->finish;
    }
    is_deeply [ map { $_->[0] } @{ $rows[0] } ], [ 3, 4, 5, 7, 8 ], 'the rows';
    is_deeply $rows[1], $rows[0], 'the values of all types are those of a plain cursor';

    my $s = $dbh->prepare( "SELECT COUNT(*) FROM $table WHERE CAST(? AS INTEGER) IS NULL",
        { fb_scrollable => 1 } );
    $s->execute(undef);
    is $s->fetchrow_arrayref->[0], 10, 'a NULL parameter';
    $s->finish;

    $s = $dbh->prepare( "SELECT COUNT(*) FROM $table WHERE ? IS NULL", { fb_scrollable => 1 } );
    for ( [ 1, 0 ], [ undef, 10 ] ) {
        $s->execute( $_->[0] );
        is $s->fetchrow_arrayref->[0], $_->[1],
          '? IS NULL with ' . ( defined $_->[0] ? 'a value' : 'NULL' );
        $s->finish;
    }
}

# a long walk: the drivers read rows in advance, some of them in both
# directions, so any move may start inside or at the end of what was read. The
# wide rows make that few rows at a time.
{
    my $rows = 45;
    my $s    = $dbh->prepare( "SELECT FIRST $rows (a.id - 1) * 10 + b.id AS n,
        CAST('x' AS CHAR(6000)) FROM $table a CROSS JOIN $table b ORDER BY 1",
        { fb_scrollable => 1 } );
    $s->execute;
    my ( $at, $seed, @moves, $wrong ) = ( 0, 20261221 );
    my $random = sub { $seed = ( $seed * 1103515245 + 12345 ) % 2**31; int( $seed / 65536 ) % $_[0] };
    for ( 1 .. 120 ) {
        my $kind = $random->(12);
        my @move = $kind < 3 ? ('next') : $kind < 6 ? ('prior') : $kind == 6 ? ('first')
            : $kind == 7 ? ('last') : $kind == 8 ? ( 'absolute', $random->(101) - 50 )
            : $kind == 9 ? ( 'relative', $random->(61) - 30 ) : ( 'relative', $random->(11) - 5 );
        for ( 1 .. ( $kind < 6 ? 1 + $random->(12) : 1 ) ) {    # (next and prior: a few in a row)
            my ( $where, $n ) = @move;
            $at = $where eq 'next' ? $at + 1 : $where eq 'prior' ? $at - 1
                : $where eq 'first' ? 1 : $where eq 'last' ? $rows
                : $where eq 'relative' ? $at + $n : $n < 0 ? $rows + 1 + $n : $n;
            $at = $at < 0 ? 0 : $at > $rows ? $rows + 1 : $at;
            my $want = $at < 1 || $at > $rows ? undef : $at;
            my $got  = id_of( $where eq 'next' && $random->(2)
                ? $s->fetchrow_arrayref : $s->func( @move, 'fb_scroll' ) );
            push @moves, "@move: " . ( defined $got ? $got : 'none' );
            next if defined $got ? defined $want && $got == $want : !defined $want;
            $wrong = "want " . ( defined $want ? $want : 'none' ) . " after " . join ', ',
                @moves > 12 ? @moves[ -12 .. -1 ] : @moves;
            last;
        }
        last if $wrong;
    }
    is $wrong, undef, 'a long walk: always the right row';
    $s->finish;
}

# an error of the server when the cursor opens or moves
{
    my $s = $dbh->prepare( "SELECT 1 / (id - 5) FROM $table ORDER BY id", { fb_scrollable => 1 } );
    ok !eval { $s->execute; $s->fetchall_arrayref; 1 }, 'a division by zero';
    like $@, qr/divide by zero/i, '... message';
    $s->finish;
    is $dbh->selectrow_array("SELECT COUNT(*) FROM $table"), 10, 'the connection still works';
}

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

# disconnect with a scrollable cursor open, then destroy the statement
{
    my ($dbh2) = $T->connect_to_database( { RaiseError => 1, PrintError => 0, AutoCommit => 1 } );
    my $open = $dbh2->prepare( 'SELECT 1 FROM RDB$DATABASE', { fb_scrollable => 1 } );
    $open->execute;
    $open->fetchrow_arrayref;
    local $SIG{__WARN__} = sub { };    # "disconnect invalidates 1 active statement"
    $dbh2->disconnect;
    undef $open;
    pass 'disconnect with an open scrollable cursor';
}

undef $_ for $sth, $plain, $ins;    # prepared statements keep the table
$dbh->do("DROP TABLE $table");
$dbh->disconnect;
done_testing;
