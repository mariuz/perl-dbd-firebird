#!perl
#
#   DBD::FirebirdPP, the driver in Perl only, against a server: the login,
#   the encryption, and the same values and errors as the other driver.
#

use strict;
use warnings;
use utf8;

use Test::More;
use Config;

BEGIN {
    plan skip_all => 'DBD::FirebirdPP needs Perl 5.10 with 64-bit integers'
      if $] < 5.010 || $Config{ivsize} < 8;
}

use DBI;

use lib 't', '.';

use TestFirebird;
my $T = TestFirebird->new;


my ( $ref, $error_str ) =
  $T->connect_to_database( { RaiseError => 1, PrintError => 0, AutoCommit => 1 } );
plan skip_all => "no connection: $error_str" if $error_str;
plan skip_all => 'DBD::FirebirdPP has no embedded engine'
  if $T->{tdsn} =~ /^dbi:FirebirdEmbedded:/i;
plan skip_all => 'compares DBD::FirebirdPP with another driver' if $T->is_pp;
require DBD::FirebirdPP;
plan skip_all => "no random numbers for the login: $@"
  if !eval { DBD::FirebirdPP::Auth->new( 'u', 'p' ); 1 };

( my $dsn = $T->{tdsn} ) =~ s/^dbi:Firebird(?:FFI|Cpp|Rust)?:/dbi:FirebirdPP:/i
  or BAIL_OUT("unexpected DSN $T->{tdsn}");
$dsn =~ s/;?ib_charset=[^;]*//i;
$dsn .= ';ib_charset=UTF8';
( my $ref_dsn = $dsn ) =~ s/FirebirdPP/$T->dbd =~ m{::(.*)}; $1/e;
$ref->disconnect;

my @attr = ( { RaiseError => 1, PrintError => 0, AutoCommit => 1, ib_enable_utf8 => 1 } );
my $connect = sub {
    my ( $dsn, %more ) = @_;
    return DBI->connect( $dsn, $T->{user}, $T->{pass}, { %{ $attr[0] }, %more } );
};
$ref = $connect->($ref_dsn);

# ---- the connection ----

my $encrypted = sub {
    my ($dbh) = @_;
    return ( $dbh->selectrow_array(
        q{SELECT RDB$GET_CONTEXT('SYSTEM', 'ENGINE_VERSION') FROM RDB$DATABASE}) )[0] ? 1 : 0;
};
my $cipher = sub { my ($dbh) = @_; return ( tied %$dbh )->{fbpp_wire}->cipher };

my $dbh = eval { $connect->($dsn) };
if ( !$dbh && $@ =~ /authentication plugin|login/ ) {
    plan skip_all => "the server has no Srp login for this user: $@";
}
ok $dbh, 'connect' or diag $@;
ok $dbh->ping, 'ping';
my $major = ( split /\./, $dbh->selectrow_array(
    q{SELECT RDB$GET_CONTEXT('SYSTEM', 'ENGINE_VERSION') FROM RDB$DATABASE}) )[0];
note "Firebird $major, protocol ", ( tied %$dbh )->{fbpp_wire}->protocol, ', ', $cipher->($dbh) // 'not encrypted';

SKIP: {
    skip 'the server does not encrypt', 1 unless $cipher->($dbh);
    for my $plugin ( 'Arc4', $major >= 4 ? qw(ChaCha ChaCha64) : () ) {
        my $c = eval { $connect->( $dsn, fb_config => "WireCrypt=Required;WireCryptPlugin=$plugin" ) };
        SKIP: {
            skip "no $plugin: $@", 2 if !$c && $@ =~ /does not offer/;
            is $cipher->($c), $plugin, "encrypted with $plugin";
            ok $encrypted->($c), '... a query';
        }
    }
    ok !eval { $connect->( $dsn, fb_config => "WireCrypt=Required;WireCryptPlugin=None" ); 1 },
      'WireCrypt=Required without a common plugin';
    like $@, qr/does not offer wire encryption/, '... says why';
}
my $plain = eval { $connect->( $dsn, fb_config => 'WireCrypt=Disabled' ) };
if ($plain) {
    is $cipher->($plain), undef, 'WireCrypt=Disabled';
    ok $encrypted->($plain), '... a query';
}
else {
    like $@, qr/wire encryption/i, 'WireCrypt=Disabled, with a server that requires it';
}

# zlib compression (WireCompression), also with an encryption and without
my $compressed = sub {
    my ( $dbh, $want ) = @_;
  SKIP: {
        skip 'MON$WIRE_COMPRESSED needs Firebird 4.0', 1 if $major < 4;
        is( ( $dbh->selectrow_array( 'SELECT MON$WIRE_COMPRESSED FROM MON$ATTACHMENTS'
                    . ' WHERE MON$ATTACHMENT_ID = CURRENT_CONNECTION' ) )[0] ? 1 : 0,
            $want, '... says the server' );
    }
};
ok !( tied %$dbh )->{fbpp_wire}->compressed, 'not compressed by default';
$compressed->( $dbh, 0 );
for my $config ( 'WireCompression=true', $plain ? 'WireCompression=true;WireCrypt=Disabled' : () ) {
    my $z = $connect->( $dsn, fb_config => $config, LongReadLen => 2_000_000 );
    ok( ( tied %$z )->{fbpp_wire}->compressed, "$config: compressed" );
    $compressed->( $z, 1 );
    is !!$cipher->($z), !!( $config !~ /Disabled/ && $cipher->($dbh) ), '... encrypted as without it';
    my $text = join '', map { chr( 32 + $_ % 95 ) . ( $_ % 7 ? '' : "\n" ) } 1 .. 1_500_000;
    is $z->selectrow_array( 'SELECT CAST(? AS BLOB SUB_TYPE TEXT) FROM RDB$DATABASE', undef, $text ), $text,
      '... 1.5 MB there and back';
    is_deeply $z->selectall_arrayref('SELECT RDB$RELATION_ID FROM RDB$RELATIONS ORDER BY 1'),
      $dbh->selectall_arrayref('SELECT RDB$RELATION_ID FROM RDB$RELATIONS ORDER BY 1'), '... rows';
    $z->disconnect;
}

# the SQLSTATE is compared with DBD::FirebirdFFI only: DBD::Firebird has none
my $error = sub {
    my ($h) = @_;
    return [ $h->err, $h->errstr, ( $T->is_ffi ? $h->state : () ) ];
};

# errors of connect as with the other driver
for ( [ 'a wrong password', $T->{user}, 'not-the-password', '' ],
    [ 'no such database', $T->{user}, $T->{pass}, '-none' ] )
{
    my ( $what, $user, $pass, $suffix ) = @$_;
    my @got;
    for my $d ( $dsn, $ref_dsn ) {
        ( my $to = $d ) =~ s/((?:db|database|dbname)=[^;]+)/$1$suffix/;
        my $c = DBI->connect( $to, $user, $pass, { PrintError => 0, RaiseError => 0 } );
        ok !$c, "$what: no connection";
        push @got, $error->($DBI::lasth);
    }
    is_deeply $got[0], $got[1], '... the same error';
}
{
    my $c = DBI->connect( 'dbi:FirebirdPP:db=x;host=127.0.0.1;port=1', 'u', 'p', { PrintError => 0 } );
    ok !$c, 'nobody listens';
    like $DBI::errstr, qr/Unable to complete network request to host "127\.0\.0\.1"/, '... says so';
    is $DBI::state, '08006', '... SQLSTATE';
}

# ---- types: what each driver reads of what each driver wrote ----

my $table = 'TEST_PP';
eval { $dbh->do("DROP TABLE $table") };
my @columns = (
    [ 'SMALLINT',      -32768, 32767, 0 ],
    [ 'INTEGER',       -2147483648, 2147483647, 0 ],
    [ 'BIGINT',        '-9223372036854775808', '9223372036854775807', 1 ],
    [ 'NUMERIC(4,2)',  '-99.99', '0.05', 0 ],
    [ 'NUMERIC(9,3)',  '-0.001', '123456.789', 1 ],
    [ 'NUMERIC(18,4)', '-12345678901234.5678', '0.0001', 5 ],
    [ 'DOUBLE PRECISION', -1.5, 1e100, 0.1 ],
    [ 'FLOAT',         0.5, -2.25, 1024 ],
    [ 'CHAR(5)',       'ab', 'żółty', '' ],
    [ 'VARCHAR(40)',   '', "Zażółć \x{1F600}", 'x' x 40 ],
    [ 'CHAR(3) CHARACTER SET WIN1250', 'ąę', 'abc', '' ],
    [ 'DATE',          '2024-02-29', '0001-01-01', '9999-12-31' ],
    [ 'TIME',          '00:00:00', '23:59:59.9999', '12:34:56' ],
    [ 'TIMESTAMP',     '1858-11-16 23:59:59', '2026-12-19 10:20:30.1234', '1900-01-01 00:00:00' ],
    [ 'BOOLEAN',       1, 0, 1 ],
    [ 'BLOB SUB_TYPE TEXT', 'short', 'ż' x 50_000, '' ],
    [ 'BLOB SUB_TYPE BINARY', "\0\1\2", pack( 'C*', map { $_ & 255 } 1 .. 70_000 ), '' ],
);
push @columns,
  [ 'INT128',         '-170141183460469231731687303715884105728', '170141183460469231731687303715884105727', 0 ],
  [ 'NUMERIC(38,10)', '-1.0000000001', '1234567890123456789012345678.0123456789', 0 ],
  [ 'DECFLOAT(16)',   '1.5', '-1E+300', 0 ],
  [ 'DECFLOAT(34)',   '0.1', '1234567890123456789012345678901234', 0 ],
  [ 'TIME WITH TIME ZONE', '10:00:00 +02:00', '23:30:00 -05:30', '00:00:00 +00:00' ],
  [ 'TIMESTAMP WITH TIME ZONE', '2026-06-01 10:00:00 +02:00', '2026-12-31 23:30:00 -05:30', '2026-01-01 00:00:00 Europe/Warsaw' ]
  if $major >= 4;

my $n = 0;
$dbh->do( "CREATE TABLE $table (ID INTEGER NOT NULL PRIMARY KEY, W VARCHAR(5),\n"
      . join( ",\n", map { 'C' . ++$n . " $_->[0]" } @columns ) . ')' );
pass 'CREATE TABLE';

my $insert = "INSERT INTO $table VALUES (" . join( ',', ('?') x ( 2 + @columns ) ) . ')';
for ( [ pp => $dbh ], [ ref => $ref ] ) {
    my ( $who, $h ) = @$_;
    my $sth = $h->prepare($insert);
    for my $row ( 1 .. 3 ) {
        my $id = $row + ( $who eq 'pp' ? 0 : 10 );
        is $sth->execute( $id, $who, map { $_->[$row] } @columns ), 1, "$who: INSERT row $row";
    }
    is $sth->execute( 4 + ( $who eq 'pp' ? 0 : 10 ), $who, (undef) x @columns ), 1, "$who: a row of NULLs";
}

# known differences of the XS driver: how it writes a NUMERIC (0 for 0.00), and
# what it has in place of the date of a TIME. CHAR without ChopBlanks is below.
my $same_form = sub {
    my ( $type, $format, $v ) = @_;
    return $v if !defined $v || $T->is_ffi;
    return $v + 0 if $type =~ /^NUMERIC\([1-9],/;
    return [ @$v[ 0 .. 2 ] ] if ref $v && $type =~ /^TIME\b/;
    return [ @$v[ 0 .. 5 ], @$v[ 8 .. $#$v ] ] if ref $v && $type =~ /ZONE/;
    if ( $format =~ /%Y/ && $type =~ /^TIME\b/ ) {
        return if $^O eq 'MSWin32';    # it has nothing there
        return substr $v, 11;
    }
    return $v;
};

my %read;
for ( [ pp => $dbh ], [ ref => $ref ] ) {
    my ( $who, $h ) = @$_;
    for my $format ( 'ISO', 'TM', '%Y-%m-%d %H:%M:%S' ) {
        my $sth = $h->prepare( "SELECT * FROM $table ORDER BY ID",
            { ib_time_all => $format } );
        $sth->{ChopBlanks}  = 1;
        $sth->{LongReadLen} = 200_000;
        $sth->execute;
        $read{$who}{$format} = $sth->fetchall_arrayref;
        $read{$who}{$_} = $sth->{$_} for qw(NAME TYPE NULLABLE SCALE PRECISION NUM_OF_FIELDS NUM_OF_PARAMS);
    }
}
for my $format ( 'ISO', 'TM', '%Y-%m-%d %H:%M:%S' ) {
    my ( $pp, $other ) = map { $read{$_}{$format} } qw(pp ref);
    is scalar @$pp, 8, "$format: the rows";
    for my $c ( 0 .. $#columns ) {
        my @got = map {
            [ map { $same_form->( $columns[$c][0], $format, $_->[ $c + 2 ] ) } @$_ ]
        } $pp, $other;
        is_deeply $got[0], $got[1], "$format: $columns[$c][0], as the other driver reads it";
        is_deeply [ @{ $got[0] }[ 0 .. 3 ] ], [ @{ $got[0] }[ 4 .. 7 ] ], '... and wrote it'
          if $format eq 'ISO';
    }
}
is_deeply $read{pp}{$_}, $read{ref}{$_}, "\$sth->{$_}"
  for qw(NAME TYPE NULLABLE SCALE PRECISION NUM_OF_FIELDS NUM_OF_PARAMS);

{
    my ($c) = grep { $columns[ $_ - 1 ][0] eq 'CHAR(5)' } 1 .. @columns;
    is_deeply $dbh->selectcol_arrayref("SELECT C$c FROM $table WHERE ID IN (1, 2, 3) ORDER BY ID"),
      [ 'ab   ', 'żółty', '     ' ], 'CHAR has its blanks, up to its length in characters';
}

# ---- statements ----

my $sth = $dbh->prepare("SELECT ID FROM $table WHERE ID > ? ORDER BY ID");
for my $from ( 0, 12, 100 ) {
    $sth->execute($from);
    is_deeply [ map { $_->[0] } @{ $sth->fetchall_arrayref } ],
      [ grep { $_ > $from } 1 .. 4, 11 .. 14 ], "a prepared SELECT, > $from";
}
is $dbh->do("UPDATE $table SET W = 'x' WHERE ID < 10"), 4, 'UPDATE: the number of rows';
is $dbh->do("UPDATE $table SET W = 'x' WHERE ID = 99"), '0E0', '... none';
is_deeply [ $dbh->selectrow_array("INSERT INTO $table (ID, W) VALUES (20, 'ret') RETURNING ID, W") ],
  [ 20, 'ret' ], 'INSERT ... RETURNING';
is $dbh->selectrow_array("UPDATE $table SET W = 'y' WHERE ID = 99 RETURNING ID"), undef,
  'RETURNING of no row';
$sth = $dbh->prepare("SELECT W FROM $table WHERE ID = 20 FOR UPDATE OF W");
$sth->execute;
$sth->fetch;
is $dbh->do("UPDATE $table SET W = 'cur' WHERE CURRENT OF $sth->{CursorName}"), 1, 'WHERE CURRENT OF';
$sth->finish;
is $dbh->selectrow_array("SELECT W FROM $table WHERE ID = 20"), 'cur', '... changed the row';

# more rows than one answer has, and two cursors at once
my $many = 'WITH RECURSIVE R (N) AS (SELECT 1 FROM RDB$DATABASE UNION ALL'
  . ' SELECT N + 1 FROM R WHERE N < 900) SELECT A.N, B.N FROM R A CROSS JOIN R B WHERE B.N <= 4';
my ( $one, $two ) = map { $dbh->prepare($many) } 1, 2;
$_->execute for $one, $two;
my ( $count, $same ) = ( 0, 1 );
while ( my $r1 = $one->fetchrow_arrayref ) {
    my @r1 = @$r1;
    my $r2 = $two->fetchrow_arrayref;
    $same &&= "@r1" eq "@$r2";
    $count++;
}
is $count, 3600, 'many rows';
ok $same, '... through two cursors at once';
ok !$two->fetchrow_arrayref, '... both at the end';

# a description of more than one answer
{
    no warnings 'once';
    local $DBD::FirebirdPP::st::INFO_SIZE = 300;
    my $wide = 'SELECT ' . join( ',', map { "CAST(? AS VARCHAR(10)) AS COLUMN_NUMBER_$_" } 1 .. 40 )
      . ' FROM RDB$DATABASE';
    my $s = $dbh->prepare($wide);
    is_deeply $s->{NAME}, [ map { "COLUMN_NUMBER_$_" } 1 .. 40 ], 'a long description';
    is $s->{NUM_OF_PARAMS}, 40, '... of the parameters too';
    is_deeply [ $dbh->selectrow_array( $s, undef, 1 .. 40 ) ], [ 1 .. 40 ], '... and their values';
}

# ---- transactions ----

$dbh->{AutoCommit} = 0;
$dbh->do("INSERT INTO $table (ID) VALUES (30)");
$dbh->rollback;
is $dbh->selectrow_array("SELECT COUNT(*) FROM $table WHERE ID = 30"), 0, 'rollback';
$dbh->do("INSERT INTO $table (ID) VALUES (30)");
$dbh->commit;
is $ref->selectrow_array("SELECT COUNT(*) FROM $table WHERE ID = 30"), 1, 'commit';
$dbh->{AutoCommit} = 1;

# ---- errors as with the other driver ----

for my $sql ( 'SELECT * FROM NO_SUCH_TABLE', 'SELEKT 1', "SELECT NO_COLUMN FROM $table",
    "INSERT INTO $table (ID) VALUES (1)", "INSERT INTO $table (ID) VALUES (NULL)",
    'SELECT 1/0 FROM RDB$DATABASE', q{SELECT CAST('abc' AS INTEGER) FROM RDB$DATABASE},
    "INSERT INTO $table (ID, W) VALUES (40, 'longer than five')",
    q{EXECUTE BLOCK AS BEGIN EXCEPTION NO_SUCH; END} )
{
    my @got;
    for my $h ( $dbh, $ref ) {
        local $h->{RaiseError} = 0;
        my $s = $h->prepare($sql);
        $s->fetchall_arrayref if $s && $s->execute;
        push @got, $error->($h);
    }
    is_deeply $got[0], $got[1], "the error of $sql";
}
for ( [ 'SELECT * FROM NO_SUCH_TABLE', '42S02' ], [ 'SELECT 1/0 FROM RDB$DATABASE', '22012' ],
    [ "INSERT INTO $table (ID) VALUES (1)", '23000' ] )
{
    local $dbh->{RaiseError} = 0;
    $dbh->selectall_arrayref( $_->[0] );
    is $dbh->state, $_->[1], "the SQLSTATE of $_->[0]";
}
is $dbh->selectrow_array('SELECT 1 FROM RDB$DATABASE'), 1, 'the connection works after errors';

# ---- a child process leaves the connection of its parent alone ----

SKIP: {
    skip 'no fork', 2 if !$Config{d_fork};
    my $h = $connect->( $dsn, AutoInactiveDestroy => 1 );
    my $s = $h->prepare("SELECT ID FROM $table ORDER BY ID");
    $s->execute;
    $s->fetch;
    my $pid = fork;
    skip "fork: $!", 2 unless defined $pid;
    if ( !$pid ) {
        undef $_ for $s, $h;
        require POSIX;
        POSIX::_exit(0);
    }
    waitpid $pid, 0;
    is $?, 0, 'a child process with the handles';
    is scalar @{ $s->fetchall_arrayref }, $h->selectrow_array("SELECT COUNT(*) - 1 FROM $table"),
      '... the parent goes on';
}

# ---- a timeout by the program itself ----

SKIP: {
    skip 'no alarm that interrupts', 4 if $^O eq 'MSWin32';
    my $h = $connect->($dsn);
    ok !eval {
        local $SIG{ALRM} = sub { die "too long\n" };
        alarm 1;
        $h->selectrow_array( 'EXECUTE BLOCK RETURNS (N BIGINT) AS BEGIN N = 0;'
              . ' WHILE (N < 50000000) DO N = N + 1; SUSPEND; END' );
        alarm 0;
        1;
    }, 'a query interrupted by alarm';
    alarm 0;
    like $@, qr/too long/, '... with the error of the program';
    my @row = eval { $h->selectrow_array('SELECT 1 FROM RDB$DATABASE') };
    is_deeply \@row, [], '... its late answer is not that of the next query';
    ok !$h->ping, '... as the connection is closed';
}

# ---- cancel from one of Perl's usual signal handlers ----

# (on a compressed connection too: the cancel goes into the same zlib stream)
for my $config ( '', 'WireCompression=true' ) {
  SKIP: {
    skip 'no alarm that interrupts', 5 if $^O eq 'MSWin32';
    my $h = $connect->( $dsn, $config ? ( fb_config => $config ) : () );
    my $on = $config ? ", $config" : '';
    ok !$h->func('fb_cancel'), "nothing to cancel$on";
    my $sent;
    local $SIG{ALRM} = sub { $sent = $h->func('fb_cancel') };
    alarm 1;
    ok !eval { $h->do('EXECUTE BLOCK AS DECLARE N BIGINT = 0; BEGIN'
              . ' WHILE (N < 1000000000) DO N = N + 1; END'); 1 }, 'a query cancelled by fb_cancel';
    alarm 0;
    like $@, qr/cancelled/, '... with the error of the server';
    ok $sent, '... fb_cancel says so';
    is $h->selectrow_array('SELECT 1 FROM RDB$DATABASE'), 1, '... the connection goes on';
  }
}

# ---- arrays: each driver reads what each driver wrote ----

my $arrays = 'TEST_PP_A';
SKIP: {
    skip 'arrays: not in ' . $T->dbd . ' yet', 3 if $T->is_cpp || $T->is_rust;
    # a prepare that failed (above) leaves the transaction open, and its
    # snapshot would not have the new table: a query ends it
    $ref->selectrow_array('SELECT 1 FROM RDB$DATABASE');
    eval { $dbh->do("DROP TABLE $arrays") };
    $dbh->do("CREATE TABLE $arrays (ID INTEGER, I INTEGER[-1:3], V VARCHAR(10)[2,2],"
          . ' N NUMERIC(18,2)[2], D DOUBLE PRECISION[2], T TIMESTAMP[2], B BOOLEAN[3])');
    my @row = ( [ -2147483648, 0, 1, 2, 2147483647 ], [ [ 'żółw', '' ], [ 'a ', 'b' ] ],
        [ '-0.01', '1234567890123456.78' ], [ 1.5, -1e100 ],
        [ '1858-11-16 23:59:59', '2026-12-20 10:20:30.1234' ], [ 1, 0, 1 ] );
    my $insert = "INSERT INTO $arrays VALUES (?, ?, ?, ?, ?, ?, ?)";
    $dbh->do( $insert, undef, 1, @row );
    $ref->do( $insert, undef, 2, @row );
    my ( $mine, $other ) = map {
        $_->selectall_arrayref( "SELECT * FROM $arrays ORDER BY ID", { ib_time_all => 'ISO' } )
    } $dbh, $ref;
    # (how the XS driver writes a NUMERIC may differ)
    $_ = [ map { $_ + 0 } @$_ ] for map { $_->[3] } @$mine, @$other;
    is_deeply $mine, $other, 'arrays: the same values as the other driver';
    is_deeply [ @{ $mine->[0] }[ 1 .. 6 ] ], [ @{ $mine->[1] }[ 1 .. 6 ] ],
      '... of those that either wrote';
    is_deeply $mine->[1][1], $row[0], '... and those that were bound';
}

# ---- the catalog, and the end ----

is_deeply [ map { $_->{COLUMN_NAME} } @{ $dbh->column_info( undef, undef, $table, '%' )
          ->fetchall_arrayref( {} ) } ],
  [ 'ID', 'W', map { "C$_" } 1 .. @columns ], 'column_info';
is_deeply [ $dbh->primary_key( undef, undef, $table ) ], ['ID'], 'primary_key';
$ref->disconnect;
ok $dbh->do("DROP TABLE $_"), "DROP TABLE $_" for ( $T->is_cpp || $T->is_rust ? () : $arrays ), $table;
ok $dbh->disconnect, 'disconnect';
ok !$dbh->ping, 'no ping after it';

done_testing;
