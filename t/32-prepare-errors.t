#!/usr/bin/perl
# a prepare that fails, and then the end of the connection: the driver must
# drop the statement it had allocated (until 1.87 the Firebird 3 client
# library could write to freed memory at the disconnect)

use strict;
use warnings;

use Test::More;
use lib 't','.';

use TestFirebird;
my $T = TestFirebird->new;

my ( $dbh, $error_str ) = $T->connect_to_database( { RaiseError => 0, PrintError => 0 } );
plan skip_all => "no connection: $error_str" if $error_str || !$dbh;

my $table = find_new_table($dbh);
ok $dbh->do("CREATE TABLE $table (ID INTEGER)"), "CREATE TABLE $table";

my @bad = (
    [ 'SELECT * FROM NO_SUCH_TABLE_PE',                  'a table that is not there' ],
    [ "SELECT NO_SUCH_COLUMN FROM $table",               'a column that is not there' ],
    [ "SELECT ID FROM $table WHERE",                     'a syntax error' ],
    [ "INSERT INTO $table (ID) VALUES ('not a number')", 'a wrong value, at prepare or execute' ],
);
for my $round ( 1 .. 3 ) {
    for (@bad) {
        my ( $sql, $what ) = @$_;
        my $sth = $dbh->prepare($sql);
        if ($sth) {    # a value is checked at execute only
            ok !$sth->execute, "$what (round $round)";
        }
        else {
            ok $dbh->err, "$what (round $round)";
        }
    }
}

# the statements that failed are gone, and others work
for my $id ( 1 .. 3 ) {
    ok $dbh->do( "INSERT INTO $table (ID) VALUES (?)", undef, $id ), "INSERT $id";
}
is $dbh->selectrow_array("SELECT COUNT(*) FROM $table"), 3, 'the connection goes on';

ok $dbh->do("DROP TABLE $table"), "DROP TABLE $table";
ok $dbh->disconnect, 'disconnect after the failed prepares';

# again in a connection of its own, which ends right after them
my ($other) = $T->connect_to_database( { RaiseError => 0, PrintError => 0 } );
ok !$other->prepare( $_->[0] ), "only failed prepares: $_->[1]" for @bad[ 0 .. 2 ];
ok $other->disconnect, '... and disconnect';

done_testing;
