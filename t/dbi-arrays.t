#!perl
#
#   ARRAY columns: read as nested array references, written from them
#

use strict;
use warnings;

use Test::More;
use DBI qw(:sql_types);

use lib 't', '.';

use TestFirebird;
my $T = TestFirebird->new;
$T->needs('arrays');

my ( $dbh, $error_str ) = $T->connect_to_database( { RaiseError => 1, PrintError => 0 } );

if ($error_str) {
    BAIL_OUT("Unknown: $error_str!");
}

unless ( $dbh->isa('DBI::db') ) {
    plan skip_all => 'Connection to database failed, cannot continue testing';
}

my $orig_ver = $dbh->func( version => 'fb_database_info' )->{version};
( my $ver = $orig_ver ) =~ s/.*\bFirebird\s*//;
my ($major) = $ver =~ /^(\d+)\./;
$major ||= 0;

$dbh->{fb_dateformat}      = '%Y-%m-%d';
$dbh->{fb_timeformat}      = '%H:%M:%S';
$dbh->{fb_timestampformat} = '%Y-%m-%d %H:%M:%S';

my $table = find_new_table($dbh);
my $view  = "${table}_V";
my @drop;

my $bool = $major >= 3 ? ', BO BOOLEAN[2]' : '';
$dbh->do(<<"SQL");
CREATE TABLE $table (
    ID INTEGER NOT NULL PRIMARY KEY,
    A  INTEGER[0:2],
    V  VARCHAR(5)[2],
    C  CHAR(3)[2,2],
    N  NUMERIC(9,2)[3],
    BI BIGINT[2],
    S  SMALLINT[-1:1],
    F  FLOAT[2],
    D  DOUBLE PRECISION[2],
    DT DATE[2],
    TM TIME[2],
    TS TIMESTAMP[2]
    $bool
)
SQL
push @drop, "DROP TABLE $table";

my @cols = qw(A V C N BI S F D DT TM TS);
push @cols, 'BO' if $major >= 3;

my %full = (
    A  => [ 10, -7, 42 ],
    V  => [ 'ab ', 'xyz' ],
    C  => [ [ 'abc', 'de ' ], [ 'f  ', 'ghi' ] ],
    N  => [ '1.25', '-3.50', '1000000.01' ],
    BI => [ '9007199254740993', '-9223372036854775808' ],
    S  => [ -32768, 0, 32767 ],
    F  => [ 1.5, -0.25 ],
    D  => [ 3.25, -1e100 ],
    DT => [ '2024-02-29', '1999-12-31' ],
    TM => [ '23:59:58', '00:00:01' ],
    TS => [ '2024-02-29 12:34:56', '1858-11-17 00:00:00' ],
    BO => [ 1, 0 ],
);

my $insert = $dbh->prepare( "INSERT INTO $table (ID, " . join( ', ', @cols ) . ') VALUES (?' . ', ?' x @cols . ')' );
ok $insert->execute( 1, @full{@cols} ), 'insert a row of full arrays';

my $sth = $dbh->prepare("SELECT ID, " . join( ', ', @cols ) . " FROM $table WHERE ID = ?");
is $sth->{TYPE}[1], SQL_ARRAY, 'TYPE is SQL_ARRAY';

my %want = (
    %full,
    N  => [ 1.25, -3.5, 1000000.01 ],
    # (as the doubles they are stored as: -1e100 is another number in a perl
    # with -Duselongdouble)
    D  => [ map { unpack 'd', pack 'd', $_ } @{ $full{D} } ],
    BI => [ '9007199254740993', '-9223372036854775808' ],
    BO => [ 1, 0 ],
);

$sth->execute(1);
my $row = $sth->fetchrow_hashref;
$sth->finish;
for my $c (@cols) {
    if ( $c eq 'BO' ) {
        is_deeply [ map { $_ ? 1 : 0 } @{ $row->{BO} } ], $want{BO}, 'BOOLEAN[2]';
        next;
    }
    # (a NUMERIC is a number in the XS driver, '-3.50' in DBD::FirebirdFFI)
    $row->{N} = [ map { $_ + 0 } @{ $row->{N} } ] if $c eq 'N';
    is_deeply $row->{$c}, $want{$c}, "column $c";
}

# -- a NUMERIC column is the number that Perl reads, as an element of an array
#    is, whatever the type of Perl's numbers is (GitHub issue #118)
is_deeply [
    map { $_ + 0 } $dbh->selectrow_array(
        "SELECT CAST('1000000.01' AS NUMERIC(9,2)), CAST('-3.27' AS NUMERIC(4,2)), CAST('0.001' AS NUMERIC(9,3))"
          . ' FROM RDB$DATABASE'
    )
  ],
  [ 1000000.01, -3.27, 0.001 ], 'NUMERIC columns';

# -- NULL, and values that leave elements out
ok $insert->execute( 2, (undef) x @cols ), 'insert NULL arrays';
$sth->execute(2);
$row = $sth->fetchrow_hashref;
$sth->finish;
is_deeply [ @$row{@cols} ], [ (undef) x @cols ], 'NULL arrays are undef';

$dbh->do( "INSERT INTO $table (ID, A, V, C, N, DT, TM) VALUES (3, ?, ?, ?, ?, ?, ?)",
    undef, [5], [ undef, 'x' ], [ ['ab'] ], [], [ undef, '2000-01-01' ], [] );
$sth->execute(3);
$row = $sth->fetchrow_hashref;
$sth->finish;
is_deeply $row->{A},  [ 5, 0, 0 ],    'missing INTEGER elements are 0';
is_deeply $row->{V},  [ '', 'x' ],    'undef and missing VARCHAR elements are empty';
is_deeply $row->{C},  [ [ 'ab ', '   ' ], [ '   ', '   ' ] ], 'missing rows of a 2-dimensional array';
is_deeply [ map { $_ + 0 } @{ $row->{N} } ], [ 0, 0, 0 ], 'an empty list';
is_deeply $row->{DT}, [ '1858-11-17', '2000-01-01' ], 'missing DATE elements are 1858-11-17';
is_deeply $row->{TM}, [ '00:00:00', '00:00:00' ], 'missing TIME elements are midnight';

{
    local $dbh->{ChopBlanks} = 1;
    my $s = $dbh->prepare("SELECT C FROM $table WHERE ID = 1");
    $s->execute;
    is_deeply $s->fetchrow_arrayref->[0], [ [ 'abc', 'de' ], [ 'f', 'ghi' ] ], 'ChopBlanks applies to CHAR elements';
    $s->finish;
}

# -- character sets: the connection is UTF8
{
    use utf8;
    my $t = "${table}_CS";
    $dbh->do("CREATE TABLE $t (L VARCHAR(4) [2] CHARACTER SET ISO8859_1,"
        . " U CHAR(2) [2] CHARACTER SET UTF8, K CHAR(3) [2] CHARACTER SET ISO8859_1)");
    unshift @drop, "DROP TABLE $t";
    $dbh->do( "INSERT INTO $t VALUES (?, ?, ?)", undef, [ 'déjà', 'ü' ], [ 'ăî', 'é' ], ['ç'] );
    my $r = $dbh->selectrow_hashref("SELECT * FROM $t");
    is_deeply $r->{L}, [ 'déjà', 'ü' ], 'ISO8859_1 VARCHAR elements';
    is_deeply $r->{U}, [ 'ăî', 'é ' ], 'UTF8 CHAR elements, padded to their length in characters';
    is_deeply $r->{K}, [ 'ç  ', '   ' ], 'ISO8859_1 CHAR elements';
    my $s = $dbh->prepare("UPDATE $t SET L = ?");
    local $s->{RaiseError} = 0;
    ok !$s->execute( ['déjàv'] ), 'an element too long for its VARCHAR';
}

# -- UPDATE, and a parameter that is not the first
$dbh->do( "UPDATE $table SET S = ?, A = ? WHERE ID = ?", undef, [ 1, 2, 3 ], [ 7, 8, 9 ], 3 );
is_deeply $dbh->selectrow_arrayref("SELECT S, A FROM $table WHERE ID = 3"),
    [ [ 1, 2, 3 ], [ 7, 8, 9 ] ], 'UPDATE ... SET array = ?';

# -- several rows, one statement
{
    my $rows = $dbh->selectall_arrayref("SELECT ID, A FROM $table ORDER BY ID");
    is_deeply $rows, [ [ 1, [ 10, -7, 42 ] ], [ 2, undef ], [ 3, [ 7, 8, 9 ] ] ], 'selectall_arrayref';
}

# -- large arrays: more than one packet, and elements of different lengths
SKIP: {
    my $t = "${table}_BIG";
    $dbh->do("CREATE TABLE $t (ID INTEGER, I INTEGER[20000], V VARCHAR(200)[4,150])");
    unshift @drop, "DROP TABLE $t";
    my @i = map { $_ * 7919 - 50_000_000 } 1 .. 20_000;
    my @v = map { my $row = $_; [ map { 'x' x ( ( $row * $_ ) % 201 ) } 1 .. 150 ] } 1 .. 4;
    my $s = $dbh->prepare("INSERT INTO $t VALUES (?, ?, ?)");
    $s->execute( $_, \@i, \@v ) for 1 .. 3;

    # snapshots of Firebird 6.0 (build 2610, not yet 2561) cannot read an array
    # of more than some 360 bytes, not even one element of it in SQL
    skip "this Firebird 6.0 snapshot cannot read large arrays: $@", 3
        if $major >= 6
        && !eval { $dbh->selectrow_array("SELECT FIRST 1 I[20000] FROM $t"); 1 }
        && $@ =~ /null or invalid array/;

    my $rows = $dbh->selectall_arrayref("SELECT I, V FROM $t");
    is scalar @$rows, 3, 'rows with large arrays';
    is_deeply $rows->[2][0], \@i, '... 20000 INTEGER elements';
    is_deeply $rows->[2][1], \@v, '... 600 VARCHAR(200) elements';
}

# -- RETURNING, under AutoCommit
is_deeply $dbh->selectrow_arrayref( "INSERT INTO $table (ID, A) VALUES (4, ?) RETURNING ID, A", undef, [ 4, 5, 6 ] ),
    [ 4, [ 4, 5, 6 ] ], 'an array from RETURNING';

# -- through a view
$dbh->do("CREATE VIEW $view (VID, VA) AS SELECT ID, A FROM $table");
unshift @drop, "DROP VIEW $view";
is_deeply $dbh->selectrow_arrayref("SELECT VA FROM $view WHERE VID = 1")->[0], [ 10, -7, 42 ], 'read through a view';

# -- errors
{
    my $s = $dbh->prepare("UPDATE $table SET A = ? WHERE ID = 3");
    local $s->{RaiseError} = 0;
    ok !$s->execute( [ 1, 2, 3, 4 ] ), 'too many elements';
    like $s->errstr, qr/4 elements in dimension 1, the column has 3/, '... message';
    ok !$s->execute(42), 'not an array reference';
    like $s->errstr, qr/takes an array reference/, '... message';
    ok !$s->execute( [ [1] ] ), 'a reference as an element';
    like $s->errstr, qr/is a reference, not a value/, '... message';
    ok !$s->execute( [ 'abc' ] ), 'a value the server cannot convert';

    my $c = $dbh->prepare("UPDATE $table SET C = ? WHERE ID = 3");
    local $c->{RaiseError} = 0;
    ok !$c->execute( [ 'abc' ] ), 'a value where a dimension is expected';
    like $c->errstr, qr/dimension 2 must be an array reference/, '... message';
}
is_deeply $dbh->selectrow_arrayref("SELECT A FROM $table WHERE ID = 3")->[0], [ 7, 8, 9 ], 'failed updates changed nothing';

# -- Firebird 4.0+: INT128, DECFLOAT and long names
if ( $major >= 4 ) {
    my $long_t = 'ARR_' . ( 'T' x 36 );
    my $long_c = 'ARR_' . ( 'C' x 36 );
    $dbh->do("CREATE TABLE $long_t (ID INTEGER, $long_c INTEGER[2], I128 INT128[2], DF DECFLOAT(16)[2],"
        . " TZ TIMESTAMP WITH TIME ZONE [2])");
    unshift @drop, "DROP TABLE $long_t";
    $dbh->do( "INSERT INTO $long_t VALUES (1, ?, ?, ?, ?)", undef,
        [ 1, 2 ], [ '170141183460469231731687303715884105727', -1 ], [ '1.5E+300', '0.1' ],
        [ '2024-01-02 03:04:05 +02:00' ] );
    my $r = $dbh->selectrow_hashref("SELECT * FROM $long_t");
    is_deeply $r->{$long_c}, [ 1, 2 ], 'long table and column names';
    is_deeply $r->{I128}, [ '170141183460469231731687303715884105727', '-1' ], 'INT128[2]';
    {
        local $dbh->{fb_bignum} = 1;
        my $big = $dbh->selectrow_arrayref("SELECT I128 FROM $long_t")->[0];
        isa_ok $big->[0], 'Math::BigInt', 'INT128 element with fb_bignum';
        is "$big->[0]", '170141183460469231731687303715884105727', '... value';
    }
    is_deeply $r->{DF}, [ '1.5E+300', '0.1' ], 'DECFLOAT(16)[2]';
    is_deeply $r->{TZ}, [ '2024-01-02 03:04:05', '1858-11-17 00:00:00' ],
        'TIMESTAMP WITH TIME ZONE elements, formatted like such a column';
    local $dbh->{fb_timestampformat} = 'iso';
    is $dbh->selectrow_arrayref("SELECT TZ FROM $long_t")->[0][0], '2024-01-02 03:04:05.0000 +02:00',
        '... ISO format with the offset';
}

# -- Firebird 6.0+: a table in another schema
if ( $major >= 6 ) {
    my $schema = "${table}_S";
    $dbh->do("CREATE SCHEMA $schema");
    unshift @drop, "DROP SCHEMA $schema";
    $dbh->do("CREATE TABLE $schema.$table (ID INTEGER, A VARCHAR(3)[3])");
    unshift @drop, "DROP TABLE $schema.$table";
    $dbh->do( "INSERT INTO $schema.$table VALUES (1, ?)", undef, [ 'p', 'q', 'r' ] );
    is_deeply $dbh->selectrow_arrayref("SELECT A FROM $schema.$table")->[0], [ 'p', 'q', 'r' ],
        'a table of the same name in another schema';
    is_deeply $dbh->selectrow_arrayref("SELECT A FROM $table WHERE ID = 1")->[0], [ 10, -7, 42 ],
        '... and the one in PUBLIC';
}

$dbh->do($_) for @drop;
$dbh->disconnect;
done_testing;
