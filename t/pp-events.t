#!perl
#
#   DBD::FirebirdPP: events. fb_wait_event, and callbacks, which run in
#   Perl's own thread (by a signal), where the platform has them.
#   (t/rust-events.t runs it for DBD::FirebirdRust, which has the same.)
#

use strict;
use warnings;

use Test::More;
use DBI;

use lib 't', '.';

use TestFirebird;
my $T = TestFirebird->new;
our $DRIVER ||= 'FirebirdPP';

my ( $other, $error_str ) =
  $T->connect_to_database( { RaiseError => 1, PrintError => 0, AutoCommit => 1 } );
plan skip_all => "no connection: $error_str" if $error_str;

plan skip_all => "DBD::$DRIVER needs a server, not an embedded database"
  if $T->{tdsn} =~ /^dbi:FirebirdEmbedded:/i;
( my $dsn = $T->{tdsn} ) =~ s/^dbi:Firebird(?:FFI|PP|Cpp|Rust)?:/dbi:$DRIVER:/i
  or BAIL_OUT("unexpected DSN $T->{tdsn}");

sub connect_pp {
    return DBI->connect( $dsn, $T->{user}, $T->{pass},
        { RaiseError => 1, PrintError => 0, AutoCommit => 1 } );
}
my $dbh = connect_pp();

# (the test database is shared with other test files: names of our own)
my ( $one, $two ) = map { "pp_${$}_$_" } 'one', 'two';
sub post { $other->do("EXECUTE BLOCK AS BEGIN POST_EVENT '$_'; END") for @_ }

# Perl works on, without a system call that a signal could interrupt
sub busy_until {
    my ( $done, $seconds ) = @_;
    my $end = time + ( $seconds || 20 );
    my %h;
    while ( !$done->() && time < $end ) { $h{ $_ % 50 } = [ $_, "$_" ] for 1 .. 100 }
    return $done->();
}

# --- waiting -----------------------------------------------------------------
ok !eval { $dbh->func('fb_init_event'); 1 }, 'fb_init_event needs names';
like $@, qr/Names of the events/, '... message';
ok !eval { $dbh->func( ( map { "e$_" } 1 .. 16 ), 'fb_init_event' ); 1 }, 'at most 15';

my $evh = $dbh->func( $one, $two, 'fb_init_event' );
isa_ok $evh, "DBD::${DRIVER}::Event";
post( $one, $two, $one );
my %got;
while ( ( $got{$one} || 0 ) < 2 || ( $got{$two} || 0 ) < 1 ) {
    my $posted = $dbh->func( $evh, 'fb_wait_event' ) or last;
    $got{$_} += $posted->{$_} for keys %$posted;
}
is_deeply \%got, { $one => 2, $two => 1 }, 'fb_wait_event counts';
ok !eval { $dbh->func( $evh, 'fb_cancel_callback' ); 1 }, 'no callback to cancel';
like $@, qr/No callback found/, '... message';

if ( !"DBD::$DRIVER"->event_callbacks ) {
    ok !eval { $dbh->func( $evh, sub { 1 }, 'fb_register_callback' ); 1 },
      'callbacks are refused here';
    like $@, qr/no event callbacks.*use fb_wait_event/, '... message';
    undef $evh;
    ok $dbh->disconnect, 'disconnect';
    $other->disconnect;
    done_testing;
    exit;
}

# --- callbacks ---------------------------------------------------------------
my @warnings;
$SIG{__WARN__} = sub { push @warnings, @_ };

%got = ();
my $calls = 0;
my $count = sub {
    my ($posted) = @_;
    $calls++;
    $got{$_} += $posted->{$_} for keys %$posted;
    return 1;
};
my $own = 0;
$SIG{IO} = sub { $own++ };    # the program's own, for other sockets
ok $dbh->func( $evh, $count, 'fb_register_callback' ), 'fb_register_callback';
post( ($one) x 30, ($two) x 20 );
ok busy_until( sub { ( $got{$one} || 0 ) >= 30 && ( $got{$two} || 0 ) >= 20 } ), 'called in a busy program';
cmp_ok $own, '>', 0, "the program's own handler of SIGIO is called too";
is_deeply \%got, { $one => 30, $two => 20 }, 'every event counted once';
cmp_ok $calls, '>=', 1, "in $calls calls";

# a statement of the same connection, while events come
%got = ();
for my $i ( 1 .. 50 ) {
    post($one);
    my ($n) = $dbh->selectrow_array("SELECT $i FROM RDB\$DATABASE");
    $n == $i or fail("statement $i"), last;
}
ok busy_until( sub { ( $got{$one} || 0 ) >= 50 } ), 'events between statements';
is $got{$one}, 50, 'none lost, none twice';

# a forked child that ends leaves the events alone
SKIP: {
    $other->{AutoInactiveDestroy} = $dbh->{AutoInactiveDestroy} = 1;
    my $pid = fork;
    skip 'no fork', 3 unless defined $pid;
    if ( !$pid ) {
        Test::More->builder->no_ending(1);
        exit 0;
    }
    waitpid $pid, 0;
    is $?, 0, 'a child ends';
    %got = ();
    $calls = 0;
    busy_until( sub { $calls }, 1 );
    is $calls, 0, '... which is not an event';
    post($two);
    ok busy_until( sub { $got{$two} } ), '... and events still come';
}

# one callback replaces the other; cancel
my $second = 0;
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

# returning false ends it; a late registration gets what was posted meanwhile
%got = ();
my $once = 0;
ok $dbh->func( $evh, sub { $once++; 0 }, 'fb_register_callback' ), 'a callback that returns false';
ok busy_until( sub { $once } ), 'called for the event posted before';
post($one);
busy_until( sub { $once > 1 }, 1 );
is $once, 1, 'called once';
ok $dbh->func( $evh, 'fb_cancel_callback' ), 'cancel it';

# errors in a callback
my $in_callback;
ok $dbh->func( $evh,
    sub { eval { $dbh->func( $evh, 'fb_cancel_callback' ) }; $in_callback = $@; die "oops\n" },
    'fb_register_callback' ), 'a callback that dies';
post($one);
ok busy_until( sub { @warnings } ), 'warns';
like $in_callback, qr/inside a callback/, 'fb_cancel_callback inside a callback';
is scalar @warnings, 1, 'one warning';
like $warnings[0], qr/callback died: oops/, '... message';
@warnings = ();

# a signal that comes as the reading of events ends, after its last look
# (here: at the end of fb_register_callback) is not lost
{
    my $n = 0;
    my $ev = $dbh->func( $one, 'fb_init_event' );
    my $alive = \&DBD::FirebirdPP::Wire::Events::alive;
    my $late = 1;
    no warnings 'redefine';
    local *DBD::FirebirdPP::Wire::Events::alive = sub {
        if ($late) {
            $late = 0;
            post($one);
            busy_until( sub { $n }, 1 );
        }
        return $alive->(@_);
    };
    $dbh->func( $ev, sub { $n++; 1 }, 'fb_register_callback' );
    ok busy_until( sub { $n }, 5 ), 'an event at the end of fb_register_callback';
    $dbh->func( $ev, 'fb_cancel_callback' );
}

# --- many ends of a handle ------------------------------------------------------
# while events come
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
    pass 'handles that end while events come';

    # a statement of the same connection: the callback registers again
    # after it
    %got = ();
    my $ev = $dbh->func( $one, 'fb_init_event' );
    $dbh->func( $ev, $count, 'fb_register_callback' );
    my $big = $dbh->prepare(
        'SELECT a.RDB$RELATION_NAME FROM RDB$RELATIONS a CROSS JOIN RDB$RELATIONS b');
    for ( 1 .. 3 ) {
        post( ($one) x 5 );
        $big->execute;
        1 while $big->fetch;
    }
    ok busy_until( sub { ( $got{$one} || 0 ) >= 15 } ), 'events during long statements';
    is $got{$one}, 15, '... each once';
    my ($row) = $dbh->selectrow_array('SELECT 1 FROM RDB$DATABASE');
    is $row, 1, '... and the connection works';
    $dbh->func( $ev, 'fb_cancel_callback' );

    # without events: the registrations are used again
    my $fds = sub { opendir my $d, '/proc/self/fd' or return; scalar( () = readdir $d ) };
    my $before = $fds->();
    for ( 1 .. 300 ) {
        my $ev = $dbh->func( $two, 'fb_init_event' );
        $dbh->func( $ev, $count, 'fb_register_callback' );
    }
  SKIP: {
        skip 'no /proc/self/fd', 1 unless defined $before;
        cmp_ok $fds->() - $before, '<=', 4, 'handles without events leave no files open';
    }
    my ( $n1, $n2 ) = ( 0, 0 );
    my ( $ev1, $ev2 ) = map { $dbh->func( $two, 'fb_init_event' ) } 1, 2;
    $dbh->func( $ev1, sub { $n1 += $_[0]{$two}; 1 }, 'fb_register_callback' );
    $dbh->func( $ev2, sub { $n2 += $_[0]{$two}; 1 }, 'fb_register_callback' );
    post($two);
    ok busy_until( sub { $n1 && $n2 } ), 'a registration used again calls the new callback';
    post($two);
    ok busy_until( sub { $n1 > 1 && $n2 > 1 } ), '... again';
    is "$n1 $n2", '2 2', '... once for each event';
    $dbh->func( $_, 'fb_cancel_callback' ) for $ev1, $ev2;
}

# --- the end of the handle, and of the connection ------------------------------
# (an event posted before may still call it until then)
$dbh->func( $evh, $count, 'fb_register_callback' );
undef $evh;
$calls = 0;
post($one);
busy_until( sub { $calls }, 1 );
is $calls, 0, 'no callback once the event handle is gone';

my $dbh2 = connect_pp();
my $ev2 = $dbh2->func( $one, 'fb_init_event' );
$dbh2->func( $ev2, $count, 'fb_register_callback' );
ok !eval { $dbh->func( $ev2, 'fb_wait_event' ); 1 }, 'the handle of another connection';
ok $dbh2->disconnect, 'disconnect with a callback registered';
$calls = 0;
post($one);
busy_until( sub { $calls }, 1 );
is $calls, 0, 'no callback after that';
undef $ev2;

is_deeply \@warnings, [], 'no warnings';
ok $dbh->disconnect, 'disconnect';

# left registered when the program ends
my $dbh3 = connect_pp();
our $ev3 = $dbh3->func( $one, 'fb_init_event' );
ok $dbh3->func( $ev3, $count, 'fb_register_callback' ), 'one is left when the program ends';
$other->disconnect;
done_testing;
