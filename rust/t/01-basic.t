#!/usr/bin/perl
#
#   DBD::FirebirdRust: attachments, transactions, statements and BLOBs.
#   The database is $FIREBIRD_DATABASE (or $DBI_DSN), the user $ISC_USER.
#
use strict;
use warnings;
use utf8;
use Test::More;
use DBI;

my $dsn = $ENV{DBI_DSN} && $ENV{DBI_DSN} =~ /^dbi:FirebirdRust:/ ? $ENV{DBI_DSN}
    : $ENV{FIREBIRD_DATABASE} ? "dbi:FirebirdRust:db=$ENV{FIREBIRD_DATABASE}"
    :                           undef;
plan skip_all => 'set FIREBIRD_DATABASE or DBI_DSN' unless $dsn;
my ( $user, $pass ) = ( $ENV{ISC_USER} // 'SYSDBA', $ENV{ISC_PASSWORD} // 'masterkey' );

my $dbh = DBI->connect( $dsn, $user, $pass, { RaiseError => 1, PrintError => 0, AutoCommit => 1 } );
ok $dbh, 'connect';
ok $dbh->ping, 'ping';

# rsfbclient declares the text columns of a row as blr_varying without a
# character set, and Firebird 6.0 reads that length in characters of the
# connection's (UTF8: a quarter): a CHAR(5) gets room for one
my ($major) = $dbh->selectrow_array(q{SELECT RDB$GET_CONTEXT('SYSTEM', 'ENGINE_VERSION') FROM RDB$DATABASE})
    =~ /^(\d+)/;
our $TODO;
my $short_text = $major >= 6 ? 'rsfbclient: short text columns on Firebird 6.0' : undef;

my $t = 'FBRS_T' . $$;
eval { $dbh->do("DROP TABLE $t") };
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
local $TODO = $short_text;
$sth->{RaiseError} = !$short_text;
$sth->execute;
my $r = $sth->fetchrow_arrayref;
is_deeply [ @$r[ 0 .. 8 ] ],
    [ 1, 'one', '12.34', '-123456789.0001', 1.5, '2024-01-31', '12:34:56.7891', '2024-02-29 23:59:59.1234', 1 ],
    'the values of a row';
ok $r->[9] eq $long, 'a text BLOB of 200 kB';
ok $r->[10] eq $bin, 'a binary BLOB of 70 kB';
is $r->[11], 'ab   ', 'CHAR is padded';
$r = $sth->fetchrow_arrayref;
is_deeply $r, [ 2, undef, '-0.05', '0.0001', undef, undef, undef, undef, 0, undef, undef, undef ], 'NULLs';
$r = $sth->fetchrow_arrayref;
is_deeply [ @$r[ 0 .. 7 ] ], [ 3, 'three', '7.00', '1.0000', -2, '1900-01-01', '00:00:00.0000', '2000-01-01 00:00:00.0000' ],
    'scaled whole numbers';
ok !$sth->fetchrow_arrayref, 'end of the rows';
$TODO = undef;

# ---- ChopBlanks, UTF-8 ----
{
    local $TODO = $short_text;
    local $dbh->{RaiseError} = !$short_text;
    is_deeply $dbh->selectcol_arrayref( "SELECT C FROM $t WHERE ID = 1", { ChopBlanks => 1 } ), ['ab'], 'ChopBlanks';
}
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

undef $_ for $ins, $sth;    # (a prepared statement keeps the table in use)
$dbh->do("DROP TABLE $t");
ok $dbh->disconnect, 'disconnect';

done_testing;
