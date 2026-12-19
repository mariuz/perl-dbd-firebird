#!perl
#
#   Statement timeouts: $sth->{fb_timeout}, the prepare attribute, the
#   $dbh->{fb_timeout} default and do(). Firebird 4.0+ (client and server).
#

use strict;
use warnings;

use Test::More;
use Test::Exception;
use DBI;

use lib 't', '.';

use TestFirebird;
my $T = TestFirebird->new;

my ( $dbh, $error_str ) = $T->connect_to_database( { RaiseError => 1, PrintError => 0 } );

if ($error_str) {
    BAIL_OUT("Unknown: $error_str!");
}

unless ( $dbh->isa('DBI::db') ) {
    plan skip_all => 'Connection to database failed, cannot continue testing';
}

my ($engine) = $dbh->selectrow_array(
    q{SELECT RDB$GET_CONTEXT('SYSTEM', 'ENGINE_VERSION') FROM RDB$DATABASE});
my ($major) = ( defined $engine ? $engine : '' ) =~ /^(\d+)\./;
$major ||= 0;

# without a Firebird 4 client library only "no timeout" can be set
{
    my $probe = $dbh->prepare('SELECT 1 FROM RDB$DATABASE');
    unless ( eval { $probe->{fb_timeout} = 1000; 1 } ) {
        like( $@, qr/fb_timeout needs a (?:Firebird 4\.0 or later client library|server of Firebird 4\.0 or later)/,
            'old client: timeout refused' );
        lives_ok { $probe->{fb_timeout} = 0 } 'old client: 0 accepted';
        done_testing();
        exit;
    }
}

plan skip_all => 'statement timeouts need Firebird 4.0' if $major < 4;

# runs for many seconds
my $slow = <<'__SQL__';
EXECUTE BLOCK AS
  DECLARE i BIGINT = 0;
BEGIN
  WHILE (i < 1000000000) DO i = i + 1;
END
__SQL__

my $quick = 'SELECT 1 FROM RDB$DATABASE';

sub timed_out {
    my ( $code, $name ) = @_;
    my $t0 = time;
    my $ok = eval { $code->(); 1 };
    ok( !$ok, "$name: fails" );
    like( $@, qr/timeout/i, "$name: timeout error" );
    cmp_ok( time - $t0, '<', 30, "$name: stopped early" );
}

# --- $sth->{fb_timeout} --------------------------------------------------------
{
    my $sth = $dbh->prepare($slow);
    is( $sth->{fb_timeout}, undef, 'no timeout by default' );
    $sth->{fb_timeout} = 300;
    is( $sth->{fb_timeout}, 300, 'fb_timeout set on the statement' );
    is( $sth->{ib_timeout}, 300, 'ib_timeout reads it too' );
    timed_out( sub { $sth->execute }, 'statement timeout' );

    my $q = $dbh->prepare($quick);
    $q->{fb_timeout} = 10_000;
    $q->execute;
    is( ( $q->fetchrow_array )[0], 1, 'quick statement within its timeout' );
    $q->finish;
}

# --- prepare attribute ---------------------------------------------------------
{
    my $sth = $dbh->prepare( $slow, { fb_timeout => 300 } );
    is( $sth->{fb_timeout}, 300, 'fb_timeout prepare attribute' );
    timed_out( sub { $sth->execute }, 'prepare attribute' );

    my $ib = $dbh->prepare( $quick, { ib_timeout => 250 } );
    is( $ib->{fb_timeout}, 250, 'ib_timeout prepare attribute' );
}

# --- $dbh->{fb_timeout}: default for new statements --------------------------
{
    $dbh->{fb_timeout} = 300;
    is( $dbh->{fb_timeout}, 300, 'database handle default' );
    is( $dbh->{ib_timeout}, 300, 'ib_timeout on the database handle' );

    my $sth = $dbh->prepare($slow);
    is( $sth->{fb_timeout}, 300, 'new statement takes the default' );
    timed_out( sub { $sth->execute }, 'default timeout' );
    timed_out( sub { $dbh->do($slow) }, 'do() with the default timeout' );

    my $own = $dbh->prepare( $quick, { fb_timeout => 5000 } );
    is( $own->{fb_timeout}, 5000, 'prepare attribute overrides the default' );

    $dbh->{fb_timeout} = undef;
    is( $dbh->{fb_timeout}, 0, 'default cleared' );
}

# --- do() with an attribute ---------------------------------------------------
timed_out( sub { $dbh->do( $slow, { fb_timeout => 300 } ) }, 'do() with fb_timeout' );

# --- connect attribute ---------------------------------------------------------
{
    my $h = DBI->connect( $T->{tdsn}, $T->{user}, $T->{pass},
        { RaiseError => 1, PrintError => 0, fb_timeout => 300 } );
    is( $h->{fb_timeout}, 300, 'fb_timeout as a connect attribute' );
    timed_out( sub { $h->do($slow) }, 'connect attribute' );
    is( $h->selectrow_array($quick), 1, 'connection usable after a timeout' );
    $h->disconnect;
}

# --- bad value -------------------------------------------------------------------
throws_ok { $dbh->{fb_timeout} = -1 } qr/must not be negative/, 'negative timeout';

is( $dbh->selectrow_array($quick), 1, 'connection usable after the timeouts' );

done_testing();
