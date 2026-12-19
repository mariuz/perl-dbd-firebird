#
#   DBD::FirebirdPP::Auth - the login with SRP (secure remote password)
#
#   You may distribute under the terms of either the GNU General Public
#   License or the Artistic License, as specified in the Perl README file.
#

package DBD::FirebirdPP::Auth;

use 5.010;
use strict;
use warnings;

use Digest::SHA ();
use Math::BigInt ();

# the plugins: Firebird's Srp* differ in the hash of the proof only
my %PROOF = (
    Srp512 => \&Digest::SHA::sha512,
    Srp384 => \&Digest::SHA::sha384,
    Srp256 => \&Digest::SHA::sha256,
    Srp224 => \&Digest::SHA::sha224,
    Srp    => \&Digest::SHA::sha1,
);

# the preferred first, as the client library has them
our @PLUGINS = qw(Srp256 Srp);

# the group of Firebird: a safe prime of 1024 bits, the generator 2, and
# k = SHA1( N, g padded )
my $N_HEX = 'E67D2E994B2F900C3F41F08F5BB2627ED0D49EE1FE767A52EFCD565CD6E76881'
    . '2C3E1E9CE8F0A8BEA6CB13CD29DDEBF7A96D4A93B55D488DF099A15C89DCB064'
    . '0738EB2CBDD9A8F7BAB561AB1B0DC1C6CDABF303264A08D1BCA932D1F1EE428B'
    . '619D970F342ABA9A65793B8B2F041AE5364350C16F735F56ECBCA87BD57B29E7';
my $K_HEX = unpack 'H*', Digest::SHA::sha1( pack( 'H*', $N_HEX ) . "\0" x 127 . "\2" );

sub knows { return exists $PROOF{ $_[1] } }

# the name as the server has it: upper case unless it is quoted
sub account {
    my ( $class, $user ) = @_;
    if ( $user =~ /^"(.*)"\z/s ) {
        ( my $name = $1 ) =~ s/""/"/g;
        return $name;
    }
    utf8::decode( my $name = $user );
    $name = uc $name;
    utf8::encode($name);
    return $name;
}

# numbers: from bytes, and to the fewest bytes
sub _num   { return Math::BigInt->new( '0x' . unpack 'H*', $_[0] ) }
sub _bytes {
    ( my $hex = $_[0]->as_hex ) =~ s/^0x//;
    return pack 'H*', length($hex) % 2 ? "0$hex" : $hex;
}

# a program may have set these for its own numbers
sub _exact {
    my ($code) = @_;
    no warnings 'once';
    local $Math::BigInt::accuracy  = undef;
    local $Math::BigInt::precision = undef;
    local $Math::BigInt::upgrade   = undef;
    local $Math::BigInt::downgrade = undef;
    return $code->();
}

# $private (bytes) is for the tests
sub new {
    my ( $class, $user, $password, $private ) = @_;
    $private = _random(32) unless defined $private;
    my $self = bless { account => $class->account($user), password => $password }, $class;
    _exact( sub {
        $self->{N} = Math::BigInt->new("0x$N_HEX");
        $self->{a} = _num($private);
        $self->{A} = Math::BigInt->new(2)->bmodpow( $self->{a}, $self->{N} );
    } );
    return $self;
}

# the client's public key as it is sent
sub public { return uc unpack 'H*', _bytes( $_[0]{A} ) }

# the server's salt and public key: the proof to send. The session key, which
# is the key of the wire encryption, is then in $self->{key}.
sub proof {
    my ( $self, $plugin, $data ) = @_;
    my ( $salt, $server ) = eval { unpack 'v/a* v/a*', $data };
    die "invalid data of the server for $plugin\n"
        unless defined $server && length $salt && $server =~ /^[0-9A-Fa-f]{1,256}\z/;
    return _exact( sub { $self->_proof( $plugin, $salt, $server ) } );
}

sub _proof {
    my ( $self, $plugin, $salt, $server ) = @_;
    my ( $n, $g ) = ( $self->{N}, Math::BigInt->new(2) );
    my $sha1 = \&Digest::SHA::sha1;

    my $b = Math::BigInt->new("0x$server");
    die "invalid public key of the server\n" if $b->copy->bmod($n) < 2;
    my ( $a_bytes, $b_bytes ) = ( _bytes( $self->{A} ), _bytes($b) );
    my $u = _num( $sha1->( $a_bytes . $b_bytes ) );
    die "invalid public key of the server\n" if $u->is_zero;
    my $x = _num( $sha1->( $salt . $sha1->("$self->{account}:$self->{password}") ) );

    # S = ( B - k g^x ) ^ ( a + u x )
    my $kgx = $g->copy->bmodpow( $x, $n )->bmul( Math::BigInt->new("0x$K_HEX") );
    my $s   = $b->copy->bsub($kgx)->bmod($n)
        ->bmodpow( $u->copy->bmul($x)->badd( $self->{a} ), $n );
    $self->{key} = $sha1->( _bytes($s) );

    # H( H(N) ^ H(g), H(I), salt, A, B, K ), where Firebird's "^" is a power
    my $n1 = _num( $sha1->( _bytes($n) ) )->bmodpow( _num( $sha1->("\2") ), $n );
    my $n2 = _num( $sha1->( $self->{account} ) );
    my $m = $PROOF{$plugin}->(
        _bytes($n1) . _bytes($n2) . $salt . $a_bytes . $b_bytes . $self->{key} );
    return uc unpack 'H*', $m;
}

# random bytes for a key: never from rand()
sub _random {
    my ($n) = @_;
    my $bytes = '';
    if ( eval { local $SIG{__DIE__}; require Crypt::URandom; 1 } ) {
        $bytes = Crypt::URandom::urandom($n);
    }
    elsif ( open my $fh, '<:raw', '/dev/urandom' ) {
        sysread $fh, $bytes, $n;
    }
    die "no source of random numbers: install Crypt::URandom\n" unless length $bytes == $n;
    return $bytes;
}

1;

__END__

=head1 NAME

DBD::FirebirdPP::Auth - the login to Firebird with SRP

=head1 DESCRIPTION

Part of L<DBD::FirebirdPP>: the client side of the authentication plugins
C<Srp>, C<Srp224>, C<Srp256>, C<Srp384> and C<Srp512>. The password is not
sent to the server.

=cut
