#!perl
#
#   Services API: repair and limbo transactions; fb_prepare_transaction
#

use strict;
use warnings;

use Test::More;
use DBI;
use Config;
use POSIX ();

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
$dbh->disconnect;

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

# a database of its own
$db .= '.repair.fdb';
my $path = ( $host ? "$host:" : '' ) . $db;
my %db = ( database => $db );
# left over from a run that died (perhaps with limbo transactions in it)
eval { connect_db()->func('fb_drop_database') };
$T->dbd->create_database( { db_path => $path, %login, character_set => 'UTF8' } );

sub connect_db
{
    return DBI->connect( "dbi:$driver:db=$path;ib_charset=UTF8", $T->{user}, $T->{pass},
        { RaiseError => 1, PrintError => 0, @_ } );
}

sub fails
{
    my ( $code, $re, $name ) = @_;
    my $ok = eval { $code->(); 1 };
    my $error = $@;
    ok !$ok, "$name: fails";
    like $error, $re, "$name: message";
}

sub ids
{
    my $h = connect_db();
    my $ids = join ',', map { $_->[0] } @{ $h->selectall_arrayref('SELECT ID FROM T ORDER BY ID') };
    $h->disconnect;
    return $ids;
}

{
    my $h = connect_db();
    $h->do('CREATE TABLE T (ID INTEGER NOT NULL PRIMARY KEY)');
    $h->do("INSERT INTO T VALUES ($_)") for 1 .. 3;
    $h->disconnect;
}

# -- repair: not while somebody else is connected
{
    my $h = connect_db();
    fails( sub { $svc->repair( { %db, validate => 1 } ) }, qr/cannot validate/, 'repair while connected' );
    $h->disconnect;
}

# -- repair: a healthy database has nothing to report
for my $p ( { validate => 1 }, { validate => 1, full => 1 }, { validate => 1, no_update => 1 },
    { validate => 1, ignore_checksums => 1 }, { mend => 1 } )
{
    my $what = join ', ', sort keys %$p;
    my $report = $svc->repair( { %db, %$p } );
    is $report, '', "repair: $what";
}
is ids(), '1,2,3', 'the data is still there';

# -- fb_prepare_transaction
{
    my $h = connect_db();
    ok !eval { $h->func('fb_prepare_transaction') }, 'prepare with AutoCommit on fails';
    like $@, qr/AutoCommit is on/, '... message';

    $h->{AutoCommit} = 0;
    $h->do('INSERT INTO T VALUES (4)');
    ok $h->func('fb_prepare_transaction'), 'prepare';
    ok $h->commit, '... then commit';
    is_deeply [ $svc->limbo( {%db} ) ], [], 'a committed prepared transaction is not in limbo';

    $h->do('INSERT INTO T VALUES (5)');
    ok $h->func('fb_prepare_transaction'), 'prepare';
    ok $h->rollback, '... then roll back';
    $h->disconnect;
}
is ids(), '1,2,3,4', 'the second one was rolled back';

# -- limbo transactions: a prepared transaction whose connection goes away
is_deeply [ $svc->limbo( {%db} ) ], [], 'no limbo transactions';

SKIP: {
    skip 'needs fork', 12 if !$Config{d_fork} || $^O eq 'MSWin32';

    # insert a row, prepare and die without detaching: returns the
    # limbo transaction
    my $make = sub {
        my ($id) = @_;
        my $pid = fork;
        die "fork: $!" unless defined $pid;
        if ( !$pid ) {
            # the handle must live until _exit: its DESTROY rolls back
            my $h;
            my $code = eval {
                $h = connect_db( AutoCommit => 0 );
                $h->do("INSERT INTO T VALUES ($id)");
                $h->func('fb_prepare_transaction');
            } ? 0 : 1;
            POSIX::_exit($code);
        }
        waitpid $pid, 0;
        is $?, 0, "transaction inserting $id prepared";
        my @limbo = $svc->limbo( {%db} );
        return $limbo[0];
    };

    my $t = $make->(6);
    ok $t && $t->{id} > 0, 'limbo lists it';
    is $t->{multi_database}, 0, '... as a transaction of one database';
    ok $svc->commit_limbo( { %db, id => $t->{id} } ), 'commit_limbo';
    is_deeply [ $svc->limbo( {%db} ) ], [], '... and it is gone';
    is ids(), '1,2,3,4,6', '... its row is there';

    $t = $make->(7);
    ok $svc->rollback_limbo( { %db, id => $t->{id} } ), 'rollback_limbo';
    is ids(), '1,2,3,4,6', '... its row is not';

    # automatic recovery needs the description of a multi-database transaction
    $t = $make->(8);
    ok !eval { $svc->recover_limbo( { %db, id => $t->{id} } ) }, 'recover_limbo without a description fails';
    ok $svc->rollback_limbo( { %db, id => $t->{id} } ), '... rollback_limbo then';
}

fails( sub { $svc->commit_limbo( { %db, id => 999_999 } ) }, qr/reconnect/, 'commit_limbo of no such transaction' );

# -- the reply for a transaction of two databases, as gfix -list gets it
{
    my $reply = pack( 'C V', 20, 77 )                              # multi_tra_id
      . pack( 'C v a*', 26, 4, 'host' )                             # host_site
      . pack( 'C V', 18, 77 ) . pack( 'C C', 21, 22 )               # tra_id, limbo
      . pack( 'C v a*', 27, 6, 'remote' ) . pack( 'C v a*', 28, 6, '/a.fdb' )
      . pack( 'C v a*', 26, 4, 'host' )
      . pack( 'C V', 18, 12 ) . pack( 'C C', 21, 23 )               # committed
      . pack( 'C v a*', 28, 6, '/b.fdb' )
      . pack( 'C C', 29, 30 )                                       # advise commit
      . pack( 'C V', 19, 80 )                                       # single_tra_id
      . pack( 'C', 47 ) . pack( 'V V', 5, 1 );                      # single, 64 bit
    is_deeply [ DBD::Firebird::Service::_parse_limbo($reply) ], [
        {   id             => 77,
            multi_database => 1,
            advise         => 'commit',
            databases      => [
                { host_site => 'host', id => 77, state => 'limbo', remote_site => 'remote', path => '/a.fdb' },
                { host_site => 'host', id => 12, state => 'commit', path => '/b.fdb' },
            ],
        },
        { id => 80,         multi_database => 0 },
        { id => 4294967301, multi_database => 0 },
    ], 'a reply with all items';
}

# -- wrong parameters
fails( sub { $svc->$_( {} ) }, qr/^$_: 'database' is required at \Q$0\E/, "$_ without a database" )
  for qw(repair limbo commit_limbo rollback_limbo recover_limbo);
fails( sub { $svc->repair( {%db} ) }, qr/give at least one of validate, mend/, 'repair without an action' );
fails( sub { $svc->repair( { %db, sweep => 1 } ) }, qr/unknown parameter 'sweep'/, 'repair: sweep' );
fails( sub { $svc->commit_limbo( {%db} ) }, qr/'id' must be a transaction number/, 'commit_limbo without id' );
fails( sub { $svc->rollback_limbo( { %db, id => -1 } ) }, qr/'id' must be a transaction number/, 'negative id' );
fails( sub { $svc->limbo( { %db, id => 1 } ) }, qr/unknown parameter 'id'/, 'limbo: id' );

$svc->disconnect;
ok connect_db()->func('fb_drop_database'), 'database dropped';

done_testing;
