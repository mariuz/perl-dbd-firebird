#!perl
#
#   Services API: backup and restore, with files on the server and streamed
#   through this process
#

use strict;
use warnings;

use Test::More;
use DBI;
use File::Temp qw(tempfile);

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

( my $driver = $T->dbd ) =~ s/^DBD:://;
my %login = ( user => $T->{user}, password => $T->{pass} );

sub service { return $T->dbd->service( { host => $host, %login, @_ } ) }

my $table = find_new_table($dbh);
my $other = "${table}_O";
my $rows  = 3000;
$dbh->do("CREATE TABLE $table (ID INTEGER NOT NULL PRIMARY KEY, NAME VARCHAR(100))");
$dbh->do("CREATE TABLE $other (ID INTEGER)");
$dbh->do("INSERT INTO $other (ID) VALUES (1)");
{
    local $dbh->{AutoCommit} = 0;
    my $sth = $dbh->prepare("INSERT INTO $table (ID, NAME) VALUES (?, ?)");
    # varied text, so that the backup takes many replies
    my $seed = 7;
    for my $id ( 1 .. $rows ) {
        my $text = '';
        for ( 1 .. 90 ) {
            $seed = ( $seed * 1103 + 12345 ) % 65536;
            $text .= chr( 65 + int( $seed / 64 ) % 26 );
        }
        $sth->execute( $id, $text );
    }
    $dbh->commit;
}

my $svc = eval { service() };
if ( !$svc ) {
    my $error = $@;
    cleanup();
    # an embedded or local server may not offer services
    plan skip_all => "no services manager: $error" if !$host;
    die $error;
}

my $copy = "$db.restored.fdb";
my $fbk  = "$db.fbk";

sub restored
{
    my ($code) = @_;
    my $h = DBI->connect( "dbi:$driver:db=" . ( $host ? "$host:" : '' ) . $copy,
        $T->{user}, $T->{pass}, { RaiseError => 1, PrintError => 0 } );
    $code->($h) if $code;
    $h->func('fb_drop_database');
}

sub count { $_[0]->selectrow_array("SELECT COUNT(*) FROM $_[1]") }

like $svc->server_version, qr/Firebird/, 'server_version';

# -- files on the server
{
    my @lines;
    ok $svc->backup( { database => $db, file => $fbk, verbose => sub { push @lines, $_[0] } } ),
      'backup';
    ok scalar( grep( {/\Q$table\E/} @lines ) ), 'progress messages name the table'
      or diag join "\n", @lines;
    ok !grep( {/\n/} @lines ), 'lines without newlines';

    ok $svc->restore( { database => $copy, file => $fbk, page_size => 16384 } ),
      'restore, on the same connection';

    ok !eval { $svc->restore( { database => $copy, file => $fbk } ); 1 },
      'restore over an existing database fails';
    like $@, qr/\S/, 'with a message: ' . ( split /\n/, $@ )[0];
    unlike $@, qr/Service\.pm/, 'reported for the caller';

    @lines = ();
    ok $svc->restore( { database => $copy, file => $fbk, replace => 1,
            verbose => sub { push @lines, $_[0] } } ), 'replace => 1, after an error';
    ok scalar(@lines), 'progress messages of restore';
    restored( sub { is count( $_[0], $table ), $rows, 'all rows restored' } );
}

# -- streamed
{
    my ( $fh, $name ) = tempfile( UNLINK => 1 );
    ok $svc->backup( { database => $db, output => $fh } ), 'backup to a file handle';
    close $fh or die $!;
    cmp_ok -s $name, '>', 100_000, 'local backup file: ' . -s $name;

    open my $in, '<', $name or die $!;
    ok $svc->restore( { database => $copy, input => $in } ), 'restore from a file handle';
    close $in;
    restored( sub {
        my ($h) = @_;
        is count( $h, $table ), $rows, 'all rows restored';
        my $sql = "SELECT NAME FROM $table ORDER BY ID";
        is_deeply $h->selectcol_arrayref($sql), $dbh->selectcol_arrayref($sql), 'same data';
    } );

    open $in, '<', $name or die $!;
    my @lines;
    ok $svc->restore( { database => $copy, input => $in, verbose => sub { push @lines, $_[0] } } ),
      'restore from a file handle with messages';
    close $in;
    ok scalar( grep( {/\Q$table\E/} @lines ) ), 'progress messages';
    like $lines[-1], qr/finishing|adjusting/, 'up to the last one';
    restored();

    # errors come at the end, after all input was taken or while it is read
    open $in, '<', $name or die $!;
    service()->restore( { database => $copy, input => $in } );
    seek $in, 0, 0;
    ok !eval { service()->restore( { database => $copy, input => $in } ); 1 },
      'restore from a file handle over an existing database fails';
    like $@, qr/\Q$copy\E/, 'the message names it';
    close $in;
    restored();

    # cut short
    truncate $name, 50_000 or die $!;
    open $in, '<', $name or die $!;
    ok !eval { service()->restore( { database => $copy, input => $in } ); 1 },
      'an incomplete backup is an error: ' . ( split /\n/, $@ || '' )[0];
    close $in;
    eval { restored() };    # whatever is left of it
}

# -- options
{
    my $count = sub {
        my ($params) = @_;
        my $s = service();
        $s->backup( { database => $db, file => $fbk, %$params } );
        $s->restore( { database => $copy, file => $fbk } );
        my @n;
        restored( sub { @n = map { count( $_[0], $_ ) } $table, $other } );
        return \@n;
    };
    is_deeply $count->( { metadata_only => 1 } ), [ 0, 0 ], 'metadata_only';
  SKIP: {
        skip 'skip_data needs Firebird 3.0', 1 if $major < 3;
        is_deeply $count->( { skip_data => $other } ), [ $rows, 0 ], 'skip_data';
    }
  SKIP: {
        skip 'zip and include_data need Firebird 4.0', 1 if $major < 4;
        my $n = eval { $count->( { zip => 1, include_data => $other } ) };
        # e.g. the Firebird macOS package, which looks for libz.dylib.1.dylib
        skip 'the server cannot load zlib', 1
          if !$n && $@ =~ /Compe?ssion support library not loaded/;
        die $@ unless $n;
        is_deeply $n, [ 0, 1 ], 'zip and include_data';
    }
  SKIP: {
        skip 'parallel_workers needs Firebird 5.0', 1 if $major < 5;
        is_deeply $count->( { parallel_workers => 2 } ), [ $rows, 1 ], 'parallel_workers';
    }
    my $s = service();
    $s->backup( { database => $db, file => $fbk } );
    $s->restore( { database => $copy, file => $fbk, read_only => 1 } );
    $s->disconnect;
    my $h = DBI->connect( "dbi:$driver:db=" . ( $host ? "$host:" : '' ) . $copy,
        $T->{user}, $T->{pass}, { RaiseError => 1, PrintError => 0 } );
    ok !eval { $h->do("INSERT INTO $other (ID) VALUES (2)"); 1 }, 'read_only';
    $h->disconnect;
    service()->restore( { database => $copy, file => $fbk, replace => 1, read_only => 0 } );
    restored( sub {
        ok $_[0]->do("INSERT INTO $other (ID) VALUES (2)"), 'read_only => 0';
    } );
}

# -- errors
{
    ok !eval { service()->backup( { database => "$db.missing", file => $fbk } ); 1 },
      'backup of a missing database: ' . ( split /\n/, $@ || '' )[0];

    my $s = service();
    for my $case (
        [ 'unknown parameter', { database => $db, file => $fbk, fiel => 1 }, qr/unknown parameter 'fiel'/ ],
        [ 'no database', { file => $fbk }, qr/'database' is required/ ],
        [ 'no file',     { database => $db }, qr/either 'file' or 'output'/ ],
        [ 'file and output', { database => $db, file => $fbk, output => \*STDOUT }, qr/either 'file' or 'output'/ ],
        [ 'verbose', { database => $db, file => $fbk, verbose => 1 }, qr/code reference/ ],
        [ 'number', { database => $db, file => $fbk, parallel_workers => 'x' }, qr/not a number/ ],
      )
    {
        my ( $name, $params, $re ) = @$case;
        ok !eval { $s->backup($params); 1 }, "$name: fails";
        like $@, $re, "$name: message";
    }
    ok $s->server_version, 'a wrong parameter leaves the connection open';

    ok !eval { $s->backup( { database => $db, file => $fbk, verbose => sub { die "stop\n" } } ); 1 },
      'a callback that dies';
    is $@, "stop\n", 'its exception is passed on';
}

SKIP: {
    skip 'embedded: no authentication', 1 if !$host;
    ok !eval { service( password => 'wrong' ); 1 }, 'wrong password: ' . ( split /\n/, $@ || '' )[0];
}

ok $svc->disconnect, 'disconnect';
ok !eval { $svc->server_version; 1 }, 'not usable after disconnect';
like $@, qr/not connected/, 'and says so';

cleanup();
unlink $fbk;    # may belong to the server's user

done_testing;

sub cleanup
{
    $dbh->disconnect;
    ( $dbh, $error_str ) = $T->connect_to_database( { RaiseError => 1, PrintError => 0 } );
    $dbh->do("DROP TABLE $_") for $table, $other;
    $dbh->disconnect;
}
