#!perl
#
#   execute_array: the rows go to the server in batches (Firebird 4.0+, and
#   the client library too, but for DBD::FirebirdPP); otherwise one by one.
#   The results are the same either way.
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

my $table = 'TEST_BATCH';
eval { $dbh->do("DROP TABLE $table") };
$dbh->do(
    "CREATE TABLE $table (id INTEGER NOT NULL PRIMARY KEY, name VARCHAR(20), d DATE, n NUMERIC(9,2))");
$dbh->{fb_dateformat} = '%Y-%m-%d';

my $ins = $dbh->prepare("INSERT INTO $table (id, name, d, n) VALUES (?, ?, ?, ?)");
note( 'batches: ' . ( $ins->func('_batch_usable') ? 'yes' : 'no (one by one)' ) );

# (a NUMERIC is '0.50' or 0.5, depending on the driver)
sub all_rows {
    my $rows = $dbh->selectall_arrayref("SELECT id, name, d, n FROM $table ORDER BY id");
    defined $_->[3] and $_->[3] += 0 for @$rows;
    return $rows;
}

# many rows
my @ids = ( 1 .. 2500 );
my @status;
my ( $tuples, $rows ) = $ins->execute_array(
    { ArrayTupleStatus => \@status },
    \@ids, [ map {"name $_"} @ids ], [ ('2026-12-16') x @ids ], [ map { $_ / 4 } @ids ]
);
is $tuples, 2500, 'execute_array: 2500 tuples';
is $rows,   2500, '... 2500 rows';
is scalar(@status), 2500, 'a status for each';
is_deeply [ grep { $_ ne 1 } @status ], [], '... each 1';
my $all = all_rows();
is scalar(@$all), 2500, 'all inserted';
is_deeply $all->[1], [ 2, 'name 2', '2026-12-16', '0.5' ], 'the values';

# they went in a batch and not one by one, unless the server has none (then
# the statement is not usable after the first try)
SKIP: {
    skip 'no batches with this client library or server', 3 unless $ins->func('_batch_usable');
    $dbh->do("DELETE FROM $table");
    my $result = $ins->func( [ [ 1, 'a', undef, 1 ], [ 1, 'b', undef, 1 ], [3], [ 4, 'd', undef, 2 ] ],
        '_batch_execute' );
    is_deeply [ @$result[ 0, 3 ] ], [ 1, 1 ], 'a batch: the rows ran in it';
    is ref $result->[1], 'ARRAY', '... a duplicate key is an error';
    ok !defined $result->[2], '... a short row is left to execute';
}

# a value that is too long, after one that fits
$dbh->do("DELETE FROM $table");
@status = ();
eval { $ins->execute_array( { ArrayTupleStatus => \@status }, [ 1 .. 4 ],
    [ 'a', 'b' x 21, 'c' x 80, 'd' x 20 ], undef, undef ) };
is_deeply [ map { ref $_ ? 'error' : $_ } @status ], [ 1, 'error', 'error', 1 ],
  'values longer than the column: an error for each';
is_deeply [ map { $_->[1] } @{ all_rows() } ], [ 'a', 'd' x 20 ], '... and not in the table';

# NULLs, dates given in different ways, bind_param_array
$dbh->do("DELETE FROM $table");
$ins->bind_param_array( 1, [ 1, 2, 3, 4 ] );
$ins->bind_param_array( 2, [ undef, 'b', '', 'd' ] );
$ins->bind_param_array( 3, [ '2026-01-01', undef, '1 JAN 2027', '2026-12-31' ] );
$ins->bind_param_array( 4, 1.5 );    # the same for all
@status = ();
is $ins->execute_array( { ArrayTupleStatus => \@status } ), 4, 'bind_param_array';
is_deeply all_rows(), [
    [ 1, undef, '2026-01-01', '1.5' ],
    [ 2, 'b',   undef,        '1.5' ],
    [ 3, '',    '2027-01-01', '1.5' ],
    [ 4, 'd',   '2026-12-31', '1.5' ],
  ],
  '... NULL, empty string, dates in two forms';

# errors: a duplicate key and a bad date; the other rows are inserted
$dbh->do("DELETE FROM $table");
@status = ();
my $rc = eval {
    $ins->execute_array( { ArrayTupleStatus => \@status },
        [ 1, 2, 2, 3, 4 ], 'x', [ '2026-01-01', '2026-01-02', '2026-01-03', 'not a date', '2026-01-05' ], 0 );
};
my $error = $@;
ok !defined $rc, 'execute_array with errors fails';
like $error, qr/executing 5 generated 2 errors/, '... and says how many';
is_deeply [ @status[ 0, 1, 4 ] ], [ 1, 1, 1 ], 'the good rows: 1';
is ref $status[2], 'ARRAY', 'the duplicate: an error';
like $status[2][1], qr/PRIMARY or UNIQUE KEY/, '... the message';
ok $status[2][0], '... an error code';
is ref $status[3], 'ARRAY', 'the bad date: an error';
like $status[3][1], qr/conversion error/i, '... the message';
is_deeply [ map { $_->[0] } @{ all_rows() } ], [ 1, 2, 4 ], 'the good rows are in the table';

# more errors in a batch than the server gives messages for
for my $n ( 100, 600 ) {
    $dbh->do("DELETE FROM $table");
    @status = ();
    eval { $ins->execute_array( { ArrayTupleStatus => \@status }, [ 0, (0) x $n, 1 ], 'x', undef, undef ) };
    is_deeply [ @status[ 0, $n + 1 ] ], [ 1, 1 ], "$n rows that fail: the others are inserted";
    is scalar( grep { ref && $_->[1] =~ /PRIMARY or UNIQUE KEY/ } @status ), $n,
      '... each of them has its error';
}

# a text of several bytes per character, and one longer than fits as text
{
    my @text = ( "\x{17e}\x{263a}", '', ' a ' );
    my $longest = '2026-01-04' . ' ' x 300;
    local $dbh->{fb_enable_utf8} = 1;
    $dbh->do("DELETE FROM $table");
    my $utf8 = $dbh->prepare("INSERT INTO $table (id, name, d, n) VALUES (?, ?, ?, ?)");
    @status = ();
    eval { $utf8->execute_array( { ArrayTupleStatus => \@status }, [ 1 .. 4 ], [ @text, 'long' ],
        [ undef, undef, undef, $longest ], '-12.25' ) };
    is_deeply [ @status[ 0 .. 2 ] ], [ 1, 1, 1 ], 'texts in a batch';
    is_deeply [ map { @$_[ 1, 3 ] } @{ all_rows() }[ 0 .. 2 ] ],
      [ map { ( $_, '-12.25' ) } @text ], '... their values';
    ok defined $status[3], '... a long date value has a result';
    undef $utf8;
    $dbh->do("DELETE FROM $table");
    $dbh->do("INSERT INTO $table (id, name) VALUES ($_, 'x')") for 1, 2, 4;
}

# UPDATE and DELETE
my $upd = $dbh->prepare("UPDATE $table SET name = ? WHERE id = ?");
( $tuples, $rows ) = $upd->execute_array( {}, [ 'one', 'two', 'none' ], [ 1, 2, 99 ] );
is $tuples, 3, 'UPDATE: 3 tuples';
is $rows,   2, '... 2 rows changed';
my $del = $dbh->prepare("DELETE FROM $table WHERE id > ?");
@status = ();
$del->execute_array( { ArrayTupleStatus => \@status }, [ 1, 100 ] );
is_deeply \@status, [ 2, '0E0' ], 'DELETE: rows per tuple (0E0 for none, as execute)';
is_deeply [ map { $_->[0] } @{ all_rows() } ], [1], 'deleted';

# AutoCommit off: rollback undoes the batch
$dbh->{AutoCommit} = 0;
$ins->execute_array( {}, [ 10, 11, 12 ], 'r', undef, undef );
is scalar @{ all_rows() }, 4, 'in the transaction';
$dbh->rollback;
is scalar @{ all_rows() }, 1, 'rollback undoes it';
$ins->execute_array( {}, [ 10, 11 ], 'c', undef, undef );
$dbh->commit;
$dbh->{AutoCommit} = 1;
is scalar @{ all_rows() }, 3, 'commit keeps it';

# ArrayTupleFetch: rows from a code ref
my @source = ( [ 20, 'f', undef, 1 ], [ 21, 'g', undef, 2 ] );
is $ins->execute_array( { ArrayTupleFetch => sub { shift @source } } ), 2, 'ArrayTupleFetch';

# a tuple with too few values: an error for that row only
@status = ();
$rc = eval { $ins->execute_for_fetch( do { my @t = ( [ 30, 'a', undef, 1 ], [31], [ 32, 'b', undef, 1 ] ); sub { shift @t } }, \@status ) };
is_deeply [ @status[ 0, 2 ] ], [ 1, 1 ], 'a short tuple: the others are inserted';
is ref $status[1], 'ARRAY', '... it is an error';

# statements that do not go in batches still work
my $ret = $dbh->prepare("INSERT INTO $table (id) VALUES (?) RETURNING id");
@status = ();
is $ret->execute_array( { ArrayTupleStatus => \@status }, [ 40, 41 ] ), 2, 'RETURNING: one by one';
is scalar( grep { $_->[0] >= 40 } @{ all_rows() } ), 2, '... inserted';

# nothing to do
is $ins->execute_for_fetch( sub { undef } ), '0E0', 'no tuples';

undef $_ for $ins, $upd, $del, $ret;
$dbh->do("DROP TABLE $table");
# "? IS NULL" has only an indicator, no value
{
    my $name = 'TEST_BATCH_NULL';
    eval { $dbh->do("DROP TABLE $name") };
    $dbh->do("CREATE TABLE $name (id INTEGER, isnull INTEGER)");
    my $sth = $dbh->prepare( "INSERT INTO $name SELECT CAST(? AS INTEGER),"
          . ' CASE WHEN ? IS NULL THEN 1 ELSE 0 END FROM RDB$DATABASE' );
    $sth->execute_array( {}, [ 1 .. 3 ], [ 5, undef, 'x' ] );
    is_deeply $dbh->selectcol_arrayref("SELECT isnull FROM $name ORDER BY id"), [ 0, 1, 0 ],
      '? IS NULL in a batch';
    undef $sth;
    $dbh->do("DROP TABLE $name");
}

# every type: the rows of a batch are those of execute
{
    my $name = 'TEST_BATCH_TYPES';
    eval { $dbh->do("DROP TABLE $name") };
    my @type = ( 'SMALLINT', 'INTEGER', 'BIGINT', 'NUMERIC(18,4)', 'FLOAT', 'DOUBLE PRECISION',
        'CHAR(5)', 'VARCHAR(5)', 'DATE', 'TIME', 'TIMESTAMP', 'BOOLEAN' );
    my @row = ( -5, 70000, '-9007199254740993', '-12345.6789', 0.5, 1e100, 'ab', 'cd',
        '2026-02-28', '12:34:56', '2026-02-28 12:34:56', 1 );
    my ($major) = $dbh->get_info(18) =~ /(\d+)/;
    if ( $major >= 4 ) {
        push @type, 'NUMERIC(38,2)', 'DECFLOAT(34)', 'TIMESTAMP WITH TIME ZONE';
        push @row, '123456789012345678901234567890.25', '1.5E+100', '2026-02-28 12:34:56 +02:00';
    }
    my $cols = join ', ', map {"c$_ $type[$_]"} 0 .. $#type;
    $dbh->do("CREATE TABLE $name (id INTEGER, $cols)");
    my $sth = $dbh->prepare( "INSERT INTO $name VALUES (?" . ', ?' x @type . ')' );
    my @rows = ( [@row], [ (undef) x @row ], [ 0, 1, 2, 3, 4, 5, '', '', @row[ 8 .. 10 ], 0, @row[ 12 .. $#row ] ] );
    $sth->execute( $_, @{ $rows[ $_ - 1 ] } ) for 1 .. 3;
    my @source = map { [ $_ + 3, @{ $rows[ $_ - 1 ] } ] } 1 .. 3;
    if ( $sth->func('_batch_usable') ) {
        is_deeply $sth->func( \@source, '_batch_execute' ), [ 1, 1, 1 ], 'every type in a batch';
    }
    else {
        is $sth->execute_for_fetch( sub { shift @source } ), 3, 'every type, one by one';
    }
    my $got = $dbh->selectall_arrayref("SELECT * FROM $name ORDER BY id");
    shift @$_ for @$got;
    is_deeply [ @$got[ 3 .. 5 ] ], [ @$got[ 0 .. 2 ] ], '... the values are those of execute';
    undef $sth;
    $dbh->do("DROP TABLE $name");
}

# rows that take much more room in the server than on the way to it: all of
# them would not fit in the buffer of one batch
{
    my $name = 'TEST_BATCH_WIDE';
    eval { $dbh->do("DROP TABLE $name") };
    $dbh->do("CREATE TABLE $name (id INTEGER, a VARCHAR(4000), b VARCHAR(4000), c VARCHAR(4000))");
    my $sth = $dbh->prepare("INSERT INTO $name VALUES (?, ?, ?, ?)");
    is $sth->execute_array( {}, [ 1 .. 1000 ], 'x', undef, 'yz' ), 1000, 'wide rows';
    is_deeply $dbh->selectrow_arrayref(
        "SELECT COUNT(*), COUNT(DISTINCT id), SUM(CHAR_LENGTH(a || c)), COUNT(b) FROM $name"),
      [ 1000, 1000, 3000, 0 ], '... their values';
    undef $sth;
    $dbh->do("DROP TABLE $name");
}

$dbh->disconnect;
done_testing;
