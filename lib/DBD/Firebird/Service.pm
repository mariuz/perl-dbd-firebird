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
my %ACTION = ( backup => 1, restore => 2 );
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
);

# parameters of the actions: [ 'flag', bit in isc_spb_options ],
# [ 'str' or 'int', item ]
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

# an XS function of the driver (DBD::Firebird or DBD::FirebirdEmbedded)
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
    ( my $error = $r[0] ) =~ s/ at [^\n]* line \d+\.?\n\z//;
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
            || $item == $INFO{server_version} )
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
# output to $cb->{output}, the action's input comes from $cb->{input}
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
    my $wait = $cb->{input} ? '' : _int( $INFO{timeout}, 1 );
    my $item = $cb->{output} ? 'to_eof' : 'line';
    my @input = $cb->{input} ? 'stdin' : ();
    my $send  = $wait;
    my $eof   = 0;
    my $ended = 0;

    while (1) {
        my $r = $self->_query( $send, @input, $item );
        $send = $wait;

        my $got = defined $r->{data} && length $r->{data};
        if ($got) {
            if    ( $cb->{output} ) { $cb->{output}->( $r->{data} ) }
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
        else {
            croak "$key: not a number" unless $v =~ /\A[0-9]+\z/;
            $spb .= _int( $item, $v );
        }
    }
    return ( $spb, $flags );
}

# the backup file: on the server, or streamed through a local file handle
sub _file_or_handle
{
    my ( $method, $params, $stream ) = @_;
    croak "$method: 'database' is required" unless _given( $params->{database} );
    my ( $file, $fh ) = @$params{ 'file', $stream };
    croak "$method: give either 'file' or '$stream'"
      unless _given($file) xor defined $fh;
    croak "$method: 'verbose' must be a code reference"
      if defined $params->{verbose} && ref $params->{verbose} ne 'CODE';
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

1;
__END__

=head1 NAME

DBD::Firebird::Service - Firebird services: backup and restore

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

=head1 DESCRIPTION

A connection to the services manager of a Firebird server, which runs
C<gbak> inside the server. No database connection is needed, and no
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
library connects locally, or uses the embedded engine.

=item user, password, role

The user. Backup needs the owner of the database, SYSDBA or a user with the
rights of an administrator (then give C<< role => 'RDB$ADMIN' >>).

=item expected_db

The database to be worked on, when it has its own security database
(Firebird 3.0+).

=back

L<DBD::FirebirdEmbedded> has the same method.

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

=head2 $service->server_version

The version of the server, e.g. C<LI-V5.0.4.1812 Firebird 5.0>.

=head2 $service->disconnect

Closes the connection; this also happens when the object goes away. The
object cannot be used any more.

After an error in C<backup> or C<restore>, or when a callback dies, the
object can be used again: it makes a new connection. The server may still
be busy with the action then. Until C<disconnect> the object keeps the
password for this.

=head1 SEE ALSO

L<DBD::Firebird>

=cut
