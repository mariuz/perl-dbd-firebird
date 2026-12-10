#!perl
#
#   $dbh->ping: true on a live connection, false (without an error, even
#   under RaiseError) on a connection that was disconnected or killed, and
#   it starts no transaction.
#

use strict;
use warnings;

use Test::More;
use DBI;

use lib 't', '.';

use TestFirebird;
my $T = TestFirebird->new;

my %attr = ( RaiseError => 1, PrintError => 0, AutoCommit => 1 );

my ( $dbh, $error_str ) = $T->connect_to_database( {%attr} );

if ($error_str) {
    BAIL_OUT("Unknown: $error_str!");
}

unless ( $dbh->isa('DBI::db') ) {
    plan skip_all => 'Connection to database failed, cannot continue testing';
}

sub connect_again {
    return DBI->connect( $T->{tdsn}, $T->{user}, $T->{pass}, {%attr} );
}

# --- live connection ------------------------------------------------------------
ok( $dbh->ping, 'ping on a live connection' );
ok( !$dbh->err, '... no error' );

{
    my $ok = 1;
    $dbh->ping or $ok = 0 for 1 .. 100;
    ok( $ok, '100 pings in a row' );
}

# --- no transaction -------------------------------------------------------------
{
    my $h   = connect_again();
    my $mon = connect_again();
    my ($id) = $h->selectrow_array('SELECT CURRENT_CONNECTION FROM RDB$DATABASE');

    my $count_tx = sub {
        my ($n) = $mon->selectrow_array(
            'SELECT COUNT(*) FROM MON$TRANSACTIONS WHERE MON$ATTACHMENT_ID = ?',
            undef, $id );
        return $n;
    };

    is( $count_tx->(), 0, 'no transaction before ping' );
    ok( $h->ping, 'ping' );
    is( $count_tx->(), 0, 'ping started no transaction' );

    # --- killed by the server ---------------------------------------------------
    $mon->do( 'DELETE FROM MON$ATTACHMENTS WHERE MON$ATTACHMENT_ID = ?', undef, $id );

    my $ret = eval { $h->ping };
    is( $@, '', 'ping on a killed connection does not die under RaiseError' );
    ok( !$ret, 'ping on a killed connection is false' );
    ok( !$h->err, '... without setting err' );
    ok( !$h->ping, 'and stays false' );

    $mon->disconnect;
}

# --- PrintError: no warning ------------------------------------------------------
{
    my $h   = DBI->connect( $T->{tdsn}, $T->{user}, $T->{pass},
        { RaiseError => 0, PrintError => 1, AutoCommit => 1 } );
    my $mon = connect_again();
    my ($id) = $h->selectrow_array('SELECT CURRENT_CONNECTION FROM RDB$DATABASE');
    $mon->do( 'DELETE FROM MON$ATTACHMENTS WHERE MON$ATTACHMENT_ID = ?', undef, $id );
    $mon->disconnect;

    my @warnings;
    local $SIG{__WARN__} = sub { push @warnings, @_ };
    ok( !$h->ping, 'killed connection, PrintError on: false' );
    is( scalar @warnings, 0, '... without a warning' );
}

# --- disconnected ---------------------------------------------------------------
{
    my $h = connect_again();
    $h->disconnect;
    ok( !$h->ping, 'ping after disconnect is false' );
}

ok( $dbh->ping, 'the first connection is still alive' );
$dbh->disconnect;

done_testing();
