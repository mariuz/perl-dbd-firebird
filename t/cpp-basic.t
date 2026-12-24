#!perl
#
#   DBD::FirebirdCpp: attachments, transactions, statements and BLOBs.
#
use strict;
use warnings;
use Test::More;
use DBI;

use lib 't', '.';
use TestFirebird;

# the test database, with DBD::FirebirdCpp when it was built (with a C++20
# compiler and the headers of Firebird 4.0 or later)
my $T = TestFirebird->new;
my ( $ref, $error_str ) = $T->connect_to_database( { RaiseError => 1, PrintError => 0 } );
plan skip_all => "no connection: $error_str" if $error_str;
plan skip_all => 'DBD::FirebirdCpp has no embedded engine' if $T->{tdsn} =~ /^dbi:FirebirdEmbedded:/i;
$ref->disconnect;
plan skip_all => "DBD::FirebirdCpp was not built: " . ( split /\n| \(/, $@ )[0]
  unless eval { require DBD::FirebirdCpp; 1 };
( my $dsn = $T->{tdsn} ) =~ s/^dbi:Firebird\w*:/dbi:FirebirdCpp:/i;
$dsn =~ s/;?ib_charset=[^;]*//i;
my ( $user, $pass ) = ( $T->{user}, $T->{pass} );

my $dbh = DBI->connect( $dsn, $user, $pass, { RaiseError => 1, PrintError => 0, AutoCommit => 1 } );
ok $dbh, 'connect';
$dbh->{LongReadLen} = 1 << 20;
$dbh->{fb_time_all} = 'ISO';
my $false = $] >= 5.036 ? !!0 : 0;    # (a boolean, as the other drivers give it)
like( DBD::FirebirdCpp::client_version(), qr/^fb-cpp, Firebird client \d+\.\d+/, 'client version' );
ok $dbh->ping, 'ping';

my $t = 'FBCPP_T' . $$;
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
    [ 1, 'one', '12.34', '-123456789.0001', 1.5, '2024-01-31', '12:34:56.7891', '2024-02-29 23:59:59.1234', 1 ],
    'the values of a row';
ok $r->[9] eq $long, 'a text BLOB of 200 kB';
ok $r->[10] eq $bin, 'a binary BLOB of 70 kB';
is $r->[11], 'ab   ', 'CHAR is padded';
$r = $sth->fetchrow_arrayref;
is_deeply $r, [ 2, undef, '-0.05', '0.0001', undef, undef, undef, undef, $false, undef, undef, undef ], 'NULLs';
$r = $sth->fetchrow_arrayref;
is_deeply [ @$r[ 0 .. 7 ] ], [ 3, 'three', '7.00', '1.0000', -2, '1900-01-01', '00:00:00.0000', '2000-01-01 00:00:00.0000' ],
    'scaled whole numbers';
ok !$sth->fetchrow_arrayref, 'end of the rows';
ok !$sth->{Active}, 'not active at the end';

is $dbh->selectrow_array("SELECT C FROM $t WHERE ID = 1"), 'ab   ', 'selectrow_array';
my $chop = $dbh->prepare("SELECT C FROM $t WHERE ID = ?", { ChopBlanks => 1 });
$chop->execute(1);
is $chop->fetchrow_arrayref->[0], 'ab', 'ChopBlanks';
$chop->finish;

# ---- rows ----
is $dbh->do("UPDATE $t SET NAME = 'x' WHERE ID > 1"), 2, 'UPDATE: rows';
is $dbh->do("DELETE FROM $t WHERE ID = 99"), '0E0', 'no rows: 0E0';
is_deeply $dbh->selectcol_arrayref("SELECT ID FROM $t ORDER BY ID"), [ 1, 2, 3 ], 'selectcol_arrayref';

# ---- transactions ----
$dbh->{AutoCommit} = 0;
$dbh->do("DELETE FROM $t WHERE ID = 3");
$dbh->rollback;
is $dbh->selectrow_array("SELECT COUNT(*) FROM $t"), 3, 'rollback';
$dbh->do("DELETE FROM $t WHERE ID = 3");
$dbh->commit;
is $dbh->selectrow_array("SELECT COUNT(*) FROM $t"), 2, 'commit';
$dbh->commit;
$dbh->{AutoCommit} = 1;

# a second connection sees what AutoCommit committed
my $other = DBI->connect( $dsn, $user, $pass, { RaiseError => 1, PrintError => 0 } );
$dbh->do("INSERT INTO $t (ID) VALUES (4)");
is $other->selectrow_array("SELECT COUNT(*) FROM $t"), 3, 'AutoCommit commits';
$other->disconnect;

# ---- RETURNING and procedures ----
my $ret = $dbh->prepare("INSERT INTO $t (ID, NAME) VALUES (?, ?) RETURNING ID, NAME");
$ret->execute( 5, 'five' );
is_deeply $ret->fetchrow_arrayref, [ 5, 'five' ], 'RETURNING';
ok !$ret->fetchrow_arrayref, 'one row';
is $dbh->selectrow_array("SELECT NAME FROM $t WHERE ID = 5"), 'five', 'committed';

# ---- errors ----
my $ok = eval { $dbh->do("INSERT INTO $t (ID) VALUES (1)"); 1 };
ok !$ok, 'a duplicate key fails';
like $dbh->errstr, qr/violation of PRIMARY or UNIQUE KEY/, 'the message';
is $dbh->state, '23000', 'SQLSTATE';
cmp_ok $dbh->err, '==', -803, 'the SQLCODE, as the XS driver';
ok !eval { $dbh->prepare('SELEC 1 FROM RDB$DATABASE'); 1 }, 'a syntax error';
like $dbh->errstr, qr/Token unknown/, 'its message';
is $dbh->selectrow_array("SELECT COUNT(*) FROM $t"), 4, 'still usable';

# ---- UTF-8 ----
{
    my $u = DBI->connect( "$dsn;ib_charset=UTF8", $user, $pass,
        { RaiseError => 1, PrintError => 0, ib_enable_utf8 => 1 } );
    $u->{ib_enable_utf8} = 1;
    my $s = "\x{103}\x{219}\x{21b} \x{20ac}";
    $u->do( "UPDATE $t SET NAME = ? WHERE ID = 4", undef, $s );
    is $u->selectrow_array("SELECT NAME FROM $t WHERE ID = 4"), $s, 'UTF-8 characters';
    $u->disconnect;
}

# the prepared statements hold the table
undef $_ for $ins, $sth, $chop, $ret;
$dbh->do("DROP TABLE $t");
ok $dbh->disconnect, 'disconnect';
ok !$dbh->ping, 'no ping after disconnect';

done_testing;
