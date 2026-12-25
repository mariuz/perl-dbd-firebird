#!perl
#
#   DBD::FirebirdFFI, the driver through FFI::Platypus: the core calls,
#   and the same values as the XS driver. Skipped without FFI::Platypus.
#

use strict;
use warnings;
use utf8;

use Test::More;
use DBI;

use lib 't', '.';

use TestFirebird;
my $T = TestFirebird->new;

plan skip_all => 'a test of DBD::FirebirdFFI' if $T->is_pp;

plan skip_all => 'FFI::Platypus is not installed'
  unless eval { require FFI::Platypus; FFI::Platypus->VERSION('1.00'); 1 };

my ( $xs, $error_str ) =
  $T->connect_to_database( { RaiseError => 1, PrintError => 0, AutoCommit => 1 } );
plan skip_all => "no connection: $error_str" if $error_str;

eval { DBI->install_driver('FirebirdFFI'); 1 }
  or plan skip_all => "DBD::FirebirdFFI cannot load: $@";

# the test database, as for the XS driver, with UTF8 (in t/embed-ffi-basic.t
# a database file opened by the engine in the process: no host)
( my $dsn = $T->{tdsn} ) =~ s/^dbi:Firebird(?:Embedded|FFI|Cpp|Rust)?:/dbi:FirebirdFFI:/i
  or BAIL_OUT("unexpected DSN $T->{tdsn}");
$dsn =~ s/;?ib_charset=[^;]*//i;
$dsn .= ';ib_charset=UTF8';

my $dbh = DBI->connect( $dsn, $T->{user}, $T->{pass},
    { RaiseError => 1, PrintError => 0, AutoCommit => 1, ib_enable_utf8 => 1 } );
ok $dbh, 'connect';
like( DBD::FirebirdFFI::API::client_version(), qr/^\d+\.\d+$/, 'client version' );
like( DBD::FirebirdFFI->client_version, qr/Firebird \d+\.\d+/, 'client_version' );
cmp_ok( DBD::FirebirdFFI->fb_api_ver, '>=', 25, 'fb_api_ver' );
cmp_ok( DBD::FirebirdFFI->client_major_version, '>=', 6, 'client_major_version' );
ok !eval { DBD::FirebirdFFI->create_database( {} ); 1 }, 'create_database needs a db_path';
like $@, qr/'db_path' not supplied/, '... and says so';
ok !eval { DBD::FirebirdFFI->gfix( { db_path => '/no/such/file.fdb', buffers => 100 } ); 1 },
  'gfix croaks on an error';
like $@, qr/^gfix: \S/, '... with the message of the server';
ok $dbh->ping, 'ping';

my ($engine) = $dbh->selectrow_array(
    q{SELECT RDB$GET_CONTEXT('SYSTEM', 'ENGINE_VERSION') FROM RDB$DATABASE});
my ($major) = $engine =~ /^(\d+)\./;
note "Firebird $engine, client " . DBD::FirebirdFFI::API::client_version();

$_->{fb_dateformat} = '%Y-%m-%d', $_->{fb_timeformat} = '%H:%M:%S',
  $_->{fb_timestampformat} = '%Y-%m-%d %H:%M:%S'
  for $dbh, $xs;

my $table = 'TEST_FFI';
eval { $dbh->do("DROP TABLE $table") };
$dbh->do(<<"SQL");
CREATE TABLE $table (
    id   INTEGER NOT NULL PRIMARY KEY,
    s    SMALLINT,
    big  BIGINT,
    n    NUMERIC(10,2),
    dm   DECIMAL(18,4),
    f    FLOAT,
    dbl  DOUBLE PRECISION,
    c    CHAR(5),
    vc   VARCHAR(40),
    d    DATE,
    t    TIME,
    ts   TIMESTAMP,
    b    BOOLEAN,
    txt  BLOB SUB_TYPE TEXT,
    bin  BLOB SUB_TYPE BINARY
)
SQL

my $ins = $dbh->prepare("INSERT INTO $table VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)");
is $ins->{NUM_OF_PARAMS}, 15, 'NUM_OF_PARAMS';

my $text   = "ünïcödé ☺ " x 3;
my $binary = join '', map { chr } 0 .. 255;
is $ins->execute( 1, -7, '-9000000000', '12.5', '-3.14159', '1.5', '2.25', 'ab',
    'héllo ☺', '2026-12-17', '13:14:15', '2026-12-17 13:14:15', 1, $text, $binary ),
  1, 'INSERT: one row';
is $ins->execute( (2), (undef) x 11, 0, undef, undef ), 1, 'NULLs';
my $long = 'x' x 100_000;    # more than one segment
$ins->execute( 3, (undef) x 12, $long, $long );

$dbh->{LongReadLen} = $xs->{LongReadLen} = 200_000;    # taken at prepare
my $sql = "SELECT * FROM $table ORDER BY id";
my $sth = $dbh->prepare($sql);
is $sth->{NUM_OF_FIELDS}, 15, 'NUM_OF_FIELDS';
is_deeply $sth->{NAME},
  [qw(ID S BIG N DM F DBL C VC D T TS B TXT BIN)], 'NAME';
is_deeply [ map { $_ ? 1 : 0 } @{ $sth->{NULLABLE} } ], [ 0, (1) x 14 ], 'NULLABLE';
is $sth->{TYPE}[0], DBI::SQL_INTEGER(), 'TYPE: INTEGER';
is $sth->{TYPE}[3], DBI::SQL_BIGINT(), 'TYPE: NUMERIC, as stored';
{
    local $dbh->{fb_dbi_metadata} = 1;
    is $sth->{TYPE}[3], DBI::SQL_NUMERIC(), 'TYPE: NUMERIC, with fb_dbi_metadata';
}
is $sth->{TYPE}[8], DBI::SQL_VARCHAR(), 'TYPE: VARCHAR';

$sth->execute;
ok $sth->{Active}, 'executed';
my $row = $sth->fetchrow_arrayref;
is_deeply [ @$row[ 0 .. 12 ] ],
  [ 1, -7, '-9000000000', '12.50', '-3.1416', 1.5, 2.25, 'ab   ', 'héllo ☺',
    '2026-12-17', '13:14:15', '2026-12-17 13:14:15', 1 ],
  'the values';
is $row->[13], $text,   'a text BLOB, UTF-8';
is $row->[14], $binary, 'a binary BLOB';
$row = $sth->fetchrow_arrayref;
is_deeply $row, [ 2, (undef) x 11, ( $] >= 5.036 ? !!0 : 0 ), undef, undef ],
  'NULLs, and a false BOOLEAN';
$row = $sth->fetchrow_arrayref;
is length $row->[13], 100_000, 'a long BLOB';
ok !$sth->fetchrow_arrayref, 'the end';
ok !$sth->{Active}, '... not active';
is $sth->rows, 3, 'rows: fetched';

# the same values as the XS driver (with ib_enable_utf8 off on both sides)
{
    my $raw = DBI->connect( $dsn, $T->{user}, $T->{pass}, { RaiseError => 1 } );
    $raw->{$_} = $dbh->{$_} for qw(fb_dateformat fb_timeformat fb_timestampformat LongReadLen);
    ( my $xs_dsn = $T->{tdsn} ) =~ s/;?ib_charset=[^;]*//i;
    my $xs8 = DBI->connect( "$xs_dsn;ib_charset=UTF8", $T->{user}, $T->{pass},
        { RaiseError => 1 } );
    $xs8->{$_} = $dbh->{$_} for qw(fb_dateformat fb_timeformat fb_timestampformat LongReadLen);
    is_deeply $raw->selectall_arrayref($sql), $xs8->selectall_arrayref($sql),
      'the same values as DBD::Firebird';
    $_->disconnect for $raw, $xs8;
}

# ChopBlanks
$sth = $dbh->prepare("SELECT c FROM $table WHERE id = 1", { ChopBlanks => 1 });
$sth->execute;
is $sth->fetchrow_arrayref->[0], 'ab', 'ChopBlanks';
$sth->finish;

# rows of UPDATE and DELETE
is $dbh->do("UPDATE $table SET s = 1"),          3,     'UPDATE: rows';
is $dbh->do("DELETE FROM $table WHERE id = 99"), '0E0', 'DELETE of none: 0E0';

# a statement executed again, and two cursors at once
$sth = $dbh->prepare("SELECT id FROM $table WHERE id >= ? ORDER BY id");
$sth->execute(1);
$sth->fetchrow_arrayref;
$sth->execute(2);
is $sth->fetchrow_arrayref->[0], 2, 'executed again while active';
my $other = $dbh->prepare("SELECT COUNT(*) FROM $table");
$other->execute;
is $other->fetchrow_arrayref->[0], 3, 'a second cursor';
is $sth->fetchrow_arrayref->[0], 3, '... the first goes on';
$sth->finish;
$other->finish;

# transactions
$dbh->begin_work;
$dbh->do("DELETE FROM $table");
is $dbh->selectrow_array("SELECT COUNT(*) FROM $table"), 0, 'deleted in the transaction';
$dbh->rollback;
is $dbh->selectrow_array("SELECT COUNT(*) FROM $table"), 3, 'rollback';
ok $dbh->{AutoCommit}, 'AutoCommit again after begin_work';

$dbh->{AutoCommit} = 0;
$dbh->do("INSERT INTO $table (id) VALUES (10)");
is $xs->selectrow_array("SELECT COUNT(*) FROM $table WHERE id = 10"), 0,
  'not visible before commit';
$dbh->commit;
is $xs->selectrow_array("SELECT COUNT(*) FROM $table WHERE id = 10"), 1, 'commit';
$dbh->{AutoCommit} = 1;

# RETURNING
is_deeply $dbh->selectrow_arrayref(
    "INSERT INTO $table (id, vc) VALUES (11, 'r') RETURNING id, vc"),
  [ 11, 'r' ], 'INSERT ... RETURNING';

# errors
ok !eval { $dbh->do("INSERT INTO $table (id) VALUES (1)"); 1 }, 'a duplicate';
like $@, qr/PRIMARY or UNIQUE KEY/, '... the message';
is $dbh->err,   -803,    '... err: the SQLCODE';
is $dbh->state, '23000', '... state: the SQLSTATE';
ok !eval { $dbh->prepare('SELEC 1'); 1 }, 'a syntax error';
like $@, qr/Dynamic SQL Error/, '... the message';
ok !eval { $ins->execute(1); 1 }, 'too few values';
like $@, qr/1 values for 15 parameters/, '... the message';

$dbh->{LongReadLen} = 10;
ok !eval { $dbh->selectall_arrayref("SELECT txt FROM $table WHERE id = 1"); 1 },
  'a BLOB longer than LongReadLen';
like $@, qr/LongReadLen/, '... the message';
$dbh->{LongTruncOk} = 1;
is $dbh->selectrow_array("SELECT bin FROM $table WHERE id = 1"),
  substr( $binary, 0, 10 ), 'LongTruncOk';

# the newer types, read as text
if ( $major >= 4 ) {
    is_deeply $dbh->selectrow_arrayref(<<'SQL'),
SELECT CAST('170141183460469231731687303715884105727' AS INT128),
       CAST('1.5E+100' AS DECFLOAT(34)), CAST(12.5 AS DECFLOAT(16))
FROM RDB$DATABASE
SQL
      [ '170141183460469231731687303715884105727', '1.5E+100', '12.5' ],
      'INT128 and DECFLOAT';
}

undef $_ for $sth, $other, $ins;
$dbh->do("DROP TABLE $table");
ok $dbh->disconnect, 'disconnect';
ok !$dbh->ping, 'no ping after disconnect';
$xs->disconnect;

# the places of the methods of the object-oriented API, and the number of
# their arguments, against the header
{
    open my $in, '<', 'vendor_fb_c_api.h' or die "vendor_fb_c_api.h: $!";
    my ( $interface, $place, %place );
    while (<$in>) {
        if (/^struct (I\w+)VTable\b/) { ( $interface, $place ) = ( $1, 0 ) }
        elsif (/^\};/)               { undef $interface }
        elsif ( $interface && /^\s.*?\(\*(\w+)\)\((.*)\);/ ) {
            $place{"$interface.$1"} = [ $place++, scalar( split /,/, $2 ) - 1 ];
        }
    }
    no warnings 'once';
    my $methods = \%DBD::FirebirdFFI::API::METHODS;
    is_deeply { map { $_ => [ $methods->{$_}[0], scalar @{ $methods->{$_}[1] } ] } keys %$methods },
      { map { $_ => $place{$_} } keys %$methods }, 'the methods of the object-oriented API';
}

done_testing;
