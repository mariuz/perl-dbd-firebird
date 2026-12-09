#!/usr/bin/perl
#
#   INT128, NUMERIC/DECIMAL with precision up to 38 and DECFLOAT(16/34)
#   (Firebird 4.0+). Values are fetched as exact decimal strings and can be
#   bound as strings, numbers or Math::BigInt / Math::BigFloat objects.
#

use strict;
use warnings;

use Test::More;
use DBI qw(:sql_types);
use Math::BigInt;
use Math::BigFloat;

use lib 't', '.';

use TestFirebird;
my $T = TestFirebird->new;

my ( $dbh, $error_str ) = $T->connect_to_database( { ChopBlanks => 1 } );

if ($error_str) {
    BAIL_OUT("Unknown: $error_str!");
}

unless ( $dbh->isa('DBI::db') ) {
    plan skip_all => 'Connection to database failed, cannot continue testing';
}

my $orig_ver = $dbh->func( version => 'ib_database_info' )->{version};
( my $ver = $orig_ver ) =~ s/.*\bFirebird\s*//;

if ( $ver =~ /^(\d+)\.(\d+)/ ) {
    my ( $major, $minor ) = ( $1, $2 );
    if ( $major < 4 ) {
        plan skip_all =>
            "Firebird $major.$minor does not support INT128/DECFLOAT (requires 4.0+)";
    }
}
else {
    plan skip_all =>
        "Unable to determine Firebird version from '$orig_ver'. Assuming no INT128/DECFLOAT support";
}

my $table = find_new_table($dbh);

ok( $dbh->do(<<"SQL"), "CREATE TABLE $table" );
CREATE TABLE $table (
    ID   INTEGER NOT NULL PRIMARY KEY,
    I128 INT128,
    N38  NUMERIC(38,4),
    D38  DECIMAL(38,0),
    DF16 DECFLOAT(16),
    DF34 DECFLOAT(34)
)
SQL

# ------- fetching literals ------------------------------------------------- #

my %literal = (
    'CAST(170141183460469231731687303715884105727 AS INT128)'  => '170141183460469231731687303715884105727',
    'CAST(-170141183460469231731687303715884105728 AS INT128)' => '-170141183460469231731687303715884105728',
    'CAST(12345678901234567890.12345 AS NUMERIC(38,5))'        => '12345678901234567890.12345',
    'CAST(-0.5 AS NUMERIC(38,2))'                              => '-0.50',
    'CAST(1.5 AS DECFLOAT(16))'                                => '1.5',
    q{CAST('1.234567890123456789012345678901234E+6000' AS DECFLOAT(34))}
        => '1.234567890123456789012345678901234E+6000',
);

for my $expr ( sort keys %literal ) {
    my ($got) = $dbh->selectrow_array("SELECT $expr FROM RDB\$DATABASE");
    is( $got, $literal{$expr}, "fetch $expr" );
}

# ------- metadata ---------------------------------------------------------- #

{
    my $sth = $dbh->prepare("SELECT I128, N38, D38, DF16, DF34 FROM $table");
    $sth->execute;    # attributes are available after execute
    is_deeply(
        $sth->{TYPE},
        [ (SQL_DECIMAL) x 5 ],
        'TYPE is SQL_DECIMAL for INT128, NUMERIC(38), DECIMAL(38) and DECFLOAT'
    );
    is( $sth->{SCALE}[1], -4, 'SCALE of NUMERIC(38,4) is reported as before (-4)' );
    $sth->finish;

    my %types = map { $_->{TYPE_NAME} => $_ } $dbh->type_info(SQL_ALL_TYPES);
    ok( $types{$_}, "type_info knows $_" ) for qw(BIGINT INT128 DECFLOAT);
    is( $types{$_}{COLUMN_SIZE}, 38, "type_info: $_ precision is 38" )
        for qw(NUMERIC DECIMAL);

    # the shared type_info_all data must not be changed by the FB4+ patch
    require DBD::Firebird::TypeInfo;
    no warnings 'once';
    my ($num) = grep { ref $_ eq 'ARRAY' && $_->[0] eq 'NUMERIC' }
        @$DBD::Firebird::TypeInfo::type_info_all;
    is( $num->[2], 18, 'type_info default data is untouched' );
}

# ------- binding ----------------------------------------------------------- #

my $ins = $dbh->prepare(
    "INSERT INTO $table (ID, I128, N38, D38, DF16, DF34) VALUES (?, ?, ?, ?, ?, ?)");

my @rows = (
    # id, I128, N38, D38, DF16, DF34   => expected (same unless given)
    [ 1, '-170141183460469231731687303715884105728',
         '1234567890123456789012345678901234.5678',
         '99999999999999999999999999999999999999',
         '1.234567890123456E+384',
         '-9.999999999999999999999999999999999E+6144' ],
    [ 2, 42, 3.25, -7, 0.1, 1e10 ],
    [ 3, Math::BigInt->new('2')**100,
         Math::BigFloat->new('-123456789012345678901234.5'),
         Math::BigInt->new('-1') * Math::BigInt->new('10')**37,
         Math::BigFloat->new('2.5'),
         Math::BigFloat->new('12345678901234567890.123456789') ],
    [ 4, undef, undef, undef, undef, undef ],
);

my %expected = (
    1 => [ '-170141183460469231731687303715884105728',
           '1234567890123456789012345678901234.5678',
           '99999999999999999999999999999999999999',
           '1.234567890123456E+384',
           '-9.999999999999999999999999999999999E+6144' ],
    2 => [ '42', '3.2500', '-7', '0.1', '10000000000' ],
    3 => [ '1267650600228229401496703205376',
           '-123456789012345678901234.5000',
           '-10000000000000000000000000000000000000',
           '2.5',
           '12345678901234567890.123456789' ],
    4 => [ undef, undef, undef, undef, undef ],
);

for my $row (@rows) {
    ok( $ins->execute(@$row), "insert row $row->[0]" )
        or diag $ins->errstr;
}

my $sel = $dbh->prepare("SELECT I128, N38, D38, DF16, DF34 FROM $table WHERE ID = ?");
for my $id ( sort keys %expected ) {
    $sel->execute($id);
    my $got = $sel->fetchrow_arrayref;
    is_deeply( [ @{ $got || [] } ], $expected{$id}, "row $id round trip" );
    $sel->finish;
}

# exact arithmetic is done by the server, not by Perl
{
    my ($sum) = $dbh->selectrow_array(
        "SELECT I128 + 1 FROM $table WHERE ID = 3");
    is( $sum, '1267650600228229401496703205377', 'server side INT128 arithmetic' );

    my ($got) = $dbh->selectrow_array(
        "SELECT COUNT(*) FROM $table WHERE I128 = ?", undef,
        '-170141183460469231731687303715884105728' );
    is( $got, 1, 'INT128 as a WHERE parameter' );

    ($got) = $dbh->selectrow_array(
        "SELECT COUNT(*) FROM $table WHERE DF34 > ?", undef, '1E-6001' );
    is( $got, 2, 'DECFLOAT(34) as a WHERE parameter' );
}

# ------- ib_bignum: Math::BigInt / Math::BigFloat objects ------------------ #

{
    ok( !$dbh->{ib_bignum}, 'ib_bignum is off by default' );
    $dbh->{ib_bignum} = 1;
    ok( $dbh->{ib_bignum}, 'ib_bignum can be switched on' );

    $sel->execute(1);
    my $row = $sel->fetchrow_arrayref;
    $sel->finish;

    is_deeply(
        [ map { ref } @$row ],
        [ qw(Math::BigInt Math::BigFloat Math::BigInt Math::BigFloat Math::BigFloat) ],
        'INT128 and DECIMAL(38,0) as Math::BigInt, scaled and DECFLOAT as Math::BigFloat'
    );
    is( "$row->[0]", '-170141183460469231731687303715884105728', 'INT128 value' );
    ok( $row->[1] == Math::BigFloat->new('1234567890123456789012345678901234.5678'),
        'NUMERIC(38,4) value' );
    ok( $row->[2] == Math::BigInt->new('99999999999999999999999999999999999999'),
        'DECIMAL(38,0) value' );
    ok( $row->[3] == Math::BigFloat->new('1.234567890123456E+384'), 'DECFLOAT(16) value' );
    ok( $row->[4] == Math::BigFloat->new('-9.999999999999999999999999999999999E+6144'),
        'DECFLOAT(34) value' );

    # exact arithmetic in Perl
    $sel->execute(3);
    $row = $sel->fetchrow_arrayref;
    $sel->finish;
    is( $row->[0] + 1, '1267650600228229401496703205377', 'Math::BigInt arithmetic' );

    $sel->execute(4);
    $row = $sel->fetchrow_arrayref;
    $sel->finish;
    is_deeply( [@$row], [ (undef) x 5 ], 'NULL stays undef' );

    my ( $int, $str, $inf ) = $dbh->selectrow_array(
        "SELECT CAST(1 AS INTEGER), CAST('x' AS VARCHAR(5)), "
      . "CAST('Infinity' AS DECFLOAT(34)) FROM RDB\$DATABASE");
    ok( !ref $int && !ref $str, 'other types are not affected' );
    ok( ref $inf && $inf->is_inf('+'), 'DECFLOAT Infinity becomes +inf' );

    # objects can be bound back
    ok( $ins->execute( 7, Math::BigInt->new(2)**120, undef, undef, undef, undef ),
        'bind a Math::BigInt' );
    my ($back) = $dbh->selectrow_array("SELECT I128 FROM $table WHERE ID = 7");
    is( "$back", '1329227995784915872903807060280344576', '... round trip' );

    $dbh->{ib_bignum} = 0;
    ($back) = $dbh->selectrow_array("SELECT I128 FROM $table WHERE ID = 7");
    ok( !ref $back, 'ib_bignum off: plain strings again' );
}

{
    my ( $dbh2, $err ) = $T->connect_to_database( { ib_bignum => 1 } );
    ok( $dbh2 && $dbh2->{ib_bignum}, 'ib_bignum as a connect attribute' );
    my ($v) = $dbh2->selectrow_array("SELECT CAST(5 AS INT128) FROM RDB\$DATABASE");
    isa_ok( $v, 'Math::BigInt' );
    $dbh2->disconnect;
}

# errors
{
    local $ins->{PrintError} = 0;
    local $ins->{RaiseError} = 0;
    ok( !$ins->execute( 5, 'not a number', 0, 0, 0, 0 ),
        'invalid INT128 value is rejected' );
    like( $ins->errstr, qr/conversion error|string/i, '... with a conversion error' );

    ok( !$ins->execute( 6, '1' x 70, 0, 0, 0, 0 ),
        'too long value is rejected' );
    like( $ins->errstr, qr/String truncation/, '... with a truncation error' );
}

ok( $dbh->do("DROP TABLE $table"), "DROP TABLE $table" );
ok( $dbh->disconnect, 'disconnect' );

done_testing;
