#
#   DBD::FirebirdRust - DBI driver for Firebird on rsfbclient, the Firebird
#   client written in Rust (its own wire protocol: no client library)
#
#   Copyright (c) 2026 the DBD::Firebird authors
#
#   You may distribute under the terms of either the GNU General Public
#   License or the Artistic License, as specified in the Perl README file.
#

package DBD::FirebirdRust;

use 5.010;
use strict;
use warnings;

use Carp ();
use DBI 1.41 ();
use Scalar::Util ();

use DBD::Firebird::Driver ();

our $VERSION = '0.10';


our $drh;
our ( $err, $errstr, $sqlstate ) = ( 0, '', '' );

sub driver {
    return $drh if $drh;
    my ( $class, $attr ) = @_;
    $drh = DBI::_new_drh(
        "${class}::dr",
        {   Name        => 'FirebirdRust',
            Version     => $VERSION,
            Err         => \$err,
            Errstr      => \$errstr,
            State       => \$sqlstate,
            Attribution => "DBD::FirebirdRust $VERSION (rsfbclient)",
        }
    );
    return $drh;
}

sub CLONE { undef $drh }

# no client library: the wire protocol of Firebird 3.0 to 6.0, as
# DBD::FirebirdPP has it
sub client_version       { return '5.0' }
sub client_major_version { return 5 }
sub client_minor_version { return 0 }
sub fb_api_ver           { return 50 }
sub event_callbacks      { require DBD::FirebirdPP; return DBD::FirebirdPP->event_callbacks }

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

sub _service_attach {
    my ( $name, $spb ) = @_;
    return _service_call( sub { DBD::FirebirdRust::API::Svc->attach( $name, $spb ) } );
}

sub _service_detach { my ($svc) = @_; return _service_call( sub { $svc->detach } ) }
sub _service_start  { my ( $svc, $spb ) = @_; return _service_call( sub { $svc->start($spb) } ) }

sub _service_query {
    my ( $svc, @args ) = @_;    # items sent, items asked for, size
    return _service_call( sub { $svc->query(@args) } );
}

# the error as the message of a croak, as the other drivers give it
sub _service_call {
    my ($code) = @_;
    my $result;
    my $ok = eval { local $SIG{__DIE__}; $result = $code->(); 1 };
    return $result if $ok;
    my $error = $@;

    # anything else, such as the die of a signal handler, is passed on as it is
    die $error unless ref $error eq 'DBD::FirebirdRust::API::Error';
    Carp::croak( _message($error) );
}

# a DPB of these items: [ item, bytes ]
sub _dpb { return join '', "\x01", map { pack 'C C/a*', @$_ } @_ }

# attach with these DPB items, which do the work, and detach
sub _attached {
    my ( $prefix, $params, $create, @dpb ) = @_;
    my ( $user, $password ) = map { _bytes($_) } @{$params}{qw(user password)};
    $user     = $ENV{ISC_USER}     unless defined $user;
    $password = $ENV{ISC_PASSWORD} unless defined $password;
    my $att = eval {
        DBD::FirebirdRust::API::attach( _bytes( $params->{db_path} ), $user, $password, undef, undef,
            $params->{dialect} || 3, _dpb( [ 77, '' ], @dpb ), $create );
    };
    Carp::croak( $prefix . _message($@) ) unless $att;
    eval { $att->detach };
    return;
}

sub _bytes {
    my ($v) = @_;
    return undef unless defined $v;
    $v = "$v";
    utf8::encode($v) if utf8::is_utf8($v);
    return $v;
}

sub _message {
    my ($e) = @_;
    my $text = ref $e eq 'DBD::FirebirdRust::API::Error' ? $e->{message} : "$e";
    $text =~ s/\s+\z//;
    return $text;
}

# run a call of the API; an error goes to $h, and the call returns nothing
sub _call {
    my ( $h, $code ) = @_;
    my @r = eval { local $SIG{__DIE__}; $code->() };
    return wantarray ? @r : $r[0] unless $@;
    return _set_error( $h, $@ );
}

sub _set_error {
    my ( $h, $e ) = @_;
    if ( ref $e eq 'DBD::FirebirdRust::API::Error' ) {
        $h->set_err( $e->{code} || -1, _message($e), $e->{state} || 'HY000' );
    }
    elsif ( ref $e && eval { $e->isa('DBD::FirebirdPP::Error') } ) {    # (the connection for events)
        $h->set_err( @{$e}{qw(sqlcode text state)} );
    }
    else {
        $h->set_err( -1, _message($e), 'HY000' );
    }
    return;
}

# ----------------------------------------------------------------------

package DBD::FirebirdRust::dr;

use strict;
use warnings;

our $imp_data_size = 0;

# connection options of the DSN or connect(): [ DPB item, is a number ]
my %DPB_OPTIONS = (
    ib_cache             => [ 5,   1 ],
    ib_dbkey_scope       => [ 13,  1 ],
    ib_session_time_zone => [ 91,  0 ],
    ib_set_bind          => [ 93,  0 ],
    ib_decfloat_round    => [ 94,  0 ],
    ib_decfloat_traps    => [ 95,  0 ],
    ib_parallel_workers  => [ 100, 1 ],
    ib_search_path       => [ 105, 0 ],
    ib_config            => [ 87,  0 ],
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
    if ( defined $p->{host} && length $p->{host} && $db !~ m{^[^:/\\]{2,}(?:/\d+)?:} ) {
        $db = $p->{host} . ( $p->{port} ? "/$p->{port}" : '' ) . ":$db";
    }

    $user = $ENV{ISC_USER}     unless defined $user && length $user;
    $pass = $ENV{ISC_PASSWORD} unless defined $pass && length $pass;
    my $option  = sub { defined $p->{ $_[0] } ? $p->{ $_[0] } : $attr->{ $_[0] } };
    my $dialect = $option->('ib_dialect') || 3;
    Carp::croak('Positive timeout required')
        if defined $p->{timeout} && !( $p->{timeout} > 0 );

    my $bytes = \&DBD::FirebirdRust::_bytes;
    my @dpb = (
        [ 77, '' ],    # the strings are UTF-8
        [ 71, pack 'V', $$ ],
        [ 74, $bytes->($0) ],
        ( $p->{timeout} ? [ 57, pack 'V', $p->{timeout} ] : () ),
    );
    for my $name ( sort keys %DPB_OPTIONS ) {
        my $value = $option->($name);
        next unless defined $value && length $value;
        my ( $item, $is_int ) = @{ $DPB_OPTIONS{$name} };
        $value =~ s/[\r\n;]+/\n/g if $name eq 'ib_config';
        $value = $is_int ? pack( 'V', $value ) : $bytes->($value);
        ( my $fb = $name ) =~ s/^ib_/fb_/;
        Carp::croak( sprintf '%s: value too long (%d bytes, at most 255)', $fb, length $value )
            if length $value > 255;
        push @dpb, [ $item, $value ];
    }
    my $triggers = $option->('ib_db_triggers');
    push @dpb, [ 72, "\1" ] if defined $triggers && !$triggers;

    my $charset = $option->('ib_charset');
    my $att = DBD::FirebirdRust::_call( $drh, sub {
        DBD::FirebirdRust::API::attach( $bytes->($db), $bytes->($user), $bytes->($pass),
            $bytes->( $option->('ib_role') ), $charset, $dialect, DBD::FirebirdRust::_dpb(@dpb), 0 );
    } ) or return;

    my ($name) = $dsn =~ /(db=[^;]+)/;
    $name ||= "db=$db";
    my ( $outer, $dbh ) = DBI::_new_dbh( $drh, { Name => $name } );
    $dbh->{fbrs_att}     = $att;
    $dbh->{fbrs_dialect} = $dialect;
    $dbh->{fbrs_sths}    = {};
    $dbh->{fbrs_ddl}     = 0;
    $dbh->{fbrs_cursors} = 0;
    $dbh->{ib_charset}    = $charset;
    $dbh->{fbdrv_tpb}     = '';    # from fb_set_tx_param
    $dbh->{$_} = 0 for qw(ib_enable_utf8 ib_bignum ib_softcommit ib_dbi_metadata ib_auto_returning);
    $dbh->{ib_embedded}        = '';
    $dbh->{ib_dateformat}      = '%x';
    $dbh->{ib_timeformat}      = '%X';
    $dbh->{ib_timestampformat} = '%c';
    $dbh->STORE( Active => 1 );
    return $outer;
}

sub data_sources { return () }

sub disconnect_all { }

# ----------------------------------------------------------------------

package DBD::FirebirdRust::db;

use strict;
use warnings;
use Scalar::Util ();

# the methods shared with the other drivers
BEGIN { DBD::Firebird::Driver->install('DBD::FirebirdRust') }

our $imp_data_size = 0;

sub _start_tx {
    my ( $dbh, $h ) = @_;
    return 1 if $dbh->{fbrs_tr};
    my $tr = DBD::FirebirdRust::_call( $h,
        sub { DBD::FirebirdRust::API::Tr->start( $dbh->{fbrs_att}, $dbh->{fbdrv_tpb} ) } )
        or return;
    $dbh->{fbrs_tr} = $tr;
    $dbh->{fbdrv_tr_serial}++;
    $dbh->{fbdrv_open_blobs} = 0;
    return 1;
}

# the transaction ends: the open cursors with it, and after DDL also the
# prepared statements, which would keep their tables in use. fb_softcommit
# keeps the transaction (unless $hard).
sub _end_tx {
    my ( $dbh, $h, $commit, $hard ) = @_;
    my $ddl = $dbh->{fbrs_ddl};
    $dbh->{fbrs_ddl} = 0;
    my $tr = $dbh->{fbrs_tr} or return 1;
    my $retain = $dbh->{ib_softcommit} && !$ddl && !$hard ? 1 : 0;
    unless ($retain) {
        for my $sth ( grep {defined} values %{ $dbh->{fbrs_sths} } ) {
            if ($ddl) {
                DBD::FirebirdRust::st::_drop($sth);
                $sth->STORE( Active => 0 );
            }
            elsif ( $sth->{fbrs_open} ) {
                DBD::FirebirdRust::st::_close_cursor( $sth, $dbh );
                $sth->STORE( Active => 0 );
            }
        }
    }
    my $ok = DBD::FirebirdRust::_call( $h,
        sub { $commit ? $tr->commit($retain) : $tr->rollback($retain); 1 } );
    delete $dbh->{fbrs_tr} if $ok && !$retain;
    return $ok;
}

# under AutoCommit: commit once no cursor is open (after DDL: at once)
sub _auto_commit {
    my ( $dbh, $h ) = @_;
    return 1 unless $dbh->{AutoCommit};
    return 1 if $dbh->{fbdrv_hold};    # a query of the driver within a statement
    return 1 if $dbh->{fbrs_cursors} && !$dbh->{fbrs_ddl} && !$dbh->{ib_softcommit};
    return _end_tx( $dbh, $h, 1 );
}

# for DBD::Firebird::Driver
sub _tr_active { return $_[0]{fbrs_tr} ? 1 : 0 }

sub _info {
    my ( $dbh, $kind, $request, $size ) = @_;
    return DBD::FirebirdRust::_call( $dbh, sub {
        my $att = $dbh->{fbrs_att} or die "Database disconnected\n";
        return _info_call( $size, sub {
            return $kind eq 'database' ? $att->info( $request, $_[0] )
                : $dbh->{fbrs_tr}->info( $request, $_[0] );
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
    return $dbh->set_err( -1, 'Database disconnected', 'HY000' ) unless $dbh->{fbrs_att};
    $attr = DBD::Firebird::Common::_ib_names( ref $attr eq 'HASH' ? $attr : {} );

    my $sql = $statement;
    my $auto;
    if ( $dbh->{ib_auto_returning} && $statement =~ /^\s*INSERT\b/i ) {
        my $with = _auto_returning_sql( $dbh, $statement );
        ( $sql, $auto ) = ( $with, 1 ) if defined $with;
    }

    my ( $outer, $sth ) = DBI::_new_sth( $dbh, { Statement => $statement } );
    $sth->{fbrs_auto}     = $auto;
    $sth->{ib_blob_stream} = $attr->{ib_blob_stream} ? 1 : 0;
    $sth->{ib_scrollable}  = $attr->{ib_scrollable} ? 1 : 0;
    $sth->{fbrs_dbh}      = $dbh;
    Scalar::Util::weaken( $sth->{fbrs_dbh} );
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

    DBD::FirebirdRust::st::_prepare( $sth, $dbh, $sql ) or return;
    $dbh->{fbrs_sths}{ Scalar::Util::refaddr($sth) } = $sth;
    Scalar::Util::weaken( $dbh->{fbrs_sths}{ Scalar::Util::refaddr($sth) } );
    return $outer;
}

# fb_timeout in milliseconds
sub _timeout {
    my ( $dbh, $value ) = @_;
    my $ms = int( $value || 0 );
    Carp::croak('fb_timeout: the timeout must not be negative') if $ms < 0;
    Carp::croak('fb_timeout needs a server of Firebird 4.0 or later')
        if $ms > 0 && $dbh && $dbh->{fbrs_att} && _ods($dbh) < 13;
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
    return DBD::FirebirdRust::_call( $dbh, sub { $dbh->{fbrs_tr}->prepare2; 1 } ) ? 1 : 0;
}

# cancel what runs on the connection (from a signal handler: the call that
# runs holds the connection, the canceller does not)
sub _cancel {
    my ( $dbh, $h ) = @_;
    return 0 unless $dbh && $dbh->{fbrs_att};
    return $dbh->{fbrs_att}->cancel ? 1 : 0;
}

sub fb_cancel { return _cancel( $_[0], $_[0] ) }

*ib_drop_database = \&fb_drop_database;
sub fb_drop_database {
    my ($dbh) = @_;
    return 0 unless $dbh->{fbrs_att};
    $dbh->STORE( Active => 0 );
    _end_tx( $dbh, $dbh, 0, 1 ) or return 0;
    for my $sth ( grep {defined} values %{ $dbh->{fbrs_sths} } ) {
        DBD::FirebirdRust::st::_drop($sth);
    }
    DBD::FirebirdRust::_call( $dbh, sub { $dbh->{fbrs_att}->drop; 1 } ) or return 0;
    delete $dbh->{fbrs_att};
    return 1;
}

# events: the event handles of DBD::FirebirdPP, which reads the connection
# that the server sends them on; the library registers for them
sub fb_init_event {
    my ( $dbh, @names ) = @_;
    return $dbh->set_err( 2, 'The database handle is not connected', 'HY000' )
        unless $dbh->{fbrs_att};
    require DBD::FirebirdPP;
    @DBD::FirebirdRust::Event::ISA = ('DBD::FirebirdPP::Event');
    return DBD::FirebirdRust::Event->_new( $dbh, @names );
}

# an event handle of this connection
sub _event {
    my ( $dbh, $event ) = @_;
    Carp::croak('Not a DBD::FirebirdRust::Event object')
        unless Scalar::Util::blessed($event) && $event->isa('DBD::FirebirdRust::Event');
    return $event if $dbh->{fbrs_att} && $event->{dbh} && $event->_mine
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

# a BLOB to write piece by piece
*ib_blob_create = \&fb_blob_create;
sub fb_blob_create { return DBD::FirebirdRust::Blob->_create( $_[0] ) }

sub ping {
    my ($dbh) = @_;
    return 0 unless $dbh->FETCH('Active') && $dbh->{fbrs_att};
    return eval { $dbh->{fbrs_att}->info( "\x{1b}\x{01}", 16 ); 1 } ? 1 : 0;    # isc_info_ods_version
}

sub disconnect {
    my ($dbh) = @_;
    return 1 unless $dbh->{fbrs_att};
    $dbh->STORE( Active => 0 );
    _end_tx( $dbh, $dbh, 0, 1 );    # as the XS driver: roll back
    for my $sth ( grep {defined} values %{ $dbh->{fbrs_sths} } ) {
        DBD::FirebirdRust::st::_drop($sth);
    }
    delete $dbh->{fbrs_tr};
    my $att = delete $dbh->{fbrs_att};
    return DBD::FirebirdRust::_call( $dbh, sub { $att->detach; 1 } );
}

sub STORE {
    my ( $dbh, $attr, $value ) = @_;
    if ( $attr eq 'AutoCommit' ) {
        my $on = $value ? 1 : 0;
        if ( $on && !$dbh->{AutoCommit} && $dbh->{fbrs_att} ) {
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
    $dbh->disconnect if $dbh->{fbrs_att};
}

# ----------------------------------------------------------------------

package DBD::FirebirdRust::Event;

use strict;
use warnings;

# (a DBD::FirebirdPP::Event, once fb_init_event has loaded that: a new thread
# looks for the methods of a class, and warns of one that is not there)
our @ISA;

sub _driver { return 'DBD::FirebirdRust' }
sub _wire   { my ( $class, $dbh ) = @_; return $dbh->{fbrs_att} }
sub _try    { my ( $class, $dbh, $code ) = @_; return DBD::FirebirdRust::_call( $dbh, $code ) }

# ----------------------------------------------------------------------

# A streamed BLOB (DBD::Firebird::Driver has the rest). The server sends more
# than a read asks for: $self->{buffer} keeps that for the next one.

package DBD::FirebirdRust::Blob;

use strict;
use warnings;

our @ISA = ('DBD::Firebird::Driver::Blob');

use constant isc_info_blob_total_length => 6;

sub _connected { return $_[1]{fbrs_att} }

sub _blob_create {
    my ( $self, $dbh ) = @_;
    return DBD::FirebirdRust::_call( $dbh, sub {
        @{$self}{qw(handle id)} = $dbh->{fbrs_att}->blob_create;
        1;
    } );
}

sub _blob_open {
    my ( $self, $dbh ) = @_;
    return DBD::FirebirdRust::_call( $dbh, sub {
        my $att = $dbh->{fbrs_att};
        $self->{handle} = $att->blob_open( $self->{id} );
        $self->{buffer} = '';
        my $items = DBD::Firebird::Driver::info_items(
            $att->blob_info( $self->{handle}, chr(isc_info_blob_total_length), 32 ) );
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
        DBD::FirebirdRust::_call( $dbh, sub {
            @{$self}{qw(buffer sent)} = $dbh->{fbrs_att}->blob_get( $self->{handle} );
            1;
        } ) or return;
    }
    $self->{eof} = 1 unless length $self->{buffer};
    return substr $self->{buffer}, 0, $max, '';
}

sub _blob_put {
    my ( $self, $dbh, $part ) = @_;
    return DBD::FirebirdRust::_call( $dbh,
        sub { $dbh->{fbrs_att}->blob_put( $self->{handle}, $part ) } );
}

sub _blob_close {
    my ( $self, $dbh, $h, $cancel ) = @_;
    my $blob = $self->{handle};
    $self->_blob_forget;
    return DBD::FirebirdRust::_call( $h, sub { $dbh->{fbrs_att}->blob_end( $blob, $cancel ) } );
}

sub _blob_forget { delete @{ $_[0] }{qw(handle buffer)}; return }

# ----------------------------------------------------------------------

package DBD::FirebirdRust::st;

use strict;
use warnings;

our $imp_data_size = 0;

use constant {
    SQL_TEXT         => 452,   SQL_VARYING         => 448,   SQL_SHORT     => 500,
    SQL_LONG         => 496,   SQL_INT64           => 580,   SQL_TIMESTAMP => 510,
    SQL_TYPE_DATE    => 570,   SQL_TYPE_TIME       => 560,   SQL_BLOB      => 520,
    SQL_ARRAY        => 540,   SQL_BOOLEAN         => 32764, SQL_INT128    => 32752,
    SQL_DEC16        => 32760, SQL_DEC34           => 32762, SQL_TIMESTAMP_TZ => 32754,
    SQL_TIME_TZ      => 32756, SQL_TIME_TZ_EX      => 32750, SQL_TIMESTAMP_TZ_EX => 32748,
};

# the statement types
use constant { stmt_select => 1, stmt_insert => 2, stmt_update => 3, stmt_delete => 4,
    stmt_ddl => 5, stmt_exec_procedure => 8, stmt_select_for_upd => 12 };

my $BOOL = $] >= 5.036;    # there are booleans

# the types that fb-cpp gives as text
my %AS_TEXT = ( SQL_INT128() => 1, SQL_DEC16() => 1, SQL_DEC34() => 1 );

# the types whose values Perl finishes (_values)
my %FINISH = map { $_ => 1 } SQL_TYPE_DATE, SQL_TYPE_TIME, SQL_TIMESTAMP, SQL_TIME_TZ,
    SQL_TIME_TZ_EX, SQL_TIMESTAMP_TZ, SQL_TIMESTAMP_TZ_EX, SQL_BLOB, SQL_ARRAY, keys %AS_TEXT;

# the elements of an array on the wire (XDR), those that do not come as text,
# by the type of a column that is converted like them: [ bytes, format ]
my %ELEMENT = (
    SQL_SHORT()        => [ 4,  'l>' ],
    SQL_LONG()         => [ 4,  'l>' ],
    SQL_INT64()        => [ 8,  'q>' ],
    482                => [ 4,  'f>' ],    # FLOAT
    480                => [ 8,  'd>' ],    # DOUBLE PRECISION
    SQL_BOOLEAN()      => [ 4,  'C x3' ],
    SQL_TYPE_DATE()    => [ 4,  'l>' ],
    SQL_TYPE_TIME()    => [ 4,  'N' ],
    SQL_TIMESTAMP()    => [ 8,  'l> N' ],
    SQL_TIME_TZ()      => [ 8,  'N N' ],
    SQL_TIMESTAMP_TZ() => [ 12, 'l> N N' ],
);

# bytes per character of the multi-byte character sets (RDB$CHARACTER_SETS)
my %BYTES_PER_CHAR = ( 3 => 3, 4 => 4, 5 => 2, 6 => 2, 44 => 2, 56 => 2, 57 => 2,
    67 => 2, 68 => 2, 69 => 4 );

my $GONE = 'statement handle is no longer valid: prepared statements are dropped when a '
    . 'transaction that ran DDL ends; prepare it again';

# for DBD::Firebird::Driver
sub _dbh       { return $_[0]->{fbrs_dbh} }
sub _columns   { return $_[0]->{fbrs_cols} }
sub _statement { return $_[0]->{fbrs_st} ? $_[0]->{fbrs_type} : undef }

# one item of the statement info, or undef when the server does not know it
sub _sql_info_item {
    my ( $sth, $item ) = @_;
    my $st = $sth->{fbrs_st} or return undef;
    my $items = DBD::FirebirdRust::_call( $sth,
        sub { DBD::FirebirdRust::db::_info_call( 1024, sub { $st->info( chr($item) . "\1", $_[0] ) } ) } )
        or return undef;
    return @$items && $items->[0][0] == $item ? $items->[0][1] : undef;
}

# what the library does not say of the columns, their schemas (Firebird 6.0),
# or of the parameters, their tables, columns and schemas: read once, when it
# is needed
my %NAME_ITEM = ( 16 => 'name', 17 => 'relname', 33 => 'schema' );

sub _load_names {
    my ( $sth, $input ) = @_;
    return if $sth->{ $input ? 'fbrs_names_in' : 'fbrs_names' }++;
    my $dbh  = $sth->{fbrs_dbh} or return;
    my $st   = $sth->{fbrs_st}  or return;
    my $vars = $sth->{ $input ? 'fbrs_params' : 'fbrs_cols' };
    my @ask  = ( $input ? ( 16, 17 ) : (), DBD::FirebirdRust::db::_ods($dbh) >= 14 ? 33 : () );
    return unless @$vars && @ask;
    eval {
        local $SIG{__DIE__};
        my $seen = 0;
        while ( $seen < @$vars ) {    # (a reply may be cut: go on from there)
            # sqlda_start, bind or select, describe_vars, sqlda_seq ... describe_end
            my $reply = $st->info( pack( 'C2 v C*', 20, 2, $seen + 1, $input ? 5 : 4, 7, 9, @ask, 8 ), 32000 );
            my ( $pos, $seq, $before, %name ) = ( 0, 0, $seen );
            while ( $pos < length $reply ) {
                my $item = ord substr $reply, $pos++, 1;
                next if $item == 4 || $item == 5;
                if ( $item == 8 ) {
                    if ( $seq > 0 && $seq <= @$vars ) {
                        length $name{$_} and $vars->[ $seq - 1 ]{$_} = $name{$_} for keys %name;
                        $seen = $seq;
                    }
                    ( $seq, %name ) = (0);
                    next;
                }
                last unless $item == 7 || $item == 9 || $NAME_ITEM{$item};    # the end, or cut
                my $value = unpack "x$pos v/a*", $reply;
                $pos += 2 + length $value;
                if    ( $item == 9 ) { $seq = DBD::Firebird::Driver::vax_int($value) }
                elsif ( $item != 7 ) { $name{ $NAME_ITEM{$item} } = $value }
            }
            last if $seen == $before;
        }
    };
    return;
}

# the description of a column or parameter, as DBD::Firebird::Driver has it
# (and as Firebird describes it to the other drivers: the scale of a text
# BLOB is its character set)
sub _var {
    my ($d) = @_;
    return {
        type     => $d->{type},
        subtype  => $d->{subtype},
        scale    => $d->{type} == SQL_BLOB && $d->{subtype} == 1 ? $d->{charset} : $d->{scale},
        len      => $d->{length},
        name     => $d->{name},
        relname  => $d->{relation},
        alias    => $d->{alias},
        owner    => $d->{owner},
        nullable => $d->{nullable},
        charset  => $d->{charset},
        schema   => undef,
    };
}

sub _prepare {
    my ( $sth, $dbh, $statement ) = @_;
    DBD::FirebirdRust::db::_start_tx( $dbh, $sth ) or return;
    utf8::encode($statement) if utf8::is_utf8($statement);
    my $st = DBD::FirebirdRust::_call( $sth, sub {
        DBD::FirebirdRust::API::St->prepare( $dbh->{fbrs_att}, $dbh->{fbrs_tr}, $statement,
            $dbh->{fbrs_dialect} );
    } ) or return;
    my $type = $st->type;
    return $sth->set_err( 2, 'fb_scrollable needs a SELECT statement (without FOR UPDATE)', 'HY000' )
        if $sth->{ib_scrollable} && $type != stmt_select;
    $st->set_scrollable if $sth->{ib_scrollable};
    $sth->{fbrs_st}   = $st;
    $sth->{fbrs_type} = $type;

    # INSERT/UPDATE/DELETE/MERGE ... RETURNING: of one row (run like a
    # procedure) or of several rows (a cursor, Firebird 5.0+)
    my $dml = $statement =~ /^\s*(?:INSERT|UPDATE|DELETE|MERGE)(?![A-Za-z0-9])/i;
    $sth->{fbrs_returning}  = $dml && $type == stmt_exec_procedure;
    $sth->{fbrs_dml_cursor} = $dml && $type == stmt_select;
    $sth->{fbrs_auto} = 0 unless $sth->{fbrs_returning};

    my $cols   = [ map { _var($_) } @{ $st->columns } ];
    my $params = [ map { _var($_) } @{ $st->params } ];

    # the columns whose values Perl finishes
    my @finish;
    for my $i ( 0 .. $#$cols ) {
        my $c = $cols->[$i];
        if ( $c->{type} == SQL_TEXT ) {
            my $charset = $c->{charset} & 0xff;
            $c->{bpc}    = $BYTES_PER_CHAR{$charset} or next;
            $c->{utf8cs} = $charset == 3 || $charset == 4;
        }
        elsif ( !$FINISH{ $c->{type} } ) { next }
        push @finish, $i;
    }

    if ( $type == stmt_select_for_upd ) {
        my $name = sprintf 'perl%016X', Scalar::Util::refaddr($sth);
        DBD::FirebirdRust::_call( $sth, sub { $st->set_cursor_name($name); 1 } ) or return;
        $sth->{CursorName} = $name;
    }

    $sth->{fbrs_shape} = _shapes($cols);
    $sth->{NAME} = [ map { length $cols->[$_]{alias} ? $cols->[$_]{alias} : "COLUMN$_" } 0 .. $#$cols ];
    $sth->{fbrs_cols}   = $cols;
    $sth->{fbrs_finish} = \@finish;
    $sth->{fbrs_params} = $params;
    $sth->{fbrs_bind}   = [];
    $sth->{fbrs_values} = {};
    $sth->STORE( NUM_OF_PARAMS => scalar @$params );
    $sth->STORE( NUM_OF_FIELDS => $sth->{fbrs_auto} ? 0 : scalar @$cols );
    return 1;
}

sub bind_param {
    my ( $sth, $param, $value, $attr ) = @_;
    return $sth->set_err( -1, "bind_param: parameter $param out of range", 'HY000' )
        if $param !~ /^\d+$/ || $param < 1 || $param > @{ $sth->{fbrs_params} };
    return _bind( $sth, $param - 1, $value );
}

# check a value as the XS driver does, and keep it (as bytes) for execute
sub _bind {
    my ( $sth, $i, $value ) = @_;
    my $p = $sth->{fbrs_params}[$i];
    if ( !defined $value ) {
        return $sth->set_err( 1, "You have not provided a value for non-nullable parameter #$i.", 'HY000' )
            unless $p->{nullable};
        delete $sth->{fbrs_values}{ $i + 1 };
        $sth->{fbrs_bind}[$i] = undef;
        return 1;
    }
    my $type = $p->{type};
    if ( $type == SQL_BLOB && Scalar::Util::blessed($value) && $value->isa('DBD::FirebirdRust::Blob') ) {
        # a streamed BLOB: bind its id (and do not keep the object, which
        # would keep the connection)
        my $id = $value->_bind_id( $sth, $sth->{fbrs_dbh} ) // return;
        $sth->{fbrs_values}{ $i + 1 } = "$value";
        $sth->{fbrs_bind}[$i] = \$id;
        return 1;
    }
    $sth->{fbrs_values}{ $i + 1 } = $value;
    if ( $type == SQL_ARRAY ) {    # (execute stores it)
        $sth->{fbrs_bind}[$i] = $value;
        return 1;
    }
    my $list = ref $value eq 'ARRAY';
    $value = _date_value( $type, $value );    # (a list as localtime() gives it)
    return $sth->set_err( 2, $DBD::Firebird::Driver::st::SHORT_DATE, 'HY000' )
        if $list && !defined $value;
    if ( $type == SQL_BOOLEAN ) {    # as Perl sees it, like the XS driver
        $value = $value ? 1 : 0;
    }
    else {
        my $bytes = "$value";
        utf8::encode($bytes) if utf8::is_utf8($bytes);
        my $max = $type == SQL_TEXT || $type == SQL_VARYING ? $p->{len} : $AS_TEXT{$type} ? 64 : undef;
        return $sth->set_err( 2, sprintf(
                'String truncation (%s): attempted to bind %d octets to column sized %d',
                $type == SQL_TEXT ? 'SQL_TEXT' : 'SQL_VARYING', length $bytes, $max ), 'HY000' )
            if defined $max && length $bytes > $max;
        $value = $bytes;
    }
    $sth->{fbrs_bind}[$i] = $value;
    return 1;
}

# store the ARRAY parameters: the values to execute with, in which they are
# references to the ids of the arrays, or nothing with the error set
sub _write_arrays {
    my ( $sth, $dbh ) = @_;
    my $params = $sth->{fbrs_params};
    my $bind   = $sth->{fbrs_bind};
    my @arrays = grep { $params->[$_]{type} == SQL_ARRAY && defined $bind->[$_] } 0 .. $#$params;
    return $bind unless @arrays;
    $bind = [@$bind];
    for my $i (@arrays) {
        my ( $sdl, $flat, $size ) = _array_param( $sth, $dbh, $params->[$i], $bind->[$i] );
        return unless defined $sdl;
        my $id = DBD::FirebirdRust::_call( $sth,
            sub { $dbh->{fbrs_att}->put_slice( $sdl, $flat, $size ) } ) // return;
        $bind->[$i] = \$id;
    }
    return $bind;
}

# the array with this id as nested array references
sub _read_array {
    my ( $sth, $dbh, $c, $id ) = @_;
    my ( $d, $sdl, $type, $size ) = _array_request( $sth, $dbh, $c );
    return unless $d;
    my ( $wire, $format ) = $type ? @{ $ELEMENT{$type} } : (0);
    my $data = DBD::FirebirdRust::_call( $sth,
        sub { $dbh->{fbrs_att}->get_slice( $id, $sdl, $size, $d->{count}, $wire ) } ) // return;
    if ( !$type ) {
        my @flat = unpack '(V/a*)*', $data;
        _array_text( $sth, $dbh, $d, \@flat );
        return _array_nest( $d, @flat );
    }
    my @flat = $type == SQL_TIMESTAMP || $type == SQL_TIME_TZ || $type == SQL_TIMESTAMP_TZ
        ? map { [ unpack $format, substr $data, $_ * $wire, $wire ] } 0 .. $d->{count} - 1
        : unpack "($format)*", $data;
    if ( $type == SQL_BOOLEAN ) { $_ = $BOOL ? !!$_ : $_ ? 1 : 0 for @flat }
    elsif ( $d->{scale} < 0 && ( $type == SQL_SHORT || $type == SQL_LONG || $type == SQL_INT64 ) ) {
        $_ = DBD::Firebird::Common::_scaled( $_, $d->{scale} ) for @flat;
    }
    elsif ( $FINISH{$type} ) {
        _values( $sth, $dbh, \@flat, [ ( { type => $type } ) x @flat ], [ 0 .. $#flat ] ) or return;
    }
    return _array_nest( $d, @flat );
}

sub execute {
    my ( $sth, @bind ) = @_;
    my $dbh = $sth->{fbrs_dbh} or return $sth->set_err( -1, 'the database handle is gone', 'HY000' );
    if (@bind) {
        return $sth->set_err( -1, sprintf( 'execute: %d values for %d parameters',
                scalar @bind, scalar @{ $sth->{fbrs_params} } ), 'HY000' )
            if @bind != @{ $sth->{fbrs_params} };
        for my $i ( 0 .. $#bind ) {
            _bind( $sth, $i, $bind[$i] ) or return;
        }
    }
    if ( $sth->FETCH('Active') ) {
        my $values = $sth->{fbrs_values};
        $sth->finish;
        $sth->{fbrs_values} = $values;
    }
    my $st = $sth->{fbrs_st};
    return $sth->set_err( 2, $GONE, 'HY000' ) unless $st && $dbh->{fbrs_att};
    DBD::FirebirdRust::db::_start_tx( $dbh, $sth ) or return;

    my $type   = $sth->{fbrs_type};
    my $cols   = $sth->{fbrs_cols};
    my $cursor = $type == stmt_select || $type == stmt_select_for_upd;
    $sth->{fbrs_rows} = 0;
    $sth->{fbrs_pending} = undef;
    $dbh->{fbrs_ddl}++ if $type == stmt_ddl;

    # what fetch reads each row, read once
    $sth->{fbrs_utf8} = $dbh->{ib_enable_utf8} ? 1 : 0;
    $sth->{fbrs_blob_max} = $sth->FETCH('LongReadLen') + 1;
    _set_stream($sth);

    my $values = _write_arrays( $sth, $dbh );
    if ( !$values ) {
        my @err = ( $sth->err, $sth->errstr, $sth->state );
        DBD::FirebirdRust::db::_auto_commit( $dbh, $sth );
        return $sth->set_err(@err);
    }

    my $tr = $dbh->{fbrs_tr};
    my ( $row, $rows );
    my $ok = eval {
        local $SIG{__DIE__};
        $st->set_timeout( $sth->{ib_timeout} || 0 ) if $sth->{ib_timeout} || $sth->{fbrs_timed};
        $sth->{fbrs_timed} = $sth->{ib_timeout};
        $st->execute( $tr, $values );
        $rows = $sth->{fbrs_returning} || $sth->{fbrs_dml_cursor} ? $st->affected(1)
            : $type == stmt_insert || $type == stmt_update || $type == stmt_delete ? $st->affected(0) : -1;
        $row = _shape( $sth, $st->fetch ) if !$cursor && @$cols;
        1;
    };
    if ( !$ok ) {
        my $error = $@;
        DBD::FirebirdRust::db::_auto_commit( $dbh, $sth );
        return DBD::FirebirdRust::_set_error( $sth, $error );
    }

    if ($cursor) {
        $sth->{fbrs_open} = 1;
        $sth->{fbrs_scroll_to} = undef;
        $dbh->{fbrs_cursors}++;
        $sth->STORE( Active => 1 );
        return '0E0' unless $sth->{fbrs_dml_cursor};
        $dbh->{ib_last_returning} = undef;
        $sth->{fbrs_rows} = $rows < 0 ? 0 : $rows;
        return $sth->{fbrs_rows} || '0E0';
    }

    # EXECUTE PROCEDURE or RETURNING: the one row is already there (a
    # RETURNING that changed nothing has none, not the NULLs the server sends)
    $dbh->{ib_last_returning} = undef
        if $type == stmt_insert || $sth->{fbrs_returning} && !$rows;
    if (@$cols) {
        undef $row if $sth->{fbrs_returning} && !$rows;
        if ($row) {
            _values( $sth, $dbh, $row ) or return;
            _keep_returning( $sth, $dbh, $row ) if $sth->{fbrs_returning};
        }
        if ( !$sth->{fbrs_auto} ) {
            $sth->{fbrs_pending} = $row;
            $sth->STORE( Active => 1 );
            return $rows || '0E0';
        }
    }
    $sth->{fbrs_rows} = $rows;
    DBD::FirebirdRust::db::_auto_commit( $dbh, $sth ) or return;
    $sth->FETCH('Active');    # (again the last handle used, for $DBI::rows)
    return $rows || '0E0';
}

# whether the rows of this execute have streamed BLOBs: the library then
# fetches their ids. ($open: the cursor is open already; once rows were
# fetched it is for the next execute.)
sub _set_stream {
    my ( $sth, $open ) = @_;
    my $on = $sth->{ib_blob_stream} ? 1 : 0;
    return if $on == ( $sth->{fbrs_stream} || 0 );
    $sth->{fbrs_stream} = $on if $sth->{fbrs_st}->set_blob_ids( $on, $open );
    return;
}

sub fetch {
    my ($sth) = @_;
    my $row;
    if ( $sth->{fbrs_open} ) {
        my $dbh = $sth->{fbrs_dbh} or return;
        if ( $sth->{ib_scrollable} ) {

            # where fb_scroll moves the cursor, or the next row; at the end
            # the cursor stays open, and can move back
            my ( $op, $n ) = @{ delete $sth->{fbrs_scroll_to} || [ 0, 0 ] };
            $row = eval { $sth->{fbrs_st}->scroll( $op, $n ) };
            unless ($row) {
                DBD::FirebirdRust::_set_error( $sth, $@ ) if $@;
                return;
            }
            _shape( $sth, $row );
            _values( $sth, $dbh, $row ) or return;
            $sth->{fbrs_rows}++;
        }
        else {
            $row = eval { $sth->{fbrs_st}->fetch };
            _shape( $sth, $row ) if $row;
            if ( !$row ) {
                my $error = $@;
                $sth->finish;    # (which clears the error)
                DBD::FirebirdRust::_set_error( $sth, $error ) if $error;
                return;
            }
            if ( @{ $sth->{fbrs_finish} } && !_values( $sth, $dbh, $row ) ) {
                my @err = ( $sth->err, $sth->errstr, $sth->state );
                $sth->finish;
                return $sth->set_err(@err);
            }
            if   ( $sth->{fbrs_dml_cursor} ) { _keep_returning( $sth, $dbh, $row ) }
            else                              { $sth->{fbrs_rows}++ }
        }
    }
    else {    # the row of EXECUTE PROCEDURE or RETURNING
        $row = $sth->{fbrs_pending};
        $sth->finish if $sth->FETCH('Active');
        return unless $row;
        $sth->{fbrs_rows} = 1;
    }
    if ( $sth->FETCH('ChopBlanks') ) {
        s/ +\z// for grep { defined && !ref } @$row;
    }
    return $sth->_set_fbav($row);
}

*fetchrow_arrayref = \&fetch;

# how fetch makes each value of the library (bytes) what DBD::FirebirdCpp
# gives: [ column, kind ] for the columns that need it
my %SHAPE = (
    480 => 'num', 482 => 'num', 530 => 'num', SQL_BOOLEAN() => 'bool',
    SQL_TEXT() => 'text', SQL_VARYING() => 'text', SQL_TIMESTAMP() => 'list',
    SQL_TIME_TZ() => 'time_tz', SQL_TIME_TZ_EX() => 'time_tz',
    SQL_TIMESTAMP_TZ() => 'list', SQL_TIMESTAMP_TZ_EX() => 'list',
);

sub _shapes {
    my ($cols) = @_;
    my @shape;
    for my $i ( 0 .. $#$cols ) {
        my $c    = $cols->[$i];
        my $kind = $c->{type} == SQL_BLOB ? ( $c->{subtype} == 1 ? 'blob' : undef ) : $SHAPE{ $c->{type} };
        push @shape, [ $i, $kind ] if $kind;
    }
    return \@shape;
}

sub _shape {
    my ( $sth, $row ) = @_;
    my $utf8 = $sth->{fbrs_utf8};
    for ( @{ $sth->{fbrs_shape} } ) {
        my ( $i, $kind ) = @$_;
        my $v = $row->[$i];
        next unless defined $v;
        if    ( $kind eq 'text' ) { utf8::decode( $row->[$i] ) if $utf8 }
        elsif ( $kind eq 'blob' ) { utf8::decode( $row->[$i] ) if $utf8 && !$sth->{fbrs_stream} }
        elsif ( $kind eq 'num' )  { $row->[$i] = 0 + $v }
        elsif ( $kind eq 'bool' ) { $row->[$i] = $BOOL ? !!$v : $v ? 1 : 0 }
        elsif ( $kind eq 'list' ) { $row->[$i] = [ split / /, $v ] }
        else { my @v = split / /, $v; shift @v; $row->[$i] = \@v }    # time_tz
    }
    return $row;
}

# make the values of the columns that need it those of the XS driver: the
# dates and times in their formats, CHAR in a character set of several bytes
# cut to its characters, LongReadLen, fb_bignum, arrays. ($cols and $finish:
# of values that are not a row's, the elements of an array.)
sub _values {
    my ( $sth, $dbh, $row, $cols, $finish ) = @_;
    $cols ||= $sth->{fbrs_cols};
    for my $i ( @{ $finish || $sth->{fbrs_finish} } ) {
        my $v = $row->[$i];
        next unless defined $v;
        my $c = $cols->[$i];
        my $t = $c->{type};
        if ( $t == SQL_TEXT ) {    # padded to bytes: cut to the declared characters
            my $chars = $c->{len} / $c->{bpc};
            if ( $c->{utf8cs} ) {
                my $decoded = utf8::is_utf8($v);
                utf8::decode($v) unless $decoded;
                $v = substr $v, 0, $chars if length $v > $chars;
                utf8::encode($v) unless $decoded;
            }
            else { $v = substr $v, 0, $chars }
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
        elsif ( $t == SQL_BLOB && $sth->{fbrs_stream} ) {
            $v = DBD::FirebirdRust::Blob->_new( $dbh, id => $v, subtype => $c->{subtype} );
        }
        elsif ( $t == SQL_BLOB ) {    # (read up to LongReadLen + 1 bytes)
            my $max = $sth->{fbrs_blob_max} - 1;
            my $chars = utf8::is_utf8($v);
            utf8::encode($v) if $chars;
            if ( length $v > $max ) {
                return $sth->set_err( -1, "Not enough LongReadLen buffer ($max bytes)", 'HY000' )
                    unless $sth->FETCH('LongTruncOk');
                $v = substr $v, 0, $max;
            }
            utf8::decode($v) if $chars;
        }
        elsif ( $t == SQL_ARRAY ) {
            $v = _read_array( $sth, $dbh, $c, $v ) // return;
        }
        else {    # INT128, DECFLOAT
            next unless $dbh->{ib_bignum};
            my $class = $t == SQL_INT128 && !$c->{scale} ? 'Math::BigInt' : 'Math::BigFloat';
            $v = $class->new($v);
        }
        $row->[$i] = $v;
    }
    return 1;
}

# a time in UTC with its zone: an offset + 1439 minutes, or the number of a
# named one (shown in UTC)
sub _zoned {
    my ( $sth, $kind, $days, $ticks, $zone, $offset ) = @_;
    $offset = $zone <= 2878 ? $zone - 1439 : 0 unless defined $offset;
    $ticks += $offset * 600_000;
    if    ( $ticks < 0 )            { $ticks += 864_000_000; $days-- }
    elsif ( $ticks >= 864_000_000 ) { $ticks -= 864_000_000; $days++ }
    return DBD::Firebird::Common::_datetime( $kind,
        $sth->{ $kind eq 'time' ? 'ib_timeformat' : 'ib_timestampformat' }, $days, $ticks, $offset );
}

sub rows {
    my ($sth) = @_;
    my $rows = $sth->{fbrs_rows};
    return defined $rows ? $rows : -1;
}

sub _close_cursor {
    my ( $sth, $dbh ) = @_;
    return unless $sth->{fbrs_open};
    $sth->{fbrs_open} = 0;
    $dbh->{fbrs_cursors}--;
    eval { $sth->{fbrs_st}->close } if $dbh->{fbrs_att};
    return;
}

# the statement is freed (DESTROY of the object)
sub _drop {
    my ($sth) = @_;
    my $dbh = $sth->{fbrs_dbh};
    _close_cursor( $sth, $dbh ) if $dbh;
    delete $sth->{fbrs_st};
    return;
}

sub finish {
    my ($sth) = @_;
    my $dbh = $sth->{fbrs_dbh};
    $sth->{fbrs_pending} = undef;
    $sth->{fbrs_values}  = {};
    _close_cursor( $sth, $dbh ) if $dbh;
    $sth->STORE( Active => 0 );
    DBD::FirebirdRust::db::_auto_commit( $dbh, $sth ) if $dbh && $dbh->{fbrs_att};
    return 1;
}

sub FETCH {
    my ( $sth, $attr ) = @_;
    $attr =~ s/^fb_/ib_/;
    if ( my $code = $DBD::Firebird::Driver::st::ATTR{$attr} ) {
        my $dbh  = $sth->{fbrs_dbh};
        my $cols = $sth->{fbrs_auto} ? [] : $sth->{fbrs_cols} || [];
        return $code->( $sth, $cols, $dbh && $dbh->{ib_dbi_metadata} );
    }
    if ( $attr eq 'ParamValues' ) {
        my $values = $sth->{fbrs_values} || {};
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
        $value = DBD::FirebirdRust::db::_timeout( $sth->{fbrs_dbh}, $value ) if $name eq 'timeout';
        $sth->{"ib_$name"} = $value;
        _set_stream( $sth, 1 ) if $name eq 'blob_stream' && $sth->{fbrs_open};
        return 1;
    }
    return $sth->SUPER::STORE( $attr, $value );
}

sub cancel { return DBD::FirebirdRust::db::_cancel( $_[0]{fbrs_dbh}, $_[0] ) }

# fb_scroll: where the next fetch goes (an operation of Common's %SCROLL)
sub _scroll_set {
    my ( $sth, $op, $n ) = @_;
    return $sth->set_err( 2, $sth->{ib_scrollable}
        ? 'fb_scroll: the statement has no open cursor (execute it first)'
        : 'fb_scroll: the statement was not prepared with fb_scrollable', 'HY000' )
        unless $sth->{ib_scrollable} && $sth->{fbrs_open};
    $sth->{fbrs_scroll_to} = [ $op, $op >= 4 ? $n : 0 ];
    return 1;
}

# execute_array sends the rows in batches (Firebird 4.0+): those of INSERT,
# UPDATE and DELETE with parameters and without BLOBs or arrays among them,
# nor RETURNING
sub _batch_usable {
    my ($sth) = @_;
    my $dbh = $sth->{fbrs_dbh} or return 0;
    return 0 unless $sth->{fbrs_st} && $dbh->{fbrs_att} && $dbh->{fbrs_att}->protocol >= 16;
    return 0 if @{ $sth->{fbrs_cols} } || !@{ $sth->{fbrs_params} } || $sth->{ib_timeout};
    my $type = $sth->{fbrs_type};
    return 0 unless $type == stmt_insert || $type == stmt_update || $type == stmt_delete;
    return 0 if grep { $_->{type} == SQL_BLOB || $_->{type} == SQL_ARRAY } @{ $sth->{fbrs_params} };
    return 1;
}

# the rows in batches: for each, its count, [ err, errstr, state ], or undef
# for a row to run alone. Each row is bound as for execute.
sub _batch_execute {
    my ( $sth, $tuples ) = @_;
    my $dbh = $sth->{fbrs_dbh};
    DBD::FirebirdRust::db::_start_tx( $dbh, $sth ) or return;

    my @result;
    $#result = $#$tuples;
    my $np = @{ $sth->{fbrs_params} };
    my ( @numbers, @rows );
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
        push @numbers, $k;
        push @rows, [ @{ $sth->{fbrs_bind} } ];
    }
    $sth->{fbrs_bind}   = [];
    $sth->{fbrs_values} = {};
    if (@rows) {
        my $done = eval {
            local $SIG{__DIE__};
            $sth->{fbrs_st}->batch( \@rows, $dbh->{fbrs_dialect} );
        };
        if ( !$done ) {
            my $error = $@;
            DBD::FirebirdRust::db::_auto_commit( $dbh, $sth );
            return DBD::FirebirdRust::_set_error( $sth, $error );
        }
        @result[@numbers] = @$done;
    }

    # as after execute
    $dbh->{ib_last_returning} = undef if $sth->{fbrs_type} == stmt_insert;
    DBD::FirebirdRust::db::_auto_commit( $dbh, $sth ) or return;
    return \@result;
}

# ----------------------------------------------------------------------
# The calls of the library (src/lib.rs), as the objects that
# DBD::FirebirdCpp has from its XS: an error dies with a
# DBD::FirebirdRust::API::Error, { code, state, message }.

package DBD::FirebirdRust::API;

use strict;
use warnings;
use Config ();
use File::Spec ();
use FFI::Platypus 2.00;
use FFI::Platypus::Buffer qw(scalar_to_buffer buffer_to_scalar);

# the library: $DBD_FIREBIRD_RUST_LIB, the one installed with this module
# (auto/DBD/FirebirdRust in @INC), or the one cargo built in rust/target
sub _lib {
    return $ENV{DBD_FIREBIRD_RUST_LIB} if $ENV{DBD_FIREBIRD_RUST_LIB};
    my $name = $^O eq 'darwin' ? 'libfbrust.dylib' : $^O eq 'MSWin32' ? 'fbrust.dll' : 'libfbrust.so';
    for my $dir (@INC) {
        next if ref $dir;
        my $file = File::Spec->catfile( $dir, qw(auto DBD FirebirdRust), $name );
        return $file if -f $file;
    }
    my ( $vol, $dir ) = File::Spec->splitpath( File::Spec->rel2abs(__FILE__) );
    return File::Spec->catpath( $vol,
        File::Spec->catdir( $dir, File::Spec->updir, File::Spec->updir, qw(target release) ), $name );
}

my $ffi = FFI::Platypus->new( api => 2, lib => _lib() );
$ffi->attach( [ fbr_error      => '_error' ]      => [qw(int* opaque*)] => 'string' );
$ffi->attach( [ fbr_error_status => '_error_status' ] => [qw(opaque* size_t*)] => 'void' );
$ffi->attach( [ fbr_attach     => '_attach' ]     => [qw(string uint16 string string string string string int opaque size_t int)] => 'opaque' );
$ffi->attach( [ fbr_detach     => '_detach' ]     => ['opaque'] => 'int' );
$ffi->attach( [ fbr_canceller  => '_canceller' ]  => ['opaque'] => 'opaque' );
$ffi->attach( [ fbr_cancel     => '_cancel' ]     => ['opaque'] => 'int' );
$ffi->attach( [ fbr_canceller_free => '_canceller_free' ] => ['opaque'] => 'void' );
$ffi->attach( [ fbr_drop       => '_drop' ]       => ['opaque'] => 'int' );
$ffi->attach( [ fbr_info       => '_info' ]       => [qw(opaque int opaque size_t uint32 opaque* size_t*)] => 'int' );
$ffi->attach( [ fbr_start      => '_start' ]      => [qw(opaque opaque size_t)] => 'int' );
$ffi->attach( [ fbr_end        => '_end' ]        => [qw(opaque int)] => 'int' );
$ffi->attach( [ fbr_prepare2   => '_prepare2' ]   => ['opaque'] => 'int' );
$ffi->attach( [ fbr_prepare    => '_prepare' ]    => [qw(opaque opaque size_t int)] => 'opaque' );
$ffi->attach( [ fbr_stmt_type  => '_stmt_type' ]  => [qw(opaque int* int*)] => 'int' );
$ffi->attach( [ fbr_describe   => '_describe' ]   => [qw(opaque int int int[5] opaque[4] size_t[4])] => 'int' );
$ffi->attach( [ fbr_execute    => '_execute' ]    => [qw(opaque opaque size_t int)] => 'int' );
$ffi->attach( [ fbr_event_port => '_event_port' ] => ['opaque'] => 'int' );
$ffi->attach( [ fbr_que_events => '_que_events' ] => [qw(opaque opaque size_t uint32)] => 'int' );
$ffi->attach( [ fbr_cancel_events => '_cancel_events' ] => [qw(opaque uint32)] => 'int' );
$ffi->attach( [ fbr_service_attach => '_service_attach' ] => [qw(string uint16 string string opaque size_t)] => 'opaque' );
$ffi->attach( [ fbr_service_detach => '_service_detach' ] => ['opaque'] => 'int' );
$ffi->attach( [ fbr_service_start  => '_service_start' ]  => [qw(opaque opaque size_t)] => 'int' );
$ffi->attach( [ fbr_service_query  => '_service_query' ]  => [qw(opaque opaque size_t opaque size_t uint32 opaque* size_t*)] => 'int' );
$ffi->attach( [ fbr_protocol   => '_protocol' ]   => ['opaque'] => 'int' );
$ffi->attach( [ fbr_batch      => '_batch' ]      => [qw(opaque opaque size_t uint32 int opaque* size_t*)] => 'int' );
$ffi->attach( [ fbr_affected   => '_affected' ]   => [qw(opaque int)] => 'sint64' );
$ffi->attach( [ fbr_fetch      => '_fetch' ]      => [qw(opaque opaque* size_t*)] => 'int' );
$ffi->attach( [ fbr_close      => '_close' ]      => ['opaque'] => 'int' );
$ffi->attach( [ fbr_free       => '_free' ]       => [qw(opaque int)] => 'void' );
$ffi->attach( [ fbr_stmt_info  => '_stmt_info' ]  => [qw(opaque opaque size_t uint32 opaque* size_t*)] => 'int' );
$ffi->attach( [ fbr_set_timeout => '_set_timeout' ] => [qw(opaque uint32)] => 'int' );
$ffi->attach( [ fbr_set_cursor => '_set_cursor' ] => [qw(opaque opaque size_t)] => 'int' );
$ffi->attach( [ fbr_set_scrollable => '_set_scrollable' ] => ['opaque'] => 'int' );
$ffi->attach( [ fbr_set_blob_ids => '_set_blob_ids' ] => [qw(opaque int int)] => 'int' );
$ffi->attach( [ fbr_blob_create => '_blob_create' ] => [qw(opaque opaque* size_t*)] => 'sint64' );
$ffi->attach( [ fbr_blob_open  => '_blob_open' ]  => [qw(opaque opaque size_t)] => 'sint64' );
$ffi->attach( [ fbr_blob_get   => '_blob_get' ]   => [qw(opaque uint32 opaque* size_t*)] => 'int' );
$ffi->attach( [ fbr_blob_put   => '_blob_put' ]   => [qw(opaque uint32 opaque size_t)] => 'int' );
$ffi->attach( [ fbr_blob_end   => '_blob_end' ]   => [qw(opaque uint32 int)] => 'int' );
$ffi->attach( [ fbr_blob_info  => '_blob_info' ]  => [qw(opaque uint32 opaque size_t uint32 opaque* size_t*)] => 'int' );
$ffi->attach( [ fbr_slice_get  => '_slice_get' ]
    => [qw(opaque opaque size_t opaque size_t uint32 uint32 uint32 opaque* size_t*)] => 'int' );
$ffi->attach( [ fbr_slice_put  => '_slice_put' ]
    => [qw(opaque opaque size_t uint32 opaque size_t opaque* size_t*)] => 'int' );
$ffi->attach( [ fbr_fetch_scroll => '_fetch_scroll' ] => [qw(opaque uint32 sint32 opaque* size_t*)] => 'int' );

# a call that talks to the server is running (in this thread): fb_cancel,
# from a signal handler, has something to cancel. The server does not answer
# the cancel packet, as fb_cancel_operation of the client library says
# "nothing to cancel".
our $BUSY = 0;
our @LATER;    # what waits for the end of that call (see Att::when_idle)
for my $name (qw(_detach _drop _info _start _end _prepare2 _prepare _execute _affected _fetch _close
    _stmt_info _set_cursor _fetch_scroll _batch
    _event_port _que_events _cancel_events
    _blob_create _blob_open _blob_get _blob_put _blob_end _blob_info
    _slice_get _slice_put))
{
    no strict 'refs';
    no warnings 'redefine';
    my $call = \&$name;
    *$name = sub {
        my $r;
        { local $BUSY = 1; $r = &$call }
        if ( @LATER && !$BUSY ) { $_->() for splice @LATER }
        return $r;
    };
}

# the error of a status vector as on the wire, made as DBD::FirebirdPP makes
# it, with the messages of Firebird: sqlcode, state, text
sub _status_error {
    my ($raw) = @_;
    my ( @status, $pos );
    $pos = 0;
    while ( $pos + 4 <= length $raw ) {
        my $arg = unpack 'N', substr $raw, $pos, 4;
        $pos += 4;
        last if $arg == 0;
        if ( $arg == 2 || $arg == 5 || $arg == 19 ) {    # strings
            my $len = unpack 'N', substr $raw, $pos, 4;
            push @status, $arg, substr $raw, $pos + 4, $len;
            $pos += 4 + $len + ( -$len & 3 );
        }
        else {
            push @status, $arg, unpack 'N', substr $raw, $pos, 4;
            $pos += 4;
        }
    }
    $status[$_] = unpack 'l', pack 'L', $status[$_] for grep { $_ & 1 && $status[ $_ - 1 ] == 4 } 0 .. $#status;
    return unless @status;
    require DBD::FirebirdPP::Wire;
    return DBD::FirebirdPP::Error->new(@status);
}

# die with the error of the call that failed. An error of the server is
# made from its status vector as DBD::FirebirdPP makes it, with the messages
# of Firebird: the text, SQLCODE and SQLSTATE of the client library.
sub _die {
    my ( $code, $state ) = ( 0, undef );
    my $message = _error( \$code, \$state );
    $state = $state ? $ffi->cast( opaque => 'string', $state ) : '';
    my ( $p, $n );
    _error_status( \$p, \$n );
    if ($n) {
        my $raw = buffer_to_scalar( $p, $n );
        my $e = _status_error($raw);
        ( $code, $state, $message ) = @{$e}{qw(sqlcode state text)} if $e;
    }
    die bless { code => $code || -1, state => $state || 'HY000', message => $message },
        'DBD::FirebirdRust::API::Error';
}

sub _ok { _die() if $_[0] < 0; return $_[0] }

# the bytes the library gave through ($ptr, $len)
sub _out { my ( $p, $n ) = @_; return $n ? buffer_to_scalar( $p, $n ) : '' }

sub version { return 'rsfbclient 0.31.0 (pure Rust, no client library)' }

# host[/port]:path: host (localhost when there is none), port (0: 3050), path
sub _parse {
    my ($db) = @_;
    return ( $1, $2 || 0, $3 ) if $db =~ m{^([^:/\\]{2,})(?:/(\d+))?:(.+)\z}s;
    return ( 'localhost', 0, $db );
}

# attach to host[/port]:path (localhost when there is no host), or create it
sub attach {
    my ( $db, $user, $pass, $role, $charset, $dialect, $dpb, $create ) = @_;
    ( my ( $host, $port ), $db ) = _parse($db);
    $dpb = substr $dpb, 1 if defined $dpb && length $dpb;    # (without the version)
    my ( $p, $n ) = scalar_to_buffer( $dpb // '' );
    my $h = _attach( $host, $port, $db, $user // '', $pass // '', $role, $charset, $dialect, $p, $n,
        $create ? 1 : 0 ) or _die();
    # (made now: fb_cancel runs while another call holds the attachment)
    return bless { h => $h, pid => $$, tid => _tid(), host => $host, cancel => _canceller($h) },
        'DBD::FirebirdRust::API::Att';
}

# The handles belong to the process and the thread that made them: a forked
# child and a new thread have copies, which must not free them.
sub _tid  { return $INC{'threads.pm'} ? threads->tid : 0 }
sub _mine { return $_[0]{pid} == $$ && $_[0]{tid} == _tid() }

package DBD::FirebirdRust::API::Att;

sub detach {
    my ($att) = @_;
    my $h = delete $att->{h} or return;
    my $r = DBD::FirebirdRust::API::_detach($h);
    $att->_close_events;
    return DBD::FirebirdRust::API::_ok($r);
}

sub drop {
    my ($att) = @_;
    DBD::FirebirdRust::API::_ok( DBD::FirebirdRust::API::_drop( $att->{h} ) );
    delete $att->{h};
    $att->_close_events;
    return;
}

# ---- for the event handles: what DBD::FirebirdPP::Wire has for them

sub is_open { return $_[0]{h} ? 1 : 0 }

# the connection that the server sends events on, made when it is first needed
sub events {
    my ($att) = @_;
    return $att->{events} if $att->{events};
    my $port = DBD::FirebirdRust::API::_ok( DBD::FirebirdRust::API::_event_port( $att->{h} ) );
    return $att->{events} = DBD::FirebirdPP::Wire::Events->new(
        DBD::FirebirdPP::Wire::_socket( $att->{host}, $port ) );
}

sub _close_events { my $events = delete $_[0]{events}; $events->close if $events; return }

sub que_events {
    my ( $att, $block, $id ) = @_;
    my ( $p, $n ) = FFI::Platypus::Buffer::scalar_to_buffer($block);
    DBD::FirebirdRust::API::_ok( DBD::FirebirdRust::API::_que_events( $att->{h}, $p, $n, $id ) );
    return 1;
}

sub cancel_events {
    my ( $att, $id ) = @_;
    DBD::FirebirdRust::API::_ok( DBD::FirebirdRust::API::_cancel_events( $att->{h}, $id ) );
    return 1;
}

# Run $code now, or, in a signal handler in the middle of a call of the
# library, when that is over. (Not if the connection is gone then.)
sub when_idle {
    my ( $att, $code ) = @_;
    if ($DBD::FirebirdRust::API::BUSY) {
        push @DBD::FirebirdRust::API::LATER, sub { $code->() if $att->{h} };
        return 0;
    }
    $code->();
    return 1;
}

# the reply of an info call of the database (or of its transaction)
sub info {
    my ( $att, $items, $size, $tr ) = @_;
    my ( $p, $n ) = FFI::Platypus::Buffer::scalar_to_buffer($items);
    my ( $out, $len );
    DBD::FirebirdRust::API::_ok(
        DBD::FirebirdRust::API::_info( $att->{h}, $tr ? 1 : 0, $p, $n, $size, \$out, \$len ) );
    return DBD::FirebirdRust::API::_out( $out, $len );
}

# ---- BLOBs piece by piece (an id: 8 bytes)

# ( handle, id )
sub blob_create {
    my ($att) = @_;
    my ( $out, $len );
    my $blob = DBD::FirebirdRust::API::_ok(
        DBD::FirebirdRust::API::_blob_create( $att->{h}, \$out, \$len ) );
    return ( $blob, DBD::FirebirdRust::API::_out( $out, $len ) );
}

sub blob_open {
    my ( $att, $id ) = @_;
    my ( $p, $n ) = FFI::Platypus::Buffer::scalar_to_buffer($id);
    return DBD::FirebirdRust::API::_ok( DBD::FirebirdRust::API::_blob_open( $att->{h}, $p, $n ) );
}

# the next bytes, and whether they are the last ones
sub blob_get {
    my ( $att, $blob ) = @_;
    my ( $out, $len );
    my $end = DBD::FirebirdRust::API::_ok(
        DBD::FirebirdRust::API::_blob_get( $att->{h}, $blob, \$out, \$len ) );
    return ( DBD::FirebirdRust::API::_out( $out, $len ), $end );
}

sub blob_put {
    my ( $att, $blob, $data ) = @_;
    my ( $p, $n ) = FFI::Platypus::Buffer::scalar_to_buffer($data);
    DBD::FirebirdRust::API::_ok( DBD::FirebirdRust::API::_blob_put( $att->{h}, $blob, $p, $n ) );
    return 1;
}

# close it, or with $cancel drop it
sub blob_end {
    my ( $att, $blob, $cancel ) = @_;
    DBD::FirebirdRust::API::_ok(
        DBD::FirebirdRust::API::_blob_end( $att->{h}, $blob, $cancel ? 1 : 0 ) );
    return 1;
}

sub blob_info {
    my ( $att, $blob, $items, $size ) = @_;
    my ( $p, $n ) = FFI::Platypus::Buffer::scalar_to_buffer($items);
    my ( $out, $len );
    DBD::FirebirdRust::API::_ok(
        DBD::FirebirdRust::API::_blob_info( $att->{h}, $blob, $p, $n, $size, \$out, \$len ) );
    return DBD::FirebirdRust::API::_out( $out, $len );
}

# ---- ARRAY columns (an id: 8 bytes), with a slice description (SDL)

# the $count elements of an array, of $size bytes each in the SDL's type: as
# they are on the wire, $wire bytes each, or (0) text, each with its length
sub get_slice {
    my ( $att, $id, $sdl, $size, $count, $wire ) = @_;
    my ( $out, $len );
    DBD::FirebirdRust::API::_ok( DBD::FirebirdRust::API::_slice_get( $att->{h},
        FFI::Platypus::Buffer::scalar_to_buffer($id), FFI::Platypus::Buffer::scalar_to_buffer($sdl),
        $count * $size, $count, $wire, \$out, \$len ) );
    return DBD::FirebirdRust::API::_out( $out, $len );
}

# store a new array of text elements; returns its id
sub put_slice {
    my ( $att, $sdl, $elements, $size ) = @_;
    my $data = pack '(N/a* x!4)*', @$elements;
    my ( $out, $len );
    DBD::FirebirdRust::API::_ok( DBD::FirebirdRust::API::_slice_put( $att->{h},
        FFI::Platypus::Buffer::scalar_to_buffer($sdl), @$elements * $size,
        FFI::Platypus::Buffer::scalar_to_buffer($data), \$out, \$len ) );
    return DBD::FirebirdRust::API::_out( $out, $len );
}

# the version of the wire protocol (16: Firebird 4.0)
sub protocol { return DBD::FirebirdRust::API::_protocol( $_[0]{h} ) }

# cancel what runs on it: true when the packet goes
sub cancel {
    my $c = $_[0]{cancel} or return 0;
    return $DBD::FirebirdRust::API::BUSY && DBD::FirebirdRust::API::_cancel($c) == 0;
}

sub DESTROY {
    my ($att) = @_;
    return unless DBD::FirebirdRust::API::_mine($att);
    my $c = delete $att->{cancel};
    DBD::FirebirdRust::API::_canceller_free($c) if $c;
    my $h = delete $att->{h};
    DBD::FirebirdRust::API::_detach($h) if $h;
    $att->_close_events;
}

# a connection to the service manager
package DBD::FirebirdRust::API::Svc;

# (the user and the password of the SPB go to the login)
sub attach {
    my ( $class, $name, $spb ) = @_;
    my ( $host, $port ) = DBD::FirebirdRust::API::_parse($name);
    my %login   = ( 28 => '', 29 => '' );    # isc_spb_user_name, isc_spb_password
    my $items = '';
    my $pos   = 2;                           # (after the version)
    while ( $pos + 2 <= length $spb ) {
        my ( $tag, $value ) = unpack "x$pos C C/a*", $spb;
        $pos += 2 + length $value;
        if ( exists $login{$tag} ) { $login{$tag} = $value }
        else                       { $items .= pack 'C C/a*', $tag, $value }
    }
    my ( $p, $n ) = FFI::Platypus::Buffer::scalar_to_buffer($items);
    my $h = DBD::FirebirdRust::API::_service_attach( $host, $port, @login{ 28, 29 }, $p, $n )
        or DBD::FirebirdRust::API::_die();
    return bless { h => $h, pid => $$, tid => DBD::FirebirdRust::API::_tid() }, $class;
}

sub detach {
    my $h = delete $_[0]{h} or return 1;
    DBD::FirebirdRust::API::_ok( DBD::FirebirdRust::API::_service_detach($h) );
    return 1;
}

# start an action: $spb is the action and its items
sub start {
    my ( $svc, $spb ) = @_;
    my ( $p, $n ) = FFI::Platypus::Buffer::scalar_to_buffer($spb);
    DBD::FirebirdRust::API::_ok( DBD::FirebirdRust::API::_service_start( $svc->{h}, $p, $n ) );
    return 1;
}

# the reply to the items asked for ($items), with the items sent ($send)
sub query {
    my ( $svc, $send, $items, $size ) = @_;
    my ( $out, $len );
    DBD::FirebirdRust::API::_ok( DBD::FirebirdRust::API::_service_query( $svc->{h},
        ( map { FFI::Platypus::Buffer::scalar_to_buffer($_) } $send, $items ),
        $size, \$out, \$len ) );
    return DBD::FirebirdRust::API::_out( $out, $len );
}

sub DESTROY {
    my ($svc) = @_;
    return unless $svc->{h} && DBD::FirebirdRust::API::_mine($svc);
    DBD::FirebirdRust::API::_service_detach( delete $svc->{h} );
}

package DBD::FirebirdRust::API::Tr;

sub start {
    my ( $class, $att, $tpb ) = @_;
    my ( $p, $n ) = FFI::Platypus::Buffer::scalar_to_buffer( $tpb // '' );
    DBD::FirebirdRust::API::_ok( DBD::FirebirdRust::API::_start( $att->{h}, $p, $n ) );
    return bless { att => $att }, $class;
}

sub commit   { DBD::FirebirdRust::API::_ok( DBD::FirebirdRust::API::_end( $_[0]{att}{h}, $_[1] ? 1 : 0 ) ) }
sub rollback { DBD::FirebirdRust::API::_ok( DBD::FirebirdRust::API::_end( $_[0]{att}{h}, $_[1] ? 3 : 2 ) ) }
sub prepare2 { DBD::FirebirdRust::API::_ok( DBD::FirebirdRust::API::_prepare2( $_[0]{att}{h} ) ) }
sub info     { my ( $tr, $items, $size ) = @_; return $tr->{att}->info( $items, $size, 1 ) }

package DBD::FirebirdRust::API::St;

use constant { SQL_TEXT => 452, SQL_VARYING => 448, SQL_BLOB => 520 };

sub prepare {
    my ( $class, $att, $tr, $sql, $dialect ) = @_;
    my ( $p, $n ) = FFI::Platypus::Buffer::scalar_to_buffer($sql);
    my $h = DBD::FirebirdRust::API::_prepare( $att->{h}, $p, $n, $dialect ) or DBD::FirebirdRust::API::_die();
    my $st = bless { h => $h, att => $att }, $class;
    my ( $np, $nc ) = ( 0, 0 );
    $st->{type} = DBD::FirebirdRust::API::_stmt_type( $h, \$np, \$nc );
    $st->{params}  = [ map { _describe( $h, 1, $_ ) } 0 .. $np - 1 ];
    $st->{columns} = [ map { _describe( $h, 0, $_ ) } 0 .. $nc - 1 ];
    return $st;
}

sub _describe {
    my ( $h, $params, $i ) = @_;
    my ( @out, @p, @n ) = ( (0) x 5 );
    @p = (undef) x 4;
    @n = (0) x 4;
    DBD::FirebirdRust::API::_ok( DBD::FirebirdRust::API::_describe( $h, $params, $i, \@out, \@p, \@n ) );
    my %d;
    @d{qw(type subtype scale length nullable)} = @out;
    @d{qw(name relation alias owner)} = map { DBD::FirebirdRust::API::_out( $p[$_], $n[$_] ) } 0 .. 3;
    $d{charset} = $d{type} == SQL_TEXT || $d{type} == SQL_VARYING ? $d{subtype} & 0xff
        : $d{type} == SQL_BLOB && $d{subtype} == 1 ? $d{scale} & 0xff : 0;
    return \%d;
}

sub type    { $_[0]{type} }
sub columns { $_[0]{columns} }
sub params  { $_[0]{params} }

# the values (bytes, undef for NULL, or a reference to the id of a BLOB) in
# one buffer
sub _pack {
    my ( $n, $values ) = @_;
    return pack( 'C*', map { defined $values->[$_] ? ref $values->[$_] ? 2 : 0 : 1 } 0 .. $n - 1 )
        . pack( '(V/a*)*', map { defined $_ ? ref $_ ? $$_ : $_ : '' } @{$values}[ 0 .. $n - 1 ] );
}

sub execute {
    my ( $st, $tr, $values ) = @_;
    my $buf = _pack( scalar @{ $st->{params} }, $values );
    my ( $p, $len ) = FFI::Platypus::Buffer::scalar_to_buffer($buf);
    my $cursor = $st->{type} == 1 || $st->{type} == 12 ? 1 : 0;
    DBD::FirebirdRust::API::_ok( DBD::FirebirdRust::API::_execute( $st->{h}, $p, $len, $cursor ) );
    return;
}

# execute for each of the rows, in batches: for each the rows it changed (-1
# when that is not known), its error [ code, text, state ], or undef for a
# row to execute alone
sub batch {
    my ( $st, $rows, $dialect ) = @_;
    my $n = @{ $st->{params} };
    my $buf = join '', map { _pack( $n, $_ ) } @$rows;
    my ( $p, $len ) = FFI::Platypus::Buffer::scalar_to_buffer($buf);
    my ( $out, $out_len );
    DBD::FirebirdRust::API::_ok( DBD::FirebirdRust::API::_batch(
        $st->{h}, $p, $len, scalar @$rows, $dialect, \$out, \$out_len ) );
    my @done = unpack '(l< V/a*)*', DBD::FirebirdRust::API::_out( $out, $out_len );
    my @result;
    while ( my ( $count, $status ) = splice @done, 0, 2 ) {
        my $e;
        push @result, $count != -1 ? ( $count < 0 ? -1 : $count )
            : length $status && ( $e = DBD::FirebirdRust::API::_status_error($status) )
            ? [ @{$e}{qw(sqlcode text state)} ] : undef;
    }
    return \@result;
}

sub affected {
    my $n = DBD::FirebirdRust::API::_affected( $_[0]{h}, $_[1] ? 1 : 0 );
    DBD::FirebirdRust::API::_die() if $n < 0;
    return $n;
}

# the next row: the values as bytes (the Perl side of the driver makes them
# what DBD::FirebirdCpp gives), or nothing at the end
sub fetch {
    my ($st) = @_;
    my ( $p, $len );
    my $r = DBD::FirebirdRust::API::_fetch( $st->{h}, \$p, \$len );
    return $st->_row( $r, $p, $len );
}

# the row where the scrollable cursor goes (see fbr_fetch_scroll)
sub scroll {
    my ( $st, $op, $n ) = @_;
    my ( $p, $len );
    my $r = DBD::FirebirdRust::API::_fetch_scroll( $st->{h}, $op, $n, \$p, \$len );
    return $st->_row( $r, $p, $len );
}

# fetch the BLOBs as their ids (false: too late for the open cursor)
sub set_blob_ids {
    my ( $st, $on, $open ) = @_;
    return DBD::FirebirdRust::API::_ok(
        DBD::FirebirdRust::API::_set_blob_ids( $st->{h}, $on, $open ? 1 : 0 ) );
}

sub set_scrollable { DBD::FirebirdRust::API::_ok( DBD::FirebirdRust::API::_set_scrollable( $_[0]{h} ) ) }

sub _row {
    my ( $st, $r, $p, $len ) = @_;
    DBD::FirebirdRust::API::_die() if $r < 0;
    return unless $r;
    my $n = @{ $st->{columns} };
    my ( $nulls, @v ) = unpack "a$n (V/a*)$n", FFI::Platypus::Buffer::buffer_to_scalar( $p, $len );
    my @null = unpack 'C*', $nulls;
    $null[$_] and $v[$_] = undef for 0 .. $n - 1;
    return \@v;
}

sub close { DBD::FirebirdRust::API::_ok( DBD::FirebirdRust::API::_close( $_[0]{h} ) ) }

sub info {
    my ( $st, $items, $size ) = @_;
    my ( $p, $n ) = FFI::Platypus::Buffer::scalar_to_buffer($items);
    my ( $out, $len );
    DBD::FirebirdRust::API::_ok( DBD::FirebirdRust::API::_stmt_info( $st->{h}, $p, $n, $size, \$out, \$len ) );
    return DBD::FirebirdRust::API::_out( $out, $len );
}

sub set_timeout { DBD::FirebirdRust::API::_set_timeout( $_[0]{h}, $_[1] || 0 ); return }

sub set_cursor_name {
    my ( $st, $name ) = @_;
    my ( $p, $n ) = FFI::Platypus::Buffer::scalar_to_buffer($name);
    DBD::FirebirdRust::API::_ok( DBD::FirebirdRust::API::_set_cursor( $st->{h}, $p, $n ) );
    return;
}

# freed with its attachment still there, or after it
sub DESTROY {
    my ($st) = @_;
    my $h = delete $st->{h} or return;
    return unless DBD::FirebirdRust::API::_mine( $st->{att} );
    DBD::FirebirdRust::API::_free( $h, $st->{att}{h} ? 1 : 0 );
}


1;

__END__

=head1 NAME

DBD::FirebirdRust - DBI driver for Firebird on rsfbclient, the client written in Rust

=head1 SYNOPSIS

  use DBI;

  my $dbh = DBI->connect( 'dbi:FirebirdRust:db=localhost:/path/to/db.fdb;ib_charset=UTF8',
      $user, $password, { RaiseError => 1, AutoCommit => 1 } );

=head1 DESCRIPTION

DBD::FirebirdRust is a driver of L<DBI> for Firebird on
L<rsfbclient|https://github.com/fernandobatels/rsfbclient>, the Firebird client
written in Rust, in its own implementation of the wire protocol: it needs no
Firebird client library. It talks to Firebird 3.0 to 6.0 over TCP, with SRP
authentication and wire encryption. It is built with L<DBD::Firebird> when
C<cargo> is found and can fetch the crates of F<rust/Cargo.lock>, on Linux,
the BSDs and macOS, and L<FFI::Platypus> 2.00 or later is installed, which
calls its library. C<perl Makefile.PL --no-rust> (or
C<DBD_FIREBIRD_NO_RUST=1>) leaves it out. C<perl Makefile.PL
--rust-lib=/path/to/libfbrust.so> takes a library that was built before, and
needs no C<cargo>: the releases on
L<GitHub|https://github.com/mariuz/perl-dbd-firebird/releases> have one for
Linux (x86-64 and ARM64) and macOS, see F<rust/README.md>.

The values of a row are read in Rust; the rest is the Perl of the other
drivers (L<DBD::Firebird::Driver>): the DSN, the attributes, the catalog
methods and the C<fb_*> methods are those of L<DBD::Firebird>, and it gives
the same values and errors. The database is C<host[/port]:path>, or a path on
C<localhost>.

The login uses the authentication plugin C<Srp256> or C<Srp>. A server that has
C<Legacy_Auth> in its C<AuthServer> goes on to it for a user it does not know
with these, and the driver then sends the hash of that plugin, as the client
library does. That hash is weak, and there is no wire encryption after such a
login: over a network that is not trusted, give the users a password for
C<Srp> and take C<Legacy_Auth> out of C<AuthServer>.

Not in it: the embedded engine.

ARRAY columns are nested array references, both ways: see
L<DBD::Firebird/ARRAYS>.

BLOBs can be read and written L<piece by piece|DBD::Firebird/STREAMING BLOBS>
(C<fb_blob_stream>, C<fb_blob_create>), with objects of the class
C<DBD::FirebirdRust::Blob>. C<fb_blob_stream> set on a statement handle after
its first row was fetched is for the next C<execute>.

L<Events|DBD::Firebird/EVENT ALERT SUPPORT> are those of DBD::FirebirdPP, on
the second connection that the server asks for: see
L<DBD::FirebirdPP/Events> for how a callback runs, and where there are
callbacks (C<< DBD::FirebirdRust->event_callbacks >>). One that comes during a
call of the library runs when that is over.

The L<services API|DBD::Firebird::Service> is C<< DBD::FirebirdRust->service >>:
backup and restore, also streamed, users, statistics, validation, repair,
limbo transactions, shutdown and trace sessions. Its connection is encrypted
and logs in as that of a database.

C<execute_array> sends the rows of an INSERT, UPDATE or DELETE in
L<batches|DBD::Firebird/BATCH EXECUTION>, to a server of Firebird 4.0 or
later.

C<fb_scrollable> opens scrollable cursors on a server of Firebird 5.0 or
later; a scrollable cursor fetches one row at a time. C<fb_cancel> and
C<< $sth->cancel >> send the cancel packet of the wire protocol, from the
signal handler that calls them (as with the XS driver, an unsafe one: see
L<POSIX/sigaction>); they return false when no call of the driver is
running.

The tests of DBD::Firebird run through it with C<DBD_FIREBIRD_TEST_RUST=1>.
C<DBD_FIREBIRD_RUST_LIB> names a library to load in place of the installed
one.

=head1 SEE ALSO

L<DBD::Firebird>, L<DBD::FirebirdCpp>, L<DBD::FirebirdFFI>, L<DBD::FirebirdPP>,
F<rust/README.md> in the distribution.

=head1 LICENSE

You may distribute under the terms of either the GNU General Public License
or the Artistic License, as specified in the Perl README file. rsfbclient is
under the MIT license (F<rust/vendor/rsfbclient-rust/LICENSE>), with the changes listed in
F<rust/vendor/README.md>.

=cut
