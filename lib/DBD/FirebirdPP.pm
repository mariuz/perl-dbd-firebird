#
#   DBD::FirebirdPP - DBI driver for Firebird in Perl only
#
#   Copyright (c) 2026 the DBD::Firebird authors
#
#   You may distribute under the terms of either the GNU General Public
#   License or the Artistic License, as specified in the Perl README file.
#

package DBD::FirebirdPP;

use 5.010;
use strict;
use warnings;

use Carp ();
use Config ();
use DBI 1.41 ();

use DBD::Firebird::Driver ();
use DBD::FirebirdPP::Wire ();

our $VERSION = '0.01';

our $drh;
our ( $err, $errstr, $sqlstate ) = ( 0, '', '' );

sub driver {
    return $drh if $drh;
    my ( $class, $attr ) = @_;
    die "DBD::FirebirdPP needs a perl with 64-bit integers\n" if $Config::Config{ivsize} < 8;

    $drh = DBI::_new_drh(
        "${class}::dr",
        {   Name        => 'FirebirdPP',
            Version     => $VERSION,
            Err         => \$err,
            Errstr      => \$errstr,
            State       => \$sqlstate,
            Attribution => "DBD::FirebirdPP $VERSION (pure Perl)",
        }
    );
    return $drh;
}

sub CLONE { undef $drh }

# there is no client library: what its version would be is the version of
# Firebird whose protocol this driver speaks
sub fb_api_ver           { return 50 }
sub event_callbacks      { return DBD::FirebirdPP::Event::_has_callbacks() }
sub client_major_version { return 5 }
sub client_minor_version { return 0 }
sub client_version       { return '5.0' }

# the class methods of DBD::Firebird; they croak on an error
sub create_database {
    my ( $class, $params ) = @_;
    Carp::croak("Usage: $class->create_database( { params...} )")
        unless @_ == 2 && ref $params eq 'HASH';
    Carp::croak("Required parameter 'db_path' not supplied") unless defined $params->{db_path};
    _attached( '', $params, 1,
        ( $params->{page_size} ? [ 4, pack 'V', $params->{page_size} ] : () ),
        ( defined $params->{character_set} ? [ 68, $params->{character_set} ] : () ),
        [ 65, pack 'V', $params->{dialect} || 3 ] );
    return;
}

sub gfix {
    my ( $class, $params ) = @_;
    Carp::croak("Usage: $class->gfix( { params...} )")
        unless @_ == 2 && ref $params eq 'HASH';
    Carp::croak('Missing db_path') unless defined $params->{db_path};
    _attached( 'gfix: ', $params, 0,
        ( $params->{buffers} ? [ 5, pack 'V', $params->{buffers} ] : () ),
        ( defined $params->{forced_writes}
            ? [ 24, pack 'V', $params->{forced_writes} ? 1 : 0 ] : () ) );
    return;
}

# the services API: DBD::Firebird::Service, with these functions
sub service {
    my ( $class, $params ) = @_;
    require DBD::Firebird::Service;
    return DBD::Firebird::Service->new( $class, $params );
}

# the connection to the service manager. The SPB comes from
# DBD::Firebird::Service, as for a client library: the password goes to the
# login instead. The handle is the connection; errors are thrown.
sub _service_attach {
    my ( $name, $spb ) = @_;
    my ( $host, $port, $service ) = DBD::FirebirdPP::dr::_parse_database($name);
    my ( %value, @items );
    my $pos = 2;    # isc_spb_version, isc_spb_current_version
    while ( $pos + 2 <= length $spb ) {
        my ( $tag, $value ) = unpack "x$pos C C/a*", $spb;
        $pos += 2 + length $value;
        $value{$tag} = $value;
        push @items, [ $tag, $value ] unless $tag == 29;    # isc_spb_password
    }
    return _service_call(
        sub {
            DBD::FirebirdPP::Wire->connect(
                host => $host, port => $port, database => $service, service => 1,
                user => $value{28}, password => $value{29}, dpb => \@items,
            );
        } );
}

sub _service_detach { my ($wire) = @_; return _service_call( sub { $wire->service_detach } ) }
sub _service_start  { my ( $wire, $spb ) = @_; return _service_call( sub { $wire->service_start($spb) } ) }

sub _service_query {
    my ( $wire, $send, $items, $size ) = @_;
    return _service_call( sub { $wire->service_info( $send, $items, $size ) } );
}

# the error as the message of a croak, as the other drivers give it
sub _service_call {
    my ($code) = @_;
    my $result;
    my $ok = eval { local $SIG{__DIE__}; $result = $code->(); 1 };
    return $result if $ok;
    my $error = $@;

    # anything else, such as the die of a signal handler, is passed on as it is
    die $error unless ref $error && eval { $error->isa('DBD::FirebirdPP::Error') };
    ( my $text = "$error" ) =~ s/\s+\z//;
    Carp::croak($text);
}

# connect with these DPB items, which do the work, and disconnect
sub _attached {
    my ( $prefix, $params, $create, @dpb ) = @_;
    my ( $host, $port, $path ) = DBD::FirebirdPP::dr::_parse_database( $params->{db_path} );
    my ( $user, $password ) = map { _bytes($_) } @{$params}{qw(user password)};
    $user     = $ENV{ISC_USER}     unless defined $user;
    $password = $ENV{ISC_PASSWORD} unless defined $password;
    my $ok = eval {
        local $SIG{__DIE__};
        DBD::FirebirdPP::Wire->connect(
            host => $host, port => $port, database => _bytes($path), create => $create,
            user => $user, password => $password,
            dpb  => [ [ 77, '' ], [ 28, $user ], [ 63, pack 'V', $params->{dialect} || 3 ], @dpb ],
        )->detach;
        1;
    };
    Carp::croak( $prefix . $@ ) unless $ok;
    return;
}

sub _bytes {
    my ($v) = @_;
    return undef unless defined $v;
    $v = "$v";
    utf8::encode($v) if utf8::is_utf8($v);
    return $v;
}

# run a call of the protocol; an error is set in the handle
sub _try {
    my ( $h, $code ) = @_;
    my $result;
    return $result if eval { local $SIG{__DIE__}; $result = $code->(); 1 };
    return _set_error( $h, $@ );
}

sub _set_error {
    my ( $h, $e ) = @_;
    $h->set_err( ref $e ? @{$e}{qw(sqlcode text state)} : ( -1, $e, 'HY000' ) );
    return;
}

# ----------------------------------------------------------------------

package DBD::FirebirdPP::dr;

use strict;
use warnings;

our $imp_data_size = 0;

# connection options of the DSN or connect(): [ DPB item, is a number ]
my %DPB_OPTIONS = (
    ib_charset           => [ 48,  0 ],
    ib_role              => [ 60,  0 ],
    ib_cache             => [ 5,   1 ],
    ib_dbkey_scope       => [ 13,  1 ],
    ib_session_time_zone => [ 91,  0 ],
    ib_set_bind          => [ 93,  0 ],
    ib_decfloat_round    => [ 94,  0 ],
    ib_decfloat_traps    => [ 95,  0 ],
    ib_parallel_workers  => [ 100, 1 ],
    ib_search_path       => [ 105, 0 ],
);

sub connect {
    my ( $drh, $dsn, $user, $pass, $attr ) = @_;
    $attr = DBD::Firebird::Common::_ib_names( $attr || {} );

    # the DSN as the XS driver reads it; its parameters by their ib_ names
    my $p = {};
    DBD::Firebird::Common->_OdbcParse( $dsn, $p, \@DBD::Firebird::Common::DSN_KEYS );
    $p = DBD::Firebird::Common::_ib_names($p);
    my $db = $p->{database} || $ENV{ISC_DATABASE};
    return $drh->set_err( -1, 'no database in the DSN', 'HY000' )
        unless defined $db && length $db;
    my ( $host, $port, $path ) = _parse_database($db);

    $user = $ENV{ISC_USER}     unless defined $user && length $user;
    $pass = $ENV{ISC_PASSWORD} unless defined $pass && length $pass;
    my $option  = sub { defined $p->{ $_[0] } ? $p->{ $_[0] } : $attr->{ $_[0] } };
    my $dialect = $option->('ib_dialect') || 3;
    Carp::croak('Positive timeout required')
        if defined $p->{timeout} && !( $p->{timeout} > 0 );

    my $bytes = \&DBD::FirebirdPP::_bytes;
    my @dpb = (
        [ 77, '' ],    # the strings are UTF-8
        [ 28, defined $user ? $bytes->($user) : undef ],
        [ 63, pack 'V', $dialect ],
        [ 71, pack 'V', $$ ],
        [ 74, $bytes->($0) ],
    );
    for my $name ( sort keys %DPB_OPTIONS ) {
        my $value = $option->($name);
        next unless defined $value && length $value;
        my ( $item, $is_int ) = @{ $DPB_OPTIONS{$name} };
        push @dpb, [ $item, $is_int ? pack( 'V', $value ) : $bytes->($value) ];
    }
    my $triggers = $option->('ib_db_triggers');
    push @dpb, [ 72, "\1" ] if defined $triggers && !$triggers;

    # fb_config: the entries of firebird.conf that the client library would use
    my %config;
    for ( split /[\r\n;]+/, $option->('ib_config') // '' ) {
        $config{ lc $1 } = $2 if /^\s*(\w+)\s*=\s*(.*?)\s*\z/;
    }
    my $list = sub { defined $config{ $_[0] } ? [ split /[\s,]+/, $config{ $_[0] } ] : undef };

    my $wire = DBD::FirebirdPP::_try( $drh, sub {
        DBD::FirebirdPP::Wire->connect(
            host               => $host,
            port               => $port,
            database           => $bytes->($path),
            user               => defined $user ? $bytes->($user) : undef,
            password           => defined $pass ? $bytes->($pass) : undef,
            timeout            => $p->{timeout},
            dpb                => \@dpb,
            wire_crypt         => $config{wirecrypt},
            compress           => ( $config{wirecompression} // q{} ) =~ /^(?:true|yes|y|1|on)\z/i ? 1 : 0,
            wire_crypt_plugins => $list->('wirecryptplugin'),
            auth_plugins       => $list->('authclient'),
        );
    } ) or return;

    my ($name) = $dsn =~ /(db=[^;]+)/;
    $name ||= "db=$db";
    my ( $outer, $dbh ) = DBI::_new_dbh( $drh, { Name => $name } );
    $dbh->{fbpp_wire}    = $wire;
    $dbh->{fbpp_dialect} = $dialect;
    $dbh->{fbpp_sths}    = {};
    $dbh->{fbpp_ddl}     = 0;
    $dbh->{fbpp_cursors} = 0;
    $dbh->{ib_charset}   = $option->('ib_charset');
    $dbh->{fbdrv_tpb}    = '';    # from fb_set_tx_param
    $dbh->{$_} = 0 for qw(ib_enable_utf8 ib_bignum ib_softcommit ib_dbi_metadata ib_auto_returning);
    $dbh->{ib_embedded}        = '';
    $dbh->{ib_dateformat}      = '%x';
    $dbh->{ib_timeformat}      = '%X';
    $dbh->{ib_timestampformat} = '%c';
    $dbh->STORE( Active => 1 );
    return $outer;
}

# host, port and path of host:path, host/port:path, [IPv6]/port:path or
# inet://host:port/path; without a host the local one
sub _parse_database {
    my ($db) = @_;
    my ( $host, $port, $path );
    if ( $db =~ m{^inet[46]?://(?:(\[[^\]]+\]|[^/:]+)(?::(\w+))?)?/(.+)\z}is ) {
        ( $host, $port, $path ) = ( $1, $2, $3 );
    }
    elsif ( $db =~ m{^(\[[^\]]+\]|[^/\\:]{2,})(?:/(\w+))?:(.+)\z}s ) {    # (not C:\...)
        ( $host, $port, $path ) = ( $1, $2, $3 );
    }
    else { $path = $db }
    $host = 'localhost' unless defined $host;
    $host =~ s/^\[(.*)\]\z/$1/;
    return ( $host, $port || 3050, $path );
}

sub data_sources { return () }

sub disconnect_all { }

# ----------------------------------------------------------------------

package DBD::FirebirdPP::db;

use strict;
use warnings;
use Scalar::Util ();

# the methods shared with the other drivers
BEGIN { DBD::Firebird::Driver->install('DBD::FirebirdPP') }

our $imp_data_size = 0;

sub _start_tx {
    my ( $dbh, $h ) = @_;
    return 1 if defined $dbh->{fbpp_tr};
    my $tr = DBD::FirebirdPP::_try( $h,
        sub { $dbh->{fbpp_wire}->start_transaction( $dbh->{fbdrv_tpb} ) } );
    return unless defined $tr;
    $dbh->{fbpp_tr} = $tr;
    $dbh->{fbdrv_tr_serial}++;
    $dbh->{fbdrv_open_blobs} = 0;
    return 1;
}

# the transaction ends: the open cursors with it, and after DDL also the
# prepared statements, which would keep their tables in use. fb_softcommit
# keeps the transaction (unless $hard).
sub _end_tx {
    my ( $dbh, $h, $commit, $hard ) = @_;
    my $ddl = $dbh->{fbpp_ddl};
    $dbh->{fbpp_ddl} = 0;
    my $tr = $dbh->{fbpp_tr};
    return 1 unless defined $tr;
    my $how = $commit ? 'commit' : 'rollback';
    my $retain = $dbh->{ib_softcommit} && !$ddl && !$hard;
    if ($retain) {
        $how .= '_retaining';
    }
    else {
        for my $sth ( grep { defined } values %{ $dbh->{fbpp_sths} } ) {
            if ($ddl) {
                DBD::FirebirdPP::st::_drop($sth);
                $sth->STORE( Active => 0 );
            }
            elsif ( $sth->{fbpp_open} ) {
                DBD::FirebirdPP::st::_close_cursor( $sth, $dbh );
                $sth->STORE( Active => 0 );
            }
        }
    }
    my $ok = DBD::FirebirdPP::_try( $h, sub { $dbh->{fbpp_wire}->end_transaction( $tr, $how ) } );
    $dbh->{fbpp_tr} = undef if $ok && !$retain || !$dbh->{fbpp_wire}{socket};
    return $ok;
}

# under AutoCommit: commit once no cursor is open (after DDL: at once)
sub _auto_commit {
    my ( $dbh, $h ) = @_;
    return 1 unless $dbh->{AutoCommit};
    return 1 if $dbh->{fbdrv_hold};    # a query of the driver within a statement
    return 1 if $dbh->{fbpp_cursors} && !$dbh->{fbpp_ddl} && !$dbh->{ib_softcommit};
    return _end_tx( $dbh, $h, 1 );
}

# for DBD::Firebird::Driver
sub _tr_active { return defined $_[0]{fbpp_tr} }

sub _info {
    my ( $dbh, $kind, $request, $size ) = @_;
    return DBD::FirebirdPP::_try( $dbh, sub {
        my $wire = $dbh->{fbpp_wire} or die "Database disconnected\n";
        return _info_call( $size, sub {
            return $kind eq 'database' ? $wire->database_info( $request, $_[0] )
                : $wire->transaction_info( $dbh->{fbpp_tr}, $request, $_[0] );
        } );
    } );
}

# call an info function with a growing size until the whole reply fits
sub _info_call {
    my ( $size, $call ) = @_;
    while (1) {
        my $items = DBD::Firebird::Driver::info_items( $call->($size) );
        return $items || [] if $items || $size >= 32767;
        $size = $size * 4 > 32767 ? 32767 : $size * 4;
    }
}

sub commit {
    my ($dbh) = @_;
    if ( $dbh->{AutoCommit} ) {
        warn "commit ineffective with AutoCommit enabled" if $dbh->FETCH('Warn');
        return 1;
    }
    return _end_tx( $dbh, $dbh, 1 );
}

sub rollback {
    my ($dbh) = @_;
    if ( $dbh->{AutoCommit} ) {
        warn "rollback ineffective with AutoCommit enabled" if $dbh->FETCH('Warn');
        return 1;
    }
    return _end_tx( $dbh, $dbh, 0 );
}

sub do {
    my ( $dbh, $statement, $attr, @params ) = @_;
    my $sth = $dbh->prepare( $statement, $attr ) or return undef;
    my $rv = $sth->execute(@params);
    return undef unless defined $rv;
    $sth->finish if $sth->FETCH('Active');    # (a RETURNING)
    return $rv;
}

sub prepare {
    my ( $dbh, $statement, $attr ) = @_;
    return $dbh->set_err( -1, 'Database disconnected', 'HY000' ) unless $dbh->{fbpp_wire};
    $attr = DBD::Firebird::Common::_ib_names( ref $attr eq 'HASH' ? $attr : {} );

    my $sql = $statement;
    my $auto;
    if ( $dbh->{ib_auto_returning} && $statement =~ /^\s*INSERT\b/i ) {
        my $with = _auto_returning_sql( $dbh, $statement );
        ( $sql, $auto ) = ( $with, 1 ) if defined $with;
    }

    my ( $outer, $sth ) = DBI::_new_sth( $dbh, { Statement => $statement } );
    $sth->{fbpp_auto} = $auto;
    $sth->{ib_blob_stream} = $attr->{ib_blob_stream} ? 1 : 0;
    $sth->{ib_scrollable}  = $attr->{ib_scrollable}  ? 1 : 0;
    $sth->{fbpp_dbh} = $dbh;
    Scalar::Util::weaken( $sth->{fbpp_dbh} );
    for my $name (qw(ib_dateformat ib_timeformat ib_timestampformat)) {
        $sth->{$name} = $dbh->{$name};
        for my $value ( $attr->{ib_time_all}, $attr->{$name} ) {
            $sth->{$name} = $value if _is_format($value);
        }
    }
    $sth->{ib_timeout} =
        exists $attr->{ib_timeout} ? _timeout( $dbh, $attr->{ib_timeout} ) : $dbh->{ib_timeout};
    for my $k ( grep { !/^ib_/ } keys %$attr ) {    # ChopBlanks ...
        $sth->STORE( $k, $attr->{$k} );
    }

    DBD::FirebirdPP::st::_prepare( $sth, $dbh, $sql ) or return;
    $dbh->{fbpp_sths}{ Scalar::Util::refaddr($sth) } = $sth;
    Scalar::Util::weaken( $dbh->{fbpp_sths}{ Scalar::Util::refaddr($sth) } );
    return $outer;
}

# fb_timeout in milliseconds
sub _timeout {
    my ( $dbh, $value ) = @_;
    my $ms = int( $value || 0 );
    Carp::croak('fb_timeout: the timeout must not be negative') if $ms < 0;
    Carp::croak('fb_timeout needs a server of Firebird 4.0 or later')
        if $ms > 0 && $dbh && $dbh->{fbpp_wire} && $dbh->{fbpp_wire}->protocol < 16;
    return $ms;
}

# the first phase of a two-phase commit: commit or rollback ends it
sub fb_prepare_transaction {
    my ($dbh) = @_;
    my $why = $dbh->{AutoCommit} ? 'AutoCommit is on'
        : !_tr_active($dbh) ? 'no transaction is active' : undef;
    if ($why) {
        $dbh->set_err( 2, "fb_prepare_transaction: $why", 'HY000' );
        return 0;
    }
    return DBD::FirebirdPP::_try( $dbh,
        sub { $dbh->{fbpp_wire}->prepare_transaction( $dbh->{fbpp_tr} ) } ) ? 1 : 0;
}

# cancel what runs on the connection, from a signal handler
sub _cancel {
    my ( $dbh, $h ) = @_;
    return 0 unless $dbh && $dbh->{fbpp_wire};
    return DBD::FirebirdPP::_try( $h, sub { $dbh->{fbpp_wire}->cancel } ) ? 1 : 0;
}

sub fb_cancel { return _cancel( $_[0], $_[0] ) }

# a BLOB to write piece by piece
*ib_blob_create = \&fb_blob_create;
sub fb_blob_create { return DBD::FirebirdPP::Blob->_create( $_[0] ) }

*ib_drop_database = \&fb_drop_database;
sub fb_drop_database {
    my ($dbh) = @_;
    return 0 unless $dbh->{fbpp_wire};
    $dbh->STORE( Active => 0 );
    _end_tx( $dbh, $dbh, 0, 1 ) or return 0;
    for my $sth ( grep { defined } values %{ $dbh->{fbpp_sths} } ) {
        DBD::FirebirdPP::st::_drop($sth);
    }
    DBD::FirebirdPP::_try( $dbh, sub { $dbh->{fbpp_wire}->drop_database } ) or return 0;
    delete $dbh->{fbpp_wire};
    return 1;
}

# events: wait for them, or have a callback called
sub fb_init_event {
    my ( $dbh, @names ) = @_;
    return $dbh->set_err( 2, 'The database handle is not connected', 'HY000' )
        unless $dbh->{fbpp_wire};
    return DBD::FirebirdPP::Event->_new( $dbh, @names );
}

# an event handle of this connection
sub _event {
    my ( $dbh, $event ) = @_;
    Carp::croak('Not a DBD::FirebirdPP::Event object')
        unless Scalar::Util::blessed($event) && $event->isa('DBD::FirebirdPP::Event');
    return $event if $dbh->{fbpp_wire} && $event->{dbh} && $event->_mine
        && Scalar::Util::refaddr( $event->{dbh} ) == Scalar::Util::refaddr($dbh);
    return $dbh->set_err( 2, 'The event handle belongs to another or a closed connection', 'HY000' );
}

sub fb_wait_event {
    my ( $dbh, $event ) = @_;
    _event( $dbh, $event ) or return;
    return $event->_wait($dbh);
}

sub fb_register_callback {
    my ( $dbh, $event, $code ) = @_;
    _event( $dbh, $event ) or return;
    return $event->_register( $dbh, $code );
}

sub fb_cancel_callback {
    my ( $dbh, $event ) = @_;
    _event( $dbh, $event ) or return;
    return $event->_cancel;
}

*ib_init_event        = \&fb_init_event;
*ib_wait_event        = \&fb_wait_event;
*ib_register_callback = \&fb_register_callback;
*ib_cancel_callback   = \&fb_cancel_callback;

sub ping {
    my ($dbh) = @_;
    return 0 unless $dbh->FETCH('Active') && $dbh->{fbpp_wire};
    return eval { local $SIG{__DIE__}; $dbh->{fbpp_wire}->ping; 1 } ? 1 : 0;
}

sub disconnect {
    my ($dbh) = @_;
    return 1 unless $dbh->{fbpp_wire};
    $dbh->STORE( Active => 0 );
    my $alive = $dbh->{fbpp_wire}{socket};
    _end_tx( $dbh, $dbh, 0, 1 ) if $alive;    # as the XS driver: roll back
    for my $sth ( values %{ $dbh->{fbpp_sths} } ) {
        DBD::FirebirdPP::st::_drop($sth) if $sth;
    }
    my $wire = delete $dbh->{fbpp_wire};
    return 1 unless $alive && $wire->{socket};
    return DBD::FirebirdPP::_try( $dbh, sub { $wire->detach } );
}

sub STORE {
    my ( $dbh, $attr, $value ) = @_;
    if ( $attr eq 'AutoCommit' ) {
        my $on = $value ? 1 : 0;
        if ( $on && !$dbh->{AutoCommit} && $dbh->{fbpp_wire} ) {
            _end_tx( $dbh, $dbh, 1 ) or return;
        }
        $dbh->{AutoCommit} = $on;
        return 1;
    }
    if ( my $key = _attr_key($attr) ) {
        if ( $key eq 'ib_enable_utf8' ) {    # only with the UTF8 charset
            my $cs = $dbh->{ib_charset};
            if ( $value && !( defined $cs && uc $cs eq 'UTF8' ) ) {
                Carp::croak( 'fb_enable_utf8 requires fb_charset=UTF8 in DSN (you gave '
                        . ( defined $cs ? $cs : '<nothing>' ) . ')' );
            }
            $value = $value ? 1 : 0;
        }
        elsif ( $key eq 'ib_softcommit' ) {
            my $was = $dbh->{$key};
            $dbh->{$key} = $value ? 1 : 0;
            return $was && !$value ? _end_tx( $dbh, $dbh, 1 ) : 1;
        }
        elsif ( $key =~ /^ib_(?:bignum|dbi_metadata|auto_returning)\z/ ) {
            require Math::BigFloat if $value && $key eq 'ib_bignum';
            $value = $value ? 1 : 0;
        }
        elsif ( $key eq 'ib_timeout' ) {
            $value = _timeout( $dbh, $value );
        }
        elsif ( $key eq 'ib_time_all' ) {
            if ( _is_format($value) ) {
                $dbh->{$_} = $value for qw(ib_dateformat ib_timeformat ib_timestampformat);
            }
            return 1;
        }
        elsif ( $key =~ /format$/ ) {
            return 1 unless _is_format($value);
        }
        elsif ( $key eq 'ib_embedded' || $key eq 'ib_last_returning' ) {
            return 1;    # read only
        }
        $dbh->{$key} = $value;
        return 1;
    }
    return $dbh->SUPER::STORE( $attr, $value );
}

sub FETCH {
    my ( $dbh, $attr ) = @_;
    return $dbh->{AutoCommit} if $attr eq 'AutoCommit';
    if ( my $key = _attr_key($attr) ) {
        return $dbh->{$key};
    }
    return $dbh->SUPER::FETCH($attr);
}

sub DESTROY {
    my ($dbh) = @_;
    return if $dbh->FETCH('InactiveDestroy');    # a forked child's copy
    $dbh->disconnect if $dbh->{fbpp_wire};
}

# ----------------------------------------------------------------------

# An event handle. The server sends events on a connection of its own (see
# DBD::FirebirdPP::Wire::Events), once for each registration: each has an id
# of its own. A callback runs from the signal SIGIO, which that connection
# sends when an event comes: in Perl's own thread, between two operations.
# DBD::FirebirdRust has a subclass, with a connection of its own.

package DBD::FirebirdPP::Event;

use strict;
use warnings;

use Fcntl ();
use Scalar::Util ();

use constant MAX_EVENTS => 15;

my %LISTENING;    # the event connections with callbacks, by address (weak)
my $PREVIOUS;     # the program's own handler of SIGIO
my $INSTALLED;    # ours

# A new thread and a forked child have a copy of an event handle, which is
# not theirs to use
sub CLONE { %LISTENING = (); $INSTALLED = undef }

sub _tid  { return $INC{'threads.pm'} ? threads->tid : 0 }
sub _mine { return $_[0]{pid} == $$ && $_[0]{tid} == _tid() }

# the flag that has a socket send SIGIO
sub _o_async {
    for my $name (qw(O_ASYNC FASYNC)) {
        my $flag = eval { no strict 'refs'; &{"Fcntl::$name"}() };
        return $flag if $flag;
    }
    return;
}

# Whether callbacks are possible: a signal from a socket. With threads, Linux
# can send it to the first thread, where Perl handles signals.
sub _has_callbacks {
    return 0 if $^O eq 'MSWin32' || $^O eq 'cygwin' || !_o_async();
    return $^O eq 'linux' || !$Config::Config{useithreads} ? 1 : 0;
}

# the driver: its name, the connection of a database handle, and a call of it
# whose error goes to the handle
sub _driver { return 'DBD::FirebirdPP' }
sub _wire   { my ( $class, $dbh ) = @_; return $dbh->{fbpp_wire} }
sub _try    { my ( $class, $dbh, $code ) = @_; return DBD::FirebirdPP::_try( $dbh, $code ) }

sub _new {
    my ( $class, $dbh, @names ) = @_;
    Carp::croak('Names of the events in interest are not specified') unless @names;
    Carp::croak('Max number of events exceeded.') if @names > MAX_EVENTS;

    # the event block: version 1, then each name with its count
    my $block = chr 1;
    for (@names) {
        my $name = defined $_ ? "$_" : '';
        utf8::encode($name) if utf8::is_utf8($name);
        $name =~ s/ +\z//;
        Carp::croak('The name of an event is too long') if length $name > 255;
        $block .= pack( 'C/a* V', $name, 0 );
    }
    my $wire = $class->_wire($dbh);
    my $events = $class->_try( $dbh, sub { $wire->events } ) or return;
    my $self = bless {
        dbh    => $dbh,
        pid    => $$,
        tid    => _tid(),
        names  => [ map { defined $_ ? "$_" : '' } @names ],
        block  => $block,
        events => $events,
    }, $class;
    Scalar::Util::weaken( $self->{dbh} );

    # the server answers the first wait at once, with the counts so far
    $self->_wait($dbh) or return;
    return $self;
}

# a registration: its id, which the event will carry
sub _que {
    my ( $self, $wire, $key ) = @_;
    my $id = ++$wire->{event_id};
    $self->{$key} = $id;
    $self->{events}{ids}{$id} = $self;
    Scalar::Util::weaken( $self->{events}{ids}{$id} );
    return $id;
}

# wait for the events; returns { name => times posted since the last time }
sub _wait {
    my ( $self, $dbh ) = @_;
    my $wire   = $self->_wire($dbh);
    my $events = $self->{events};
    Carp::croak(q{Can't wait for the events of a handle in its callback}) if $self->{running};
    delete $self->{posted};
    my $id = $self->_que( $wire, 'wait' );
    $self->_try( $dbh, sub { $wire->que_events( $self->{block}, $id ) } ) or return;
    my $done = sub { $self->{posted} };
    until ( $self->{posted} ) {
        next if _pump( $events, undef, $done );
        delete $self->{wait};
        return $dbh->set_err( 2, 'The connection for events is gone', 'HY000' );
    }
    return delete $self->{posted};
}

# take the events that have come (waiting at most $timeout seconds, undef:
# until one comes, unless $done says it is there) and hand them to their
# handles; false if the connection is gone. Once at a time: a signal that
# comes meanwhile is for the running one.
sub _pump {
    my ( $events, $timeout, $done ) = @_;
    if ( $events->{pumping} ) { $events->{missed} = 1; return 1 }
    do {
        local $events->{pumping} = 1;
        $events->{missed} = 0;

        # (a signal may have brought it just before: from here on a signal
        # only says that there is more)
        unless ( $done && $done->() ) {
            $events->read($timeout);
            while ( my $event = $events->take ) {
                my ( $id, $block ) = @$event;
                my $self = delete $events->{ids}{$id} or next;    # (cancelled)
                $self->_arrived( $id, $block );
            }
        }
        ( $timeout, $done ) = (0);

        # (missed is looked at when pumping is over: a signal that comes
        # between the two would be lost otherwise)
    } while ( $events->{missed} && $events->alive );
    return $events->alive;
}

sub _arrived {
    my ( $self, $id, $block ) = @_;
    my %posted;
    my @old = _counts( $self->{block} );
    my @now = _counts($block);
    for my $i ( 0 .. $#now ) {
        my $n = ( $now[$i] - ( $old[$i] // 0 ) ) & 0xffffffff;
        $posted{ $self->{names}[$i] } = $n if $n;
    }
    $self->{block} = $block;
    if ( ( $self->{wait} // 0 ) == $id ) {
        delete $self->{wait};
        $self->{posted} = \%posted;
        return;
    }
    return unless ( $self->{id} // 0 ) == $id && $self->{callback} && $self->_mine;
    delete $self->{id};
    if (%posted) {
        my $callback = $self->{callback};
        my $go_on;
        {
            local $self->{running} = 1;
            local ( $@, $!, $SIG{__DIE__} );
            eval { $go_on = $callback->( \%posted ); 1 }
                or warn $self->_driver . ": the event callback died: $@";
        }
        # it stays until it is cancelled, but it is not called again
        return unless $go_on;
    }
    $self->_queue if $self->{callback};    # (not if the callback cancelled it)
    return;
}

sub _counts {
    my ($block) = @_;
    my @fields = unpack 'x (C/a* V)*', $block;
    return @fields[ grep { $_ % 2 } 0 .. $#fields ];
}

# ---- callbacks

# (it may come while the driver waits for an answer: what the driver looks at
# when the wait is interrupted, such as $!, is left as it was)
sub _on_signal {
    local ( $!, $@, $?, $^E );
    _pump( $_, 0 ) for grep { defined } values %LISTENING;

    # the program may have other sockets that send it
    $PREVIOUS->(@_) if ref $PREVIOUS eq 'CODE';
    return;
}

sub _install {
    my $now = $SIG{IO};
    return if $INSTALLED && ref $now && $now == $INSTALLED;
    $PREVIOUS  = $now;
    $INSTALLED = \&_on_signal;
    $SIG{IO}   = $INSTALLED;    # (and stays: without one SIGIO ends the program)
    return;
}

# have the event connection send SIGIO to this process: on Linux to its first
# thread, as the threads of a client library (of another driver) must not get
# it
sub _async {
    my ($events) = @_;
    return 1 if $events->{async};
    my $socket = $events->socket or return 0;
    if ( $^O eq 'linux' ) {    # F_SETOWN_EX: { F_OWNER_TID, $$ }
        fcntl( $socket, 15, pack 'i i', 0, $$ ) or return 0;
    }
    else {                                           # (+ 0: fcntl takes $$ for a string)
        fcntl( $socket, Fcntl::F_SETOWN(), $$ + 0 ) or return 0;
    }
    my $flags = fcntl( $socket, Fcntl::F_GETFL(), 0 ) or return 0;
    fcntl( $socket, Fcntl::F_SETFL(), $flags | _o_async() ) or return 0;
    return $events->{async} = 1;
}

sub _register {
    my ( $self, $dbh, $code ) = @_;
    return $dbh->set_err( 2, 'fb_register_callback: ' . $self->_driver . ' has no event callbacks '
            . "with this Perl on $^O; use fb_wait_event", 'HY000' )
        unless _has_callbacks();
    return $dbh->set_err( 2, 'fb_register_callback: ' . $self->_driver . ' has event callbacks in '
            . 'the first thread only; use fb_wait_event', 'HY000' )
        if _tid();
    Carp::croak(q{Can't be called from inside a callback}) if $self->{running};
    $self->_stop if $self->{callback};
    my $events = $self->{events};
    _install();
    _async($events)
        or return $dbh->set_err( 2, "fb_register_callback: no signal from the connection: $!",
        'HY000' );
    $LISTENING{ Scalar::Util::refaddr($events) } = $events;
    Scalar::Util::weaken( $LISTENING{ Scalar::Util::refaddr($events) } );
    $self->{callback} = $code;
    $self->_queue or return;
    _pump( $events, 0 );    # an event that came before
    return 1;
}

# register the callback's events with the server: in the middle of a request
# of the connection, when it is over
sub _queue {
    my ($self) = @_;
    my $wire = $self->{dbh} && $self->_wire( $self->{dbh} ) or return 0;
    my $id    = $self->_que( $wire, 'id' );
    my $block = $self->{block};
    Scalar::Util::weaken( my $weak = $self );
    $wire->when_idle( sub {
        return unless $weak && ( $weak->{id} // 0 ) == $id;
        local ( $@, $SIG{__DIE__} );
        eval { $wire->que_events( $block, $id ); 1 } or $weak->_lost($@);
    } );
    return 1;
}

# no more callbacks: the server forgets the registration
sub _stop {
    my ($self) = @_;
    delete $self->{callback};
    my $id = delete $self->{id} or return;
    delete $self->{events}{ids}{$id};
    my $wire = $self->{dbh} && $self->_wire( $self->{dbh} ) or return;
    return if !$wire->is_open || ${^GLOBAL_PHASE} eq 'DESTRUCT';
    $wire->when_idle( sub {
        local ( $@, $SIG{__DIE__} );
        eval { $wire->cancel_events($id) };
    } );
    return;
}

sub _lost {
    my ( $self, $error ) = @_;
    delete $self->{callback};
    delete $self->{events}{ids}{ delete $self->{id} } if $self->{id};
    warn $self->_driver . ": no more event callbacks: $error\n";
    return;
}

sub _cancel {
    my ($self) = @_;
    Carp::croak(q{Can't be called from inside a callback}) if $self->{running};
    Carp::croak('No callback found for this event handle. Have you called fb_register_callback?')
        unless $self->{callback};
    $self->_stop;
    return 1;
}

sub DESTROY {
    my ($self) = @_;
    return unless $self->_mine;
    local ( $@, $!, $SIG{__DIE__} );
    delete $self->{events}{ids}{ delete $self->{wait} } if $self->{wait};
    $self->_stop;
    return;
}

# ----------------------------------------------------------------------

# A streamed BLOB (DBD::Firebird::Driver has the rest). The server sends more
# than a read asks for: $self->{buffer} keeps that for the next one.

package DBD::FirebirdPP::Blob;

use strict;
use warnings;

our @ISA = ('DBD::Firebird::Driver::Blob');

use constant isc_info_blob_total_length => 6;

sub _connected { return $_[1]{fbpp_wire} }

sub _blob_create {
    my ( $self, $dbh ) = @_;
    return DBD::FirebirdPP::_try( $dbh, sub {
        @{$self}{qw(handle id)} = $dbh->{fbpp_wire}->create_blob( $dbh->{fbpp_tr} );
        1;
    } );
}

sub _blob_open {
    my ( $self, $dbh ) = @_;
    return DBD::FirebirdPP::_try( $dbh, sub {
        my $wire = $dbh->{fbpp_wire};
        $self->{handle} = $wire->open_blob( $dbh->{fbpp_tr}, $self->{id} );
        $self->{buffer} = '';
        my $items = DBD::Firebird::Driver::info_items(
            $wire->blob_info( $self->{handle}, chr(isc_info_blob_total_length), 32 ) );
        for ( @{ $items || [] } ) {
            $self->{length} = DBD::Firebird::Driver::vax_int( $_->[1] )
                if $_->[0] == isc_info_blob_total_length;
        }
        1;
    } );
}

sub _blob_get {
    my ( $self, $dbh, $max ) = @_;
    while ( !length $self->{buffer} && !$self->{sent} ) {
        DBD::FirebirdPP::_try( $dbh, sub {
            @{$self}{qw(buffer sent)} = $dbh->{fbpp_wire}->get_segments( $self->{handle} );
            1;
        } ) or return;
    }
    $self->{eof} = 1 unless length $self->{buffer};
    return substr $self->{buffer}, 0, $max, '';
}

sub _blob_put {
    my ( $self, $dbh, $part ) = @_;
    return DBD::FirebirdPP::_try( $dbh,
        sub { $dbh->{fbpp_wire}->put_segment( $self->{handle}, $part ) } );
}

sub _blob_close {
    my ( $self, $dbh, $h, $cancel ) = @_;
    my $blob = $self->{handle};
    $self->_blob_forget;
    return DBD::FirebirdPP::_try( $h, sub { $dbh->{fbpp_wire}->end_blob( $blob, $cancel ) } );
}

sub _blob_forget { delete @{ $_[0] }{qw(handle buffer)}; return }

# ----------------------------------------------------------------------

package DBD::FirebirdPP::st;

use strict;
use warnings;

our $imp_data_size = 0;

use constant {
    SQL_TEXT         => 452,   SQL_VARYING         => 448,   SQL_SHORT     => 500,
    SQL_LONG         => 496,   SQL_INT64           => 580,   SQL_FLOAT     => 482,
    SQL_DOUBLE       => 480,   SQL_TIMESTAMP       => 510,   SQL_TYPE_DATE => 570,
    SQL_TYPE_TIME    => 560,   SQL_BLOB            => 520,   SQL_ARRAY     => 540,
    SQL_BOOLEAN      => 32764, SQL_INT128          => 32752, SQL_DEC16     => 32760,
    SQL_DEC34        => 32762, SQL_TIMESTAMP_TZ    => 32754, SQL_TIME_TZ   => 32756,
    SQL_TIME_TZ_EX   => 32750, SQL_TIMESTAMP_TZ_EX => 32748, SQL_NULL => 32766,
};

# the statement types
use constant { stmt_select => 1, stmt_insert => 2, stmt_update => 3, stmt_delete => 4,
    stmt_ddl => 5, stmt_exec_procedure => 8, stmt_select_for_upd => 12 };

# the types read as text, which the server formats: the text length
my %AS_TEXT = ( SQL_INT128() => 48, SQL_DEC16() => 32, SQL_DEC34() => 48 );

# bytes per character of the multi-byte character sets (RDB$CHARACTER_SETS)
my %BYTES_PER_CHAR = ( 3 => 3, 4 => 4, 5 => 2, 6 => 2, 44 => 2, 56 => 2, 57 => 2,
    67 => 2, 68 => 2, 69 => 4 );

# the count that is the number of rows of a statement (isc_info_req_*)
my %COUNT_ITEM = ( stmt_insert() => 14, stmt_update() => 15, stmt_delete() => 16 );

# the description of the columns and parameters (isc_info_sql_*)
use constant { info_end => 1, info_truncated => 2, info_select => 4, info_bind => 5,
    info_describe_vars => 7, info_describe_end => 8, info_sqlda_seq => 9,
    info_sqlda_start => 20, info_stmt_type => 21, info_records => 23 };
my $SCHEMA = 33;    # isc_info_sql_relation_schema (Firebird 6.0)
my %VAR_ITEM = ( 11 => 'type', 12 => 'subtype', 13 => 'scale', 14 => 'len',
    16 => 'name', 17 => 'relname', 19 => 'alias', $SCHEMA => 'schema' );
my $DESCRIBE = pack 'C*', info_describe_vars, info_sqlda_seq,
    ( sort { $a <=> $b } grep { $_ != $SCHEMA } keys %VAR_ITEM ), info_describe_end;
our $INFO_SIZE = 32000;

my $GONE = 'statement handle is no longer valid: prepared statements are dropped when a '
    . 'transaction that ran DDL ends; prepare it again';

# for DBD::Firebird::Driver
sub _dbh       { return $_[0]->{fbpp_dbh} }
sub _columns   { return $_[0]->{fbpp_cols} }
sub _statement { return defined $_[0]->{fbpp_stmt} ? $_[0]->{fbpp_type} : undef }

# one item of the statement info, or undef when the server does not know it
sub _sql_info_item {
    my ( $sth, $item ) = @_;
    my $dbh = _dbh($sth) or return undef;
    my $items = DBD::FirebirdPP::_try( $sth, sub {
        my $wire = $dbh->{fbpp_wire} or die "Database disconnected\n";
        return DBD::FirebirdPP::db::_info_call( 1024,
            sub { $wire->statement_info( $sth->{fbpp_stmt}, chr($item) . "\1", $_[0] ) } );
    } ) or return undef;
    return @$items && $items->[0][0] == $item ? $items->[0][1] : undef;
}

# the schemas of the columns, or of the parameters (Firebird 6.0), once per
# statement; errors are not reported
sub _load_names {
    my ( $sth, $input ) = @_;
    return if $sth->{ $input ? 'fbpp_names_in' : 'fbpp_names' }++;
    my $dbh  = _dbh($sth) or return;
    my $cols = $sth->{ $input ? 'fbpp_params' : 'fbpp_cols' };
    my $kind = $input ? info_bind : info_select;
    return unless defined $sth->{fbpp_stmt} && @$cols && DBD::FirebirdPP::db::_ods($dbh) >= 14;
    my @found;
    eval {
        local $SIG{__DIE__};
        my $n = -1;
        while ( @found < @$cols && @found > $n ) {    # (a reply may be cut)
            $n = @found;
            _describe( $dbh->{fbpp_wire}->statement_info( $sth->{fbpp_stmt},
                    pack( 'C2 v C*', info_sqlda_start, 2, 1 + $n, $kind, info_describe_vars,
                        info_sqlda_seq, $SCHEMA, info_describe_end ), $INFO_SIZE ),
                { $kind => \@found } );
        }
    };
    $cols->[$_]{schema} = $found[$_]{schema} for grep { length $found[$_]{schema} } 0 .. $#found;
    return;
}

# little-endian, signed
sub _int {
    my ($bytes) = @_;
    my $n = length $bytes or return 0;
    return $n >= 8 ? unpack( 'q<', $bytes ) : $n == 4 ? unpack( 'l<', $bytes )
        : $n == 2 ? unpack( 's<', $bytes ) : unpack 'c', $bytes;
}

sub _prepare {
    my ( $sth, $dbh, $statement ) = @_;
    DBD::FirebirdPP::db::_start_tx( $dbh, $sth ) or return;
    utf8::encode($statement) if utf8::is_utf8($statement);

    my $wire = $dbh->{fbpp_wire};
    my ( $cols, $params ) = ( [], [] );
    my %vars = ( info_select() => $cols, info_bind() => $params );
    my $type = 0;
    DBD::FirebirdPP::_try( $sth, sub {
        my $items = pack( 'C2', info_stmt_type, info_select ) . $DESCRIBE
            . chr(info_bind) . $DESCRIBE;
        ( $sth->{fbpp_stmt}, my $reply ) =
            $wire->prepare( $dbh->{fbpp_tr}, $dbh->{fbpp_dialect}, $statement, $items, $INFO_SIZE );
        my $cut = _describe( $reply, \%vars, \$type );

        # a reply that did not fit is continued from the next variable
        while ($cut) {
            my $n = @$cols + @$params;
            my $request = '';
            for my $kind ( info_select, info_bind ) {
                $request .= pack( 'C2 v C', info_sqlda_start, 2, 1 + @{ $vars{$kind} }, $kind )
                    . $DESCRIBE;
            }
            $cut = _describe( $wire->statement_info( $sth->{fbpp_stmt}, $request, $INFO_SIZE ), \%vars );
            die "the description of the statement is too long\n" if $cut && $n == @$cols + @$params;
        }
        1;
    } ) or return;
    $sth->{fbpp_type} = $type;

    return $sth->set_err( 2, 'fb_scrollable needs a SELECT statement (without FOR UPDATE)', 'HY000' )
        if $sth->{ib_scrollable} && $type != stmt_select;

    # INSERT/UPDATE/DELETE/MERGE ... RETURNING: of one row (run like a
    # procedure) or of several rows (a cursor, Firebird 5.0+)
    my $dml = $statement =~ /^\s*(?:INSERT|UPDATE|DELETE|MERGE)(?![A-Za-z0-9])/i;
    $sth->{fbpp_returning}  = $dml && $type == stmt_exec_procedure;
    $sth->{fbpp_dml_cursor} = $dml && $type == stmt_select;
    $sth->{fbpp_auto} = 0 unless $sth->{fbpp_returning};

    my $size = 8;
    for my $c (@$cols) {
        $c->{as}    = $c->{type};
        undef $c->{schema};    # (see _load_names)
        $c->{bytes} = $c->{len};
        $c->{charset} = $c->{subtype};    # of the text types
        if ( my $len = $AS_TEXT{ $c->{type} } ) {
            @{$c}{qw(as bytes charset)} = ( SQL_VARYING, $len, 0 );
        }
        my $charset = $c->{charset} & 0xff;
        $c->{bpc}    = $BYTES_PER_CHAR{$charset} if $c->{type} == SQL_TEXT;
        $c->{utf8cs} = $charset == 3 || $charset == 4;
        $size += 8 + $c->{bytes};
    }

    # rows per round trip: about 64 KB; one where the cursor's position counts
    my $batch = int( 65536 / $size ) || 1;
    $sth->{fbpp_batch} = $type == stmt_select_for_upd ? 1 : $batch > 1000 ? 1000 : $batch;
    $sth->{NAME} = [ map { length $cols->[$_]{alias} ? $cols->[$_]{alias} : "COLUMN$_" } 0 .. $#$cols ];
    $sth->{fbpp_cols}   = $cols;
    $sth->{fbpp_params} = $params;
    $sth->{fbpp_bind}   = [];
    $sth->{fbpp_values} = {};
    $sth->STORE( NUM_OF_PARAMS => scalar @$params );
    $sth->STORE( NUM_OF_FIELDS => $sth->{fbpp_auto} ? 0 : scalar @$cols );
    return 1;
}

# add the variables of an info reply; true if it was cut
sub _describe {
    my ( $reply, $vars, $type ) = @_;
    my ( $pos, $list, $var ) = (0);
    while ( $pos < length $reply ) {
        my $item = ord substr $reply, $pos++, 1;
        return 0 if $item == info_end;
        return 1 if $item == info_truncated;
        if ( $item == info_select || $item == info_bind ) { $list = $vars->{$item}; next }
        if ( $item == info_describe_end ) { push @$list, $var if $var; undef $var; next }
        my $value = unpack "x$pos v/a*", $reply;
        $pos += 2 + length $value;
        if    ( $item == info_stmt_type ) { $$type = _int($value) if $type }
        elsif ( $item == info_sqlda_seq ) { $var = { map { $_ => '' } values %VAR_ITEM } }
        elsif ( my $name = $VAR_ITEM{$item} ) {
            $var->{$name} = $item <= 14 ? _int($value) : $value;
            if ( $item == 11 ) {
                $var->{nullable} = $var->{type} & 1;
                $var->{type} &= ~1;
            }
        }
    }
    return 1;
}

sub bind_param {
    my ( $sth, $param, $value, $attr ) = @_;
    return $sth->set_err( -1, "bind_param: parameter $param out of range", 'HY000' )
        if $param !~ /^\d+$/ || $param < 1 || $param > @{ $sth->{fbpp_params} };
    return _bind( $sth, $param - 1, $value );
}

# check a value as the XS driver does, and keep it for execute
sub _bind {
    my ( $sth, $i, $value ) = @_;
    my $p = $sth->{fbpp_params}[$i];
    if ( !defined $value ) {
        return $sth->set_err( 1, "You have not provided a value for non-nullable parameter #$i.", 'HY000' )
            unless $p->{nullable};
        delete $sth->{fbpp_values}{ $i + 1 };
        $sth->{fbpp_bind}[$i] = undef;
        return 1;
    }
    my $type = $p->{type};
    if ( $type == SQL_BLOB && Scalar::Util::blessed($value) && $value->isa('DBD::FirebirdPP::Blob') ) {
        # a streamed BLOB: bind its id (and do not keep the object, which
        # would keep the connection)
        my $id = $value->_bind_id( $sth, _dbh($sth) ) // return;
        $sth->{fbpp_values}{ $i + 1 } = "$value";
        $sth->{fbpp_bind}[$i] = \$id;
        return 1;
    }
    $sth->{fbpp_values}{ $i + 1 } = $value;
    my $list = ref $value eq 'ARRAY';
    $value = _date_value( $type, $value );    # (a list as localtime() gives it)
    return $sth->set_err( 2, $DBD::Firebird::Driver::st::SHORT_DATE, 'HY000' )
        if $list && !defined $value;
    if ( $type != SQL_BOOLEAN && $type != SQL_ARRAY ) {
        my $bytes = "$value";
        utf8::encode($bytes) if utf8::is_utf8($bytes);
        my $max = $type == SQL_TEXT || $type == SQL_VARYING ? $p->{len} : $AS_TEXT{$type} ? 64 : undef;
        return $sth->set_err( 2, sprintf(
                'String truncation (%s): attempted to bind %d octets to column sized %d',
                $type == SQL_TEXT ? 'SQL_TEXT' : 'SQL_VARYING', length $bytes, $max ), 'HY000' )
            if defined $max && length $bytes > $max;
        $value = $bytes;
    }
    $sth->{fbpp_bind}[$i] = $value;
    return 1;
}

# store the ARRAY parameters: their ids by position, or nothing with the error
# set
sub _write_arrays {
    my ( $sth, $dbh ) = @_;
    my %ids;
    for my $i ( 0 .. $#{ $sth->{fbpp_params} } ) {
        my $p     = $sth->{fbpp_params}[$i];
        my $value = $sth->{fbpp_bind}[$i];
        next unless $p->{type} == SQL_ARRAY && defined $value;
        my ( $sdl, $flat, $size ) = _array_param( $sth, $dbh, $p, $value );
        return unless defined $sdl;
        $ids{$i} = DBD::FirebirdPP::_try( $sth,
            sub { $dbh->{fbpp_wire}->put_slice( $dbh->{fbpp_tr}, $sdl, $flat, $size ) } ) // return;
    }
    return \%ids;
}

# the message of the parameters, as text for most, which the server converts:
# its BLR and the values
sub _message {
    my ( $sth, $dbh, $arrays ) = @_;
    my $params = $sth->{fbpp_params};
    return ( '', '' ) unless @$params;
    my @blr;
    my $nulls = "\0" x ( 4 * int( ( @$params + 31 ) / 32 ) );
    my $data  = '';
    for my $i ( 0 .. $#$params ) {
        my $p     = $params->[$i];
        my $value = $sth->{fbpp_bind}[$i];
        my $type  = $p->{type};
        if ( !defined $value ) {
            vec( $nulls, $i, 1 ) = 1;
            push @blr, pack 'C v', 37, 1;
        }
        elsif ( $type == SQL_BLOB ) {
            push @blr, pack 'C c', 9, 0;
            $data .= ref $value ? $$value    # the id of a streamed BLOB
                : $dbh->{fbpp_wire}->write_blob( $dbh->{fbpp_tr}, $value );
        }
        elsif ( $type == SQL_ARRAY ) {
            push @blr, pack 'C c', 9, 0;
            $data .= $arrays->{$i};
        }
        elsif ( $type == SQL_BOOLEAN ) {    # as Perl sees it, like the XS driver
            push @blr, chr 23;
            $data .= $value ? "\1\0\0\0" : "\0\0\0\0";
        }
        else {
            die 'a value of more than 32767 bytes for parameter ' . ( $i + 1 ) . "\n"
                if length $value > 32767;
            push @blr, $type == SQL_TEXT || $type == SQL_VARYING
                ? pack( 'C v2', 38, $p->{subtype} & 0xffff, length $value )
                : pack( 'C v', 37, length $value );
            $data .= DBD::FirebirdPP::Wire::_str($value);
        }
    }
    return ( DBD::FirebirdPP::Wire::message_blr(@blr), $nulls . $data );
}

sub execute {
    my ( $sth, @bind ) = @_;
    my $dbh = _dbh($sth) or return $sth->set_err( -1, 'the database handle is gone', 'HY000' );
    if (@bind) {
        return $sth->set_err( -1, sprintf( 'execute: %d values for %d parameters',
                scalar @bind, scalar @{ $sth->{fbpp_params} } ), 'HY000' )
            if @bind != @{ $sth->{fbpp_params} };
        for my $i ( 0 .. $#bind ) {
            _bind( $sth, $i, $bind[$i] ) or return;
        }
    }
    if ( $sth->FETCH('Active') ) {
        my $values = $sth->{fbpp_values};
        $sth->finish;
        $sth->{fbpp_values} = $values;
    }
    return $sth->set_err( 2, $GONE, 'HY000' )
        unless defined $sth->{fbpp_stmt} && $dbh->{fbpp_wire};
    DBD::FirebirdPP::db::_start_tx( $dbh, $sth ) or return;

    my $type = $sth->{fbpp_type};
    my $cols = $sth->{fbpp_cols};
    my $cursor = $type == stmt_select || $type == stmt_select_for_upd;
    $sth->{fbpp_rows}    = 0;
    $sth->{fbpp_pending} = undef;
    $dbh->{fbpp_ddl}++ if $type == stmt_ddl;

    my $arrays = _write_arrays( $sth, $dbh );
    if ( !$arrays ) {
        my @err = ( $sth->err, $sth->errstr, $sth->state );
        DBD::FirebirdPP::db::_auto_commit( $dbh, $sth );
        return $sth->set_err(@err);
    }

    my ( $row, $rows );
    my $ok = eval {
        local $SIG{__DIE__};
        my $wire = $dbh->{fbpp_wire};
        my ( $blr, $message ) = _message( $sth, $dbh, $arrays );
        $row = $wire->execute( $sth->{fbpp_stmt}, $dbh->{fbpp_tr}, $blr, $message,
            !$cursor && @$cols ? $cols : undef, $sth->{ib_timeout}, $sth->{ib_scrollable} );
        $rows = $sth->{fbpp_returning} || $sth->{fbpp_dml_cursor} ? _changed( $sth, $dbh )
            : $COUNT_ITEM{$type} ? _changed( $sth, $dbh, $COUNT_ITEM{$type} ) : -1;
        if ( $type == stmt_select_for_upd && !$sth->{CursorName} ) {
            my $name = sprintf 'perl%16.16X', $sth->{fbpp_stmt};
            $wire->set_cursor( $sth->{fbpp_stmt}, $name );
            $sth->{CursorName} = $name;
        }
        1;
    };
    if ( !$ok ) {
        my $error = $@;
        DBD::FirebirdPP::db::_auto_commit( $dbh, $sth );
        return DBD::FirebirdPP::_set_error( $sth, $error );
    }

    if ($cursor) {
        $sth->{fbpp_open} = 1;
        @{$sth}{qw(fbpp_buffer fbpp_at_end fbpp_late)} = ( [], 0, undef );
        @{$sth}{qw(fbpp_way fbpp_scroll_to)} = ( 0, undef );
        $dbh->{fbpp_cursors}++;
        $sth->STORE( Active => 1 );
        return '0E0' unless $sth->{fbpp_dml_cursor};
        $dbh->{ib_last_returning} = undef;
        $sth->{fbpp_rows} = $rows < 0 ? 0 : $rows;
        return $sth->{fbpp_rows} || '0E0';
    }

    # EXECUTE PROCEDURE or RETURNING: the one row is already there (a
    # RETURNING that changed nothing has none, not the NULLs the server sends)
    $dbh->{ib_last_returning} = undef
        if $type == stmt_insert || $sth->{fbpp_returning} && !$rows;
    if (@$cols) {
        undef $row if $sth->{fbpp_returning} && !$rows;
        if ($row) {
            _values( $sth, $dbh, $row ) or return;
            _keep_returning( $sth, $dbh, $row ) if $sth->{fbpp_returning};
        }
        if ( !$sth->{fbpp_auto} ) {
            $sth->{fbpp_pending} = $row;
            $sth->STORE( Active => 1 );
            return $rows || '0E0';
        }
    }
    $sth->{fbpp_rows} = $rows;
    DBD::FirebirdPP::db::_auto_commit( $dbh, $sth ) or return;
    $sth->FETCH('Active');    # (again the last handle used, for $DBI::rows)
    return $rows || '0E0';
}

# the rows the statement changed, of one kind or of all; -1 if not known
sub _changed {
    my ( $sth, $dbh, $kind ) = @_;
    my $reply = $dbh->{fbpp_wire}->statement_info( $sth->{fbpp_stmt}, chr(info_records), 64 );
    return -1 unless length $reply && ord $reply == info_records;
    my $info = unpack 'x v/a*', $reply;
    my ( $pos, %count ) = (0);
    while ( $pos < length $info ) {
        my $item = ord substr $info, $pos, 1;
        last if $item == info_end;
        my $value = unpack 'x' . ( $pos + 1 ) . ' v/a*', $info;
        $count{$item} = _int($value);
        $pos += 3 + length $value;
    }
    my $sum = 0;
    $sum += $count{$_} || 0 for $kind ? $kind : values %COUNT_ITEM;
    return $sum;
}

sub fetch {
    my ($sth) = @_;
    my $dbh = _dbh($sth) or return;

    my $row;
    if ( $sth->{fbpp_open} && $sth->{ib_scrollable} ) {

        # it stays open after its last row, and can move back
        $row = _scroll_fetch( $sth, $dbh ) or return;
        _values( $sth, $dbh, $row )        or return;
        $sth->{fbpp_rows}++;
    }
    elsif ( $sth->{fbpp_open} ) {
        if ( !@{ $sth->{fbpp_buffer} } && !$sth->{fbpp_at_end} ) {
            my ( $rows, $end, $error ) = eval {
                local $SIG{__DIE__};
                $dbh->{fbpp_wire}->fetch( @{$sth}{qw(fbpp_stmt fbpp_cols fbpp_batch)} );
            };
            $error = $@ unless $rows;
            $sth->{fbpp_buffer} = $rows || [];
            $sth->{fbpp_at_end} = $end || $error ? 1 : 0;
            $sth->{fbpp_late} = $error;    # for after the rows that came before it
        }
        $row = shift @{ $sth->{fbpp_buffer} };
        if ( !$row ) {
            my $error = $sth->{fbpp_late};
            $sth->finish;                  # (which clears the error)
            DBD::FirebirdPP::_set_error( $sth, $error ) if $error;
            return;
        }
        if ( !_values( $sth, $dbh, $row ) ) {
            my @err = ( $sth->err, $sth->errstr, $sth->state );
            $sth->finish;
            return $sth->set_err(@err);
        }
        if   ( $sth->{fbpp_dml_cursor} ) { _keep_returning( $sth, $dbh, $row ) }
        else                             { $sth->{fbpp_rows}++ }
    }
    else {    # the row of EXECUTE PROCEDURE or RETURNING
        $row = $sth->{fbpp_pending};
        $sth->finish if $sth->FETCH('Active');
        return unless $row;
        $sth->{fbpp_rows} = 1;
    }
    if ( $sth->FETCH('ChopBlanks') ) {
        s/ +\z// for grep { defined && !ref } @$row;
    }
    return $sth->_set_fbav($row);
}

*fetchrow_arrayref = \&fetch;

# make the values of $row, as Wire.pm decoded them, those of the XS driver
# ($cols: not the columns of the statement but the elements of an array)
sub _values {
    my ( $sth, $dbh, $row, $cols ) = @_;
    my $utf8 = $dbh->{ib_enable_utf8};
    my $i = -1;
    for my $c ( @{ $cols || $sth->{fbpp_cols} } ) {
        my $v = $row->[ ++$i ];
        next unless defined $v;
        my $t = $c->{type};
        if ( $t == SQL_VARYING ) {
            utf8::decode($v) if $utf8;
        }
        elsif ( $t == SQL_SHORT || $t == SQL_LONG || $t == SQL_INT64 ) {
            next if $c->{scale} >= 0;
            $v = DBD::Firebird::Common::_scaled( $v, $c->{scale} );
        }
        elsif ( $t == SQL_TEXT ) {
            my $bpc = $c->{bpc} || 1;
            if ( $bpc > 1 ) {    # padded to bytes: cut to the declared characters
                my $chars = $c->{bytes} / $bpc;
                if ( $c->{utf8cs} ) {
                    utf8::decode($v);
                    $v = substr $v, 0, $chars if length $v > $chars;
                    utf8::encode($v) unless $utf8;
                }
                else { $v = substr $v, 0, $chars }
            }
            elsif ($utf8) { utf8::decode($v) }
        }
        elsif ( $AS_TEXT{$t} ) {
            next unless $dbh->{ib_bignum};
            my $class = $t == SQL_INT128 && !$c->{scale} ? 'Math::BigInt' : 'Math::BigFloat';
            $v = $class->new($v);
        }
        elsif ( $t == SQL_TYPE_DATE ) {
            $v = DBD::Firebird::Common::_datetime( 'date', $sth->{ib_dateformat}, $v, 0 );
        }
        elsif ( $t == SQL_TYPE_TIME ) {
            $v = DBD::Firebird::Common::_datetime( 'time', $sth->{ib_timeformat}, 0, $v );
        }
        elsif ( $t == SQL_TIMESTAMP ) {
            $v = DBD::Firebird::Common::_datetime( 'timestamp', $sth->{ib_timestampformat}, @$v );
        }
        elsif ( $t == SQL_TIME_TZ || $t == SQL_TIME_TZ_EX ) {
            $v = _zoned( $sth, 'time', 0, @$v );
        }
        elsif ( $t == SQL_TIMESTAMP_TZ || $t == SQL_TIMESTAMP_TZ_EX ) {
            $v = _zoned( $sth, 'timestamp', @$v );
        }
        elsif ( $t == SQL_BOOLEAN ) {    # a boolean from Perl 5.36, else 1 or 0
            $v = $] >= 5.036 ? !!$v : $v ? 1 : 0;
        }
        elsif ( $t == SQL_BLOB ) {
            $v = $sth->{ib_blob_stream}
                ? DBD::FirebirdPP::Blob->_new( $dbh, id => $v, subtype => $c->{subtype} )
                : _read_blob( $sth, $dbh, $v, $c->{subtype} == 1 && $utf8 ) // return;
        }
        elsif ( $t == SQL_ARRAY ) {
            $v = _read_array( $sth, $dbh, $c, $v ) // return;
        }
        else { next }                    # FLOAT, DOUBLE PRECISION
        $row->[$i] = $v;
    }
    return 1;
}

# a time in UTC with its zone: an offset + 1439 minutes, or the number of a
# named one (shown in UTC unless the server sent its offset)
sub _zoned {
    my ( $sth, $kind, $days, $ticks, $zone, $offset ) = @_;
    $offset = $zone <= 2878 ? $zone - 1439 : 0 unless defined $offset;
    $ticks += $offset * 600_000;
    if    ( $ticks < 0 )            { $ticks += 864_000_000; $days-- }
    elsif ( $ticks >= 864_000_000 ) { $ticks -= 864_000_000; $days++ }
    return DBD::Firebird::Common::_datetime( $kind,
        $sth->{ $kind eq 'time' ? 'ib_timeformat' : 'ib_timestampformat' }, $days, $ticks, $offset );
}

sub _read_blob {
    my ( $sth, $dbh, $id, $utf8 ) = @_;
    my $max  = $sth->FETCH('LongReadLen');
    my $data = DBD::FirebirdPP::_try( $sth,
        sub { $dbh->{fbpp_wire}->read_blob( $dbh->{fbpp_tr}, $id, $max ) } ) // return;
    if ( length $data > $max ) {
        return $sth->set_err( -1, "Not enough LongReadLen buffer ($max bytes)", 'HY000' )
            unless $sth->FETCH('LongTruncOk');
        $data = substr $data, 0, $max;
    }
    utf8::decode($data) if $utf8;
    return $data;
}

# the array with this id as nested array references
sub _read_array {
    my ( $sth, $dbh, $c, $id ) = @_;
    my ( $d, $sdl, $type, $size ) = _array_request( $sth, $dbh, $c );
    return unless $d;
    my $flat = DBD::FirebirdPP::_try( $sth, sub {
        $dbh->{fbpp_wire}->get_slice( $dbh->{fbpp_tr}, $id, $sdl, $type, $size, $d->{count} );
    } ) // return;
    if ($type) {
        my $element = { type => $type, scale => $d->{scale} };
        _values( $sth, $dbh, $flat, [ ($element) x @$flat ] ) or return;
    }
    else {
        _array_text( $sth, $dbh, $d, $flat );
    }
    return _array_nest( $d, @$flat );
}

sub rows {
    my ($sth) = @_;
    my $rows = $sth->{fbpp_rows};
    return defined $rows ? $rows : -1;
}

sub _close_cursor {
    my ( $sth, $dbh ) = @_;
    return unless $sth->{fbpp_open};
    $sth->{fbpp_open}   = 0;
    $sth->{fbpp_buffer} = [];
    $dbh->{fbpp_cursors}--;
    $dbh->{fbpp_wire}->free( $sth->{fbpp_stmt}, DBD::FirebirdPP::Wire::DSQL_close() )
        if $dbh->{fbpp_wire};
    return;
}

sub finish {
    my ($sth) = @_;
    my $dbh = _dbh($sth);
    $sth->{fbpp_pending} = undef;
    $sth->{fbpp_values}  = {};
    _close_cursor( $sth, $dbh ) if $dbh;
    $sth->STORE( Active => 0 );
    DBD::FirebirdPP::db::_auto_commit( $dbh, $sth ) if $dbh && $dbh->{fbpp_wire};
    return 1;
}

sub FETCH {
    my ( $sth, $attr ) = @_;
    $attr =~ s/^fb_/ib_/;
    if ( my $code = $DBD::Firebird::Driver::st::ATTR{$attr} ) {
        my $dbh  = _dbh($sth);
        my $cols = $sth->{fbpp_auto} ? [] : $sth->{fbpp_cols} || [];
        return $code->( $sth, $cols, $dbh && $dbh->{ib_dbi_metadata} );
    }
    if ( $attr eq 'ParamValues' ) {
        my $values = $sth->{fbpp_values} || {};
        return %$values ? {%$values} : undef;
    }
    return $sth->{$attr} if $attr =~ /^(?:NAME|CursorName|ib_\w+)$/;
    return $sth->SUPER::FETCH($attr);
}

sub STORE {
    my ( $sth, $attr, $value ) = @_;
    if ( $attr =~ /^(?:fb|ib)_(\w+)/ ) {
        my $name = $1;
        return $sth->set_err( 2, 'fb_scrollable is an attribute for prepare', 'HY000' )
            if $name eq 'scrollable';
        $value = $value ? 1 : 0 if $name eq 'blob_stream';
        $value = DBD::FirebirdPP::db::_timeout( _dbh($sth), $value ) if $name eq 'timeout';
        $sth->{"ib_$name"} = $value;
        return 1;
    }
    return $sth->SUPER::STORE( $attr, $value );
}

sub cancel { return DBD::FirebirdPP::db::_cancel( _dbh( $_[0] ), $_[0] ) }

# ---- batches (execute_array), as in DBD::FirebirdFFI: a row is bound as for
# execute and goes into the batch as text, which the server converts. A batch
# runs in a savepoint: a server before 6.0 fails the whole batch on a
# conversion error (after applying the rows before it); then the savepoint is
# rolled back and the rows are left to the caller, which executes them one by
# one.
my $BATCH_TEXT      = 255;                 # bytes of a value converted from text
my $BATCH_BUFFER    = 16 * 1024 * 1024;    # the server's buffer for a batch
my $BATCH_FLUSH     = 8 * 1024 * 1024;     # execute when there is this much
my $BATCH_SAVEPOINT = 'DBD_FB_BATCH';
my @BATCH_OPTIONS   = (
    [ 1, 1 ],                # several errors
    [ 2, 1 ],                # the rows changed
    [ 3, $BATCH_BUFFER ],
    [ 5, 256 ],              # errors with a message (the most there can be)
);

# can execute_array send this statement's rows in batches?
sub _batch_usable {
    my ($sth) = @_;
    my $dbh = _dbh($sth) or return 0;
    return 0 unless defined $sth->{fbpp_stmt} && $dbh->{fbpp_wire} && $dbh->{fbpp_wire}->protocol >= 16;
    return 0 if $sth->{fbpp_returning} || $sth->{fbpp_dml_cursor} || $sth->{ib_timeout};
    return 0 unless $COUNT_ITEM{ $sth->{fbpp_type} } && @{ $sth->{fbpp_params} };

    # BLOBs and arrays are written before the statement runs
    return 0 if grep { $_->{type} == SQL_BLOB || $_->{type} == SQL_ARRAY } @{ $sth->{fbpp_params} };
    return 1;
}

# the layout of the rows, the same for all: the BLR, the length of a row in
# the server's memory, and the most bytes of each value (undef: a boolean)
sub _batch_layout {
    my ($sth) = @_;
    my ( @blr, @most );
    my $length = 0;
    for my $p ( @{ $sth->{fbpp_params} } ) {
        my $type = $p->{type};
        if ( $type == SQL_BOOLEAN ) {
            push @blr,  chr 23;
            push @most, undef;
            $length += 1;
        }
        else {
            my $text = $type == SQL_TEXT || $type == SQL_VARYING;
            my $most = $text ? $p->{len} : $type == SQL_NULL ? 0 : $BATCH_TEXT;

            # not the length of the column: a server before 6.0 checks a value
            # that it need not convert in the first row of a batch only, and
            # stores longer or malformed ones of the other rows
            my $size = $most + ( $type == SQL_VARYING || !$most ? 1 : 0 );
            push @blr, pack 'C v2', 38, $text ? $p->{subtype} & 0xffff : 0, $size;    # (0: NONE)
            push @most, $most;
            $length += $length % 2;
            $length += 2 + $size;
        }
        $length += $length % 2;
        $length += 2;    # the NULL indicator
    }
    return {
        blr    => DBD::FirebirdPP::Wire::message_blr(@blr),
        length => $length,
        size   => 8 * int( ( $length + 7 ) / 8 ),
        most   => \@most,
    };
}

# the row for the batch from the bound values; nothing if one does not fit
sub _batch_row {
    my ( $sth, $layout ) = @_;
    my $most  = $layout->{most};
    my $nulls = "\0" x ( 4 * int( ( @$most + 31 ) / 32 ) );
    my $data  = '';
    for my $i ( 0 .. $#$most ) {
        my $value = $sth->{fbpp_bind}[$i];
        if ( !defined $value ) { vec( $nulls, $i, 1 ) = 1 }
        elsif ( !defined $most->[$i] ) { $data .= $value ? "\1\0\0\0" : "\0\0\0\0" }
        else {
            $value = '' if $sth->{fbpp_params}[$i]{type} == SQL_NULL;    # "? IS NULL"
            return if length $value > $most->[$i];
            $data .= DBD::FirebirdPP::Wire::_str($value);
        }
    }
    return $nulls . $data;
}

sub _batch_savepoint {
    my ( $sth, $dbh, $sql ) = @_;
    return _batch_call( $sth, $dbh, sub {
        $dbh->{fbpp_wire}->execute_immediate( $dbh->{fbpp_tr}, $dbh->{fbpp_dialect}, $sql );
    } );
}

# an error in $code ends the batches: it is set on the handle
sub _batch_call {
    my ( $sth, $dbh, $code ) = @_;
    my $ok = eval { local $SIG{__DIE__}; $code->() };
    return 1 if $ok;
    my $error = $@;
    DBD::FirebirdPP::db::_auto_commit( $dbh, $sth );
    return DBD::FirebirdPP::_set_error( $sth, $error );
}

# run rows (the numbers in @$numbers, the messages in $$messages) and set
# their results in @$result, or leave them undefined; false on an error that
# ends it all (set on the handle)
sub _batch_run {
    my ( $sth, $dbh, $layout, $numbers, $messages, $result ) = @_;
    my ( $wire, $stmt, $tr ) = ( $dbh->{fbpp_wire}, $sth->{fbpp_stmt}, $dbh->{fbpp_tr} );
    my $created;
    _batch_call( $sth, $dbh, sub {
        $created = $wire->batch_create( $stmt, @{$layout}{qw(blr length)}, \@BATCH_OPTIONS,
            $tr, $dbh->{fbpp_dialect}, "SAVEPOINT $BATCH_SAVEPOINT" );
        1;
    } ) or return;
    my ( $changed, $errors ) = $created ? eval {
        local $SIG{__DIE__};
        $wire->batch_execute( $stmt, $tr, scalar @$numbers, $$messages );
    } : ();
    return _batch_savepoint( $sth, $dbh, "ROLLBACK TO SAVEPOINT $BATCH_SAVEPOINT" ) unless $changed;

    for my $j ( 0 .. $#$numbers ) {
        my $rows = $changed->[$j] // -1;
        if ( $rows != -1 ) {    # (-2: it ran, the count is not known)
            $result->[ $numbers->[$j] ] = $rows < 0 ? -1 : $rows;
            next;
        }

        # no message: there are too many errors. The caller executes the row,
        # which gives its error
        my $e = $errors->{$j} or next;
        $result->[ $numbers->[$j] ] = [ @{$e}{qw(sqlcode text state)} ];
    }
    return _batch_savepoint( $sth, $dbh, "RELEASE SAVEPOINT $BATCH_SAVEPOINT ONLY" );
}

# execute the rows (array references) in batches: for each the number of
# rows it changed, an error [ err, errstr, state ], or undef for a row that
# the caller must execute itself; nothing on an error that stops it all
sub _batch_execute {
    my ( $sth, $tuples ) = @_;
    my $dbh = _dbh($sth);
    DBD::FirebirdPP::db::_start_tx( $dbh, $sth ) or return;

    my @result;
    $#result = $#$tuples;
    my $np     = @{ $sth->{fbpp_params} };
    my $layout = $sth->{fbpp_batch_layout} ||= _batch_layout($sth);
    my $most   = int( $BATCH_FLUSH / $layout->{size} ) || 1;
    my ( @numbers, $messages );
    $messages = '';
    for my $k ( 0 .. $#$tuples ) {
        my $tuple = $tuples->[$k];
        next if ref $tuple ne 'ARRAY' || @$tuple != $np;    # execute gives the error
        my $bound = 1;
        for my $i ( 0 .. $np - 1 ) {
            $bound = _bind( $sth, $i, $tuple->[$i] ) or last;
        }
        if ( !$bound ) {
            $result[$k] = [ $sth->err, $sth->errstr, $sth->state ];
            $sth->set_err( undef, undef );
            next;
        }
        $messages .= _batch_row( $sth, $layout ) // next;
        push @numbers, $k;
        next if @numbers < $most;
        _batch_run( $sth, $dbh, $layout, \@numbers, \$messages, \@result ) or return;
        @numbers  = ();
        $messages = '';
    }
    if (@numbers) {
        _batch_run( $sth, $dbh, $layout, \@numbers, \$messages, \@result ) or return;
    }

    # as after execute
    $dbh->{ib_last_returning} = undef if $sth->{fbpp_type} == stmt_insert;
    DBD::FirebirdPP::db::_auto_commit( $dbh, $sth ) or return;
    return \@result;
}

# fb_scroll: where the next fetch goes, with the numbers of the protocol:
# 0 next, 1 prior, 2 first, 3 last, 4 absolute, 5 relative
sub _scroll_set {
    my ( $sth, $move, $n ) = @_;
    return $sth->set_err( 2, $sth->{ib_scrollable}
        ? 'fb_scroll: the statement has no open cursor (execute it first)'
        : 'fb_scroll: the statement was not prepared with fb_scrollable', 'HY000' )
        unless $sth->{fbpp_open} && $sth->{ib_scrollable};
    my $max = 0x7fffffff;
    $sth->{fbpp_scroll_to} = [ $move, $n > $max ? $max : $n < -$max ? -$max : int $n ];
    return 1;
}

# Move a scrollable cursor: the row there, or nothing (at an end, or with the
# error set). next and prior read several rows at once, so the server's cursor
# is ahead of the program's:
#   fbpp_way     the direction of the rows in fbpp_buffer: 1, -1, or 0
#   fbpp_at_end  1: after these rows comes the end, or the error fbpp_late;
#                2: the program has seen that
sub _scroll_fetch {
    my ( $sth, $dbh ) = @_;
    my ( $move, $n ) = @{ delete $sth->{fbpp_scroll_to} || [ 0, 0 ] };
    my $step = $move == 0 ? 1 : $move == 1 ? -1 : $move == 5 ? $n : undef;

    if ( defined $step ) {
        my ( $buffer, $way ) = @{$sth}{qw(fbpp_buffer fbpp_way)};
        if ( $step * $way > 0 ) {
            if ( abs $step <= @$buffer ) {
                splice @$buffer, 0, abs($step) - 1;
                return shift @$buffer;
            }
            return _scroll_end($sth) if $sth->{fbpp_at_end};
        }
    }

    # an error that has come comes first, as with the client library: where it
    # leaves the server's cursor is not certain
    return _scroll_end($sth) if $sth->{fbpp_late};

    if ( defined $step ) {
        my $ahead = $sth->{fbpp_way} * ( @{ $sth->{fbpp_buffer} } + ( $sth->{fbpp_at_end} == 1 ? 1 : 0 ) );
        ( $move, $n ) = ( 5, $step - $ahead ) if $ahead || $move == 5;
    }

    my $many = $move < 2;
    my ( $rows, $end, $error ) = eval {
        local $SIG{__DIE__};
        $dbh->{fbpp_wire}->fetch( @{$sth}{qw(fbpp_stmt fbpp_cols)},
            $many ? $sth->{fbpp_batch} : 1, $move, $n );
    };
    $error = $@ unless $rows;
    $rows ||= [];
    @{$sth}{qw(fbpp_buffer fbpp_late)} = ( $rows, $error );
    if ($many) {
        $sth->{fbpp_way} = $move ? -1 : 1;
        $sth->{fbpp_at_end} = $end || $error ? 1 : 0;
    }
    else {
        $sth->{fbpp_way} = @$rows || $move == 2 || $move == 3 ? 0 : $n <=> 0;
        $sth->{fbpp_at_end} = @$rows ? 0 : 1;
    }
    return @$rows ? shift @$rows : _scroll_end($sth);
}

# the program has come to the end of the rows, or to an error
sub _scroll_end {
    my ($sth) = @_;
    $sth->{fbpp_buffer} = [];
    $sth->{fbpp_at_end} = 2;
    my $error = delete $sth->{fbpp_late} or return;
    return DBD::FirebirdPP::_set_error( $sth, $error );
}

sub _drop {
    my ($sth) = @_;
    my $dbh  = $sth->{fbpp_dbh};
    my $stmt = $sth->{fbpp_stmt};
    if ( $sth->{fbpp_open} ) {
        $sth->{fbpp_open} = 0;
        $dbh->{fbpp_cursors}-- if $dbh;
    }
    $sth->{fbpp_stmt} = undef;
    $dbh->{fbpp_wire}->free( $stmt, DBD::FirebirdPP::Wire::DSQL_drop() )
        if defined $stmt && $dbh && $dbh->{fbpp_wire};
    return;
}

sub DESTROY {
    my ($sth) = @_;
    my $dbh = $sth->{fbpp_dbh};
    return if $sth->FETCH('InactiveDestroy');    # a forked child's copy
    if ($dbh) {
        # (commits under AutoCommit, as finish does)
        $sth->finish if $dbh->{fbpp_wire} && $sth->FETCH('Active');
        delete $dbh->{fbpp_sths}{ Scalar::Util::refaddr($sth) };
    }
    _drop($sth);
}

1;

__END__

=head1 NAME

DBD::FirebirdPP - DBI driver for Firebird in Perl only (prototype)

=head1 SYNOPSIS

  use DBI;

  my $dbh = DBI->connect(
      'dbi:FirebirdPP:db=/var/lib/firebird/data/test.fdb;host=localhost;fb_charset=UTF8',
      'SYSDBA', 'masterkey', { RaiseError => 1, fb_enable_utf8 => 1 } );

=head1 DESCRIPTION

A prototype of a driver that speaks the Firebird wire protocol itself: it
needs neither a C compiler nor the Firebird client library. The DSN and the
attributes are those of L<DBD::Firebird>, as far as they are supported.

It connects over TCP to a server of Firebird 3.0 or later. A DSN without a
host means C<localhost>: there is no embedded engine. It needs a Perl with
64-bit integers.

It is installed together with L<DBD::Firebird>. Where that cannot be built,
install only this driver:

  cpanm --configure-args=--pp DBD::Firebird

or, in the unpacked distribution, C<perl Makefile.PL --pp>.

=head2 Login and encryption

The login uses the authentication plugin C<Srp256> or C<Srp>: the server must
have one of them in C<AuthServer>, and a password for the user that was set
with it. There is no C<Legacy_Auth>, whose password hash is not safe to send:
a user who has only a password for it gets the error of a wrong password.

The connection is encrypted if the server offers it, which is its default, with
the plugin C<ChaCha64>, C<ChaCha> (Firebird 4.0 and later) or C<Arc4>. The
attribute C<fb_config> takes the entries C<WireCrypt>, C<WireCryptPlugin>,
C<WireCompression> and C<AuthClient> of F<firebird.conf>: with
C<fb_config =E<gt> 'WireCrypt=Required'> the connection fails if it would not be
encrypted.

With C<fb_config =E<gt> 'WireCompression=true'> the connection is compressed
with zlib (by L<Compress::Raw::Zlib>, which comes with Perl), if the server
agrees; it is then compressed before it is encrypted. That pays off over a slow
network, for large rows and BLOBs; on a fast one it costs time. The connection
of the events is not compressed.

The ciphers in Perl take about half a second for a megabyte. With
L<CryptX|https://metacpan.org/dist/CryptX> installed they are much faster; it is
used by itself. The login takes part of a second, as Perl calculates with large
numbers.

=head2 Interrupted requests

A C<die> in a signal handler of the program, such as a timeout with C<alarm>,
interrupts a request at once. The connection is then closed, because the rest
of the answer is still on its way; connect again to go on.

=head2 Supported

Transactions, AutoCommit and C<fb_softcommit>; prepared statements with
parameters; all data types, with L<arrays|DBD::Firebird/ARRAYS> as
nested array references; C<RETURNING>, C<fb_auto_returning> and
C<last_insert_id>; C<EXECUTE PROCEDURE>; named cursors (C<FOR UPDATE>); BLOBs,
also piece by piece (L<DBD::Firebird/STREAMING BLOBS>, with objects of the
class C<DBD::FirebirdPP::Blob>);
L<scrollable cursors|DBD::Firebird/SCROLLABLE CURSORS> (C<fb_scrollable>,
C<fb_scroll>), with Firebird 5.0 or later; C<execute_array> in
L<batches|DBD::Firebird/BATCH EXECUTION>, with Firebird 4.0 or later;
L<events|DBD::Firebird/EVENT ALERT SUPPORT> (see L</Events>);
the L<services API|DBD::Firebird::Service> (C<< DBD::FirebirdPP->service >>:
backup and restore, also streamed, users, statistics, validation, repair, limbo
transactions, shutdown and trace sessions), whose connection is encrypted and
logs in as that of a database;
statement timeouts (C<fb_timeout>, with Firebird 4.0 or later); the catalog
methods and C<fb_dbi_metadata>; the date formats; the errors with the messages,
codes and SQLSTATEs of the client library; and the methods

  fb_database_info  fb_tx_info        fb_set_tx_param  fb_prepare_transaction
  fb_cancel         fb_drop_database  fb_plan          fb_statement_info

C<< $sth->cancel >> and C<fb_cancel> work from a signal handler, also from one
of Perl's usual, deferred kind, and the connection goes on after them.

=head2 Events

C<fb_init_event>, C<fb_wait_event>, C<fb_register_callback> and
C<fb_cancel_callback> work as in L<DBD::Firebird/EVENT ALERT SUPPORT>. The
server sends events on a second connection, which it opens when a program
first asks for events: the server's C<RemoteAuxPort> (by default a random
one) must be reachable, as for the client library. That connection is not
encrypted; it carries only the names of the events and their counts.

A callback runs from the signal C<SIGIO>, which that connection sends when an
event comes: in the thread of the program, between two Perl operations, as a
signal handler does.

=over

=item *

The callback may run in the middle of a method of a database handle, also of
that of the events: do not use the same connection in it. Its events are
registered again when that method is over.

=item *

An event ends a C<sleep>, C<select> or C<sysread> early, so that the callback
can run. The driver keeps its own handler in C<$SIG{IO}>; one that the program
had before is called too, for each signal.

=item *

A callback that dies is a warning, and it is not called again. One that
returns false is not called again either, until it is registered again or
cancelled.

=item *

C<fb_cancel_callback> and the end of an event handle cancel the registration
in the server too.

=item *

There are callbacks on the systems that have the signal (not on Windows), in
the first thread of a program only, and not at all with a Perl with threads
outside Linux: C<< DBD::FirebirdPP->event_callbacks >> says whether there
are. Otherwise C<fb_register_callback> fails; C<fb_wait_event> always works.

=back

The class methods C<create_database> and C<gfix> are those of
L<DBD::Firebird>. C<client_version> and the like give the version of Firebird
whose protocol the driver speaks, as there is no client library.

=head2 Not supported yet

Databases that need a key from the client, and the compression of the
connection to the services manager.

=head1 SEE ALSO

L<DBD::Firebird>, L<DBD::FirebirdFFI>

=head1 COPYRIGHT

Copyright (c) 2026 the DBD::Firebird authors.

You may distribute under the terms of either the GNU General Public License
or the Artistic License, as specified in the Perl README file.

=cut
