#!perl
#
#   DBD::FirebirdCpp: what the OO API adds: the types of Firebird 4.0,
#   scrollable cursors (fb_scroll) and execute_array in batches (IBatch)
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
my ($engine) = $dbh->selectrow_array(q{SELECT RDB$GET_CONTEXT('SYSTEM', 'ENGINE_VERSION') FROM RDB$DATABASE});
my ($major) = $engine =~ /^(\d+)/;
my ($client) = DBD::FirebirdCpp::client_version() =~ /client (\d+)/;
note "server $engine, client $client";

my $t = 'FBCPP_OO' . $$;
# a table that a run stopped halfway left (the process ids repeat in a container)
eval { local $dbh->{RaiseError} = 1; $dbh->do("DROP TABLE $t") };
$dbh->do("CREATE TABLE $t (ID INTEGER NOT NULL PRIMARY KEY, NAME VARCHAR(10), N NUMERIC(9,2))");

# ---- the types of Firebird 4.0: converted by fb-cpp, no code of the driver's
# (the times with a time zone as the other drivers give them) ----
SKIP: {
    skip 'the types of Firebird 4.0 need a server and a client of 4.0', 7 if $major < 4 || $client < 4;
    my $one = sub {
        my ( $type, $value ) = @_;
        return $dbh->selectrow_array( "SELECT CAST(? AS $type) FROM RDB\$DATABASE", undef, $value );
    };
    is $one->( 'INT128', '-170141183460469231731687303715884105728' ),
        '-170141183460469231731687303715884105728', 'INT128';
    is $one->( 'NUMERIC(38,4)', '12345678901234567890123456789012.3456' ),
        '12345678901234567890123456789012.3456', 'NUMERIC(38,4)';
    is $one->( 'DECFLOAT(16)', '1.5E300' ), '1.5E+300', 'DECFLOAT(16)';
    is $one->( 'DECFLOAT(34)', '-0.000000000000000000000000000001' ), '-1E-30', 'DECFLOAT(34)';
    local $dbh->{fb_time_all} = 'ISO';
    is $one->( 'TIME WITH TIME ZONE', '12:34:56.789 +03:00' ), '12:34:56.7890 +03:00',
        'TIME WITH TIME ZONE';
    is $one->( 'TIMESTAMP WITH TIME ZONE', '2024-07-01 12:34:56.7891 -03:00' ),
        '2024-07-01 12:34:56.7891 -03:00', 'TIMESTAMP WITH TIME ZONE';
    ok !eval { $one->( 'DECFLOAT(16)', 'x' ); 1 }, 'a value that is not a number fails';
}

# ---- execute_array: batches from 4.0 on, one row at a time before ----
{
    my $sth = $dbh->prepare("INSERT INTO $t (ID, NAME, N) VALUES (?, ?, ?)");
    my @status;
    my ( $tuples, $rows ) = eval {
        $sth->execute_array( { ArrayTupleStatus => \@status, RaiseError => 0 },
            [ 1 .. 5, 3, 7 ], [ map {"n$_"} 1 .. 7 ], [ 1.5, 2, '3.25', 4, 'x', 6, 7 ] );
    };
    ok !defined $tuples, 'execute_array fails with errors in rows';
    is $dbh->{fbcpp_no_batch} ? 0 : 1, $major >= 4 && $client >= 4 ? 1 : 0,
        $major >= 4 && $client >= 4 ? 'the rows went in a batch' : 'no batches before 4.0: one row at a time';
    like $sth->errstr, qr/executing 7 generated 2 errors/, 'how many';
    is_deeply [ map { ref $_ ? 'error' : $_ } @status ], [ 1, 1, 1, 1, 'error', 'error', 1 ], 'the status of each row';
    like $status[4][1], qr/conversion error|Overflow|string/i, 'a value that does not convert: its error';
    like $status[5][1], qr/violation of PRIMARY or UNIQUE KEY/, 'a duplicate key: its error';
    like $status[5][1], qr/"\Q$t\E"/, 'with the name of the table (the strings of the error are kept)';
    is $status[5][2], '23000', 'its SQLSTATE';
    is_deeply $dbh->selectcol_arrayref("SELECT ID FROM $t ORDER BY ID"), [ 1, 2, 3, 4, 7 ], 'the rows that went in';
    is_deeply $dbh->selectcol_arrayref("SELECT N FROM $t ORDER BY ID"), [ '1.50', '2.00', '3.25', '4.00', '7.00' ],
        'their values';

    my $upd = $dbh->prepare("UPDATE $t SET NAME = ? WHERE ID >= ?");
    ( $tuples, $rows ) = $upd->execute_array( {}, [qw(a b)], [ 4, 1 ] );
    is $tuples, 2, 'two tuples';
    is $rows, 7, 'the rows they changed: 2 and 5';

    ok $sth->execute( 9, 'nine', 9 ), 'execute after execute_array';
    $dbh->{AutoCommit} = 0;
    $sth->execute_array( {}, [ 10, 11 ], [qw(x y)], [ 1, 2 ] );
    $dbh->rollback;
    is $dbh->selectrow_array("SELECT COUNT(*) FROM $t WHERE ID >= 10"), 0, 'a batch is in the transaction';
    $dbh->{AutoCommit} = 1;
    undef $sth;
    undef $upd;
}

# ---- scrollable cursors (a server of 5.0 or later) ----
SKIP: {
    skip 'scrollable cursors need a server and a client of 5.0', 13 if $major < 5 || $client < 5;
    my $sth = $dbh->prepare( "SELECT ID FROM $t ORDER BY ID", { fb_scrollable => 1 } );
    ok $sth->{fb_scrollable}, 'fb_scrollable';
    $sth->execute;
    my $at = sub { my $r = $sth->func( @_, 'fb_scroll' ); $r ? $r->[0] : undef };
    is $sth->fetchrow_arrayref->[0], 1, 'the first row with fetch';
    is $at->('next'), 2, 'next';
    is $at->('last'), 9, 'last';
    is $at->('prior'), 7, 'prior';
    is $at->('first'), 1, 'first';
    is $at->( 'absolute', 3 ), 3, 'absolute 3';
    is $at->( 'absolute', -2 ), 7, 'absolute -2: from the end';
    is $at->( 'relative', -1 ), 4, 'relative -1';
    ok !defined $at->( 'relative', 10 ), 'past the end: no row';
    is $at->('prior'), 9, 'and back';
    $sth->execute;
    is $at->( 'relative', 2 ), 2, 'relative 2 after execute: from before the first row';
    $sth->finish;
    undef $sth;
    ok !eval { $dbh->prepare( "DELETE FROM $t", { fb_scrollable => 1 } ); 1 }, 'only a SELECT is scrollable';
}

my $plain = $dbh->prepare("SELECT ID FROM $t");
$plain->execute;
{
    local $plain->{RaiseError} = 0;
    ok !$plain->func( 'first', 'fb_scroll' ), 'fb_scroll needs fb_scrollable';
}
like $plain->errstr, qr/not prepared with fb_scrollable/, 'the message';
$plain->finish;
undef $plain;

$dbh->do("DROP TABLE $t");
$dbh->disconnect;
done_testing;
