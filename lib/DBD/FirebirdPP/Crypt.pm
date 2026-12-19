#
#   DBD::FirebirdPP::Crypt - the ciphers of the Firebird wire protocol
#
#   You may distribute under the terms of either the GNU General Public
#   License or the Artistic License, as specified in the Perl README file.
#

package DBD::FirebirdPP::Crypt;

use 5.010;
use strict;
use warnings;

use Digest::SHA ();

# the wire encryption plugins of Firebird, the preferred one first (the order
# of the client library): ChaCha from Firebird 4.0 on, Arc4 since 3.0
our @PLUGINS = qw(ChaCha64 ChaCha Arc4);

# CryptX, if it is installed, does the same in C; 0: never
our $USE_CRYPTX = 1;

# the cipher of one direction: the name of the plugin, the session key of the
# login, and the IV that the server sent for the plugin (none for Arc4)
sub new {
    my ( $class, $plugin, $key, $iv ) = @_;
    return $class->_arc4($key) if $plugin eq 'Arc4';

    my $len = length( $iv // '' );
    die "wire encryption plugin $plugin: no valid IV from the server\n"
        unless $plugin eq 'ChaCha' && $len == 16 || $plugin eq 'ChaCha64' && $len == 8;
    return $class->_chacha( Digest::SHA::sha256($key), $iv );
}

sub _cryptx {
    my ($module) = @_;
    return unless $USE_CRYPTX;
    ( my $file = "$module.pm" ) =~ s{::}{/}g;
    return eval { local $SIG{__DIE__}; require $file; 1 };
}

# ---- RC4 ----

sub _arc4 {
    my ( $class, $key ) = @_;
    return DBD::FirebirdPP::Crypt::X->new( Crypt::Stream::RC4->new($key) )
        if _cryptx('Crypt::Stream::RC4');

    my @k = unpack 'C*', $key;
    my @s = 0 .. 255;
    my $j = 0;
    for my $i ( 0 .. 255 ) {
        $j = ( $j + $s[$i] + $k[ $i % @k ] ) & 255;
        @s[ $i, $j ] = @s[ $j, $i ];
    }
    return bless { s => \@s, i => 0, j => 0 }, 'DBD::FirebirdPP::Crypt::Arc4';
}

# ---- ChaCha20 ----

# a 16 byte IV: a nonce of 12 and a (big-endian) block counter; 8 bytes: the
# nonce, with a counter of 64 bits
sub _chacha {
    my ( $class, $key, $iv ) = @_;
    my $wide = length $iv == 8;
    my ( $nonce, $counter ) = $wide ? ( $iv, 0 ) : unpack 'a12 N', $iv;
    return DBD::FirebirdPP::Crypt::X->new(
        Crypt::Stream::ChaCha->new( $key, $nonce, $counter, 20 ) )
        if _cryptx('Crypt::Stream::ChaCha');

    my @state = ( 0x61707865, 0x3320646e, 0x79622d32, 0x6b206574,
        unpack( 'V8', $key ), $counter, $wide ? ( 0, unpack 'V2', $nonce ) : unpack 'V3', $nonce );
    return bless { state => \@state, wide => $wide, left => '' }, 'DBD::FirebirdPP::Crypt::ChaCha';
}

package DBD::FirebirdPP::Crypt::X;

use strict;
use warnings;

sub new   { my ( $class, $c ) = @_; return bless { c => $c }, $class }
sub crypt { return $_[0]{c}->crypt( $_[1] ) }

package DBD::FirebirdPP::Crypt::Arc4;

use strict;
use warnings;

sub crypt {
    my ( $self, $data ) = @_;
    my ( $s, $i, $j ) = @{$self}{qw(s i j)};
    my ( $x, $y );

    # (the elements exist before the loop: while Perl restores a "local" value,
    # what is assigned to others through the loop variable is lost)
    my @out = (0) x length $data;
    for my $o (@out) {
        $i = ( $i + 1 ) & 255;
        $x = $s->[$i];
        $j = ( $j + $x ) & 255;
        $y = $s->[$i] = $s->[$j];
        $s->[$j] = $x;
        $o = $s->[ ( $x + $y ) & 255 ];
    }
    @{$self}{qw(i j)} = ( $i, $j );
    return $data ^ pack( 'C*', @out );
}

package DBD::FirebirdPP::Crypt::ChaCha;

use strict;
use warnings;

sub crypt {
    my ( $self, $data ) = @_;
    my $need = length($data) - length $self->{left};
    $self->{left} .= _blocks( $self, int( ( $need + 63 ) / 64 ) ) if $need > 0;
    return $data ^ substr( $self->{left}, 0, length($data), '' );
}

# the next $n blocks of the key stream. The 20 rounds are written out: this
# runs once for every 64 bytes. (The integers need 64 bits.)
BEGIN {
    my $quarter = sub {
        my ( $a, $b, $c, $d ) = map { "\$x$_" } @_;
        my $step = sub {
            my ( $p, $q, $r, $bits ) = @_;
            return "$p = ( $p + $q ) & 0xffffffff; $r ^= $p;"
                . " $r = ( $r << $bits ) & 0xffffffff | $r >> " . ( 32 - $bits ) . ";\n";
        };
        return $step->( $a, $b, $d, 16 ) . $step->( $c, $d, $b, 12 )
            . $step->( $a, $b, $d, 8 ) . $step->( $c, $d, $b, 7 );
    };
    my $rounds = join '', map { $quarter->(@$_) }
        [ 0, 4, 8, 12 ], [ 1, 5, 9, 13 ], [ 2, 6, 10, 14 ], [ 3, 7, 11, 15 ],
        [ 0, 5, 10, 15 ], [ 1, 6, 11, 12 ], [ 2, 7, 8, 13 ], [ 3, 4, 9, 14 ];
    my $vars = join ', ', map { "\$x$_" } 0 .. 15;
    my $sums = join ', ', map { "\$x$_ + \$s->[$_]" } 0 .. 15;
    my $code = <<"EOT";
sub _blocks {
    my ( \$self, \$n ) = \@_;
    my \$s = \$self->{state};
    my \$out = '';
    while ( \$n-- > 0 ) {
        my ( $vars ) = \@\$s;
        for ( 1 .. 10 ) {
$rounds        }
        \$out .= pack 'V16', map { \$_ & 0xffffffff } $sums;
        if ( ++\$s->[12] > 0xffffffff ) {
            die "ChaCha: too much data for one connection\\n" unless \$self->{wide};
            \$s->[12] = 0;
            \$s->[13]++;
        }
    }
    return \$out;
}
1;
EOT
    eval $code or die $@;    ## no critic (a string eval of constant code)
}

1;

__END__

=head1 NAME

DBD::FirebirdPP::Crypt - the ciphers of the Firebird wire protocol

=head1 DESCRIPTION

Part of L<DBD::FirebirdPP>: Arc4 and ChaCha20 in Perl, or through
L<CryptX|https://metacpan.org/dist/CryptX> if it is installed, which is many
times faster.

=cut
