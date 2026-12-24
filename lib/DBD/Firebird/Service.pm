package DBD::Firebird::Service;

#   You may distribute under the terms of either the GNU General Public
#   License or the Artistic License, as specified in the Perl README file.

use strict;
use warnings;
use Carp;

# a service connection: not shared with a new thread
sub CLONE_SKIP { 1 }

# numbers from ibase.h: an older client library does not declare all of them,
# and the server tells when it does not know one
my %SPB = (
    version         => 2,      # isc_spb_version, isc_spb_current_version
    user            => 28,     # isc_spb_user_name
    password        => 29,     # isc_spb_password
    role            => 60,     # isc_spb_sql_role_name
    utf8            => 118,    # isc_spb_utf8_filename
    expected_db     => 124,    # isc_spb_expected_db
    dbname          => 106,    # isc_spb_dbname
    options         => 108,    # isc_spb_options
    verbose         => 107,    # isc_spb_verbose
);
my %ACTION = (
    backup        => 1,
    restore       => 2,
    repair        => 3,
    add_user      => 4,
    delete_user   => 5,
    modify_user   => 6,
    properties    => 8,
    statistics    => 11,
    trace_start   => 22,
    trace_stop    => 23,
    trace_suspend => 24,
    trace_resume  => 25,
    trace_list    => 26,
    users         => 29,    # isc_action_svc_display_user_adm
    validate      => 30,
);
my %INFO = (
    end            => 1,
    truncated      => 2,
    not_ready      => 4,
    server_version => 55,
    line           => 62,
    to_eof         => 63,
    timeout        => 64,
    running        => 67,
    stdin          => 78,
    limbo          => 66,     # isc_info_svc_limbo_trans: binary
    users          => 68,     # isc_info_svc_get_users: binary
);

# parameters of the actions: [ 'flag', bit in isc_spb_options ],
# [ 'str' or 'int', item ], [ 'list', item ] (one string or several)
my %BOTH = (
    metadata_only    => [ flag => 0x04 ],
    skip_data        => [ str  => 8 ],
    include_data     => [ str  => 19 ],
    parallel_workers => [ int  => 21 ],
);
my %BACKUP = (
    %BOTH,
    ignore_checksums   => [ flag => 0x01 ],
    ignore_limbo       => [ flag => 0x02 ],
    no_garbage_collect => [ flag => 0x08 ],
    non_transportable  => [ flag => 0x20 ],
    convert_external   => [ flag => 0x40 ],
    no_triggers        => [ flag => 0x8000 ],
    zip                => [ flag => 0x010000 ],
);
my %RESTORE = (
    %BOTH,
    deactivate_indexes => [ flag => 0x0100 ],
    no_shadow          => [ flag => 0x0200 ],
    no_validity        => [ flag => 0x0400 ],
    one_at_a_time      => [ flag => 0x0800 ],
    use_all_space      => [ flag => 0x4000 ],
    buffers            => [ int  => 9 ],
    page_size          => [ int  => 10 ],
);

my %STATISTICS = (
    data_pages      => [ flag => 0x01 ],
    header_only     => [ flag => 0x04 ],
    index_pages     => [ flag => 0x08 ],
    system_tables   => [ flag => 0x10 ],
    record_versions => [ flag => 0x20 ],
    encryption      => [ flag => 0x0100 ],
    tables          => [ list => 64 ],
    schemas         => [ list => 65 ],
);
my %VALIDATE = (
    include_tables  => [ str => 1 ],
    exclude_tables  => [ str => 2 ],
    include_indexes => [ str => 3 ],
    exclude_indexes => [ str => 4 ],
    lock_timeout    => [ int => 5 ],
    include_schemas => [ str => 6 ],
    exclude_schemas => [ str => 7 ],
);
my %SWEEP = ( parallel_workers => [ int => 52 ] );
# isc_spb_rpr_*: the work of gfix
my %REPAIR = (
    validate         => [ flag => 0x01 ],
    mend             => [ flag => 0x04 ],
    no_update        => [ flag => 0x10 ],
    ignore_checksums => [ flag => 0x20 ],
    kill_shadows     => [ flag => 0x40 ],
    full             => [ flag => 0x80 ],
    icu              => [ flag => 0x0800 ],
    upgrade          => [ flag => 0x1000 ],
);
my @REPAIR_ACTIONS = qw(validate mend kill_shadows icu upgrade);

# isc_spb_prp_sm_*
my %MODE = ( normal => 0, multi => 1, single => 2, full => 3 );
# how shutdown treats the users still connected
my %SHUTDOWN = ( force => 41, attachments => 42, transactions => 43 );

my $BUFFER = 32_000;    # sizes in the service calls are 16 bit

# names are sent as UTF-8 (with isc_spb_utf8_filename)
sub _bytes
{
    my ($s) = @_;
    utf8::encode($s) if utf8::is_utf8($s);
    return $s;
}

sub _str
{
    my ( $item, $s ) = @_;
    $s = _bytes($s);
    croak 'service parameter too long' if length $s > 32_000;
    return pack( 'C v', $item, length $s ) . $s;
}

sub _int { pack 'C V', @_ }

sub _given { defined $_[0] && length $_[0] }

sub _check_params
{
    my ( $method, $params, @known ) = @_;
    croak "Usage: \$service->$method( { params... } )" unless ref $params eq 'HASH';
    my %known = map { $_ => 1 } @known;
    my @unknown = sort grep { !$known{$_} } keys %$params;
    croak "$method: unknown parameter '$unknown[0]'" if @unknown;
}

# called by DBD::Firebird->service
sub new
{
    my ( $class, $driver, $params ) = @_;
    $params ||= {};
    croak "Usage: $driver->service( { params... } )" unless ref $params eq 'HASH';
    _check_params( 'service', $params, qw(host port user password role expected_db) );

    my $spb = pack 'C C', $SPB{version}, $SPB{version};
    for my $key (qw(user password role expected_db)) {
        next unless _given( $params->{$key} );
        my $v = _bytes( $params->{$key} );
        croak "service: $key too long" if length $v > 255;
        $spb .= pack( 'C C', $SPB{$key}, length $v ) . $v;
    }
    $spb .= pack 'C C', $SPB{utf8}, 0;

    my $name = 'service_mgr';
    if ( _given( $params->{host} ) ) {
        my $host = $params->{host};
        $host .= "/$params->{port}" if _given( $params->{port} );
        $name = "$host:$name";
    }
    elsif ( _given( $params->{port} ) ) {
        croak 'service: port needs a host';
    }

    my $self = bless { driver => $driver, attach => [ _bytes($name), $spb ] }, $class;
    $self->_handle;
    return $self;
}

# a function of the driver (DBD::Firebird, DBD::FirebirdEmbedded, DBD::FirebirdFFI)
sub _call
{
    my ( $self, $function, @args ) = @_;
    my @r;
    my $ok = do {
        local $@;
        my $done = eval { @r = $self->{driver}->can($function)->(@args); 1 };
        @r = ($@) unless $done;
        $done;
    };
    return $r[0] if $ok;
    my $error = $r[0];
    # an exception of a signal handler is passed on as it is
    die $error if ref $error || $error !~ s/ at [^\n]* line \d+\.?\n\z//;
    croak $error;
}

# the connection; made again when _drop closed it, or in a forked child
sub _handle
{
    my ($self) = @_;
    croak 'service: not connected' unless $self->{attach};
    if ( !defined $self->{handle} || $self->{pid} != $$ ) {
        delete $self->{handle};
        $self->{handle} = $self->_call( '_service_attach', @{ $self->{attach} } );
        $self->{pid}    = $$;
    }
    return $self->{handle};
}

# close the connection, ignoring errors; the next method makes a new one
sub _drop
{
    my ($self) = @_;
    my $handle = delete $self->{handle};
    return unless defined $handle && $self->{pid} == $$;
    local $@;
    eval { $self->_call( '_service_detach', $handle ) };
    return;
}

sub disconnect
{
    my ($self) = @_;
    $self->_drop;
    delete $self->{attach};
    return 1;
}

sub DESTROY
{
    my ($self) = @_;
    $self->_drop;
}

# one query; returns a hash of the items in the reply
sub _query
{
    my ( $self, $send, @items ) = @_;
    my $reply = $self->_call( '_service_query', $self->_handle, $send,
        pack( 'C*', map { $INFO{$_} } @items ), $BUFFER );

    my %r;
    my $pos = 0;
    while ( $pos < length $reply ) {
        my $item = ord substr $reply, $pos++, 1;
        if ( $item == $INFO{end} ) { last }
        elsif ( $item == $INFO{truncated} || $item == $INFO{not_ready}
            || $item == $INFO{timeout} )
        {
            $r{more} = 1;
        }
        elsif ( $item == $INFO{stdin} || $item == $INFO{running} ) {
            $r{ $item == $INFO{stdin} ? 'stdin' : 'running' } =
              unpack 'V', substr $reply, $pos, 4;
            $pos += 4;
        }
        elsif ( $item == $INFO{line} || $item == $INFO{to_eof}
            || $item == $INFO{server_version} || $item == $INFO{limbo}
            || $item == $INFO{users} )
        {
            my $len = unpack 'v', substr $reply, $pos, 2;
            $r{data} = substr $reply, $pos + 2, $len;
            $pos += 2 + $len;
        }
        else { croak "service: unexpected item $item in the reply" }
    }
    return \%r;
}

sub server_version
{
    my ($self) = @_;
    return $self->_query( '', 'server_version' )->{data};
}

# start an action and see it through: output lines go to $cb->{line}, raw
# output to $cb->{output}, binary output (the item $cb->{item}) to
# $cb->{data}, the action's input comes from $cb->{input}
sub _run
{
    my ( $self, $spb, $cb ) = @_;

    my $handle   = $self->_handle;
    my $finished = 0;
    my $error;
    {
        local $@;
        $finished = eval {
            $self->_call( '_service_start', $handle, $spb );
            $self->_follow($cb);
            1;
        };
        $error = $@;
    }

    # Give up this connection after an error, as the action may still be
    # running, and after a backup to stdout: the server then sends no output
    # of later actions on it.
    $self->_drop if !$finished || $cb->{output};
    return 1 if $finished;

    die $error if ref $error || $error !~ s/ at [^\n]*Service\.pm line \d+\.?\n\z//;
    croak $error;
}

sub _follow
{
    my ( $self, $cb ) = @_;

    # wake up every second, so that Perl can run signal handlers
    my $wait = $cb->{input} ? '' : pack( 'C v V', $INFO{timeout}, 4, 1 );
    my $item = $cb->{output} ? 'to_eof' : $cb->{item} || 'line';
    my @input = $cb->{input} ? 'stdin' : ();
    my $send  = $wait;
    my $eof   = 0;
    my $ended = 0;

    while (1) {
        $cb->{tick}->() if $cb->{tick};
        my $r = $self->_query( $send, @input, $item );
        $send = $wait;

        my $got = defined $r->{data} && length $r->{data};
        if ($got) {
            if    ( $cb->{output} ) { $cb->{output}->( $r->{data} ) }
            elsif ( $cb->{data} )   { $cb->{data}->( $r->{data} ) }
            elsif ( $cb->{line} ) {
                ( my $line = $r->{data} ) =~ s/\s+\z//;
                $cb->{line}->($line);
            }
        }

        # An empty reply is not always the end: while the action works on the
        # input just sent there is nothing to read either. It has ended when
        # it no longer runs and there is still nothing to read after that.
        if ( !$got && !$r->{more} && !$r->{stdin} ) {
            last if $ended;
            $r = $self->_query( '', @input, 'running' );
            if ( !$r->{stdin} ) {
                if   ( $r->{running} ) { select undef, undef, undef, 0.02 }
                else                   { $ended = 1 }
            }
        }

        if ( $r->{stdin} ) {
            die "the backup is incomplete\n" if $eof;
            my $max = $r->{stdin} > $BUFFER ? $BUFFER : $r->{stdin};
            my $data = $cb->{input}->($max);
            $eof = 1 unless length $data;
            $send = pack( 'C v', $INFO{line}, length $data ) . $data;
        }
    }
}

sub _options
{
    my ( $known, $params ) = @_;
    my ( $spb, $flags ) = ( '', 0 );
    for my $key ( sort keys %$known ) {
        my $v = $params->{$key};
        next unless defined $v;
        my ( $type, $item ) = @{ $known->{$key} };
        if    ( $type eq 'flag' ) { $flags |= $item if $v }
        elsif ( $type eq 'str' )  { $spb .= _str( $item, $v ) if length $v }
        elsif ( $type eq 'list' ) {
            $spb .= _str( $item, $_ ) for grep { _given($_) } ref $v ? @$v : $v;
        }
        else {
            croak "$key: not a number" unless $v =~ /\A[0-9]+\z/;
            $spb .= _int( $item, $v );
        }
    }
    return ( $spb, $flags );
}

sub _check_common
{
    my ( $method, $params ) = @_;
    croak "$method: 'database' is required" unless _given( $params->{database} );
    croak "$method: 'verbose' must be a code reference"
      if defined $params->{verbose} && ref $params->{verbose} ne 'CODE';
}

# the backup file: on the server, or streamed through a local file handle
sub _file_or_handle
{
    my ( $method, $params, $stream ) = @_;
    _check_common( $method, $params );
    my ( $file, $fh ) = @$params{ 'file', $stream };
    croak "$method: give either 'file' or '$stream'"
      unless _given($file) xor defined $fh;
    return ( $file, $fh );
}

sub backup
{
    my ( $self, $params ) = @_;
    _check_params( 'backup', $params, qw(database file output verbose), keys %BACKUP );
    my ( $file, $fh ) = _file_or_handle( 'backup', $params, 'output' );
    croak "backup: 'verbose' cannot be used with 'output'" if $fh && $params->{verbose};

    my ( $options, $flags ) = _options( \%BACKUP, $params );
    my $spb = pack( 'C', $ACTION{backup} )
      . _str( $SPB{dbname}, $params->{database} )
      . _str( 5, $fh ? 'stdout' : $file )    # isc_spb_bkp_file
      . $options
      . _int( $SPB{options}, $flags )
      . ( $params->{verbose} ? pack( 'C', $SPB{verbose} ) : '' );

    return $self->_run( $spb, { line => $params->{verbose} } ) unless $fh;

    binmode $fh;
    return $self->_run( $spb, { output => sub {
        print {$fh} $_[0] or die "backup: cannot write the output: $!\n";
    } } );
}

sub restore
{
    my ( $self, $params ) = @_;
    _check_params( 'restore', $params,
        qw(database file input verbose replace read_only), keys %RESTORE );
    my ( $file, $fh ) = _file_or_handle( 'restore', $params, 'input' );

    my ( $options, $flags ) = _options( \%RESTORE, $params );
    $flags |= $params->{replace} ? 0x1000 : 0x2000;    # isc_spb_res_replace / _create
    my $spb = pack( 'C', $ACTION{restore} )
      . _str( 5, $fh ? 'stdin' : $file )
      . _str( $SPB{dbname}, $params->{database} )
      . $options
      # isc_spb_res_access_mode: isc_spb_res_am_readonly / _readwrite
      . ( defined $params->{read_only}
        ? pack( 'C C', 12, $params->{read_only} ? 39 : 40 ) : '' )
      . _int( $SPB{options}, $flags )
      . ( $params->{verbose} ? pack( 'C', $SPB{verbose} ) : '' );

    return $self->_run( $spb, { line => $params->{verbose} } ) unless $fh;

    binmode $fh;
    return $self->_run( $spb, { line => $params->{verbose}, input => sub {
        my $n = read $fh, my $data, $_[0];
        defined $n or die "restore: cannot read the input: $!\n";
        return $data;
    } } );
}

# run an action whose output is a report; returns its text
sub _report
{
    my ( $self, $spb, $verbose ) = @_;
    my $report = '';
    $self->_run( $spb, { line => sub {
        $report .= "$_[0]\n";
        $verbose->( $_[0] ) if $verbose;
    } } );
    return $report;
}

sub statistics
{
    my ( $self, $params ) = @_;
    _check_params( 'statistics', $params, qw(database verbose), keys %STATISTICS );
    _check_common( 'statistics', $params );

    my ( $options, $flags ) = _options( \%STATISTICS, $params );
    return $self->_report(
        pack( 'C', $ACTION{statistics} )
          . _str( $SPB{dbname}, $params->{database} )
          . $options
          . _int( $SPB{options}, $flags ),
        $params->{verbose}
    );
}

sub validate
{
    my ( $self, $params ) = @_;
    _check_params( 'validate', $params, qw(database verbose), keys %VALIDATE );
    _check_common( 'validate', $params );

    my ($options) = _options( \%VALIDATE, $params );
    return $self->_report(
        pack( 'C', $ACTION{validate} )
          . _str( $SPB{dbname}, $params->{database} )
          . $options,
        $params->{verbose}
    );
}

sub sweep
{
    my ( $self, $params ) = @_;
    _check_params( 'sweep', $params, 'database', keys %SWEEP );
    _check_common( 'sweep', $params );

    # the server wants the workers after isc_spb_rpr_sweep_db
    my ($options) = _options( \%SWEEP, $params );
    return $self->_run(
        pack( 'C', $ACTION{repair} )
          . _str( $SPB{dbname}, $params->{database} )
          . _int( $SPB{options}, 0x02 )
          . $options,
        {}
    );
}

sub repair
{
    my ( $self, $params ) = @_;
    _check_params( 'repair', $params, qw(database verbose), keys %REPAIR );
    _check_common( 'repair', $params );
    croak 'repair: give at least one of ' . join( ', ', @REPAIR_ACTIONS )
      unless grep { $params->{$_} } @REPAIR_ACTIONS;

    my ( undef, $flags ) = _options( \%REPAIR, $params );
    return $self->_report(
        pack( 'C', $ACTION{repair} )
          . _str( $SPB{dbname}, $params->{database} )
          . _int( $SPB{options}, $flags ),
        $params->{verbose}
    );
}

# items of the limbo list (isc_spb_tra_*, isc_spb_*_tra_id*): [ name, bytes ]
# (0: a string with a length)
my %LIMBO = (
    18 => [ id => 4 ],     19 => [ single => 4 ],  20 => [ multi => 4 ],
    46 => [ id => 8 ],     47 => [ single => 8 ],  48 => [ multi => 8 ],
    21 => [ state => 1 ],  29 => [ advise => 1 ],
    26 => [ host_site => 0 ], 27 => [ remote_site => 0 ], 28 => [ path => 0 ],
);
my %LIMBO_WORD = (
    22 => 'limbo', 23 => 'commit', 24 => 'rollback', 25 => 'unknown',
    30 => 'commit', 31 => 'rollback', 33 => 'unknown',
);

# a little-endian number of 4 or 8 bytes (without 64-bit integers in Perl)
sub _number
{
    my ($bytes) = @_;
    my ( $low, $high ) = unpack 'V V', $bytes . "\0" x 4;
    return $high ? $high * 4294967296 + $low : $low;
}

sub _parse_limbo
{
    my ($data) = @_;
    my ( @list, $db );
    my $pos = 0;
    while ( $pos < length $data ) {
        my $tag = ord substr $data, $pos++, 1;
        last if $tag == $INFO{end};
        my $spec = $LIMBO{$tag} or croak "limbo: unexpected item $tag in the reply";
        my ( $name, $size ) = @$spec;
        my $value;
        if ($size) {
            $value = substr $data, $pos, $size;
            $pos += $size;
            $value = $size == 1 ? $LIMBO_WORD{ ord $value } || 'unknown' : _number($value);
        }
        else {
            my $len = unpack 'v', substr $data, $pos, 2;
            $value = substr $data, $pos + 2, $len;
            $pos += 2 + $len;
        }

        if ( $name eq 'single' || $name eq 'multi' ) {
            push @list, { id => $value, multi_database => $name eq 'multi' ? 1 : 0 };
            undef $db;
        }
        elsif ( !@list ) { croak "limbo: unexpected item $tag in the reply" }
        elsif ( $name eq 'advise' ) { $list[-1]{advise} = $value }
        else {
            # one database of a multi-database transaction: its host site
            # (if any) comes first, then the transaction id
            $db = undef if $db && ( $name eq 'host_site' || ( $name eq 'id' && exists $db->{id} ) );
            push @{ $list[-1]{databases} }, $db = {} unless $db;
            $db->{$name} = $value;
        }
    }
    return @list;
}

sub limbo
{
    my ( $self, $params ) = @_;
    _check_params( 'limbo', $params, 'database' );
    _check_common( 'limbo', $params );

    my $data = '';
    $self->_run(
        pack( 'C', $ACTION{repair} )
          . _str( $SPB{dbname}, $params->{database} )
          . _int( $SPB{options}, 0x08 ),    # isc_spb_rpr_list_limbo_trans
        { item => 'limbo', data => sub { $data .= $_[0] } }
    );
    return _parse_limbo($data);
}

# commit, roll back or recover the limbo transaction $params->{id}
sub _limbo_action
{
    my ( $self, $method, $params, $item, $item64 ) = @_;
    _check_params( $method, $params, qw(database id) );
    _check_common( $method, $params );
    my $id = $params->{id};
    croak "$method: 'id' must be a transaction number"
      unless defined $id && $id =~ /\A[0-9]{1,19}\z/ && $id > 0;

    my $spb = pack( 'C', $ACTION{repair} ) . _str( $SPB{dbname}, $params->{database} );
    if ( $id < 2147483648 ) { $spb .= _int( $item, $id ) }
    else {
        my $high = int( $id / 4294967296 );
        $spb .= pack( 'C V V', $item64, $id - $high * 4294967296, $high );
    }
    return $self->_run( $spb, {} );
}

sub commit_limbo   { $_[0]->_limbo_action( 'commit_limbo',   $_[1], 15, 49 ) }
sub rollback_limbo { $_[0]->_limbo_action( 'rollback_limbo', $_[1], 34, 50 ) }
sub recover_limbo  { $_[0]->_limbo_action( 'recover_limbo',  $_[1], 17, 51 ) }

# isc_spb_sec_*
my %USER_STR = ( first_name => 10, middle_name => 11, last_name => 12 );
my %USER_INT = ( user_id => 5, group_id => 6, admin => 13 );
my @USER_FIELDS = ( 'password', sort( keys %USER_STR, keys %USER_INT ) );

sub _user_spb
{
    my ( $method, $params ) = @_;
    _check_params( $method, $params, 'name', @USER_FIELDS );
    my $name = $params->{name};
    croak "$method: 'name' is required" unless _given($name);
    # the server would cut the name there
    croak "$method: 'name' must not contain spaces" if $name =~ /\s/;

    my $spb = pack( 'C', $ACTION{$method} ) . _str( 7, $name );
    $spb .= _str( 8, $params->{password} ) if _given( $params->{password} );
    for my $key ( sort keys %USER_STR ) {
        $spb .= _str( $USER_STR{$key}, $params->{$key} ) if defined $params->{$key};
    }
    for my $key ( sort keys %USER_INT ) {
        my $v = $params->{$key};
        next unless defined $v;
        $v = $v ? 1 : 0 if $key eq 'admin';
        croak "$method: $key: not a number"
          unless $v =~ /\A[0-9]{1,10}\z/ && $v < 2147483648;
        $spb .= _int( $USER_INT{$key}, $v );
    }
    return $spb;
}

sub add_user
{
    my ( $self, $params ) = @_;
    my $spb = _user_spb( 'add_user', $params );
    croak "add_user: 'password' is required" unless _given( $params->{password} );
    return $self->_run( $spb, {} );
}

sub modify_user
{
    my ( $self, $params ) = @_;
    my $spb = _user_spb( 'modify_user', $params );
    croak 'modify_user: nothing to change'
      unless grep { defined $params->{$_} } @USER_FIELDS;
    return $self->_run( $spb, {} );
}

sub delete_user
{
    my ( $self, $params ) = @_;
    _check_params( 'delete_user', $params, 'name' );
    return $self->_run( _user_spb( 'delete_user', $params ), {} );
}

sub _parse_users
{
    my ($data) = @_;
    my %name = ( 7 => 'name', reverse(%USER_STR), reverse(%USER_INT) );
    my @users;
    my $pos = 0;
    while ( $pos < length $data ) {
        my $tag = ord substr $data, $pos++, 1;
        last if $tag == $INFO{end};
        my $key = $name{$tag};
        croak "users: unexpected item $tag in the reply"
          unless $key && ( $tag == 7 || @users );
        my $value;
        if ( exists $USER_INT{$key} ) {
            $value = unpack 'V', substr $data, $pos, 4;
            $pos += 4;
        }
        else {
            my $len = unpack 'v', substr $data, $pos, 2;
            $value = substr $data, $pos + 2, $len;
            $pos += 2 + $len;
            utf8::decode($value);
        }
        push @users, {} if $tag == 7;
        $users[-1]{$key} = $value;
    }
    return @users;
}

sub users
{
    my ( $self, $params ) = @_;
    $params ||= {};
    _check_params( 'users', $params, 'name' );
    my $spb = pack 'C', $ACTION{users};
    $spb .= _str( 7, $params->{name} ) if _given( $params->{name} );

    my $data = '';
    $self->_run( $spb, { item => 'users', data => sub { $data .= $_[0] } } );
    return _parse_users($data);
}

sub _mode
{
    my ( $method, $params, $default, @allowed ) = @_;
    my $mode = defined $params->{mode} ? $params->{mode} : $default;
    croak "$method: 'mode' must be one of " . join( ', ', @allowed )
      unless grep { $_ eq $mode } @allowed;
    return $MODE{$mode};
}

sub shutdown
{
    my ( $self, $params ) = @_;
    _check_params( 'shutdown', $params, qw(database mode), keys %SHUTDOWN );
    _check_common( 'shutdown', $params );
    my $mode = _mode( 'shutdown', $params, 'multi', qw(multi single full) );
    my ( $how, @more ) = grep { defined $params->{$_} } sort keys %SHUTDOWN;
    croak "shutdown: give one of 'force', 'attachments' and 'transactions'"
      if !$how || @more;
    croak "shutdown: $how: not a number" unless $params->{$how} =~ /\A[0-9]+\z/;

    return $self->_run(
        pack( 'C', $ACTION{properties} )
          . _str( $SPB{dbname}, $params->{database} )
          . pack( 'C C', 44, $mode )    # isc_spb_prp_shutdown_mode
          . _int( $SHUTDOWN{$how}, $params->{$how} ),
        {}
    );
}

sub online
{
    my ( $self, $params ) = @_;
    _check_params( 'online', $params, qw(database mode) );
    _check_common( 'online', $params );
    my $mode = _mode( 'online', $params, 'normal', qw(normal multi single) );

    return $self->_run(
        pack( 'C', $ACTION{properties} )
          . _str( $SPB{dbname}, $params->{database} )
          . pack( 'C C', 45, $mode ),    # isc_spb_prp_online_mode
        {}
    );
}

# Runs on a connection of its own, so that the object can be used for
# trace_stop and everything else in the callback.
sub trace
{
    my ( $self, $params ) = @_;
    _check_params( 'trace', $params, qw(config name line timeout) );
    croak "trace: 'config' is required" unless _given( $params->{config} );
    my ( $line, $timeout ) = @$params{qw(line timeout)};
    croak "trace: 'line' must be a code reference" unless ref $line eq 'CODE';
    croak 'trace: timeout: not a number'
      if defined $timeout && $timeout !~ /\A[0-9]+\z/;
    croak 'service: not connected' unless $self->{attach};

    my $trace = bless { driver => $self->{driver}, attach => $self->{attach} }, ref $self;
    my $spb = pack( 'C', $ACTION{trace_start} )
      . ( _given( $params->{name} ) ? _str( 2, $params->{name} ) : '' )
      . _str( 3, $params->{config} );

    my ( $id, $end );
    my %cb = ( line => sub {
        if ( !defined $id && $_[0] =~ /^Trace session ID (\d+) started/ ) {
            $id = $1;
            $end = time + $timeout if defined $timeout;
        }
        $line->( $_[0], $id );
    } );
    $cb{tick} = sub {
        return unless defined $end && time >= $end;
        undef $end;
        # it may have ended already; a trace that cannot be stopped ends with
        # its connection
        eval { $self->trace_stop($id); 1 }
          or $@ =~ /not found/
          or die "trace: cannot stop the session: $@";
    };
    my $r;
    return $r if eval { $r = $trace->_run( $spb, \%cb ); 1 };
    # a callback or a signal handler died: stop the session now, rather
    # than leave it to the server to notice that its connection is gone
    my $err = $@;
    eval { $self->trace_stop($id) } if defined $id;
    die $err;
}

sub trace_list
{
    my ($self) = @_;
    my @sessions;
    for ( split /\n/, $self->_report( pack 'C', $ACTION{trace_list} ) ) {
        if    (/^Session ID: (\d+)/) { push @sessions, { id => $1 } }
        elsif ( @sessions && /^\s+(\w+):\s*(.*)/ ) { $sessions[-1]{$1} = $2 }
    }
    return @sessions;
}

# the server reports a failure as the output of the action, not as an error
sub _trace_control
{
    my ( $self, $method, $id, $done ) = @_;
    croak "Usage: \$service->$method( \$id )"
      unless defined $id && $id =~ /\A[0-9]+\z/;
    my $report = $self->_report( pack( 'C', $ACTION{$method} ) . _int( 1, $id ) );
    return 1 if $report =~ /^Trace session ID $id $done/m;
    $report =~ s/\s+\z//;
    croak "$method: $report";
}

sub trace_stop    { $_[0]->_trace_control( 'trace_stop',    $_[1], 'stopped' ) }
sub trace_suspend { $_[0]->_trace_control( 'trace_suspend', $_[1], 'paused' ) }
sub trace_resume  { $_[0]->_trace_control( 'trace_resume',  $_[1], 'resumed' ) }

1;
__END__

=head1 NAME

DBD::Firebird::Service - Firebird services: backup, restore, maintenance, trace, users

=head1 SYNOPSIS

  use DBD::Firebird;

  my $service = DBD::Firebird->service( {
      host     => 'server',
      user     => 'SYSDBA',
      password => $password,
  } );

  # files on the server
  $service->backup( {
      database => '/srv/db/orders.fdb',
      file     => '/srv/backup/orders.fbk',
      verbose  => sub { print "$_[0]\n" },
  } );
  $service->restore( {
      file     => '/srv/backup/orders.fbk',
      database => '/srv/db/orders_copy.fdb',
  } );

  # a backup file on this computer
  open my $out, '>', 'orders.fbk' or die $!;
  $service->backup( { database => '/srv/db/orders.fdb', output => $out } );
  close $out or die $!;

  open my $in, '<', 'orders.fbk' or die $!;
  $service->restore( { input => $in, database => '/srv/db/orders_copy.fdb' } );

  # maintenance
  my %db = ( database => '/srv/db/orders.fdb' );
  print $service->statistics( { %db, tables => 'ORDERS' } );
  my $report = $service->validate( {%db} );
  warn $report if $report =~ /ERRORS found/;
  $service->sweep( {%db} );
  $service->shutdown( { %db, mode => 'single', attachments => 60 } );
  $service->online( {%db} );
  print $service->repair( { %db, validate => 1, full => 1 } );

  # transactions left in limbo by a two-phase commit
  for my $t ( $service->limbo( {%db} ) ) {
      $service->rollback_limbo( { %db, id => $t->{id} } );
  }

  # users of the security database
  $service->add_user( { name => 'ANNA', password => $new_password } );
  $service->modify_user( { name => 'ANNA', last_name => 'Smith' } );
  print "$_->{name}\n" for $service->users;
  $service->delete_user( { name => 'ANNA' } );

  # watch the slow statements for a minute
  $service->trace( {
      config => <<'END', timeout => 60, line => sub { print "$_[0]\n" } } );
  database = %[\\/]orders.fdb
  {
      enabled = true
      log_statement_finish = true
      time_threshold = 100
  }
  END

=head1 DESCRIPTION

A connection to the services manager of a Firebird server, which does the
work of C<gbak>, C<gstat>, C<gfix>, C<gsec> and C<fbtracemgr> inside the server. No database connection is needed, and no
Firebird tools on this computer. Since 1.59.

All methods throw an exception (C<die>) on error; DBI's C<RaiseError> and
C<PrintError> do not apply. File and database names are names on the server,
without a host, or database aliases. They are sent as UTF-8: give them as
Perl character strings or as UTF-8 bytes.

=head1 METHODS

=head2 DBD::Firebird->service( { params } )

Connects and returns the service object. Parameters, all optional:

=over

=item host, port

The server; C<port> is a number or service name. Without a host the client
library connects locally, or uses the embedded engine (L<DBD::FirebirdPP>,
which has no client library, connects to C<localhost>).

=item user, password, role

The user. The methods need the owner of the database, SYSDBA or a user with the
rights of an administrator (then give C<< role => 'RDB$ADMIN' >>).

=item expected_db

The database to be worked on, when it has its own security database
(Firebird 3.0+).

=back

L<DBD::FirebirdEmbedded>, L<DBD::FirebirdFFI> and L<DBD::FirebirdPP> have the
same method.

=head2 $service->backup( { params } )

Backs up a database and returns when the backup is complete. Parameters:

=over

=item database (required)

=item file

The backup file, written by the server. An existing file is overwritten.

=item output

Instead of C<file>: a file handle the backup is written to, on this
computer. It is set to C<binmode>. Not together with C<verbose>.

=item verbose

A code reference, called with each line of progress messages.

=item metadata_only, ignore_checksums, ignore_limbo, no_garbage_collect, non_transportable, convert_external, no_triggers

Booleans, the options of C<gbak>.

=item zip

Boolean: compress the backup file (Firebird 4.0+).

=item skip_data, include_data

A C<SIMILAR TO> pattern of the tables whose data is left out (Firebird
3.0+), or the only ones whose data is kept (Firebird 4.0+).

=item parallel_workers

The number of parallel workers (Firebird 5.0+).

=back

=head2 $service->restore( { params } )

Restores a backup into a database and returns when it is complete.
Parameters:

=over

=item database (required)

=item file

The backup file, on the server.

=item input

Instead of C<file>: a file handle the backup is read from, on this computer.
It is set to C<binmode>.

=item replace

Boolean: overwrite the database if it exists. Without it, restoring over an
existing database is an error.

=item verbose

A code reference, called with each line of progress messages.

=item page_size, buffers

The page size in bytes and the number of page buffers of the new database.

=item read_only

Boolean: make the new database read-only, or read-write. By default it is
as it was backed up.

=item metadata_only, deactivate_indexes, no_shadow, no_validity, one_at_a_time, use_all_space

Booleans, the options of C<gbak>.

=item skip_data, include_data, parallel_workers

As for C<backup>.

=back

=head2 $service->statistics( { params } )

Returns the report of C<gstat> on a database, as text. Without other
parameters than C<database> that is the header page and the data and index
pages of all user tables. Since 1.60. Parameters:

=over

=item database (required)

=item tables

The name of a table, or a reference to an array of names: report on these
only. The names are as stored in the database, usually in upper case, and
without quotes. A table that does not exist is an error.

=item schemas

Likewise the schemas to report on (Firebird 6.0+).

=item header_only

Boolean: only the header page.

=item data_pages, index_pages

Booleans: only data pages, or only index pages.

=item system_tables

Boolean: the system tables too.

=item record_versions

Boolean: also the average lengths of records and record versions. This
reads all data pages.

=item encryption

Boolean: only the number of encrypted pages.

=item verbose

A code reference, called with each line of the report as it arrives.

=back

=head2 $service->validate( { params } )

Checks the tables of a database and their indexes while it is in use
(online validation), and returns the report as text. Since 1.60.

Errors found in the database are B<not> an exception. They are in the
report, as a line with C<ERRORS found> for each table affected; a table that
could not be locked in time is reported in the same way.

Each table is locked against writing while it is checked. System tables are
not checked, nothing is repaired. Parameters:

=over

=item database (required)

=item include_tables, exclude_tables, include_indexes, exclude_indexes

C<SIMILAR TO> patterns of the tables and indexes to check, or to leave out.
A pattern that matches nothing is not an error: the report then names no
table.

=item include_schemas, exclude_schemas

The same for schemas (Firebird 6.0+).

=item lock_timeout

How many seconds to wait for the lock on a table, by default 10.

=item verbose

A code reference, called with each line of the report as it arrives.

=back

=head2 $service->sweep( { params } )

Sweeps a database: removes the record versions that no transaction needs any
more. Returns when the sweep is complete. Since 1.60. Parameters:

=over

=item database (required)

=item parallel_workers

The number of parallel workers (Firebird 5.0+).

=back

=head2 $service->shutdown( { params } )

Shuts a database down, so that only an administrator can connect to it.
Since 1.60. Parameters:

=over

=item database (required)

=item mode

C<multi> (the default): the owner and administrators can connect, any number
of times. C<single>: only one such connection. C<full>: none.

=item force, attachments, transactions

Exactly one of these is required: what to do about the users still
connected, with the number of seconds to wait for them.

C<force> disconnects whoever remains after that time, with C<0> at once.
Their transactions are rolled back. This includes connections of this
program.

C<attachments> admits no new connections meanwhile, and fails if somebody is
still connected after that time. C<transactions> admits no new transactions,
and fails if one is still active. The database then stays online.

Some servers do not wait that long: Firebird 5.0.4 and the 6.0 snapshots
were seen to give up, or to disconnect the users, after about a tenth of the
time (C<gfix> has the same problem).

=back

=head2 $service->online( { params } )

Brings a database back online after C<shutdown>. Since 1.60. Parameters:

=over

=item database (required)

=item mode

C<normal> (the default), or C<multi> or C<single> for going back to a less
strict shutdown mode. It is an error if the database is in this mode
already.

=back

=head2 $service->repair( { params } )

Does what C<gfix> does with the switches of the same names, and returns
what it reports, as text: nothing if no error was found. Since 1.64.
Parameters:

=over

=item database (required)

=item validate

Boolean: check the database (C<gfix -validate>). Unlike C<validate>
above it also checks system tables and the pages themselves, and it frees
lost pages and fixes some errors. Errors found are B<not> an exception: they
are in the report, as the numbers of errors of each kind, and details are
in the server's log.

=item full

Boolean, with C<validate>: check the records and BLOBs too.

=item no_update

Boolean, with C<validate>: change nothing, only report.

=item ignore_checksums

Boolean: ignore checksum errors of pages.

=item mend

Boolean: mark the damaged records and pages as free, so that the database
can be backed up (C<gfix -mend>). Data is lost: run it on a copy, after a
validation, and back up and restore the database afterwards.

=item kill_shadows

Boolean: remove the references to shadow files that are no longer there.

=item icu

Boolean: fix the database after the ICU library of the server changed
(C<gfix -icu>).

=item upgrade

Boolean: raise the minor version of the on-disk structure to that of the
server (Firebird 4.0+).

=item verbose

A code reference, called with each line of the report as it arrives.

=back

At least one of C<validate>, C<mend>, C<kill_shadows>, C<icu> and
C<upgrade> must be given. C<validate> and C<mend> need the database for
themselves: they fail while anybody else is connected (shut it down with
C<shutdown> first). The other things C<gfix> does are C<sweep>,
C<shutdown> and C<online> above, and C<limbo> and the methods after it.

=head2 $service->limbo( { database => $name } )

Returns the transactions in limbo of a database: transactions prepared for
a two-phase commit (see L<DBD::Firebird/fb_prepare_transaction>) and then
neither committed nor rolled back, because the program or a server died in
between. Since 1.64.

Each is a hash reference with C<id>, the number of the transaction, and
C<multi_database>: 0 for a transaction prepared on its own, 1 for one that
the client library committed in several databases at once. For the latter
there are also C<databases>, a reference to an array of hashes with C<id>,
C<state> (C<limbo>, C<commit>, C<rollback> or C<unknown>), C<path>,
C<host_site> and C<remote_site> for each database, as far as they are
known, and C<advise>: what C<recover_limbo> would do (C<commit>,
C<rollback> or C<unknown>).

=head2 $service->commit_limbo( { database => $name, id => $id } ), $service->rollback_limbo( { ... } )

Commits or rolls back the transaction in limbo with this number. In a
transaction of several databases, do the same in all of them. Since 1.64.

=head2 $service->recover_limbo( { database => $name, id => $id } )

Commits or rolls back a multi-database transaction in limbo, as C<advise>
says: commits it if it was committed in one of its databases, rolls it back
if it is not prepared in all of them. It fails for a transaction that was
prepared on its own: the server knows nothing to decide by, so use
C<commit_limbo> or C<rollback_limbo>. Since 1.64.

=head2 $service->trace( { params } )

Runs a trace session: the server reports statements, connections, errors and
so on while they happen. Returns when the session is stopped: by
C<trace_stop>, or after C<timeout>. Since 1.61. Parameters:

=over

=item config (required)

The configuration of the session, as text in the format of
F<fbtrace.conf>, which is in the directory of the server and describes all
settings. The format of Firebird 3.0 and later differs from that of 2.5.

A mistake in it is B<not> an exception: the server starts the session and
reports lines with C<Error creating trace session> instead of the events.

=item line (required)

A code reference, called with each line of the output and the number of the
session. The first line is C<Trace session ID 1 started>; what happens from
then on is traced. The lines are bytes.

The object can be used in it, for example to stop the session:

  line => sub {
      my ( $line, $id ) = @_;
      $service->trace_stop($id) if $line =~ /deadlock/;
  },

Some more lines may follow after that. When the callback dies, the session
ends and the exception is passed on.

=item name

A name for the session, shown by C<trace_list>.

=item timeout

Stop the session after this number of seconds.

=back

The session has a connection of its own, and ends with it. Other users than
administrators see only their own connections. The server suspends a session
whose output is not read fast enough.

=head2 $service->trace_list

Returns a list of the trace sessions on the server, each as a hash reference
with C<id>, C<user>, C<date>, C<flags> (such as C<active, trace>) and, if it
has one, C<name>. Since 1.61.

=head2 $service->trace_stop( $id ), $service->trace_suspend( $id ), $service->trace_resume( $id )

Stops, suspends or resumes the trace session with this number, which may
belong to another program. It is an error if there is none. Since 1.61.

=head2 $service->add_user( { params } )

Adds a user to the security database, like C<CREATE USER> in SQL. Since
1.65. The parameters:

=over

=item name (required)

The user name. The server turns it into upper case; a name with spaces is
refused, as the server would cut it at the first space. For a name in mixed
case use SQL: C<CREATE USER "Anna" PASSWORD '...'>.

=item password (required)

=item first_name, middle_name, last_name

=item admin

True to give the user the C<RDB$ADMIN> role in the security database, so
that it can manage users.

=item user_id, group_id

Numbers kept for the user; Firebird itself does not use them.

=back

The user is added by the first user manager plugin of the server
(C<UserManager> in F<firebird.conf>), in the security database of the
connection: the one of C<expected_db> (see above) if it has one of its own.
C<CREATE USER> in SQL can also choose the plugin, set tags and make a user
inactive.

=head2 $service->modify_user( { params } )

Changes a user: C<name> (required) and any of the parameters of C<add_user>.
An empty string clears a name; C<< admin => 0 >> takes C<RDB$ADMIN> away.
Since 1.65.

=head2 $service->delete_user( { name => $name } )

Deletes a user. Since 1.65.

=head2 $service->users, $service->users( { name => $name } )

Returns the users of the security database, or the one with this name (an
empty list if there is none). Each is a hash reference with C<name>,
C<first_name>, C<middle_name>, C<last_name>, C<user_id>, C<group_id> and
C<admin> (1 when the user has C<RDB$ADMIN> in the security database). A
user that is not an administrator only sees itself. Since 1.65.

=head2 $service->server_version

The version of the server, e.g. C<LI-V5.0.4.1812 Firebird 5.0>.

=head2 $service->disconnect

Closes the connection; this also happens when the object goes away. The
object cannot be used any more.

Perl runs signal handlers while a method waits for output of the server, but
not while the server starts an action, and on Windows C<alarm> does not
reach a waiting method at all. For C<sweep>, C<shutdown> and
C<online> that can be the whole time.

After an error, or when a callback dies, the
object can be used again: it makes a new connection. The server may still
be busy with the action then. Until C<disconnect> the object keeps the
password for this.

=head1 SEE ALSO

L<DBD::Firebird>

=cut
