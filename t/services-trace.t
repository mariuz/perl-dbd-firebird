#!perl
#
#   Services API: trace sessions
#

use strict;
use warnings;

use Test::More;
use DBI;

use lib 't', '.';

use TestFirebird;
my $T = TestFirebird->new;
$T->needs_xs('the services API');

my ( $dbh, $error_str ) = $T->connect_to_database( { RaiseError => 1, PrintError => 0 } );

if ($error_str) {
    BAIL_OUT("Unknown: $error_str!");
}

unless ( $dbh->isa('DBI::db') ) {
    plan skip_all => 'Connection to database failed, cannot continue testing';
}

my $orig_ver = $dbh->func( version => 'fb_database_info' )->{version};
( my $ver = $orig_ver ) =~ s/.*\bFirebird\s*//;
my ($major) = $ver =~ /^(\d+)\./;
$major ||= 0;

my $db = $T->{path};
my ($host) = $T->{tdsn} =~ /\bhost=([^;]+)/;
$host = $1 if !$host && $db =~ s/^([^:]{2,}):(?=.)//;
plan skip_all => "the test database is an alias ($db)" unless $db =~ m{[/\\]};
plan skip_all => 'needs Firebird 3.0' if $major < 3;

( my $driver = $T->dbd ) =~ s/^DBD:://;
my %login = ( user => $T->{user}, password => $T->{pass} );

my $svc = eval { $T->dbd->service( { host => $host, %login } ) };
if ( !$svc ) {
    my $error = $@;
    # an embedded or local server may not offer services
    plan skip_all => "no services manager: $error" if !$host;
    die $error;
}


my $mark = "DBD_TRACE_$$";

# only the statements of this test, in whatever database
sub config { return <<"END" }
database
{
    enabled = true
    log_statement_finish = true
    time_threshold = 0
    include_filter = "%$mark%"
}
END

sub statement { $dbh->selectrow_array("SELECT '${mark}_$_[0]' FROM RDB\$DATABASE") }

sub fails
{
    my ( $code, $re, $name ) = @_;
    my $ok = eval { $code->(); 1 };
    my $error = $@;
    ok !$ok, "$name: fails";
    like $error, $re, "$name: message";
}

sub session { return grep { $_->{id} == $_[0] } $svc->trace_list }

# the server may need a moment to end a session
sub ended
{
    my ($id) = @_;
    for ( 1 .. 20 ) {
        return 1 if !session($id);
        select undef, undef, undef, 0.25;
    }
    return 0;
}

# -- a session, stopped from the callback
{
    my ( @lines, %ids, $id, $info, $paused, $resumed );
    ok $svc->trace( {
        config  => config(),
        name    => $mark,
        timeout => 60,
        line    => sub {
            ( my $line, $id ) = @_;
            push @lines, $line;
            $ids{$id} = 1;
            if ( @lines == 1 ) {
                ($info) = session($id);
                statement('ONE');
            }
            elsif ( $line =~ /${mark}_ONE/ ) {
                $svc->trace_suspend($id);
                ($paused) = session($id);
                statement('TWO');
                $svc->trace_resume($id);
                ($resumed) = session($id);
                statement('THREE');
            }
            elsif ( $line =~ /${mark}_THREE/ ) {
                $svc->trace_stop($id);
            }
        },
    } ), 'trace';
    my $text = join "\n", @lines;
    like $lines[0], qr/^Trace session ID $id started$/, 'first line';
    is_deeply [ keys %ids ], [$id], 'the callback gets the number of the session';
    like $text,   qr/EXECUTE_STATEMENT_FINISH/, 'events';
    like $text,   qr/${mark}_ONE/,   'a statement';
    unlike $text, qr/${mark}_TWO/,   'none while suspended';
    like $text,   qr/${mark}_THREE/, 'a statement after it was resumed';

    is $info->{name}, $mark, 'trace_list: name';
    is uc $info->{user}, uc $T->{user}, 'trace_list: user' if $host;
    like $info->{date},     qr/^\d{4}-\d\d-\d\d /, 'trace_list: date';
    like $info->{flags},    qr/active/,  'trace_list: flags';
    like $paused->{flags},  qr/suspend/, 'trace_suspend';
    like $resumed->{flags}, qr/active/,  'trace_resume';
    ok ended($id), 'the session is gone';

    fails( sub { $svc->$_($id) }, qr/^$_: Trace session ID $id not found at \Q$0\E/, "$_ after it ended" )
      for qw(trace_stop trace_suspend trace_resume);
}

# -- other ends
{
    my $id;
    my $start = time;
    ok $svc->trace( { config => config(), timeout => 2, line => sub { $id = $_[1] } } ), 'timeout';
    my $took = time - $start;
    cmp_ok $took, '>=', 2,  'not before';
    cmp_ok $took, '<',  20, "nor much later ($took s)";
    ok ended($id), 'the session is gone';

    fails( sub { $svc->trace( { config => config(), timeout => 60,
                line => sub { $id = $_[1]; die "stop\n" } } ) }, qr/^stop\n\z/, 'a callback that dies' );
    ok ended($id), 'the session is gone';

    # nothing is reported meanwhile
    SKIP: {
        skip 'alarm does not reach a waiting method on Windows', 3 if $^O eq 'MSWin32';
        local $SIG{ALRM} = sub { die "enough\n" };
        $start = time;
        fails( sub { $svc->trace( { config => config(), timeout => 60,
                    line => sub { $id = $_[1]; alarm 2 } } ) }, qr/^enough\n\z/, 'a signal handler that dies' );
        cmp_ok time - $start, '<', 20, 'at once';
    }
    ok ended($id), 'the session is gone';
}

# -- wrong parameters
{
    my $line = sub { };
    fails( sub { $svc->trace( { line => $line } ) }, qr/'config' is required/, 'no config' );
    fails( sub { $svc->trace( { config => config() } ) }, qr/'line' must be a code reference/, 'no callback' );
    fails( sub { $svc->trace( { config => config(), line => $line, timeout => 'x' } ) },
        qr/not a number/, 'timeout' );
    fails( sub { $svc->trace( { config => config(), line => $line, database => 'x' } ) },
        qr/unknown parameter 'database'/, 'unknown parameter' );
    fails( sub { $svc->trace_stop }, qr/Usage/, 'trace_stop without a number' );
    $svc->disconnect;
    fails( sub { $svc->trace( { config => config(), line => $line } ) }, qr/not connected/,
        'after disconnect' );
}

$dbh->disconnect;

done_testing;
