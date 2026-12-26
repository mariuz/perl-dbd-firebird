#!perl
#
#   DBD::FirebirdRust: attachments, transactions, statements and BLOBs.
#
use strict;
use warnings;
use utf8;
use Test::More;
use DBI;

use lib 't', '.';
use TestFirebird;

# the test database, with DBD::FirebirdRust when it was built (with cargo)
my $T = TestFirebird->new;
my ( $ref, $error_str ) = $T->connect_to_database( { RaiseError => 1, PrintError => 0 } );
plan skip_all => "no connection: $error_str" if $error_str;
plan skip_all => 'DBD::FirebirdRust needs a server' if $T->{tdsn} =~ /^dbi:FirebirdEmbedded:/i;
$ref->disconnect;
plan skip_all => "DBD::FirebirdRust was not built: " . ( split /\n| \(/, $@ )[0]
  unless eval { require DBD::FirebirdRust; 1 };
( my $dsn = $T->{tdsn} ) =~ s/^dbi:Firebird\w*:/dbi:FirebirdRust:/i;
my ( $user, $pass ) = ( $T->{user}, $T->{pass} );

my $dbh = DBI->connect( $dsn, $user, $pass, { RaiseError => 1, PrintError => 0, AutoCommit => 1 } );
ok $dbh, 'connect';
$dbh->{LongReadLen} = 1 << 20;
$dbh->{fb_time_all} = 'ISO';
my ( $true, $false ) = $] >= 5.036 ? ( !!1, !!0 ) : ( 1, 0 );    # (as the other drivers give them)
like( DBD::FirebirdRust::API::version(), qr/^rsfbclient /, 'client version' );
ok $dbh->ping, 'ping';

my $t = 'FBRS_T' . $$;
# a table that a run stopped halfway left (the process ids repeat in a container)
eval { local $dbh->{RaiseError} = 1; $dbh->do("DROP TABLE $t") };
$dbh->do("CREATE TABLE $t (ID INTEGER NOT NULL PRIMARY KEY, NAME VARCHAR(40), PRICE NUMERIC(9,2),
    BIG NUMERIC(18,4), R DOUBLE PRECISION, D DATE, TM TIME, TS TIMESTAMP, B BOOLEAN,
    TXT BLOB SUB_TYPE TEXT, BIN BLOB SUB_TYPE BINARY, C CHAR(5))");

# ---- statements with parameters ----
my $ins = $dbh->prepare("INSERT INTO $t VALUES (?,?,?,?,?,?,?,?,?,?,?,?)");
is $ins->{NUM_OF_PARAMS}, 12, 'NUM_OF_PARAMS';
my $long = join q{}, map { chr( 32 + $_ % 90 ) } 1 .. 200_000;
my $bin  = join q{}, map { chr( $_ % 256 ) } 1 .. 70_000;
is $ins->execute( 1, 'one', '12.34', '-123456789.0001', 1.5, '2024-01-31', '12:34:56.7891',
    '2024-02-29 23:59:59.1234', 1, $long, $bin, 'ab' ), 1, 'insert: one row';
is $ins->execute( 2, undef, '-0.05', '0.0001', undef, undef, undef, undef, 0, undef, undef, undef ), 1,
    'insert with NULLs';
is $ins->execute( 3, 'three', 7, 1, -2, '1900-01-01', '00:00:00', '2000-01-01 00:00:00', undef, q{}, q{}, 'x' ),
    1, 'insert with whole numbers';

my $sth = $dbh->prepare("SELECT * FROM $t ORDER BY ID");
is $sth->{NUM_OF_FIELDS}, 12, 'NUM_OF_FIELDS';
is_deeply $sth->{NAME}, [qw(ID NAME PRICE BIG R D TM TS B TXT BIN C)], 'NAME';
$sth->execute;
my $r = $sth->fetchrow_arrayref;
is_deeply [ @$r[ 0 .. 8 ] ],
    [ 1, 'one', '12.34', '-123456789.0001', 1.5, '2024-01-31', '12:34:56.7891', '2024-02-29 23:59:59.1234', $true ],
    'the values of a row';
ok $r->[9] eq $long, 'a text BLOB of 200 kB';
ok $r->[10] eq $bin, 'a binary BLOB of 70 kB';
is $r->[11], 'ab   ', 'CHAR is padded (and fits on Firebird 6.0: blr_varying2)';
$r = $sth->fetchrow_arrayref;
is_deeply $r, [ 2, undef, '-0.05', '0.0001', undef, undef, undef, undef, $false, undef, undef, undef ], 'NULLs';
$r = $sth->fetchrow_arrayref;
is_deeply [ @$r[ 0 .. 7 ] ], [ 3, 'three', '7.00', '1.0000', -2, '1900-01-01', '00:00:00.0000', '2000-01-01 00:00:00.0000' ],
    'scaled whole numbers';
ok !$sth->fetchrow_arrayref, 'end of the rows';

# ---- ChopBlanks, UTF-8 ----
is_deeply $dbh->selectcol_arrayref( "SELECT C FROM $t WHERE ID = 1", { ChopBlanks => 1 } ), ['ab'], 'ChopBlanks';
$dbh->do( "UPDATE $t SET NAME = ? WHERE ID = 3", undef, 'żółw €' );
{
    local $dbh->{ib_enable_utf8} = 1;
    is $dbh->selectrow_array("SELECT NAME FROM $t WHERE ID = 3"), 'żółw €', 'UTF-8 text with ib_enable_utf8';
}

# ---- transactions ----
$dbh->{AutoCommit} = 0;
$dbh->do("DELETE FROM $t WHERE ID = 3");
is $dbh->selectrow_array("SELECT COUNT(*) FROM $t"), 2, 'a delete, in the transaction';
$dbh->rollback;
is $dbh->selectrow_array("SELECT COUNT(*) FROM $t"), 3, 'rollback';
$dbh->do("DELETE FROM $t WHERE ID = 3");
$dbh->commit;
$dbh->{AutoCommit} = 1;
is $dbh->selectrow_array("SELECT COUNT(*) FROM $t"), 2, 'commit';

# ---- rows, RETURNING, errors ----
is $dbh->do("UPDATE $t SET R = 0"), 2, 'rows changed';
is_deeply [ $dbh->selectrow_array("INSERT INTO $t (ID, NAME) VALUES (9, 'ret') RETURNING ID, NAME") ], [ 9, 'ret' ],
    'RETURNING';
ok !eval { $dbh->do("INSERT INTO $t (ID) VALUES (9)"); 1 }, 'a duplicate key';
like $@, qr/violation of PRIMARY or UNIQUE KEY/, '... its message';
is $dbh->err, -803, '... its SQLCODE';
ok !eval { $dbh->prepare('SELECT * FROM NO_SUCH_TABLE'); 1 }, 'prepare of a wrong statement';
is $dbh->err, -204, '... its SQLCODE';
is $dbh->state, '42S02', '... its SQLSTATE';
like $dbh->errstr, qr/^Undefined name\n-Dynamic SQL Error\n-SQL error code = -204\n-Table unknown\n-"?NO_SUCH_TABLE"?\n/,
    '... its message, as the client library gives it';

undef $_ for $ins, $sth;    # (a prepared statement keeps the table in use)
# ---- a thread that ends leaves the connection alone ----
SKIP: {
    require Config;
    skip 'no threads', 3 unless $Config::Config{useithreads} && eval { require threads; 1 };
    my @warnings;
    local $SIG{__WARN__} = sub { push @warnings, @_ };
    my $sth = $dbh->prepare('SELECT 1 FROM RDB$DATABASE');
    threads->create( sub { 1 } )->join for 1 .. 2;
    is_deeply \@warnings, [], 'a new thread: no warnings';
    is eval { $dbh->selectrow_array($sth) }, 1, '... a statement still runs';
    ok $dbh->ping, '... and the connection is there';
}

$dbh->do("DROP TABLE $t");
ok $dbh->disconnect, 'disconnect';

done_testing;
