#!perl
#
#   Cancelling a running statement: $sth->cancel and $dbh->func('fb_cancel'),
#   called from a signal handler. Firebird 2.5+ (client and server).
#

use strict;
use warnings;

use Test::More;
use DBI;

use lib 't', '.';

use TestFirebird;
my $T = TestFirebird->new;
$T->needs('cancel');

plan skip_all => 'needs SIGALRM and POSIX::sigaction'
    if $^O eq 'MSWin32' || !eval { require POSIX; POSIX::SigAction->can('new') };

my ( $dbh, $error_str ) = $T->connect_to_database( { RaiseError => 1, PrintError => 0 } );

if ($error_str) {
    BAIL_OUT("Unknown: $error_str!");
}

unless ( $dbh->isa('DBI::db') ) {
    plan skip_all => 'Connection to database failed, cannot continue testing';
}

plan skip_all => 'cancel needs a Firebird 2.5 or later client library'
    if $T->dbd->fb_api_ver < 25;

my $quick = 'SELECT 1 FROM RDB$DATABASE';

# runs for many seconds in execute
my $slow = <<'__SQL__';
EXECUTE BLOCK AS
  DECLARE i BIGINT = 0;
BEGIN
  WHILE (i < 1000000000) DO i = i + 1;
END
__SQL__

# executes at once, then runs for many seconds before the first row
my $slow_rows = <<'__SQL__';
EXECUTE BLOCK RETURNS (n BIGINT) AS
BEGIN
  n = 0;
  WHILE (n < 1000000000) DO n = n + 1;
  SUSPEND;
END
__SQL__

# Perl defers ordinary signal handlers until the running C call returns, so
# the handler has to be an unsafe one to run while Firebird is busy.
sub on_alarm {
    my ($code) = @_;
    my $action = POSIX::SigAction->new($code);
    $action->safe(0);
    POSIX::sigaction( POSIX::SIGALRM(), $action ) or die "sigaction: $!";
}

sub cancelled {
    my ( $code, $name ) = @_;
    my $t0 = time;
    alarm 1;
    my $ok = eval { $code->(); 1 };
    my $err = $@;
    alarm 0;
    ok( !$ok, "$name: fails" );
    like( $err, qr/cancel/i, "$name: cancelled error" );
    cmp_ok( time - $t0, '<', 30, "$name: stopped early" );
    is( $dbh->selectrow_array($quick), 1, "$name: connection still usable" );
}

# --- nothing running ----------------------------------------------------------
{
    my $sth = $dbh->prepare($quick);
    ok( !$sth->cancel, 'cancel with nothing running returns false' );
    ok( !$sth->err, '... without an error' );
    ok( !$dbh->func('fb_cancel'), 'fb_cancel with nothing running returns false' );
    is( $dbh->selectrow_array($quick), 1, 'next statement is not cancelled' );
}

# --- $sth->cancel during execute ---------------------------------------------
{
    my $sth = $dbh->prepare($slow);
    my $cancel_ret;
    on_alarm( sub { $cancel_ret = $sth->cancel } );
    cancelled( sub { $sth->execute }, '$sth->cancel in execute' );
    ok( $cancel_ret, 'cancel returned true' );

    # the statement can run again
    on_alarm( sub { $sth->cancel } );
    cancelled( sub { $sth->execute }, 'same statement again' );
}

# --- $sth->cancel during fetch -------------------------------------------------
{
    my $sth = $dbh->prepare($slow_rows);
    on_alarm( sub { $sth->cancel } );
    cancelled( sub { $sth->execute; $sth->fetchrow_array }, '$sth->cancel in fetch' );
    $sth->finish;
}

# --- $dbh->func('fb_cancel') during do() ----------------------------------------
{
    on_alarm( sub { $dbh->func('fb_cancel') } );
    cancelled( sub { $dbh->do($slow) }, 'fb_cancel in do()' );
}

# --- AutoCommit off: the transaction survives -----------------------------------
{
    $dbh->{AutoCommit} = 0;
    my $sth = $dbh->prepare($slow);
    on_alarm( sub { $sth->cancel } );
    cancelled( sub { $sth->execute }, 'cancel in a transaction' );
    ok( $dbh->commit, 'commit after a cancelled statement' );
    $dbh->{AutoCommit} = 1;
}

$SIG{ALRM} = 'DEFAULT';
$dbh->disconnect;

done_testing();
