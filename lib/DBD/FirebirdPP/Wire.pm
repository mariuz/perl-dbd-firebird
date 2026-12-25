#
#   DBD::FirebirdPP::Wire - the Firebird wire protocol
#
#   You may distribute under the terms of either the GNU General Public
#   License or the Artistic License, as specified in the Perl README file.
#
#   One object is one connection to a server. The methods die with a
#   DBD::FirebirdPP::Error.
#

package DBD::FirebirdPP::Wire;

use 5.010;
use strict;
use warnings;

use Socket ();
use DBD::FirebirdPP::Auth ();
use DBD::FirebirdPP::Crypt ();

# the operations (src/remote/protocol.h)
use constant {
    op_connect           => 1,
    op_accept            => 3,
    op_reject            => 4,
    op_disconnect        => 6,
    op_response          => 9,
    op_que_events        => 48,
    op_cancel_events     => 49,
    op_event             => 52,
    op_connect_request   => 53,
    op_attach            => 19,
    op_create            => 20,
    op_detach            => 21,
    op_transaction       => 29,
    op_commit            => 30,
    op_rollback          => 31,
    op_prepare           => 32,
    op_get_segment       => 36,
    op_put_segment       => 37,
    op_cancel_blob       => 38,
    op_close_blob        => 39,
    op_info_database     => 40,
    op_info_transaction  => 42,
    op_info_blob         => 43,
    op_commit_retaining  => 50,
    op_open_blob2        => 56,
    op_create_blob2      => 57,
    op_get_slice         => 58,
    op_put_slice         => 59,
    op_slice             => 60,
    op_allocate_statement => 62,
    op_execute           => 63,
    op_exec_immediate    => 64,
    op_fetch             => 65,
    op_fetch_response    => 66,
    op_free_statement    => 67,
    op_prepare_statement => 68,
    op_set_cursor        => 69,
    op_info_sql          => 70,
    op_dummy             => 71,
    op_execute2          => 76,
    op_sql_response      => 78,
    op_drop_database     => 81,
    op_service_attach    => 82,
    op_service_detach    => 83,
    op_service_info      => 84,
    op_service_start     => 85,
    op_rollback_retaining => 86,
    op_cancel            => 91,
    op_cont_auth         => 92,
    op_ping              => 93,
    op_accept_data       => 94,
    op_crypt             => 96,
    op_crypt_key_callback => 97,
    op_cond_accept       => 98,
    op_batch_create      => 99,
    op_batch_msg         => 100,
    op_batch_exec        => 101,
    op_batch_rls         => 102,
    op_batch_cs          => 103,
    op_fetch_scroll      => 112,
};

# the protocol versions: 13 is Firebird 3.0, 16 and 17 are 4.0, 18 is 5.0.
# (19 can send small BLOBs with the rows, 20 has flags for prepare.)
my @VERSIONS = ( 13 .. 18 );

use constant {
    ptype_lazy_send => 5,
    pflag_compress  => 0x100,
    INVALID_OBJECT  => 0xffff,    # the statement that was just allocated
    DSQL_close      => 1,
    DSQL_drop       => 2,
};

# the status vector
use constant { arg_end => 0, arg_gds => 1, arg_string => 2, arg_number => 4,
    arg_interpreted => 5, arg_warning => 18, arg_sql_state => 19 };

use constant {
    isc_connect_reject => 335544421,
    isc_login          => 335544472,
    isc_wish_list      => 335544378,
    isc_network_error  => 335544721,
    isc_net_connect_err => 335544722,
    isc_net_read_err   => 335544726,
    isc_net_write_err  => 335544727,
};

my $READ_SIZE = 65536;

our %TYPES;    # see below: the values of a row

# ---- the connection ----

# host, port, database, user, password, dpb (clumplets: [ item, value ]),
# timeout (of the TCP connect, in seconds), wire_crypt (Disabled, Enabled or
# Required), wire_crypt_plugins and auth_plugins (the preferred first), create
# (true to create the database), compress (true to ask for zlib compression);
# or service (true: database is the name of the service, and dpb the items of
# its SPB)
sub connect {
    my ( $class, %arg ) = @_;
    my $self = bless {
        host => $arg{host}, timeout => $arg{timeout}, in => '', pos => 0, out => '', pending => 0,
        protocol => 0,
    }, $class;
    $self->{socket} = _socket( @arg{qw(host port timeout)} );

    my $ok = eval {
        my $dpb = $self->_login( \%arg );
        my @items = ( @{ $arg{dpb} || [] }, @$dpb );
        $self->_send(
            pack( 'N2', $arg{service} ? op_service_attach : $arg{create} ? op_create : op_attach, 0 )
                . _str( $arg{database} ) . _str( $arg{service} ? _spb(@items) : _dpb(@items) ) );
        $self->{db} = $self->_authenticate( $self->_op )->{object};
        delete $self->{login};
        1;
    };
    if ( !$ok ) {
        my $error = $@;
        $self->close;
        die $error;
    }
    return $self;
}

sub _socket {
    my ( $host, $port, $timeout ) = @_;
    local $@;
    my $class = eval { local $SIG{__DIE__}; require IO::Socket::IP; 1 } ? 'IO::Socket::IP'
        : do { require IO::Socket::INET; 'IO::Socket::INET' };
    my $socket = $class->new(
        PeerHost => $host,
        PeerPort => $port,
        Proto    => 'tcp',
        ( $timeout ? ( Timeout => $timeout ) : () ),
    );
    if ( !$socket ) {
        my $reason = $@ || "$!";
        $reason =~ s/^IO::Socket::\w+: //;
        DBD::FirebirdPP::Error->throw( arg_gds, isc_network_error, arg_string, $host,
            arg_gds, isc_net_connect_err, arg_interpreted, $reason );
    }
    binmode $socket;
    setsockopt $socket, Socket::IPPROTO_TCP(), Socket::TCP_NODELAY(), 1;
    setsockopt $socket, Socket::SOL_SOCKET(),  Socket::SO_KEEPALIVE(), 1;
    return $socket;
}

# negotiate the protocol, log in and start the encryption: the DPB items that
# op_attach needs for it
sub _login {
    my ( $self, $arg ) = @_;
    my $level = ucfirst lc( $arg->{wire_crypt} || 'Enabled' );
    _fail("WireCrypt: unknown value '$level'") unless $level =~ /^(?:Disabled|Enabled|Required)\z/;
    my ( $user, $password ) = map { defined $_ ? $_ : '' } @{$arg}{qw(user password)};
    my @plugins = grep { DBD::FirebirdPP::Auth->knows($_) }
        @{ $arg->{auth_plugins} || \@DBD::FirebirdPP::Auth::PLUGINS };
    _fail('no authentication plugin that this driver supports (Srp256, Srp, ...)') unless @plugins;

    my $auth = $self->_auth( sub { DBD::FirebirdPP::Auth->new( $user, $password ) } );
    $self->{login} = { auth => $auth, plugin => $plugins[0], plugins => \@plugins, keys => '' };
    my $list = join ',', @plugins;

    # who connects: tag, length, value; the public key in numbered parts
    my $id = '';
    my $n = 0;
    my $os_user = $^O eq 'MSWin32' ? $ENV{USERNAME} : getpwuid $<;
    require Sys::Hostname;
    my $me = eval { local $SIG{__DIE__}; Sys::Hostname::hostname() };
    for (
        [ 9, $user ], [ 8, $plugins[0] ], [ 10, $list ],                  # login, plugin(s)
        ( map { [ 7, chr( $n++ ) . $_ ] } $auth->public =~ /(.{1,254})/g ),
        [ 11, pack 'V', $level eq 'Disabled' ? 0 : $level eq 'Enabled' ? 1 : 2 ],
        [ 1, $os_user ], [ 4, $me ], [ 6, '' ]                        # user, host, verification
        )
    {
        my ( $tag, $value ) = @$_;
        $value = '' unless defined $value;
        _fail('the user name is too long') if length $value > 255;
        $id .= pack 'C C/a*', $tag, $value;
    }
    $self->_send( pack( 'N4', op_connect, op_attach, 3, 1 ) . _str( $arg->{database} )
            . pack( 'N', scalar @VERSIONS ) . _str($id)
            . join '', map {
                pack 'N5', 0xffff8000 | $_, 1, 0,
                    ptype_lazy_send | ( $arg->{compress} ? pflag_compress : 0 ), 2 * ( $_ - 9 )
            } @VERSIONS );

    my $op = $self->_op;
    $self->_raise( $self->_response ) if $op == op_response;
    DBD::FirebirdPP::Error->throw( arg_gds, isc_connect_reject ) if $op == op_reject;
    $self->_unexpected($op)
        unless $op == op_accept || $op == op_accept_data || $op == op_cond_accept;
    ( $self->{protocol}, undef, my $type ) = $self->_ints(3);
    $self->{protocol} &= 0x7fff;
    $self->{lazy} = ( $type & 0xff ) == ptype_lazy_send;

    $self->_compress if $op == op_accept && $type & pflag_compress;

    my @dpb;
    if ( $op != op_accept ) {
        my ( $data, $name ) = ( $self->_string, $self->_string );
        my ($authenticated) = $self->_ints(1);
        $self->{login}{keys} = $self->_string;
        $self->_compress if $type & pflag_compress;

        if ( $op == op_cond_accept ) {

            # the login comes before op_attach, and then the encryption
            $self->_answer( $data, $name );
            $self->_authenticate( $self->_op );
            $self->_encrypt( $auth->{key}, $self->{login}{keys}, $arg->{wire_crypt_plugins} )
                if $level ne 'Disabled' && $auth->{key};
        }
        elsif ( !$authenticated ) {

            # without encryption it goes with op_attach: isc_dpb_specific_auth_data,
            # _auth_plugin_name, _auth_plugin_list, or those of the SPB
            my @tags = $arg->{service} ? ( 111, 116, 117 ) : ( 84, 86, 85 );
            push @dpb, [ $tags[0], $self->_proof( $data, $name ) ],
                [ $tags[1], $self->{login}{plugin} ], [ $tags[2], $list ];
        }
    }
    _fail('the server does not offer wire encryption, which WireCrypt=Required asks for')
        if $level eq 'Required' && !$self->{cipher};
    return \@dpb;
}

# the data to send for what the server sent: the proof for its salt and key, or
# the public key if it only named a plugin
sub _proof {
    my ( $self, $data, $name ) = @_;
    my $login = $self->{login};
    if ( length $name && $name ne $login->{plugin} ) {
        my $known = grep { $_ eq $name } @{ $login->{plugins} };

        # the password was wrong, and the server tries its next plugin
        DBD::FirebirdPP::Error->throw( arg_gds, isc_login ) if !$known && $login->{refused};
        _fail( "the server asks for the authentication plugin $name, this driver offered "
                . join ',', @{ $login->{plugins} } )
            unless $known;
        $login->{plugin} = $name;
    }
    return $login->{auth}->public unless length $data;
    $login->{refused} = 1;    # if the server asks again
    return $self->_auth( sub { $login->{auth}->proof( $login->{plugin}, $data ) } );
}

sub _answer {
    my ( $self, $data, $name ) = @_;
    my $answer = $self->_proof( $data, $name );
    $self->_send( pack( 'N', op_cont_auth ) . join '', map { _str($_) }
            $answer, $self->{login}{plugin}, join( ',', @{ $self->{login}{plugins} } ), '' );
    return;
}

# go on with the login until the server answers the request: its response
sub _authenticate {
    my ( $self, $op ) = @_;
    my $login = $self->{login};
    while ( $op == op_cont_auth ) {
        my ( $data, $name, undef, $keys ) = map { $self->_string } 1 .. 4;
        $login->{keys} .= $keys;
        $self->_answer( $data, $name );
        $op = $self->_op;
    }
    $self->_unexpected($op) unless $op == op_response;
    my $r = $self->_response;
    $self->_raise($r);
    $login->{keys} .= $r->{data};
    return $r;
}

sub _auth {
    my ( $self, $code ) = @_;
    my $result = eval { local $SIG{__DIE__}; $code->() };
    return $result if defined $result;
    ( my $error = $@ ) =~ s/\s+\z//;
    return _fail("login: $error");
}

# choose a cipher of those the server offers; none if there is no common one
sub _encrypt {
    my ( $self, $key, $keys, $wanted ) = @_;
    my ( $type, %offered, %iv ) = ('');
    for ( my $pos = 0; $pos + 2 <= length $keys; ) {
        my ( $tag, $value ) = unpack "x$pos C C/a*", $keys;
        $pos += 2 + length $value;
        if    ( $tag == 0 ) { $type = $value }
        elsif ( $tag == 1 ) { $offered{$_} = 1 for $type eq 'Symmetric' ? split( /[\s,;]+/, $value ) : () }
        elsif ( $tag == 3 && $value =~ /^([^\0]+)\0(.*)\z/s ) { $iv{$1} = $2 }
    }
    my %known = map { $_ => 1 } @DBD::FirebirdPP::Crypt::PLUGINS;
    my ($plugin) = grep { $known{$_} && $offered{$_} } @{ $wanted || \@DBD::FirebirdPP::Crypt::PLUGINS }
        or return;

    # both directions have the same key and IV; the answer is encrypted already
    my ( $enc, $dec ) = map {
        $self->_auth( sub { DBD::FirebirdPP::Crypt->new( $plugin, $key, $iv{$plugin} ) } )
    } 1, 2;
    $self->_send( pack( 'N', op_crypt ) . _str($plugin) . _str('Symmetric') );
    $self->_flush;
    @{$self}{qw(enc dec cipher)} = ( $enc, $dec, $plugin );
    $self->response;
    return;
}

# From the packet after the accept on, each direction is a zlib stream: what
# is sent is compressed and then encrypted, what comes is decrypted and then
# inflated.
sub _compress {
    my ($self) = @_;
    require Compress::Raw::Zlib;
    my ( $deflate, $status ) = Compress::Raw::Zlib::Deflate->new( -AppendOutput => 1 );
    _fail("zlib: $status") unless $deflate;
    ( my $inflate, $status ) = Compress::Raw::Zlib::Inflate->new(
        -AppendOutput => 1, -ConsumeInput => 1, -LimitOutput => 0 );
    _fail("zlib: $status") unless $inflate;
    @{$self}{qw(deflate inflate compressed)} = ( $deflate, $inflate, 1 );

    # what came after the accept (nothing, as the server waits for the client)
    my $rest = substr $self->{in}, $self->{pos};
    $self->{in}  = '';
    $self->{pos} = 0;
    $self->{in}  = $self->_inflate($rest) if length $rest;
    return;
}

sub _inflate {
    my ( $self, $data ) = @_;
    my $out = '';
    my $status = $self->{inflate}->inflate( $data, $out );
    $self->_lost( isc_net_read_err, "zlib: $status" )
        unless $status == Compress::Raw::Zlib::Z_OK() || $status == Compress::Raw::Zlib::Z_BUF_ERROR();
    return $out;
}

sub protocol   { return $_[0]{protocol} }
sub compressed { return $_[0]{compressed} }
sub cipher   { return $_[0]{cipher} }

sub detach {
    my ($self) = @_;
    my $ok = eval {
        $self->_send( pack 'N2', op_detach, $self->{db} );
        $self->response;
        $self->_send( pack 'N', op_disconnect );
        $self->_flush;
        1;
    };
    my $error = $@;
    $self->close;
    die $error unless $ok;
    return 1;
}

sub close {
    my ($self) = @_;
    my $events = delete $self->{events};
    $events->close if $events;
    my $socket = delete $self->{socket} or return;
    CORE::close($socket);
    return;
}

# ---- services ----

sub service_detach {
    my ($self) = @_;
    my $ok = eval {
        $self->_send( pack 'N2', op_service_detach, $self->{db} );
        $self->response;
        $self->_send( pack 'N', op_disconnect );
        $self->_flush;
        1;
    };
    my $error = $@;
    $self->close;
    die $error unless $ok;
    return 1;
}

# start an action: $spb is the action and its items
sub service_start {
    my ( $self, $spb ) = @_;
    $self->_send( pack( 'N3', op_service_start, $self->{db}, 0 ) . _str($spb) );
    $self->response;
    return 1;
}

# the reply to the items asked for ($items), with the items sent ($send)
sub service_info {
    my ( $self, $send, $items, $size ) = @_;
    $self->_send( pack( 'N3', op_service_info, $self->{db}, 0 ) . _str($send) . _str($items)
            . pack( 'N', $size ) );
    return $self->response->{data};
}

# the database is gone, and the connection with it
sub drop_database {
    my ($self) = @_;
    $self->_send( pack 'N2', op_drop_database, $self->{db} );
    $self->response;
    $self->close;
    return 1;
}

# cancel the request that runs, from a signal handler: true if there is one.
# It has no answer of its own: the request ends with an error. (While a packet
# waits or is being encrypted or sent, the cancel goes after it.)
sub cancel {
    my ($self) = @_;
    return 0 unless $self->{busy} && $self->{socket};
    $self->{cancel} = 1;
    $self->_flush_cancel unless $self->{flushing} || length $self->{out};
    return 1;
}

sub _flush_cancel {
    my ($self) = @_;
    return unless delete $self->{cancel};
    local $self->{flushing} = 1;    # no other cancel in the middle of this one
    $self->_write( pack 'N2', op_cancel, 3 );    # fb_cancel_raise
    return;
}

sub ping {
    my ($self) = @_;
    $self->_send( pack 'N', op_ping );
    return $self->response;
}

# ---- transactions ----

sub start_transaction {
    my ( $self, $tpb ) = @_;
    $self->_send( pack( 'N2', op_transaction, $self->{db} ) . _str( $tpb // '' ) );
    return $self->response->{object};
}

my %END = ( 'commit' => op_commit, 'rollback' => op_rollback,
    'commit_retaining' => op_commit_retaining, 'rollback_retaining' => op_rollback_retaining );

sub end_transaction {
    my ( $self, $tr, $how ) = @_;
    $self->_send( pack 'N2', $END{$how}, $tr );
    $self->response;
    return 1;
}

# the first phase of a two-phase commit
sub prepare_transaction {
    my ( $self, $tr ) = @_;
    $self->_send( pack 'N2', op_prepare, $tr );
    $self->response;
    return 1;
}

sub transaction_info {
    my ( $self, $tr, $items, $size ) = @_;
    $self->_send( pack( 'N3', op_info_transaction, $tr, 0 ) . _str($items) . pack 'N', $size );
    return $self->response->{data};
}

# ---- statements ----

# the reply to the info request: [ statement handle, reply ]
sub prepare {
    my ( $self, $tr, $dialect, $sql, $items, $size ) = @_;
    my $prepare = sub {
        my ($stmt) = @_;
        return pack( 'N4', op_prepare_statement, $tr, $stmt, $dialect ) . _str($sql)
            . _str($items) . pack 'N', $size;
    };

    # with lazy sending both in one round trip
    $self->_send( pack( 'N2', op_allocate_statement, $self->{db} )
            . ( $self->{lazy} ? $prepare->(INVALID_OBJECT) : '' ) );
    my $stmt = eval { $self->response->{object} };
    if ( !defined $stmt ) {
        my $error = $@;
        eval { $self->response } if $self->{lazy} && $self->{socket};
        die $error;
    }
    $self->_send( $prepare->($stmt) ) unless $self->{lazy};
    my $r = eval { $self->response };
    if ( !$r ) {
        my $error = $@;
        $self->free( $stmt, DSQL_drop ) if $self->{socket};
        die $error;
    }
    return ( $stmt, $r->{data} );
}

sub statement_info {
    my ( $self, $stmt, $items, $size ) = @_;
    $self->_send( pack( 'N3', op_info_sql, $stmt, 0 ) . _str($items) . pack 'N', $size );
    return $self->response->{data};
}

sub database_info {
    my ( $self, $items, $size ) = @_;
    $self->_send( pack( 'N3', op_info_database, $self->{db}, 0 ) . _str($items) . pack 'N', $size );
    return $self->response->{data};
}

# run a statement with the message of its parameters (a BLR description and
# the encoded values, or empty). With columns: the one row it returns, or
# undef if there is none. The timeout is in milliseconds. $scrollable: open the
# cursor as a scrollable one.
sub execute {
    my ( $self, $stmt, $tr, $blr, $message, $columns, $timeout, $scrollable ) = @_;
    DBD::FirebirdPP::Error->throw( arg_gds, isc_wish_list )    # (as the client library)
        if $scrollable && $self->{protocol} < 18;
    my $out = pack( 'N3', $columns ? op_execute2 : op_execute, $stmt, $tr )
        . _str($blr) . pack( 'N2', 0, length $blr ? 1 : 0 ) . $message;
    $out .= _str( _blr($columns) ) . pack 'N', 0 if $columns;
    $out .= pack 'N', $timeout || 0 if $self->{protocol} >= 16;
    $out .= pack 'N', $scrollable ? 1 : 0 if $self->{protocol} >= 18;    # cursor flags
    $self->_send($out);
    my $row;
    if ($columns) {
        $self->_drain;
        my $op = $self->_op;
        if ( $op == op_response ) {    # an error
            $self->_raise( $self->_response );
            return;
        }
        $self->_unexpected($op) unless $op == op_sql_response;
        $row = $self->_row($columns) if ( $self->_ints(1) )[0];
    }
    $self->response;
    return $row;
}

# up to $count rows: ( rows, true at the end, error after these rows ). For a
# scrollable cursor $move is where to go: 0 next, 1 prior (these two can have
# several rows), 2 first, 3 last, 4 absolute or 5 relative, to $n
sub fetch {
    my ( $self, $stmt, $columns, $count, $move, $n ) = @_;
    $self->_send( pack( 'N2', $move ? op_fetch_scroll : op_fetch, $stmt ) . _str( _blr($columns) )
            . pack( 'N2', 0, $count ) . ( $move ? pack 'N l>', $move, $n || 0 : '' ) );
    $self->_drain;
    my @rows;
    while (1) {
        my $op = $self->_op;
        if ( $op == op_response ) {
            my $r = $self->_response;
            return ( \@rows, 1, DBD::FirebirdPP::Error->new( @{ $r->{status} } ) );
        }
        $self->_unexpected($op) unless $op == op_fetch_response;
        my ( $status, $messages ) = $self->_ints(2);
        return ( \@rows, $status == 100 ) unless $messages;
        push @rows, $self->_row($columns);
    }
}

# run a statement without parameters or a result, not prepared
sub execute_immediate {
    my ( $self, $tr, $dialect, $sql ) = @_;
    $self->_send( $self->_immediate( $tr, $dialect, $sql ) );
    $self->response;
    return 1;
}

sub _immediate {
    my ( $self, $tr, $dialect, $sql ) = @_;
    return pack( 'N4', op_exec_immediate, $tr, $self->{db}, $dialect ) . _str($sql) . _str('')
        . pack 'N', 0;
}

# A batch (Firebird 4.0+) runs a statement for many rows. $blr describes one
# row, $length is its length in the server's memory, $options are clumplets
# [ tag, number ]. The server keeps its answer until it has another one to
# send, so $sql, which sets a savepoint, goes along. False if there is no
# batch; then only $sql has run.
sub batch_create {
    my ( $self, $stmt, $blr, $length, $options, $tr, $dialect, $sql ) = @_;
    $self->_send( pack( 'N2', op_batch_create, $stmt ) . _str($blr) . pack( 'N', $length )
            . _str( "\1" . join '', map { pack 'C V V', $_->[0], 4, $_->[1] } @$options )
            . $self->_immediate( $tr, $dialect, $sql ) );
    $self->_drain;
    my @answers;
    for ( 1, 2 ) {
        my $op = $self->_op;
        $self->_unexpected($op) unless $op == op_response;
        push @answers, $self->_response;
    }
    my $created = eval { $self->_raise( $answers[0] ); 1 };
    if ( !eval { $self->_raise( $answers[1] ); 1 } ) {
        my $error = $@;
        $self->_batch_release($stmt) if $created;
        die $error;
    }
    return $created;
}

# (as free() does it)
sub _batch_release {
    my ( $self, $stmt ) = @_;
    $self->{out} .= pack 'N2', op_batch_rls, $stmt;
    $self->{pending}++;
    return;
}

# Execute the batch with $count rows, in $messages as execute() takes one, and
# end it. For each row the rows it changed (-1: it failed, -2: not known), and
# by their numbers the errors of rows that failed; not all of them have one.
sub batch_execute {
    my ( $self, $stmt, $tr, $count, $messages ) = @_;
    $self->_send( pack( 'N3', op_batch_msg, $stmt, $count ) . $messages
            . pack 'N3', op_batch_exec, $stmt, $tr );
    $self->_drain;
    my $op = $self->_op;
    $self->_unexpected($op) unless $op == op_response;
    my $rows = $self->_response;
    $op = $self->_op;
    my ( $result, @changed, %errors );
    if ( $op == op_batch_cs ) {
        my ( undef, undef, $n, $with, $without ) = $self->_ints(5);
        @changed = $self->_ints($n) if $n;
        for ( 1 .. $with ) {
            my ($row) = $self->_ints(1);
            $errors{$row} = DBD::FirebirdPP::Error->new( @{ $self->_status } );
        }
        $self->_ints($without) if $without;    # (the rows whose error is left out)
    }
    elsif ( $op == op_response ) { $result = $self->_response }
    else                         { $self->_unexpected($op) }

    $self->_batch_release($stmt);
    $self->_raise($_) for $rows, $result || ();
    return ( \@changed, \%errors );
}

# ---- events: the server sends them on a connection of their own, which is
# made when they are first needed (and is not encrypted)
sub events {
    my ($self) = @_;
    return $self->{events} if $self->{events};
    $self->_send( pack 'N4', op_connect_request, 1, $self->{db}, 0 );    # (1: asynchronous)
    my $r = $self->response;

    # the address of the server's end, as a struct sockaddr: of it the port
    # only, as the client library takes it (the host may be behind NAT)
    _fail('the server gave no address for the connection of events') if length $r->{data} < 4;
    my $port = unpack 'n', substr $r->{data}, 2, 2;
    return $self->{events}
        = DBD::FirebirdPP::Wire::Events->new( _socket( $self->{host}, $port, $self->{timeout} ) );
}

# have the server send an event when one of the events in $block is posted
# more often than it says; $id is what the event will carry
sub que_events {
    my ( $self, $block, $id ) = @_;
    $self->_send( pack( 'N2', op_que_events, $self->{db} ) . _str($block) . pack 'N3', 0, 0, $id );
    $self->response;
    return 1;
}

sub cancel_events {
    my ( $self, $id ) = @_;
    $self->_send( pack 'N3', op_cancel_events, $self->{db}, $id );
    $self->response;
    return 1;
}

sub is_open { return $_[0]{socket} ? 1 : 0 }

# Run $code now, or, in the middle of a request (in a signal handler), when
# it is over. False if it waits.
sub when_idle {
    my ( $self, $code ) = @_;
    if ( $self->{busy} ) {
        push @{ $self->{later} }, $code;
        return 0;
    }
    $code->();
    return 1;
}

sub set_cursor {
    my ( $self, $stmt, $name ) = @_;
    $self->_send( pack( 'N2', op_set_cursor, $stmt ) . _str("$name\0") . pack 'N', 0 );
    $self->response;
    return 1;
}

# close the cursor or drop the statement: sent with the next request, and an
# error is ignored
sub free {
    my ( $self, $stmt, $how ) = @_;
    $self->{out} .= pack 'N3', op_free_statement, $stmt, $how;
    $self->{pending}++;
    return;
}

# ---- BLOBs (an id: 8 bytes) ----

sub read_blob {
    my ( $self, $tr, $id, $max ) = @_;
    $self->_send( pack( 'N', op_open_blob2 ) . _str('') . pack( 'N', $tr ) . $id );
    my $blob = $self->response->{object};
    my ( $data, $state ) = ( '', 0 );
    while ( $state != 2 && !( defined $max && length $data > $max ) ) {
        $self->_send( pack 'N4', op_get_segment, $blob, 65000, 0 );
        my $r = $self->response;
        $state = $r->{object};    # 2: that was all
        $data .= join '', unpack '(v/a*)*', $r->{data};
    }
    $self->_close_blob($blob);
    return $data;
}

sub write_blob {
    my ( $self, $tr, $data ) = @_;
    $self->_send( pack( 'N', op_create_blob2 ) . _str('') . pack 'N3', $tr, 0, 0 );
    my $r = $self->response;
    for ( my $pos = 0; $pos < length $data; $pos += 32000 ) {
        my $part = substr $data, $pos, 32000;
        $self->_send( pack( 'N3', op_put_segment, $r->{object}, length $part ) . _str($part) );
        $self->response;
    }
    $self->_send( pack 'N2', op_close_blob, $r->{object} );
    $self->response;
    return $r->{blob_id};
}

# the same step by step, for streamed BLOBs. create_blob: ( handle, id )
sub create_blob {
    my ( $self, $tr ) = @_;
    $self->_send( pack( 'N', op_create_blob2 ) . _str('') . pack 'N3', $tr, 0, 0 );
    return @{ $self->response }{qw(object blob_id)};
}

sub open_blob {
    my ( $self, $tr, $id ) = @_;
    $self->_send( pack( 'N', op_open_blob2 ) . _str('') . pack( 'N', $tr ) . $id );
    return $self->response->{object};
}

sub blob_info {
    my ( $self, $blob, $items, $size ) = @_;
    $self->_send( pack( 'N3', op_info_blob, $blob, 0 ) . _str($items) . pack 'N', $size );
    return $self->response->{data};
}

# ( the next bytes, true at the end )
sub get_segments {
    my ( $self, $blob ) = @_;
    $self->_send( pack 'N4', op_get_segment, $blob, 65000, 0 );
    my $r = $self->response;
    return ( join( '', unpack '(v/a*)*', $r->{data} ), $r->{object} == 2 );
}

sub put_segment {
    my ( $self, $blob, $data ) = @_;
    $self->_send( pack( 'N3', op_put_segment, $blob, length $data ) . _str($data) );
    $self->response;
    return 1;
}

sub end_blob {
    my ( $self, $blob, $cancel ) = @_;
    $self->_send( pack 'N2', $cancel ? op_cancel_blob : op_close_blob, $blob );
    $self->response;
    return 1;
}

sub _close_blob {
    my ( $self, $blob ) = @_;
    $self->{out} .= pack 'N2', op_close_blob, $blob;
    $self->{pending}++;
    return;
}

# ---- ARRAY columns (an id: 8 bytes), with a slice description (SDL) ----

# the $count elements of an array: those of a column of $type (a key of %TYPES),
# or text without it. $size: their bytes in the SDL's type.
sub get_slice {
    my ( $self, $tr, $id, $sdl, $type, $size, $count ) = @_;
    $self->_send( pack( 'N2', op_get_slice, $tr ) . $id . pack( 'N', $count * $size )
            . _str($sdl) . pack 'N2', 0, 0 );    # (no parameters, no slice)
    $self->_drain;
    my $op = $self->_op;
    if ( $op == op_response ) {    # an error
        $self->_raise( $self->_response );
        $self->_unexpected($op);
    }
    $self->_unexpected($op) unless $op == op_slice;
    my ( undef, $bytes ) = $self->_ints(2);
    $self->_unexpected($op) unless $bytes == $count * $size;
    return [ map { $self->_string } 1 .. $count ] unless $type;
    my ( undef, $wire_size, $format ) = @{ $TYPES{$type} };
    my $data = $self->_take( $count * $wire_size );
    return [ map {
        my @v = unpack $format, substr $data, $_ * $wire_size, $wire_size;
        @v > 1 ? \@v : $v[0];
    } 0 .. $count - 1 ];
}

# store a new array of text elements; returns its id
sub put_slice {
    my ( $self, $tr, $sdl, $elements, $size ) = @_;
    my $bytes = @$elements * $size;
    $self->_send( pack( 'N2', op_put_slice, $tr ) . "\0" x 8 . pack( 'N', $bytes ) . _str($sdl)
            . pack( 'N2', 0, $bytes ) . join '', map { _str($_) } @$elements );
    return $self->response->{blob_id};
}

# An exception that is not from here, such as the die of a program's own
# signal handler (a timeout with alarm), leaves an answer half read. The next
# request would take the rest for its own answer, so the connection is closed.
for my $name ( qw(ping start_transaction end_transaction prepare_transaction transaction_info
    prepare statement_info database_info execute execute_immediate batch_create
    batch_execute fetch set_cursor read_blob write_blob events que_events cancel_events free
    detach drop_database service_detach service_start service_info
    create_blob open_blob blob_info get_segments put_segment end_blob get_slice put_slice) )
{
    no strict 'refs';
    no warnings 'redefine';
    my $code = \&$name;
    *$name = sub {
        my ( $self, $list ) = ( $_[0], wantarray );
        my ( @result, $error );
        {
            local $@;
            local $self->{busy} = 1;    # for cancel, and for when_idle
            eval { @result = $list ? &$code : scalar &$code; 1 } and last;
            $error = $@;
        }
        delete $self->{cancel};    # too late for it
        if ( !$self->{busy} && $self->{later} ) {
            my @later = @{ delete $self->{later} };
            $_->() for @later;
        }
        if ( defined $error ) {
            $self->close unless ref $error && eval { $error->isa('DBD::FirebirdPP::Error') };
            die $error;
        }
        return $list ? @result : $result[0];
    };
}

# ---- messages: the values of a row ----

# the types, by their SQL type: the BLR (a string or a function of the
# column), and the wire format: [ bytes, format of unpack ]
my $scaled = sub { my ($blr) = @_; return sub { chr($blr) . pack 'c', $_[0]{scale} } };
%TYPES = (
    452 => [ sub { pack 'C v2', 15, $_[0]{charset}, $_[0]{bytes} } ],    # CHAR
    448 => [ sub { pack 'C v2', 38, $_[0]{charset}, $_[0]{bytes} } ],    # VARCHAR
    500   => [ $scaled->(7),  4, 'l>' ],                                 # SMALLINT
    496   => [ $scaled->(8),  4, 'l>' ],                                 # INTEGER
    580   => [ $scaled->(16), 8, 'q>' ],                                 # BIGINT
    482   => [ chr 10, 4,  'f>' ],                                       # FLOAT
    480   => [ chr 27, 8,  'd>' ],                                       # DOUBLE PRECISION
    530   => [ chr 11, 8,  'd>' ],
    570   => [ chr 12, 4,  'l>' ],                                       # DATE
    560   => [ chr 13, 4,  'N' ],                                        # TIME
    510   => [ chr 35, 8,  'l> N' ],                                     # TIMESTAMP
    32756 => [ chr 28, 8,  'N N' ],                                      # TIME WITH TIME ZONE
    32750 => [ chr 30, 12, 'N N l>' ],                                   # (with its offset)
    32754 => [ chr 29, 12, 'l> N N' ],                                   # TIMESTAMP WITH TIME ZONE
    32748 => [ chr 31, 16, 'l> N N l>' ],
    32764 => [ chr 23, 4,  'C' ],                                        # BOOLEAN
    # BLOB: with its subtype and character set. As a mere quad (what ARRAY is)
    # Firebird 6.0 does not keep a temporary one for the client.
    520   => [ sub { pack 'C v2', 17, map { $_ & 0xffff } @{ $_[0] }{qw(subtype scale)} }, 8, 'a8' ],
    540   => [ pack( 'C c', 9, 0 ), 8, 'a8' ],                           # ARRAY
);

# the BLR of a message: each value and its NULL indicator
sub message_blr {
    my (@types) = @_;
    return pack( 'C4 v', 5, 2, 4, 0, 2 * @types ) . join( '', map { "$_\x07\0" } @types )
        . "\xff\x4c";
}

sub _blr {
    my ($columns) = @_;
    return $columns->[0]{blr} ||= message_blr( map {
        my $c = $_;
        my $type = $TYPES{ $c->{as} } or _fail("unsupported column type $c->{as}");
        ref $type->[0] ? $type->[0]->($c) : $type->[0];
    } @$columns );
}

# one message: the NULLs as a bitmap, then the other values. A value of
# several numbers is an array.
sub _row {
    my ( $self, $columns ) = @_;
    my $nulls = $self->_take( 4 * int( ( @$columns + 31 ) / 32 ) );
    my @row;
    my $i = -1;
    for my $c (@$columns) {
        $i++;
        if ( vec $nulls, $i, 1 ) {
            push @row, undef;
            next;
        }
        my ( undef, $size, $format ) = @{ $TYPES{ $c->{as} } };
        if ($size) {
            my @v = unpack $format, $self->_take($size);
            push @row, @v > 1 ? \@v : $v[0];
        }
        elsif ( $c->{as} == 452 ) {
            push @row, $self->_take_padded( $c->{bytes} );
        }
        else {
            push @row, $self->_string;
        }
    }
    return \@row;
}

# ---- packets ----

# a counted string, and padding to 4 bytes
sub _str {
    my ($s) = @_;
    return pack( 'N', length $s ) . $s . "\0" x ( -length($s) & 3 );
}

# a DPB; version 2 has room for long values
sub _dpb {
    my @items = grep { defined $_->[1] } @_;
    my $long = grep { length $_->[1] > 255 } @items;
    return chr( $long ? 2 : 1 ) . join '', map { pack $long ? 'C V/a*' : 'C C/a*', @$_ } @items;
}

# the SPB of a service attach: version 3, whose values have 4-byte lengths
sub _spb {
    return chr(3) . join '', map { pack 'C V/a*', @$_ } grep { defined $_->[1] } @_;
}

sub _send { $_[0]{out} .= $_[1]; return }

sub _flush {
    my ($self) = @_;
    return unless length $self->{out};
    $self->_lost(isc_net_write_err) unless $self->{socket};
    local $self->{flushing} = 1;
    my $data = $self->{out};
    $self->{out} = '';
    $self->_write($data);
    $self->_flush_cancel while $self->{cancel};
    return;
}

sub _write {
    my ( $self, $data ) = @_;
    if ( my $deflate = $self->{deflate} ) {
        my $out = '';
        my $status = $deflate->deflate( $data, $out );
        $status = $deflate->flush( $out, Compress::Raw::Zlib::Z_SYNC_FLUSH() )
            if $status == Compress::Raw::Zlib::Z_OK();
        $self->_lost( isc_net_write_err, "zlib: $status" ) unless $status == Compress::Raw::Zlib::Z_OK();
        $data = $out;
    }
    $data = $self->{enc}->crypt($data) if $self->{enc};

    # an error, not a signal, if the server closed the connection
    local $SIG{PIPE} = 'IGNORE';
    my $pos = 0;
    while ( $pos < length $data ) {
        my $n = syswrite $self->{socket}, $data, length($data) - $pos, $pos;
        if ( defined $n ) { $pos += $n }
        elsif ( !$!{EINTR} ) { $self->_lost( isc_net_write_err, "$!" ) }
    }
    return;
}

# at least $n bytes from $self->{pos} on
sub _need {
    my ( $self, $n ) = @_;
    return if length( $self->{in} ) - $self->{pos} >= $n;
    $self->_flush;
    $self->_lost(isc_net_read_err) unless $self->{socket};
    substr $self->{in}, 0, $self->{pos}, '';
    $self->{pos} = 0;
    while ( length $self->{in} < $n ) {
        my $data;
        my $got = sysread $self->{socket}, $data, $READ_SIZE;
        if ( !defined $got ) {
            next if $!{EINTR};
            $self->_lost( isc_net_read_err, "$!" );
        }
        $self->_lost(isc_net_read_err) unless $got;
        $data = $self->{dec}->crypt($data) if $self->{dec};
        $self->{in} .= $self->{inflate} ? $self->_inflate($data) : $data;
    }
    return;
}

sub _take {
    my ( $self, $n ) = @_;
    $self->_need($n) if length( $self->{in} ) - $self->{pos} < $n;
    my $data = substr $self->{in}, $self->{pos}, $n;
    $self->{pos} += $n;
    return $data;
}

sub _take_padded {
    my ( $self, $n ) = @_;
    return substr $self->_take( ( $n + 3 ) & ~3 ), 0, $n;
}

sub _ints   { my ( $self, $n ) = @_; return unpack 'l>*', $self->_take( 4 * $n ) }
sub _string { my ($self) = @_; return $self->_take_padded( unpack 'N', $self->_take(4) ) }

# the next operation
sub _op {
    my ($self) = @_;
    while (1) {
        my ($op) = $self->_ints(1);
        next if $op == op_dummy;
        if ( $op == op_crypt_key_callback ) {
            $self->close;
            _fail('the database is encrypted and asks for a key, which this driver does not support');
        }
        return $op;
    }
}

# the rest of op_response
sub _response {
    my ($self) = @_;
    my ($object) = $self->_ints(1);
    my %r = ( object => $object, blob_id => $self->_take(8), data => $self->_string );
    $r{status} = $self->_status;
    return \%r;
}

sub _status {
    my ($self) = @_;
    my @status;
    while (1) {
        my ($arg) = $self->_ints(1);
        last if $arg == arg_end;
        my $text = $arg == arg_string || $arg == arg_interpreted || $arg == arg_sql_state;
        push @status, $arg, $text ? $self->_string : $self->_ints(1);
    }
    return \@status;
}

# the answers to what free() and the like sent
sub _drain {
    my ($self) = @_;
    while ( $self->{pending} ) {
        $self->{pending}--;
        my $op = $self->_op;
        $self->_unexpected($op) unless $op == op_response;
        $self->_response;
    }
    return;
}

# the answer of the server to a request; an error dies
sub response {
    my ($self) = @_;
    $self->_drain;
    my $op = $self->_op;
    $self->_unexpected($op) unless $op == op_response;
    my $r = $self->_response;
    $self->_raise($r);
    return $r;
}

# ---- errors ----

sub _raise {
    my ( $self, $r ) = @_;
    my $status = $r->{status};
    DBD::FirebirdPP::Error->throw(@$status)
        if @$status && $status->[0] == arg_gds && $status->[1];
    return;
}

# the connection is of no use after these two
sub _lost {
    my ( $self, $code, $reason ) = @_;
    $self->close;
    DBD::FirebirdPP::Error->throw( arg_gds, isc_network_error, arg_string, $self->{host},
        arg_gds, $code, ( defined $reason ? ( arg_interpreted, $reason ) : () ) );
}

sub _unexpected {
    my ( $self, $op ) = @_;
    $self->close;
    return _fail("unexpected answer of the server (operation $op); the connection is closed");
}

sub _fail { my ($text) = @_; die DBD::FirebirdPP::Error->new( arg_interpreted, $text ) }

# ----------------------------------------------------------------------

package DBD::FirebirdPP::Wire::Events;

# the connection that the server sends events on: it only reads, and keeps
# what it has read until a whole event is there, so that a signal handler can
# take the events that have come without waiting

use strict;
use warnings;

sub new {
    my ( $class, $socket ) = @_;
    $socket->blocking(0);
    return bless { socket => $socket, in => '' }, $class;
}

sub socket { return $_[0]{socket} }
sub alive  { return $_[0]{socket} ? 1 : 0 }

sub close {
    my ($self) = @_;
    my $socket = delete $self->{socket} or return;
    CORE::close($socket);
    return;
}

# read what has come, waiting at most $timeout seconds (undef: until
# something comes); false if the connection is gone
sub read {
    my ( $self, $timeout ) = @_;
    my $socket = $self->{socket} or return 0;
    my $in = '';
    vec( $in, fileno $socket, 1 ) = 1;
    my $n = select( my $ready = $in, undef, undef, $timeout );
    return 1 if $n == 0 || ( $n < 0 && $!{EINTR} );
    while (1) {
        my $got = sysread $socket, my $data, 65536;
        if ( !defined $got ) {
            return 1 if $!{EAGAIN} || $!{EWOULDBLOCK};
            next if $!{EINTR};
            $self->close;
            return 0;
        }
        if ( !$got ) {
            $self->close;
            return 0;
        }
        $self->{in} .= $data;
    }
}

# the next whole event of what was read: [ id, block ], or nothing
sub take {
    my ($self) = @_;
    while ( length $self->{in} >= 4 ) {
        my $op = unpack 'N', $self->{in};
        if ( $op == DBD::FirebirdPP::Wire::op_dummy() ) {
            substr $self->{in}, 0, 4, '';
            next;
        }
        if ( $op != DBD::FirebirdPP::Wire::op_event() ) {    # the server has gone
            $self->{in} = '';
            $self->close;
            return;
        }
        return if length $self->{in} < 12;
        my $n    = unpack 'x8 N', $self->{in};
        my $size = 12 + ( ( $n + 3 ) & ~3 ) + 12;
        return if length $self->{in} < $size;
        my $block = substr $self->{in}, 12, $n;
        my $id = unpack 'N', substr $self->{in}, $size - 4, 4;
        substr $self->{in}, 0, $size, '';
        return [ $id, $block ];
    }
    return;
}

package DBD::FirebirdPP::Error;

use strict;
use warnings;

use overload '""' => sub { $_[0]{text} }, 'bool' => sub { 1 }, fallback => 1;

use constant { isc_random => 335544382, isc_sqlerr => 335544436 };

# from a status vector: the text, SQLCODE and SQLSTATE, as the client library
# has them
sub new {
    my ( $class, @status ) = @_;
    require DBD::FirebirdPP::Messages;
    my ( @lines, $state, $mapped, $exact );
    my $first = $status[0] == 1 ? $status[1] : 0;
    my $sqlcode;
    while (@status) {
        my ( $type, $value ) = splice @status, 0, 2;
        if ( $type == 19 ) { $state = $value }    # arg_sql_state
        elsif ( $type == 5 ) { push @lines, $value }
        elsif ( $type == 1 || $type == 18 ) {
            my @args;
            push @args, ( splice @status, 0, 2 )[1]
                while @status && ( $status[0] == 2 || $status[0] == 4 );
            $sqlcode = $args[0] if $type == 1 && $value == isc_sqlerr && !defined $sqlcode;
            my $m = DBD::FirebirdPP::Messages::get($value);
            push @lines, $m ? _format( $m->[2], @args ) : "unknown ISC error $value";
            if ( $type == 1 && $m && length $m->[1] && !$exact
                && $value != isc_random && $value != isc_sqlerr && $m->[1] ne '00000' )
            {
                $mapped = $m->[1];
                $exact  = $mapped !~ /^(?:22000|42000|HY000)\z/;    # not a general one
            }
        }
        else { push @lines, "error $value" }
    }

    # the message of the SQLCODE comes first
    if ($first) {
        my $m = DBD::FirebirdPP::Messages::get($first);
        $sqlcode = $m && length $m->[0] ? $m->[0] : -999 unless defined $sqlcode;
        my $text = DBD::FirebirdPP::Messages::get(
            0x14000000 | ( $sqlcode < 0 ? 13 << 16 | 1000 + $sqlcode : 14 << 16 | $sqlcode ) );
        unshift @lines, $text ? _format( $text->[2] ) : "SQLCODE $sqlcode";
    }
    return bless {
        sqlcode => $sqlcode || -1,
        state   => $state || $mapped || 'HY000',
        text    => join( "\n-", @lines ),
        gds     => $first,
    }, $class;
}

sub throw { my $class = shift; die $class->new(@_) }

sub _format {
    my ( $text, @args ) = @_;

    # a server of Firebird 6.0 sends names in quotes, which the text has too
    my %quoted = map { $_ => 1 } grep { ( $args[ $_ - 1 ] // '' ) =~ /^".*"\z/s } 1 .. @args;
    $text =~ s/"\@(\d)"/$quoted{$1} ? "\@$1" : qq{"\@$1"}/ge;
    $text =~ s/\@(\d)/defined $args[ $1 - 1 ] ? $args[ $1 - 1 ] : ''/ge;
    return $text;
}

1;

__END__

=head1 NAME

DBD::FirebirdPP::Wire - the Firebird wire protocol

=head1 DESCRIPTION

Part of L<DBD::FirebirdPP>: a connection to a Firebird server (protocol
versions 13 to 18, Firebird 3.0 and later) over TCP, with the login,
encryption, transactions, statements, BLOBs and arrays. Its interface is internal.

=cut
