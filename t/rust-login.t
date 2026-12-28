#!perl
#
#   DBD::FirebirdRust: the login at a server without wire encryption
#   (WireCrypt = Disabled), whose AuthServer goes on to another plugin. The
#   servers of the tests encrypt, so a script plays the server here: it sends
#   the packets of Firebird 5.0 and notes those of the driver.
#

use strict;
use warnings;

use Test::More;
use DBI;
use IO::Socket::INET;

plan skip_all => "DBD::FirebirdRust was not built: " . ( split /\n| \(/, $@ )[0]
  unless eval { require DBD::FirebirdRust; 1 };

use constant { CONNECT => 1, RESPONSE => 9, ATTACH => 19, SERVICE_ATTACH => 82, CONT_AUTH => 92, ACCEPT_DATA => 94 };
use constant LEGACY_HASH => 'QP3LMZ/MJh.';    # of "masterkey"

my $bytes = sub { my ($s) = @_; return pack 'N/a* x![N]', $s };
my $error = sub {    # op_response with one code
    my ($code) = @_;
    return pack 'N N x8 N N N N', RESPONSE, 0, 0, 1, $code, 0;
};
my $accept = sub {    # names a plugin, without data
    my ($plugin) = @_;
    return pack( 'N4', ACCEPT_DATA, 0xffff800d, 1, 5 ) . $bytes->('') . $bytes->($plugin) . pack( 'N', 0 ) . $bytes->('');
};
my $cont_auth = sub {
    my ($plugin) = @_;
    return pack( 'N', CONT_AUTH ) . join '', map { $bytes->($_) } '', $plugin, 'Srp', '';
};
my ( $LOGIN, $UNAVAILABLE ) = ( 335544472, 335544375 );

# Runs $client->($port) at a server that answers one packet after the other
# with @replies; returns the packets of the client
my $serve = sub {
    my ( $client, @replies ) = @_;
    my $listen = IO::Socket::INET->new( Listen => 1, LocalAddr => '127.0.0.1', Proto => 'tcp' )
      or die "cannot listen: $!";
    pipe my $in, my $out or die "pipe: $!";
    my $pid = fork;
    die "fork: $!" unless defined $pid;
    if ( !$pid ) {
        close $in;
        alarm 30;
        my $s = $listen->accept;
        for my $reply (@replies) {
            sysread $s, my $packet, 65536 or last;
            syswrite $out, unpack( 'H*', $packet ) . "\n";

            # like the server: no op_cont_auth before the attach
            my $early = unpack( 'N', $packet ) == CONT_AUTH && $reply =~ /^\0\0\0\x5c/;
            syswrite $s, $early ? $error->($UNAVAILABLE) : $reply;
            last if $early;
        }
        require POSIX;
        POSIX::_exit(0);
    }
    close $out;
    $client->( $listen->sockport );
    my @packets = map { chomp; pack 'H*', $_ } <$in>;
    waitpid $pid, 0;
    return @packets;
};
my $ops = sub { return [ map { unpack 'N', $_ } @_ ] };

my $connect = sub {
    my ($port) = @_;
    my $dbh = DBI->connect( "dbi:FirebirdRust:db=/x.fdb;host=127.0.0.1;port=$port",
        'SOMEBODY', 'masterkey', { PrintError => 0, RaiseError => 0 } );
    ok !$dbh, 'the server ends it with the error of the login';
    is $DBI::err, -902, '... and the driver gives it' or diag $DBI::errstr;
};
my $service = sub {
    my ($port) = @_;
    ok !eval {
        DBD::FirebirdRust->service( { host => '127.0.0.1', port => $port, user => 'SOMEBODY', password => 'masterkey' } );
        1;
    }, 'the services manager ends it with the error of the login';
    like $@, qr/user name and password/, '... and the driver gives it';
};

for ( [ 'a database', $connect, ATTACH ], [ 'the services manager', $service, SERVICE_ATTACH ] ) {
    my ( $what, $client, $attach ) = @$_;

    # Srp256 does not know the user, nor does Srp
    my @p = $serve->( $client, $accept->('Srp'), $cont_auth->('Legacy_Auth'), $error->($LOGIN) );
    is_deeply $ops->(@p), [ CONNECT, $attach, CONT_AUTH ], "$what: the attach comes next, then the plugin's data"
      or next;
    like $p[1], qr/\x03Srp/, 'the attach names the plugin';
    like $p[2], qr/\Q${\LEGACY_HASH}\E/, 'Legacy_Auth gets its hash when the server asks for it';
    is scalar( grep { /masterkey/ } @p ), 0, 'the password itself is not sent';

    # Srp asks for the public key
    @p = $serve->( $client, $accept->('Srp'), $cont_auth->('Srp'), $error->($LOGIN) );
    is_deeply $ops->(@p), [ CONNECT, $attach, CONT_AUTH ], "$what: Srp";
    # (a random number of up to 128 bytes, in hex without leading zero bytes)
    my ( $key, $plugin ) = unpack 'x4 N/a* x![N] N/a*', $p[2];
    is $plugin, 'Srp', '... in the packet too';
    like $key, qr/^(?:[0-9a-f]{2}){100,128}\z/, 'Srp gets the public key';

    # Legacy_Auth at once
    @p = $serve->( $client, $accept->('Legacy_Auth'), $error->($LOGIN) );
    is_deeply $ops->(@p), [ CONNECT, $attach ], "$what: Legacy_Auth from the start";
    like $p[1], qr/\Q${\LEGACY_HASH}\E/, 'the hash is in the attach';
}

done_testing;
