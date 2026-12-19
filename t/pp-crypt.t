#!perl
#
#   DBD::FirebirdPP without a server: the ciphers and the login against
#   published and calculated values, errors, and the parts of a DSN.
#

use strict;
use warnings;

use Test::More;
use Config;

BEGIN {
    plan skip_all => 'DBD::FirebirdPP needs Perl 5.10 with 64-bit integers'
      if $] < 5.010 || $Config{ivsize} < 8;
}

use Math::BigInt;
use DBD::FirebirdPP;

sub bytes { ( my $h = join '', @_ ) =~ s/\s+//g; return pack 'H*', $h }

my @implementations = (0);
push @implementations, 1
  if eval { require Crypt::Stream::ChaCha; require Crypt::Stream::RC4; 1 };

for my $cryptx (@implementations) {
    local $DBD::FirebirdPP::Crypt::USE_CRYPTX = $cryptx;
    my $name = $cryptx ? 'CryptX' : 'Perl';

    # RC4: a well-known vector, and RFC 6229 (CryptX takes 5 bytes or more)
    for ( [ 'Secret', 'Attack at dawn', '45a01f645fc35b383552544b9bf5' ],
        [ "\1\2\3\4\5", "\0" x 16, 'b2396305f03dc027ccc3524a0a1118a8' ] )
    {
        my ( $key, $text, $hex ) = @$_;
        is unpack( 'H*', DBD::FirebirdPP::Crypt->new( 'Arc4', $key )->crypt($text) ),
          $hex, "$name: RC4, " . length($key) . ' byte key';
    }

    # ChaCha20: RFC 8439, 2.3.2 (the counter of 1 is the last part of the IV)
    my $key = pack 'C*', 0 .. 31;
    my $iv  = bytes('000000090000004a00000000 00000001');
    my $stream = DBD::FirebirdPP::Crypt->_chacha( $key, $iv )->crypt( "\0" x 64 );
    is unpack( 'H*', $stream ), unpack( 'H*', bytes(
        '10f1e7e4d13b5915500fdd1fa32071c4 c7d1f4c733c068030422aa9ac3d46c4e',
        'd2826446079faa0914c2d705d98b02a2 b5129cd1de164eb9cbd083e8a2503c4e' ) ),
      "$name: ChaCha20, RFC 8439";

    # ChaCha20 with a nonce of 64 bits: the key and nonce of zeros
    $stream = DBD::FirebirdPP::Crypt->_chacha( "\0" x 32, "\0" x 8 )->crypt( "\0" x 32 );
    is unpack( 'H*', $stream ),
      '76b8e0ada0f13d90405d6ae55386bd28bdd219b8a08ded1aa836efcc8b770dc7',
      "$name: ChaCha20 with a 64-bit nonce";

    # in pieces as in one
    for ( [ 'Arc4', undef ], [ 'ChaCha', "\1" x 12 . "\0" x 4 ], [ 'ChaCha64', "\1" x 8 ] ) {
        my ( $plugin, $nonce ) = @$_;
        my $text = join '', map { chr( $_ * 7 & 255 ) } 1 .. 1000;
        my $all = DBD::FirebirdPP::Crypt->new( $plugin, 'k' x 20, $nonce )->crypt($text);
        my $c   = DBD::FirebirdPP::Crypt->new( $plugin, 'k' x 20, $nonce );
        my $parts = '';
        my $pos   = 0;
        for my $n ( 1, 3, 60, 64, 0, 65, 200, 607 ) {
            $parts .= $c->crypt( substr $text, $pos, $n );
            $pos += $n;
        }
        is $pos, length $text, "$name: $plugin, the whole text";
        ok $parts eq $all, "... in pieces as in one";
        isnt $all, $text, "... encrypted";
        ok( DBD::FirebirdPP::Crypt->new( $plugin, 'k' x 20, $nonce )->crypt($all) eq $text,
            '... and decrypted' );
    }
}
ok !eval { DBD::FirebirdPP::Crypt->new( 'ChaCha', 'k' x 20, 'short' ); 1 }, 'ChaCha needs its IV';

# SRP: play the server, which knows only the verifier
my $auth_class = 'DBD::FirebirdPP::Auth';
is $auth_class->account('sysdba'),      'SYSDBA',   'a user name is upper case';
is $auth_class->account('"Mixed""q"'), 'Mixed"q', '... unless it is quoted';

my $N = Math::BigInt->new( '0x'
      . 'E67D2E994B2F900C3F41F08F5BB2627ED0D49EE1FE767A52EFCD565CD6E76881'
      . '2C3E1E9CE8F0A8BEA6CB13CD29DDEBF7A96D4A93B55D488DF099A15C89DCB064'
      . '0738EB2CBDD9A8F7BAB561AB1B0DC1C6CDABF303264A08D1BCA932D1F1EE428B'
      . '619D970F342ABA9A65793B8B2F041AE5364350C16F735F56ECBCA87BD57B29E7' );
my $k = Math::BigInt->new('1277432915985975349439481660349303019122249719989');
my $number = sub { Math::BigInt->new( '0x' . unpack 'H*', $_[0] ) };
my $hex = sub { ( my $h = $_[0]->as_hex ) =~ s/^0x//; $h };
my $to_bytes = sub { my $h = $hex->( $_[0] ); pack 'H*', length($h) % 2 ? "0$h" : $h };

{
    # a program's own setting must not change the result
    Math::BigInt->accuracy(5);
    my $client = $auth_class->new( 'sysdba', 'masterkey', "\x5a" x 32 );
    Math::BigInt->accuracy(undef);

    my $salt = 'AB' x 32;
    my $x = $number->( Digest::SHA::sha1( $salt . Digest::SHA::sha1('SYSDBA:masterkey') ) );
    my $v = Math::BigInt->new(2)->bmodpow( $x, $N );
    my $b = Math::BigInt->new( '0x' . 'c3' x 32 );
    my $B = $k->copy->bmul($v)->badd( Math::BigInt->new(2)->bmodpow( $b, $N ) )->bmod($N);
    my $A = Math::BigInt->new( '0x' . $client->public );
    my $u = $number->( Digest::SHA::sha1( $to_bytes->($A) . $to_bytes->($B) ) );
    my $S = $v->copy->bmodpow( $u, $N )->bmul($A)->bmod($N)->bmodpow( $b, $N );
    my $K = Digest::SHA::sha1( $to_bytes->($S) );

    my $data = pack 'v/a* v/a*', $salt, $hex->($B);
    my %proof;
    for my $plugin (qw(Srp Srp256)) {
        $proof{$plugin} = $client->proof( $plugin, $data );
        is unpack( 'H*', $client->{key} ), unpack( 'H*', $K ), "$plugin: the session key of the server";
    }
    like $proof{Srp},    qr/^[0-9A-F]{40}\z/, 'Srp: a proof with SHA-1';
    like $proof{Srp256}, qr/^[0-9A-F]{64}\z/, 'Srp256: a proof with SHA-256';

    for ( [ '', 'nothing' ], [ pack( 'v/a* v/a*', $salt, '0' ), 'a key of 0' ],
        [ pack( 'v/a* v/a*', $salt, $hex->($N) ), 'the prime' ], [ "\xff\xff" . 'x' x 10, 'a wrong length' ] )
    {
        my ( $bad, $what ) = @$_;
        ok !eval { $client->proof( 'Srp256', $bad ); 1 }, "$what instead of the server's key";
    }
}

# errors, as the client library has them
my $e = DBD::FirebirdPP::Error->new( 1, 335544569, 1, 335544436, 4, -204, 1, 335544580, 1, 335544382, 2, 'NO_TABLE' );
is $e->{sqlcode}, -204, 'the SQLCODE of a status vector';
is $e->{state}, '42S02', '... the SQLSTATE';
like "$e", qr/\n-Dynamic SQL Error\n-SQL error code = -204\n-Table unknown\n-NO_TABLE\z/, '... the text';
$e = DBD::FirebirdPP::Error->new( 1, 335544999 | 0x40000000 );
like "$e", qr/unknown ISC error/, 'an unknown code';

# the database of a DSN
for (
    [ 'localhost:/db/x.fdb',         'localhost', 3050, '/db/x.fdb' ],
    [ 'srv/3051:C:\\db\\x.fdb',      'srv',       3051, 'C:\\db\\x.fdb' ],
    [ '[::1]/3051:alias',            '::1',       3051, 'alias' ],
    [ 'inet://srv:3051/alias',       'srv',       3051, 'alias' ],
    [ 'inet://srv//db/x.fdb',        'srv',       3050, '/db/x.fdb' ],
    [ 'inet6://[::1]:3052/alias',    '::1',       3052, 'alias' ],
    [ 'inet:///db/x.fdb',            'localhost', 3050, 'db/x.fdb' ],
    [ '/db/x.fdb',                   'localhost', 3050, '/db/x.fdb' ],
    [ 'C:\\db\\x.fdb',               'localhost', 3050, 'C:\\db\\x.fdb' ],
    [ 'alias',                       'localhost', 3050, 'alias' ],
  )
{
    my ( $db, @expected ) = @$_;
    is_deeply [ DBD::FirebirdPP::dr::_parse_database($db) ], \@expected, "database $db";
}

# a commit can happen while Perl restores $dbh->{AutoCommit} after a local
{
    package LocalTest;
    sub TIEHASH { return bless { run => $_[1] }, $_[0] }
    sub FETCH   { return 0 }
    sub EXISTS  { return 1 }
    sub STORE   { $_[0]{run}->(); return }
}
for my $name (qw(_arc4 _chacha)) {
    my @args = ( 'k' x 32, $name eq '_chacha' ? "\0" x 16 : () );
    my ( $one, $two ) = map { DBD::FirebirdPP::Crypt->$name(@args) } 1, 2;
    my @got;
    tie my %h, 'LocalTest', sub { push @got, $one->crypt( 'x' x 100 ) };
    { local $h{a} = 1; }
    is_deeply \@got, [ map { $two->crypt( 'x' x 100 ) } @got ], "$name while a local value is restored";
}

done_testing;
