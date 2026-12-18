#!perl
#
#   Services API: users of the security database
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
$dbh->disconnect;

my $db = $T->{path};
my ($host) = $T->{tdsn} =~ /\bhost=([^;]+)/;
$host = $1 if !$host && $db =~ s/^([^:]{2,}):(?=.)//;
plan skip_all => 'needs Firebird 3.0' if $major < 3;
plan skip_all => 'needs a server: an embedded connection has no password check'
  unless $host;

( my $driver = $T->dbd ) =~ s/^DBD:://;
my %login = ( user => $T->{user}, password => $T->{pass} );

my $svc = eval { $T->dbd->service( { host => $host, %login } ) };
die $@ unless $svc;

sub fails
{
    my ( $code, $re, $name ) = @_;
    my $ok = eval { $code->(); 1 };
    my $error = $@;
    ok !$ok, "$name: fails";
    like $error, $re, "$name: message";
}

# a name of its own, removed again at the end
my $name     = "dbd_fb_test_$$";
my $NAME     = uc $name;
my $password = "pw$$";
# a character string: a string without the UTF-8 flag counts as bytes
my $marta = "M\x{e4}rta";
utf8::upgrade($marta);

my @all = $svc->users;
plan skip_all => "$NAME is there already" if grep { $_->{name} eq $NAME } @all;
ok scalar @all, 'users: some';
ok !( grep { !defined $_->{name} || !length $_->{name} } @all ), 'users: all have a name';
END { eval { $svc->delete_user( { name => $NAME } ) } if $svc && $svc->{attach} }

{
    my $ok = eval {
        $svc->add_user( {
            name        => $name,
            password    => $password,
            first_name  => 'Ann',
            middle_name => $marta,
            last_name   => 'Lee',
            user_id     => 42,
            group_id    => 7,
        } );
    };
    my $error = $@;
    if ( !$ok && $error =~ /no permission|not allowed|insufficient privileges/i ) {
        diag "$T->{user} cannot add users: $error";
        done_testing;
        exit;
    }
    ok $ok, 'add_user' or diag $error;
}

is_deeply [ $svc->users( { name => $name } ) ], [
    {   name        => $NAME,
        first_name  => 'Ann',
        middle_name => $marta,
        last_name   => 'Lee',
        user_id     => 42,
        group_id    => 7,
        admin       => 0,
    } ], 'users: the new one, with the name in upper case';
ok( ( grep { $_->{name} eq $NAME } $svc->users ), 'users: in the whole list' );

sub login
{
    my ($pw) = @_;
    my $h = DBI->connect( "dbi:$driver:db=$db;host=$host", $NAME, $pw,
        { RaiseError => 0, PrintError => 0 } );
    return 0 unless $h;
    my ($user) = $h->selectrow_array('SELECT CURRENT_USER FROM RDB$DATABASE');
    $h->disconnect;
    return $user;
}

is login($password), $NAME, 'the new user can log in';

# -- changes
ok $svc->modify_user( { name => $NAME, first_name => '', last_name => 'Smith', admin => 1 } ),
  'modify_user';
my ($u) = $svc->users( { name => $NAME } );
is_deeply [ @$u{qw(first_name middle_name last_name admin)} ], [ '', $marta, 'Smith', 1 ],
  'modify_user: names changed, admin';

ok $svc->modify_user( { name => $NAME, admin => 0, password => "$password.2" } ),
  'modify_user: password';
($u) = $svc->users( { name => $NAME } );
is $u->{admin}, 0, 'modify_user: admin taken away';
is login("$password.2"), $NAME, 'login with the new password';
ok !login($password), 'not with the old one';

fails( sub { $svc->add_user( { name => $name, password => 'x' } ) }, qr/security database/,
    'add_user: the name is taken' );

# -- delete
ok $svc->delete_user( { name => $name } ), 'delete_user';
is_deeply [ $svc->users( { name => $NAME } ) ], [], 'users: gone';
fails( sub { $svc->delete_user( { name => $NAME } ) }, qr/not found/, 'delete_user: not there' );
fails( sub { $svc->modify_user( { name => $NAME, last_name => 'X' } ) }, qr/not found/,
    'modify_user: not there' );

# -- the reply, built by hand
{
    my $s = sub { my ( $tag, $v ) = @_; utf8::encode($v); pack( 'C v', $tag, length $v ) . $v };
    my $reply = $s->( 7, 'A' ) . $s->( 10, "J\x{f6}rg" ) . $s->( 11, '' ) . $s->( 12, 'B' )
      . pack( 'C V', 5, 1 ) . pack( 'C V', 6, 2 ) . pack( 'C V', 13, 1 )
      . $s->( 7, 'C' ) . pack( 'C V', 13, 0 ) . pack( 'C', 1 );
    is_deeply [ DBD::Firebird::Service::_parse_users($reply) ], [
        {   name => 'A', first_name => "J\x{f6}rg", middle_name => '', last_name => 'B',
            user_id => 1, group_id => 2, admin => 1 },
        { name => 'C', admin => 0 },
    ], 'a reply with all items';
    fails( sub { DBD::Firebird::Service::_parse_users( pack 'C V', 5, 1 ) },
        qr/unexpected item 5/, 'a reply without a name first' );
}

# -- wrong parameters
fails( sub { $svc->$_( {} ) }, qr/^$_: 'name' is required at \Q$0\E/, "$_ without a name" )
  for qw(add_user modify_user delete_user);
fails( sub { $svc->add_user( { name => 'X' } ) }, qr/'password' is required/, 'add_user without a password' );
fails( sub { $svc->add_user( { name => 'A B', password => 'x' } ) }, qr/must not contain spaces/,
    'a name with a space' );
fails( sub { $svc->modify_user( { name => 'X' } ) }, qr/nothing to change/, 'modify_user: nothing' );
fails( sub { $svc->add_user( { name => 'X', password => 'x', user_id => -1 } ) },
    qr/user_id: not a number/, 'a negative user_id' );
fails( sub { $svc->delete_user( { name => 'X', password => 'x' } ) }, qr/unknown parameter 'password'/,
    'delete_user: password' );
fails( sub { $svc->users( { name => 'X', admin => 1 } ) }, qr/unknown parameter 'admin'/, 'users: admin' );

$svc->disconnect;
done_testing;
