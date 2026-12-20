#!perl
#
#   Services API: statistics, validation, sweep, shutdown and online
#

use strict;
use warnings;

use Test::More;
use DBI;

use lib 't', '.';

use TestFirebird;
my $T = TestFirebird->new;
$T->needs('the services API');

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

# a database of its own, as it is shut down
$db .= '.maintenance.fdb';
my $path = ( $host ? "$host:" : '' ) . $db;
$T->dbd->create_database( { db_path => $path, %login, character_set => 'UTF8' } );

sub connect_db
{
    return DBI->connect( "dbi:$driver:db=$path;ib_charset=UTF8", $T->{user}, $T->{pass},
        { RaiseError => 1, PrintError => 0 } );
}

sub fails
{
    my ( $code, $re, $name ) = @_;
    my $ok = eval { $code->(); 1 };
    my $error = $@;
    ok !$ok, "$name: fails";
    like $error, $re, "$name: message";
}

my $euro = "T\x{20ac}";
( my $euro_utf8 = $euro ) =~ s/\x{20ac}/\xe2\x82\xac/;
utf8::downgrade($euro_utf8);
my $rows = 200;
{
    my $h = connect_db();
    $h->do("CREATE TABLE T1 (ID INTEGER NOT NULL CONSTRAINT T1_PK PRIMARY KEY, N INTEGER)");
    $h->do("CREATE TABLE T2 (ID INTEGER NOT NULL CONSTRAINT T2_PK PRIMARY KEY, N INTEGER)");
    $h->do(qq{CREATE TABLE "$euro_utf8" (ID INTEGER)});
    $h->{AutoCommit} = 0;
    my $sth = $h->prepare('INSERT INTO T1 (ID, N) VALUES (?, 0)');
    $sth->execute($_) for 1 .. $rows;
    $h->commit;
    $h->disconnect;
}

# the tables a statistics report has a section on
sub tables_in
{
    return join ',', $_[0] =~ /^(?:"?PUBLIC"?\.)?"?(T\d)"? \(\d+\)$/mg;
}

# -- statistics
{
    my $report = $svc->statistics( { database => $db } );
    like $report, qr/Page size/, 'statistics: header';
    is tables_in($report), 'T1,T2', 'all user tables' or diag $report;
    like $report, qr/T1_PK/,                 'indexes';
    like $report, qr/\(\d+\)\n.*Data pages/s, 'data pages';
    like $report, qr/\Q$euro_utf8\E/,        'names in UTF-8';

    my @lines;
    $report = $svc->statistics(
        { database => $db, header_only => 1, verbose => sub { push @lines, $_[0] } } );
    like $report,   qr/Page size/, 'header_only: header';
    # (not qr/T1/: the report has the path, with a random directory name)
    is tables_in($report), '', 'header_only: no tables';
    unlike $report, qr/T1_PK|Data pages/, '... and no index';
    is $report, join( '', map {"$_\n"} @lines ), 'verbose gets the lines of the report';

    is tables_in( $svc->statistics( { database => $db, tables => 'T2' } ) ), 'T2', 'one table';
    is tables_in( $svc->statistics( { database => $db, tables => [ 'T1', 'T2' ] } ) ),
      'T1,T2', 'two tables';
    $report = $svc->statistics( { database => $db, tables => $euro } );
    like $report, qr/\Q$euro_utf8\E/, 'a name as a character string';
    is tables_in($report), '', 'and no other table';

    $report = $svc->statistics( { database => $db, tables => 'T1', data_pages => 1 } );
    unlike $report, qr/T1_PK/, 'data_pages: no index';
    $report = $svc->statistics( { database => $db, tables => 'T1', index_pages => 1 } );
    like $report,   qr/T1_PK/,      'index_pages: index';
    unlike $report, qr/Data pages/, 'index_pages: no data pages';
    $report = $svc->statistics( { database => $db, tables => 'T1', record_versions => 1 } );
    like $report, qr/total records: $rows\b/, 'record_versions';
    like $svc->statistics( { database => $db, system_tables => 1 } ), qr/RDB\$RELATIONS/,
      'system_tables';
    like $svc->statistics( { database => $db, encryption => 1 } ), qr/Data pages: total/,
      'encryption';

    fails( sub { $svc->statistics( { database => $db, tables => 'NOPE' } ) },
        qr/NOPE/, 'a missing table' );
    fails( sub { $svc->statistics( { database => "$db.missing" } ) }, qr/\S/, 'a missing database' );
}

# -- validation
{
    my $report = $svc->validate( { database => $db } );
    like $report,   qr/Validation finished/, 'validate';
    like $report,   qr/T1\b.* is ok/,        'T1 is ok';
    like $report,   qr/T2\b.* is ok/,        'T2 is ok';
    unlike $report, qr/ERRORS found/,        'no errors';

    $report = $svc->validate( { database => $db, include_tables => 'T1|T3' } );
    like $report,   qr/\bT1\b/, 'include_tables';
    unlike $report, qr/\bT2\b/, 'and no other table';
    $report = $svc->validate( { database => $db, exclude_tables => 'T1' } );
    unlike $report, qr/\bT1\b/, 'exclude_tables';
    like $report,   qr/\bT2\b/, 'and the other tables';
    $report = $svc->validate( { database => $db, exclude_indexes => 'T1%' } );
    unlike $report, qr/T1_PK/, 'exclude_indexes';
    like $report,   qr/T2_PK/, 'and the other indexes';
    $report = $svc->validate( { database => $db, include_indexes => 'T1%' } );
    like $report,   qr/T1_PK/, 'include_indexes';
    unlike $report, qr/T2_PK/, 'and no other index';

    # a table in use
    my $h = connect_db();
    $h->{AutoCommit} = 0;
    $h->do('UPDATE T1 SET N = 1 WHERE ID = 1');
    $report = $svc->validate( { database => $db, lock_timeout => 0 } );
    like $report, qr/T1\b.*ERRORS found/, 'a table that cannot be locked is in the report';
    like $report, qr/T2\b.* is ok/,       'the others are checked';
    $h->rollback;
    $h->disconnect;
}

# -- schemas
SKIP: {
    skip 'schemas need Firebird 6.0', 6 if $major < 6;
    my $h = connect_db();
    $h->do('CREATE SCHEMA S');
    $h->do('CREATE TABLE S.T9 (ID INTEGER)');
    $h->disconnect;
    my $report = $svc->statistics( { database => $db, schemas => 'S' } );
    like $report,   qr/\bT9\b/, 'statistics: schemas';
    unlike $report, qr/\bT1\b/, 'and no other schema';
    $report = $svc->validate( { database => $db, include_schemas => 'S' } );
    like $report,   qr/\bT9\b/, 'validate: include_schemas';
    unlike $report, qr/\bT1\b/, 'and no other schema';
    $report = $svc->validate( { database => $db, exclude_schemas => 'S' } );
    unlike $report, qr/\bT9\b/, 'validate: exclude_schemas';
    like $report,   qr/\bT1\b/, 'and the other schemas';
}

# -- sweep
{
    # an update leaves the old version of each row behind, until somebody
    # reads the rows again or sweeps the database
    my $versions = sub {
        my $r = $svc->statistics( { database => $db, tables => 'T1', record_versions => 1 } );
        return $r =~ /total versions: (\d+)/ ? $1 : "no versions in $r";
    };
    my $h = connect_db();
    $h->do('UPDATE T1 SET N = N + 1');
    $h->disconnect;
    cmp_ok $versions->(), '>', 0, 'old record versions';
    ok $svc->sweep( { database => $db } ), 'sweep';
    is $versions->(), 0, 'no old record versions left';

  SKIP: {
        skip 'parallel_workers needs Firebird 5.0', 1 if $major < 5;
        ok $svc->sweep( { database => $db, parallel_workers => 2 } ), 'parallel_workers';
    }
}

# -- shutdown and online
{
    my $mode = sub {
        my $h = connect_db();
        my ($m) = $h->selectrow_array('SELECT MON$SHUTDOWN_MODE FROM MON$DATABASE');
        $h->disconnect;
        return $m;
    };
    is $mode->(), 0, 'online';

    ok $svc->shutdown( { database => $db, attachments => 5 } ), 'shutdown, nobody connected';
    is $mode->(), 1, 'mode multi';
    ok $svc->shutdown( { database => $db, mode => 'single', transactions => 0 } ), 'mode single';
    is $mode->(), 2, 'is set';
    ok $svc->shutdown( { database => $db, mode => 'full', force => 0 } ), 'mode full';
    ok !eval { $mode->() }, 'nobody can connect';
    ok $svc->online( { database => $db, mode => 'multi' } ), 'back to multi';
    is $mode->(), 1, 'is set';
    ok $svc->online( { database => $db } ), 'online';
    is $mode->(), 0, 'is set';
    fails( sub { $svc->online( { database => $db } ) }, qr/\S/, 'online when it is online' );

    my $h = connect_db();
    fails( sub { $svc->shutdown( { database => $db, attachments => 1 } ) },
        qr/shutdown/, 'attachments, with somebody connected' );
    ok $h->ping, 'the connection is still there';
    is $mode->(), 0, 'and the database online';
    ok $svc->shutdown( { database => $db, force => 0 } ), 'force';
    ok !eval { $h->selectrow_array('SELECT 1 FROM RDB$DATABASE') }, 'closes the connection';
    eval { $h->disconnect };
    ok $svc->online( { database => $db } ), 'online again';
}

# -- wrong parameters
{
    my %db = ( database => $db );
    fails( sub { $svc->$_( {} ) }, qr/^$_: 'database' is required at \Q$0\E/, "$_ without a database" )
      for qw(statistics validate sweep shutdown online);
    fails( sub { $svc->sweep( { %db, verbose => sub { } } ) }, qr/unknown parameter 'verbose'/, 'sweep' );
    fails( sub { $svc->validate( { %db, lock_timeout => 'x' } ) }, qr/not a number/, 'lock_timeout' );
    fails( sub { $svc->statistics( { %db, verbose => 1 } ) }, qr/code reference/, 'verbose' );
    fails( sub { $svc->shutdown( {%db} ) }, qr/give one of/, 'shutdown without a way' );
    fails( sub { $svc->shutdown( { %db, force => 0, attachments => 1 } ) }, qr/give one of/, 'two ways' );
    fails( sub { $svc->shutdown( { %db, force => 'now' } ) }, qr/not a number/, 'force' );
    fails( sub { $svc->shutdown( { %db, force => 0, mode => 'normal' } ) },
        qr/one of multi, single, full/, 'shutdown mode' );
    fails( sub { $svc->online( { %db, mode => 'full' } ) },
        qr/one of normal, multi, single/, 'online mode' );
}

$svc->disconnect;
ok connect_db()->func('fb_drop_database'), 'database dropped';

done_testing;
