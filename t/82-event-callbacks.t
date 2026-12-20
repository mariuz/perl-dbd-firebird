#!perl
#
#   Event callbacks of the XS driver: they run in the thread of the program,
#   between two operations of Perl. (t/ffi-events.t has those of
#   DBD::FirebirdFFI.)
#

use strict;
use warnings;

use Config;
use Test::More;
use DBI;

use lib 't', '.';

use TestFirebird;
my $T = TestFirebird->new;
$T->needs('events');
plan skip_all => 'a test of the XS driver' if $T->{tdsn} !~ /^dbi:Firebird(?:Embedded)?:/;

my @attr = ( { RaiseError => 1, PrintError => 0, AutoCommit => 1 } );
my ( $dbh, $error_str ) = $T->connect_to_database(@attr);
BAIL_OUT("Unknown: $error_str!") if $error_str;
my ($other) = $T->connect_to_database(@attr);

# (the test database is shared with other test files: names of our own)
my ( $one, $two ) = map { "xs_${$}_$_" } 'one', 'two';
sub post { $other->do("EXECUTE BLOCK AS BEGIN POST_EVENT '$_'; END") for @_ }

# Perl works on, without a system call that a signal could interrupt
sub busy_until {
    my ( $done, $seconds ) = @_;
    my $end = time + ( $seconds || 20 );
    my %h;
    while ( !$done->() && time < $end ) { $h{ $_ % 50 } = [ $_, "$_" ] for 1 .. 100 }
    return $done->();
}

my @warnings;
$SIG{__WARN__} = sub { push @warnings, @_ };

# --- calls -------------------------------------------------------------------
my ( %got, $calls );
$calls = 0;
my $count = sub {
    my ($posted) = @_;
    $calls++;
    $got{$_} += $posted->{$_} for keys %$posted;
    return 1;
};
my $evh = $dbh->func( $one, $two, 'fb_init_event' );
isa_ok $evh, ref $evh, 'event handle';
ok $dbh->func( $evh, $count, 'fb_register_callback' ), 'fb_register_callback';
post( ($one) x 30, ($two) x 20 );
ok busy_until( sub { ( $got{$one} || 0 ) >= 30 && ( $got{$two} || 0 ) >= 20 } ),
  'called in a busy program';
is_deeply \%got, { $one => 30, $two => 20 }, 'every event counted once';

%got = ();
for my $i ( 1 .. 50 ) {
    post($one);
    my ($n) = $dbh->selectrow_array("SELECT $i FROM RDB\$DATABASE");
    $n == $i or fail("statement $i"), last;
}
ok busy_until( sub { ( $got{$one} || 0 ) >= 50 } ), 'events between statements';
is $got{$one}, 50, 'none lost, none twice';

# the callback does not wait for the end of a sleep
{
    my $at;
    $dbh->func( $evh, sub { $at ||= time; 1 }, 'fb_register_callback' );
    my $took;
    for ( 1 .. 3 ) {    # (an event just before the sleep begins does not end it)
        undef $at;
        my $start = time;
        post($one);
        sleep 8 unless $at;
        busy_until( sub { $at } );
        $took = $at ? $at - $start : 99;
        last if $took < 6;
    }
    cmp_ok $took, '<', 6, 'called while the program sleeps';
}

# what a callback must leave alone
{
    my $done;
    $dbh->func( $evh, sub { $done = 1; $! = 1; eval { die "inner\n" }; 1 }, 'fb_register_callback' );
    eval { die "outer\n" };
    $! = 2;
    post($one);
    my $error = $@;
    ok busy_until( sub { $done } ), 'a callback with an eval';
    is $error, "outer\n", '$@ is kept';
}

# signals of the program still work
SKIP: {
    skip 'no signals', 1 if $^O eq 'MSWin32';
    my ( $usr, $n ) = ( 0, 0 );
    local $SIG{USR1} = sub { $usr++ };
    $dbh->func( $evh, sub { $n++; 1 }, 'fb_register_callback' );
    for ( 1 .. 20 ) { post($one); kill USR1 => $$ }
    ok busy_until( sub { $usr >= 20 && $n } ), 'other signals';
}

# one callback replaces the other; cancel
my $second = 0;
ok $dbh->func( $evh, $count, 'fb_register_callback' ), 'a callback';
ok $dbh->func( $evh, sub { $second++; 1 }, 'fb_register_callback' ), 'another callback';
$calls = 0;
post($one);
ok busy_until( sub { $second } ), 'is called';
is $calls, 0, 'the first one is not';
ok $dbh->func( $evh, 'fb_cancel_callback' ), 'fb_cancel_callback';
$second = 0;
post($one);
busy_until( sub { $second }, 1 );
is $second, 0, 'not called after that';
ok !eval { $dbh->func( $evh, 'fb_cancel_callback' ); 1 }, 'no callback to cancel';
like $@, qr/No callback found/, '... message';

# returning false ends it; a late registration gets what was posted meanwhile
my $once = 0;
ok $dbh->func( $evh, sub { $once++; 0 }, 'fb_register_callback' ), 'a callback that returns false';
ok busy_until( sub { $once } ), 'called for the event posted before';
post($one);
busy_until( sub { $once > 1 }, 1 );
is $once, 1, 'called once';
ok $dbh->func( $evh, 'fb_cancel_callback' ), 'cancel it';

# errors in a callback
my $in_callback;
is_deeply \@warnings, [], 'no warnings so far';
$dbh->func( $evh,
    sub { eval { $dbh->func( $evh, 'fb_cancel_callback' ) }; $in_callback = $@; die "oops\n" },
    'fb_register_callback' );
post($one);
ok busy_until( sub { @warnings } ), 'a callback that dies: warns';
like $in_callback, qr/inside a callback/, 'fb_cancel_callback inside a callback';
is scalar @warnings, 1, 'one warning';
like $warnings[0], qr/callback died: oops/, '... message';
@warnings = ();

# the callback ends the handle, or the connection
{
    my $n = 0;
    my $ev = $dbh->func( $one, 'fb_init_event' );
    $dbh->func( $ev, sub { $n++; undef $ev; 1 }, 'fb_register_callback' );
    post($one);
    ok busy_until( sub { $n } ), 'a callback that drops its event handle';
    my ($d) = $T->connect_to_database(@attr);
    $ev = $d->func( $one, 'fb_init_event' );
    $d->func( $ev, sub { $n++; $d->disconnect; 1 }, 'fb_register_callback' );
    $n = 0;
    post($one);
    ok busy_until( sub { $n } ), '... that disconnects';
    post($one);
    busy_until( sub { $n > 1 }, 1 );
    is $n, 1, '... and is not called again';
}

# --- many ends of a handle and of a connection, while events come ---------------
{
    my $n = 0;
    for my $round ( 1 .. 1500 ) {
        my $ev = $dbh->func( $one, $two, 'fb_init_event' );
        $dbh->func( $ev, sub { $n++; 1 }, 'fb_register_callback' );
        post($one);
        my $x = 0;
        $x += $_ for 1 .. $round % 50 * 40;
        undef $ev;
        post($one);
    }
    pass "handles that end while events come ($n calls)";

    for my $round ( 1 .. 30 ) {
        my ($d) = $T->connect_to_database(@attr);
        my $ev = $d->func( $one, 'fb_init_event' );
        $d->func( $ev, sub { $n++; 1 }, 'fb_register_callback' );
        post($one);
        if   ( $round % 2 ) { $d->disconnect }
        else                { undef $d }    # before the event handle
        post($one);
    }
    pass 'connections that end while events come';

    # without events: the registrations are used again
    $dbh->func( $dbh->func( $two, 'fb_init_event' ), $count, 'fb_register_callback' ) for 1 .. 300;
    my ( $n1, $n2 ) = ( 0, 0 );
    my ( $ev1, $ev2 ) = map { $dbh->func( $two, 'fb_init_event' ) } 1, 2;
    $dbh->func( $ev1, sub { $n1 += $_[0]{$two}; 1 }, 'fb_register_callback' );
    $dbh->func( $ev2, sub { $n2 += $_[0]{$two}; 1 }, 'fb_register_callback' );
    post($two);
    ok busy_until( sub { $n1 && $n2 } ), 'a registration used again calls the new callback';
    post($two);
    ok busy_until( sub { $n1 > 1 && $n2 > 1 } ), '... again';
    is "$n1 $n2", '2 2', '... once for each event';
}

# --- a new thread ---------------------------------------------------------------
SKIP: {
    skip 'no threads', 3 unless $Config{useithreads} && eval { require threads; 1 };
    my $n = 0;
    $dbh->func( $evh, sub { $n++; 1 }, 'fb_register_callback' );
    my ($copy) = threads->create(
        { context => 'list' },
        sub {
            my ($d) = $T->connect_to_database(@attr);
            eval { $d->func( $evh, sub { 1 }, 'fb_register_callback' ) };
            my $error = $@;
            my ( $m, $ev ) = ( 0, $d->func( $one, 'fb_init_event' ) );
            $d->func( $ev, sub { $m++; 1 }, 'fb_register_callback' );
            $d->do("EXECUTE BLOCK AS BEGIN POST_EVENT '$one'; END");
            busy_until( sub { $m } );
            undef $ev;
            $d->disconnect;
            return [ $error, $m ];
        }
    )->join;
    like $copy->[0], qr/another thread/, 'the event handle of another thread';
    ok $copy->[1], 'a callback in a thread';
    ok busy_until( sub { $n } ), 'and that of the first thread';
}

# --- the end --------------------------------------------------------------------
ok !eval { $dbh->func( 'nothing', sub { 1 }, 'fb_register_callback' ); 1 }, 'not an event handle';
{
    my $ev = $other->func( $one, 'fb_init_event' );
    ok !eval { $dbh->func( $ev, sub { 1 }, 'fb_register_callback' ); 1 },
      'the handle of another connection';
    like $@, qr/not of this connection/, '... message';
}
$dbh->func( $evh, $count, 'fb_register_callback' );
ok $dbh->disconnect, 'disconnect with a callback registered';
$calls = 0;
post($one);
busy_until( sub { $calls }, 1 );
is $calls, 0, 'no callback after that';
undef $dbh;
undef $evh;
is_deeply \@warnings, [], 'no warnings';

# left registered when the program ends
our ($last) = $T->connect_to_database(@attr);
our $ev = $last->func( $one, 'fb_init_event' );
ok $last->func( $ev, $count, 'fb_register_callback' ), 'one is left when the program ends';
post($one);
$other->disconnect;
done_testing;
