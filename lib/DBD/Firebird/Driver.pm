#
#   DBD::Firebird::Driver - what the drivers written in Perl share:
#   DBD::FirebirdFFI and DBD::FirebirdPP
#
#   You may distribute under the terms of either the GNU General Public
#   License or the Artistic License, as specified in the Perl README file.
#

package DBD::Firebird::Driver;

use 5.010;
use strict;
use warnings;

use Carp ();
use DBI ();
use DBD::Firebird::Common ();

# ---- info replies: a list of item, length, value ----

# a little-endian integer, signed
sub vax_int {
    my ($bytes) = @_;
    my $n = length $bytes or return 0;
    return unpack( 'q<', $bytes ) if $n >= 8;
    my $v = unpack( 'q<', $bytes . "\0" x ( 8 - $n ) );
    $v -= 2**( 8 * $n ) if ord( substr $bytes, -1 ) & 0x80;
    return $v;
}

# an info reply as a list of [ item, value ]; nothing if it was cut
sub info_items {
    my ($buf) = @_;
    my @items;
    my $pos = 0;
    while ( $pos < length $buf ) {
        my $item = ord substr( $buf, $pos, 1 );
        return \@items if $item == 1;
        return if $item == 2 || $pos + 3 > length $buf;
        my $len = unpack( 'S<', substr( $buf, $pos + 1, 2 ) );
        push @items, [ $item, substr( $buf, $pos + 3, $len ) ];
        $pos += 3 + $len;
    }
    return;
}

# install the methods in a driver's ::db and ::st packages. A driver has these
# functions of its own:
#   ::db  _tr_active($dbh), _start_tx( $dbh, $handle ),
#         _end_tx( $dbh, $handle, $commit, $hard ) and
#         _info( $dbh, 'database' or 'transaction', $request, $size ): the
#         items, or nothing with the error set
#   ::st  _dbh($sth), _columns($sth): the descriptions, _statement($sth): the
#         type of the statement, false if it is gone, _sql_info_item( $sth,
#         $item ) and _load_names( $sth, $input ): the names of the columns, or
#         of the parameters
# While $dbh->{fbdrv_hold} is true a driver's AutoCommit must not end the
# transaction: a query of the driver's own runs within a statement.
sub install {
    my ( $class, $driver ) = @_;
    DBD::Firebird::Common->install_db("${driver}::db");
    DBD::Firebird::Common->install_st("${driver}::st");
    no strict 'refs';
    *{"${driver}::db::$_"} = \&{"DBD::Firebird::Driver::db::$_"}
        for qw(fb_database_info ib_database_info fb_tx_info ib_tx_info
        fb_set_tx_param ib_set_tx_param set_tx_param _is_format _attr_key _query
        _identity_column _declared_precision _ods);
    *{"${driver}::st::$_"} = \&{"DBD::Firebird::Driver::st::$_"}
        for qw(fb_plan ib_plan fb_statement_info _keep_returning _date_value
        _array_request _array_text _array_nest _array_param);
    return;
}

# ----------------------------------------------------------------------

package DBD::Firebird::Driver::db;

use strict;
use warnings;

# the old names
*ib_database_info = \&fb_database_info;
*ib_tx_info       = \&fb_tx_info;
*ib_set_tx_param  = \&fb_set_tx_param;
*set_tx_param     = \&fb_set_tx_param;

# the functions of the driver
sub _tr_active { goto &{ $_[0]{ImplementorClass}->can('_tr_active') } }
sub _end_tx    { goto &{ $_[0]{ImplementorClass}->can('_end_tx') } }
sub _start_tx  { goto &{ $_[0]{ImplementorClass}->can('_start_tx') } }
sub _info      { goto &{ $_[0]{ImplementorClass}->can('_info') } }

# a date or time format, as the XS driver takes it
sub _is_format { return defined $_[0] && length $_[0] >= 2 && length $_[0] <= 30 }

# fb_x and ib_x are one attribute: its key in the handle
sub _attr_key { return $_[0] =~ /^(?:ib|fb)_(\w+)/ ? "ib_$1" : undef }

# the rows of a query of the driver's own: an error gives no rows and is not
# reported. Without an active transaction it runs in one that ends here.
sub _query {
    my ( $dbh, $sql, @bind ) = @_;
    my $active = _tr_active($dbh);
    my $rows;
    if ( my $sth = $dbh->prepare( $sql, { PrintError => 0, RaiseError => 0, HandleError => undef } ) ) {
        $rows = $sth->fetchall_arrayref if $sth->execute(@bind);
    }
    _end_tx( $dbh, $dbh, 1, 1 ) unless $active;
    $dbh->set_err( undef, undef );
    return $rows || [];
}

# the identity column of a table (Firebird 3.0+) or undef. Without a schema
# the first one of the search path that has the table (Firebird 6.0+).
sub _identity_column {
    my ( $dbh, $table, $schema ) = @_;
    my $sql = 'SELECT TRIM(RDB$FIELD_NAME) FROM RDB$RELATION_FIELDS'
        . ' WHERE RDB$IDENTITY_TYPE IS NOT NULL AND RDB$RELATION_NAME = ?';
    my @bind = ($table);
    if ( _ods($dbh) >= 14 ) {
        if ( defined $schema && length $schema ) {
            $sql .= ' AND RDB$SCHEMA_NAME = ?';
            push @bind, $schema;
        }
        else {
            my $pos = q{POSITION('"' || REPLACE(TRIM(R.RDB$SCHEMA_NAME), '"', '""')}
                . q{ || '"' IN RDB$GET_CONTEXT('SYSTEM', 'SEARCH_PATH'))};
            $sql .= ' AND RDB$SCHEMA_NAME = (SELECT FIRST 1 R.RDB$SCHEMA_NAME'
                . " FROM RDB\$RELATIONS R WHERE $pos > 0 AND R.RDB\$RELATION_NAME = ?"
                . " ORDER BY $pos)";
            push @bind, $table;
        }
    }
    my $rows = _query( $dbh, $sql, @bind );
    return @$rows ? $rows->[0][0] : undef;
}

# the declared precision of a NUMERIC or DECIMAL column, or undef
sub _declared_precision {
    my ( $dbh, $table, $column, $schema ) = @_;
    return undef unless defined $table && defined $column;
    my $schemas = _ods($dbh) >= 14;
    my ( @sql, @bind );
    for ( [ 'RDB$RELATION_FIELDS P', 'P.RDB$RELATION_NAME', 'P.RDB$FIELD_NAME', '' ],
        [ 'RDB$PROCEDURE_PARAMETERS P', 'P.RDB$PROCEDURE_NAME', 'P.RDB$PARAMETER_NAME',
            ' AND P.RDB$PARAMETER_TYPE = 1' ] )
    {
        my ( $from, $tcol, $ccol, $more ) = @$_;
        my $q = "SELECT F.RDB\$FIELD_PRECISION FROM $from"
            . ' JOIN RDB$FIELDS F ON F.RDB$FIELD_NAME = P.RDB$FIELD_SOURCE'
            . ( $schemas ? ' AND F.RDB$SCHEMA_NAME = P.RDB$FIELD_SOURCE_SCHEMA_NAME' : '' )
            . " WHERE $tcol = ? AND $ccol = ?$more";
        push @bind, $table, $column;
        if ( $schemas && defined $schema ) {
            $q .= ' AND P.RDB$SCHEMA_NAME = ?';
            push @bind, $schema;
        }
        push @sql, $q;
    }
    my %seen = map { ( defined $_->[0] ? $_->[0] : 0 ) => 1 }
        @{ _query( $dbh, join( ' UNION ALL ', @sql ), @bind ) };
    my ($precision) = keys %seen;
    return keys %seen == 1 && $precision > 0 ? $precision : undef;
}

# the major ODS version: 12 is Firebird 3.0, 13 is 4.0 and 5.0, 14 is 6.0
sub _ods {
    my ($dbh) = @_;
    if ( !$dbh->{fbdrv_ods} ) {
        my $info = fb_database_info( $dbh, 'ods_version' );
        $dbh->{fbdrv_ods} = $info && $info->{ods_version} || 0;
    }
    return $dbh->{fbdrv_ods};
}

# fb_database_info: the items by name, [ code, type ] (int by default)
my %DB_INFO = (
    allocation        => [21],
    base_level        => [ 13, 'second' ],
    db_id             => [ 4, 'db_id' ],
    implementation    => [ 11, 'implementation' ],
    no_reserve        => [34],
    db_read_only      => [63],
    ods_minor_version => [33],
    ods_version       => [32],
    page_size         => [14],
    version           => [ 12, 'version' ],
    firebird_version  => [ 103, 'version' ],
    db_sql_dialect    => [62],
    current_memory    => [17],
    forced_writes     => [52],
    max_memory        => [18],
    num_buffers       => [15],
    sweep_interval    => [31],
    user_names        => [ 53, 'names' ],
    fetches           => [7],
    marks             => [8],
    reads             => [5],
    writes            => [6],
    active_tran_count => [110],
    creation_date     => [ 111, 'date' ],

    db_size_in_pages      => [64],
    oldest_transaction    => [104],
    oldest_active         => [105],
    oldest_snapshot       => [106],
    next_transaction      => [107],
    pages_used            => [124],
    pages_free            => [125],
    ses_idle_timeout_db   => [129],
    ses_idle_timeout_att  => [130],
    ses_idle_timeout_run  => [131],
    conn_flags            => [ 132, 'conn_flags' ],
    crypt_state           => [ 134, 'crypt_state' ],
    statement_timeout_db  => [135],
    statement_timeout_att => [136],
    protocol_version      => [137],
    crypt_plugin          => [ 138, 'string' ],
    creation_timestamp_tz => [ 139, 'utc' ],
    wire_crypt            => [ 140, 'string' ],
    next_attachment       => [142],
    next_statement        => [143],
    db_guid               => [ 144, 'string' ],
    replica_mode          => [ 146, 'replica' ],
    username              => [ 147, 'string' ],
    sqlrole               => [ 148, 'string' ],
    parallel_workers      => [149],
    wire_out_packets      => [150],
    wire_in_packets       => [151],
    wire_out_bytes        => [152],
    wire_in_bytes         => [153],
    wire_snd_packets      => [154],
    wire_rcv_packets      => [155],
    wire_snd_bytes        => [156],
    wire_rcv_bytes        => [157],
    wire_roundtrips       => [158],
    max_blob_cache_size   => [159],
    max_inline_blob_size  => [160],
);
my %DB_INFO_NAME = map { $DB_INFO{$_}[0] => $_ } keys %DB_INFO;

my %DB_INFO_VALUE = (
    int     => \&DBD::Firebird::Driver::vax_int,
    second  => sub { ord substr( $_[0], 1, 1 ) },
    string  => sub { $_[0] },
    version => sub { ( unpack 'C C/a', $_[0] )[1] },
    db_id   => sub {
        my ( $kind, $database, $site ) = unpack 'C C/a C/a', $_[0];
        return { connection => $kind == 2 ? 'local' : 'remote',
            database => $database, site => $site };
    },
    implementation => sub {
        my ( undef, $impl, $class ) = unpack 'c3', $_[0];
        return { implementation => $impl, class => $class };
    },
    date => sub {
        return DBD::Firebird::Common::_datetime( 'timestamp', '%c', unpack 'l< L<', $_[0] );
    },
    utc => sub {
        return undef if length $_[0] < 8;
        return DBD::Firebird::Common::_datetime( 'timestamp', 'ISO', unpack( 'l< L<', $_[0] ), 0 );
    },
    conn_flags => sub {
        my $f = DBD::Firebird::Driver::vax_int( $_[0] );
        return { compressed => $f & 1 ? 1 : 0, encrypted => $f & 2 ? 1 : 0 };
    },
    crypt_state => sub {
        my $f = DBD::Firebird::Driver::vax_int( $_[0] );
        return { encrypted => $f & 1 ? 1 : 0, process => $f & 2 ? 1 : 0 };
    },
    replica => sub {
        my $m = DBD::Firebird::Driver::vax_int( $_[0] );
        return $m == 1 ? 'read_only' : $m == 2 ? 'read_write' : 'none';
    },
);

sub fb_database_info {
    my ( $dbh, @names ) = @_;
    @names = @{ $names[0] } if @names == 1 && ref $names[0] eq 'ARRAY';

    my $request = join '', ( map { chr $DB_INFO{$_}[0] } grep { $DB_INFO{$_} } @names ),
        "\1";
    my $items = _info( $dbh, 'database', $request, 2048 ) or return;

    my %info;
    for (@$items) {
        my ( $item, $bytes ) = @$_;
        my $name = $DB_INFO_NAME{$item};    # (isc_info_error has none)
        next unless defined $name;
        my $type = $DB_INFO{$name}[1] || 'int';
        if   ( $type eq 'names' ) { push @{ $info{$name} }, unpack 'C/a', $bytes }
        else                      { $info{$name} = $DB_INFO_VALUE{$type}->($bytes) }
    }
    return \%info;
}

my %TX_INFO = ( 4 => 'id', 5 => 'oldest_interesting', 6 => 'oldest_snapshot',
    7 => 'oldest_active', 10 => 'lock_timeout', 12 => 'snapshot_number' );

sub fb_tx_info {
    my ($dbh) = @_;
    return $dbh->set_err( 2, 'No active transaction', 'HY000' ) unless _tr_active($dbh);

    my $request = pack 'C*', 4 .. 12, 1;
    my $items = _info( $dbh, 'transaction', $request, 512 ) or return;

    my %info;
    for (@$items) {
        my ( $item, $bytes ) = @$_;
        if ( my $name = $TX_INFO{$item} ) {
            $info{$name} = DBD::Firebird::Driver::vax_int($bytes);
        }
        elsif ( $item == 11 ) {    # fb_info_tra_dbpath
            $info{dbpath} = $bytes;
        }
        elsif ( $item == 9 && length $bytes ) {    # isc_info_tra_access
            $info{access} = ord $bytes ? 'readwrite' : 'readonly';
        }
        elsif ( $item == 8 && length $bytes ) {    # isc_info_tra_isolation
            my ( $level, $version ) = unpack 'C2', $bytes;
            my %level = ( 1 => 'consistency', 2 => 'snapshot (concurrency)',
                3 => { read_committed => !defined $version || $version == 1 ? 'rec_version'
                    : $version == 2 ? 'read_consistency' : 'no_rec_version' } );
            $info{isolation} = $level{$level} if $level{$level};
        }
    }
    return \%info;
}

# transaction parameters: the isc_tpb_ items
my %TPB = (
    -access_mode     => { read_only => 8, read_write => 9 },
    -isolation_level => { read_committed => 15, snapshot => 2, snapshot_table_stability => 1 },
    -lock_resolution => { wait => 6, no_wait => 7 },
);
my %TPB_VERSION = ( record_version => 17, no_record_version => 18 );

sub fb_set_tx_param {
    my ( $dbh, @args ) = @_;
    my $tpb = '';
    if ( @args > 1 || $args[0] ) {
        $tpb = _tpb( $dbh, @args );
        return unless defined $tpb;
    }
    $dbh->{fbdrv_tpb} = $tpb;

    # under AutoCommit the next transaction starts with the new parameters (a
    # retaining commit would keep the old one)
    _end_tx( $dbh, $dbh, 1, 1 ) if $dbh->FETCH('AutoCommit');
    return 1;
}

sub _tpb {
    my ( $dbh, @args ) = @_;
    my $tpb = chr 3;    # isc_tpb_version3
    my %set;
    while (@args) {
        my $key = shift @args;
        Carp::croak("You must specify parameter => value pairs, but there's no value for $key")
            unless @args;
        my $value = shift @args;

        if ( $key eq '-reserving' ) {
            $tpb .= _tpb_reserving($value);
            next;
        }
        my $codes = $TPB{$key} or Carp::croak("Unknown transaction parameter $key");
        if ( $set{$key}++ ) {
            Carp::carp("$key already set; ignoring second try!");
            next;
        }

        if ( $key eq '-isolation_level' && ref $value eq 'ARRAY' ) {
            Carp::croak('Invalid -isolation_level value')
                unless grep { $_ eq 'read_committed' } @$value;
            $tpb .= chr $codes->{read_committed};
            my ($version) = grep { $_ ne 'read_committed' } @$value;
            next unless defined $version;
            my $code = $TPB_VERSION{$version}
                or Carp::croak("Unknown -isolation_level value $version");
            $tpb .= chr $code;
        }
        elsif ( $key eq '-lock_resolution' && ref $value eq 'HASH' ) {
            return $dbh->set_err( 2, "The only valid key is 'wait'", 'HY000' )
                unless exists $value->{wait};
            my $seconds = $value->{wait};
            return $dbh->set_err( 2, 'Wait timeout value must be positive integer', 'HY000' )
                unless defined $seconds && $seconds =~ /\A\d+\z/;
            $tpb .= chr $codes->{wait};
            $tpb .= chr(21) . chr(4) . pack( 'l<', $seconds ) if $seconds;    # lock_timeout
        }
        else {
            my $code = $codes->{$value}
                or Carp::croak( $key eq '-lock_resolution'
                    ? "Unknown transaction parameter $value" : "Unknown $key value $value" );
            $tpb .= chr $code;
        }
    }
    return $tpb;
}

sub _tpb_reserving {
    my ($tables) = @_;
    Carp::croak('Invalid -reserving value. Must be hashref.') unless ref $tables eq 'HASH';
    my $tpb = '';
    for my $table ( sort keys %$tables ) {
        my $opt = $tables->{$table};
        Carp::croak('Reservation for a given table must be hashref.') unless ref $opt eq 'HASH';
        my ( $lock, $access ) = @{$opt}{qw(lock access)};
        Carp::croak('Lock value is required in -reserving') unless defined $lock;
        $tpb .= $lock =~ /^read/ ? chr 10 : $lock =~ /^write/ ? chr 11
            : Carp::croak('Invalid -reserving lock value');
        $tpb .= chr( 1 + length $table ) . uc($table) . "\0";
        next unless defined $access;
        $tpb .= $access =~ /^shared/ ? chr 3 : $access =~ /^protected/ ? chr 4
            : Carp::croak('Invalid -reserving access value');
    }
    return $tpb;
}

# ----------------------------------------------------------------------

package DBD::Firebird::Driver::st;

use strict;
use warnings;
use overload ();

use constant {
    SQL_TEXT         => 452,   SQL_VARYING         => 448,   SQL_SHORT     => 500,
    SQL_LONG         => 496,   SQL_INT64           => 580,   SQL_FLOAT     => 482,
    SQL_DOUBLE       => 480,   SQL_TIMESTAMP       => 510,   SQL_TYPE_DATE => 570,
    SQL_TYPE_TIME    => 560,   SQL_BLOB            => 520,   SQL_ARRAY     => 540,
    SQL_BOOLEAN      => 32764, SQL_INT128          => 32752, SQL_DEC16     => 32760,
    SQL_DEC34        => 32762, SQL_TIMESTAMP_TZ    => 32754, SQL_TIME_TZ   => 32756,
    SQL_TIME_TZ_EX   => 32750, SQL_TIMESTAMP_TZ_EX => 32748,
};

# the functions of the driver
sub _dbh           { goto &{ $_[0]{ImplementorClass}->can('_dbh') } }
sub _columns       { goto &{ $_[0]{ImplementorClass}->can('_columns') } }
sub _statement     { goto &{ $_[0]{ImplementorClass}->can('_statement') } }
sub _load_names    { goto &{ $_[0]{ImplementorClass}->can('_load_names') } }
sub _sql_info_item { goto &{ $_[0]{ImplementorClass}->can('_sql_info_item') } }

# DBI type codes, as the XS driver has them
our %DBI_TYPE = (
    SQL_TEXT()            => DBI::SQL_CHAR(),
    SQL_VARYING()         => DBI::SQL_VARCHAR(),
    SQL_SHORT()           => DBI::SQL_SMALLINT(),
    SQL_LONG()            => DBI::SQL_INTEGER(),
    SQL_INT64()           => DBI::SQL_BIGINT(),
    SQL_FLOAT()           => DBI::SQL_FLOAT(),
    SQL_DOUBLE()          => DBI::SQL_DOUBLE(),
    SQL_TIMESTAMP()       => DBI::SQL_TIMESTAMP(),
    SQL_TYPE_DATE()       => DBI::SQL_DATE(),
    SQL_TYPE_TIME()       => DBI::SQL_TIME(),
    SQL_TIMESTAMP_TZ()    => DBI::SQL_TIMESTAMP(),
    SQL_TIMESTAMP_TZ_EX() => DBI::SQL_TIMESTAMP(),
    SQL_TIME_TZ()         => DBI::SQL_TYPE_TIME(),
    SQL_TIME_TZ_EX()      => DBI::SQL_TYPE_TIME(),
    SQL_ARRAY()           => DBI::SQL_ARRAY(),
    SQL_INT128()          => DBI::SQL_DECIMAL(),
    SQL_DEC16()           => DBI::SQL_DECIMAL(),
    SQL_DEC34()           => DBI::SQL_DECIMAL(),
    SQL_BOOLEAN()         => DBI::SQL_BOOLEAN(),
);

# with fb_dbi_metadata: [ PRECISION, TYPE if another one, SCALE ]
our %DBI_META = (
    SQL_SHORT()     => [5],
    SQL_LONG()      => [10],
    SQL_INT64()     => [19],
    SQL_INT128()    => [39],
    SQL_FLOAT()     => [7],
    SQL_DOUBLE()    => [15],
    SQL_DEC16()     => [16],
    SQL_DEC34()     => [34],
    SQL_BOOLEAN()   => [1],
    SQL_TYPE_DATE() => [ 10, DBI::SQL_TYPE_DATE() ],
    SQL_TYPE_TIME() => [ 13, DBI::SQL_TYPE_TIME(), 4 ],
    SQL_TIMESTAMP() => [ 24, DBI::SQL_TYPE_TIMESTAMP(), 4 ],
    SQL_TIME_TZ()    => [ 21, DBI::SQL_TYPE_TIME_WITH_TIMEZONE(), 4 ],
    SQL_TIME_TZ_EX() => [ 21, DBI::SQL_TYPE_TIME_WITH_TIMEZONE(), 4 ],
    SQL_TIMESTAMP_TZ()    => [ 32, DBI::SQL_TYPE_TIMESTAMP_WITH_TIMEZONE(), 4 ],
    SQL_TIMESTAMP_TZ_EX() => [ 32, DBI::SQL_TYPE_TIMESTAMP_WITH_TIMEZONE(), 4 ],
);

# the integer types: the precision of a NUMERIC stored in one
our %NUMERIC_PRECISION = (
    SQL_SHORT() => 4,
    SQL_LONG()  => 9,
    SQL_INT64() => 18,
    SQL_INT128() => 38,
);

# the parts (date, time) of a localtime() style list that a type takes
my %DATE_PART = (
    SQL_TIMESTAMP() => [ 0, 1 ],
    SQL_TYPE_DATE() => [0],
    SQL_TYPE_TIME() => [1],
);

# the text of such a list, for a parameter of the type; undef if it is too short
# (and the list itself is not a value of another type)
sub _date_value {
    my ( $type, $value ) = @_;
    return $value unless $DATE_PART{$type} && ref $value eq 'ARRAY';
    return undef if @$value < 6;
    my ( $s, $m, $h, $day, $mon, $year ) = @$value;
    my @part = ( sprintf( '%04d-%02d-%02d', $year + 1900, $mon + 1, $day ),
        sprintf( '%02d:%02d:%02d.%04d', $h, $m, $s, ( $value->[9] || 0 ) % 10000 ) );
    return join ' ', @part[ @{ $DATE_PART{$type} } ];
}
our $SHORT_DATE = 'Cannot bind date/time value. Not enough items in localtime() style array';

# the attributes of the columns; $meta: with fb_dbi_metadata
our %ATTR = (
    NULLABLE => sub { my ( $sth, $cols ) = @_; return [ map { !!$_->{nullable} } @$cols ] },
    TYPE => sub {
        my ( $sth, $cols, $meta ) = @_;
        return [ map { _type( $_, $meta ) } @$cols ];
    },
    SCALE => sub {
        my ( $sth, $cols, $meta ) = @_;
        return [ map { $meta ? _scale($_) : $_->{scale} } @$cols ];
    },
    PRECISION => sub {
        my ( $sth, $cols, $meta ) = @_;
        return [ map { $meta ? _precision( $sth, $_ ) : $_->{len} } @$cols ];
    },
    ib_table => sub {
        my ( $sth, $cols ) = @_;
        return [ map { length $_->{relname} ? $_->{relname} : undef } @$cols ];
    },
    ib_schema => sub {
        my ( $sth, $cols ) = @_;
        _load_names($sth);
        return [ map { $_->{schema} } @$cols ];
    },
);

# a NUMERIC or DECIMAL (also one of dialect 1), not an integer
sub _is_numeric {
    my ($c) = @_;
    return $c->{scale} < 0 || $c->{subtype} == 1 || $c->{subtype} == 2
        if $NUMERIC_PRECISION{ $c->{type} };
    return $c->{type} == SQL_DOUBLE() && $c->{scale} < 0;
}

sub _type {
    my ( $c, $meta ) = @_;
    my $type = $c->{type};
    if ($meta) {
        return $c->{subtype} == 1 ? DBI::SQL_LONGVARCHAR() : DBI::SQL_LONGVARBINARY()
            if $type == SQL_BLOB();
        return $c->{subtype} == 2 ? DBI::SQL_DECIMAL() : DBI::SQL_NUMERIC() if _is_numeric($c);
        return $DBI_META{$type}[1] if $DBI_META{$type} && defined $DBI_META{$type}[1];
    }
    return $DBI_TYPE{$type} if defined $DBI_TYPE{$type};
    return -9000 - $type - ( $c->{nullable} ? 1 : 0 );    # (DBI's range for drivers)
}

sub _scale {
    my ($c) = @_;
    return -$c->{scale} if $NUMERIC_PRECISION{ $c->{type} } || _is_numeric($c);
    return $DBI_META{ $c->{type} } ? $DBI_META{ $c->{type} }[2] : undef;
}

sub _precision {
    my ( $sth, $c ) = @_;
    my $type = $c->{type};
    if ( _is_numeric($c) ) {
        my $dbh = _dbh($sth);
        _load_names($sth) if DBD::Firebird::Driver::db::_ods($dbh) >= 14;
        my $declared = DBD::Firebird::Driver::db::_declared_precision( $dbh,
            map { defined && length ? $_ : undef } @{$c}{qw(relname name schema)} );
        return $declared if $declared;
        return $NUMERIC_PRECISION{$type} if $NUMERIC_PRECISION{$type};
    }
    return $c->{len}  if $type == SQL_TEXT() || $type == SQL_VARYING();
    return 2147483647 if $type == SQL_BLOB();
    return $DBI_META{$type} ? $DBI_META{$type}[0] : undef;
}

# remember the integer columns of a returned row for last_insert_id:
# [ table, column, value, schema ]
sub _keep_returning {
    my ( $sth, $dbh, $row ) = @_;
    my $cols = _columns($sth);
    _load_names($sth) if DBD::Firebird::Driver::db::_ods($dbh) >= 14;    # the schemas
    my @keep;
    for my $i ( 0 .. $#$cols ) {
        my $c = $cols->[$i];
        push @keep, [ $c->{relname}, $c->{name}, $row->[$i], $c->{schema} ]
            if $NUMERIC_PRECISION{ $c->{type} } && !$c->{scale}
            && length $c->{relname} && length $c->{name};
    }
    $dbh->{ib_last_returning} = \@keep;
    return;
}

# ---- ARRAY columns: an array goes as a slice, which a slice description (SDL)
# describes: the type of its elements and the bounds ----

use constant {
    isc_sdl_version1      => 1,
    isc_sdl_rid           => 3,
    isc_sdl_fid           => 5,
    isc_sdl_struct        => 6,
    isc_sdl_variable      => 7,
    isc_sdl_scalar        => 8,
    isc_sdl_tiny_integer  => 9,
    isc_sdl_short_integer => 10,
    isc_sdl_long_integer  => 11,
    isc_sdl_do2           => 34,
    isc_sdl_do1           => 35,
    isc_sdl_element       => 36,
    isc_sdl_eoc           => 255,
};

# the blr type codes (also RDB$FIELD_TYPE) that elements are read as:
# [ bytes, the type of a column that is converted the same way ]
my %ELEMENT = (
    7  => [ 2,  SQL_SHORT() ],
    8  => [ 4,  SQL_LONG() ],
    16 => [ 8,  SQL_INT64() ],
    10 => [ 4,  SQL_FLOAT() ],
    27 => [ 8,  SQL_DOUBLE() ],
    12 => [ 4,  SQL_TYPE_DATE() ],
    13 => [ 4,  SQL_TYPE_TIME() ],
    35 => [ 8,  SQL_TIMESTAMP() ],
    28 => [ 8,  SQL_TIME_TZ() ],
    29 => [ 12, SQL_TIMESTAMP_TZ() ],
    23 => [ 1,  SQL_BOOLEAN() ],
);
my %BLR_IS_INT  = map { $_ => 1 } 7, 8, 16;          # (with a scale in the SDL)
my %BLR_IS_TEXT = map { $_ => 1 } 14, 37, 40;        # CHAR, VARCHAR, CSTRING
my %BLR_IS_BIG  = map { $_ => 1 } 24, 25, 26;        # DECFLOAT, INT128: as text
my ( $BLR_TEXT, $BLR_BOOL, $BLR_INT128, $BLR_VARYING ) = ( 14, 23, 26, 37 );

# what an element that the bound value leaves out (or gives as undef) is
# stored as: what Firebird puts in the elements of a new array; else 0
my %ELEMENT_ZERO = (
    14 => '', 37 => '', 40 => '',
    23 => 'FALSE',
    12 => '1858-11-17',
    13 => '00:00:00',
    35 => '1858-11-17 00:00:00',
    28 => '00:00:00 +00:00',
    29 => '1858-11-17 00:00:00 +00:00',
);

# the type and the bounds of an ARRAY column or parameter, from the system
# tables, once per statement; nothing when its table or column is not known
sub _array_desc {
    my ( $sth, $dbh, $c, $input ) = @_;
    return $c->{array} if $c->{array};

    # in the transaction of the running statement, which must not end here
    local $dbh->{fbdrv_hold} = 1;
    _load_names( $sth, $input );
    my ( $table, $column, $schema ) = @{$c}{qw(relname name schema)};
    return unless length $table && length $column;

    my $schemas = DBD::Firebird::Driver::db::_ods($dbh) >= 14;
    my $and = sub { return $schemas ? " AND $_[0]" : '' };
    my @bind = ( $table, $column );
    my $sql = 'SELECT F.RDB$FIELD_TYPE, F.RDB$FIELD_SCALE, F.RDB$FIELD_LENGTH,'
        . ' F.RDB$CHARACTER_LENGTH, F.RDB$DIMENSIONS, R.RDB$RELATION_ID, RF.RDB$FIELD_ID,'
        . ' D.RDB$LOWER_BOUND, D.RDB$UPPER_BOUND'
        . ' FROM RDB$RELATION_FIELDS RF'
        . ' JOIN RDB$RELATIONS R ON R.RDB$RELATION_NAME = RF.RDB$RELATION_NAME'
        . $and->('R.RDB$SCHEMA_NAME = RF.RDB$SCHEMA_NAME')
        . ' JOIN RDB$FIELDS F ON F.RDB$FIELD_NAME = RF.RDB$FIELD_SOURCE'
        . $and->('F.RDB$SCHEMA_NAME = RF.RDB$FIELD_SOURCE_SCHEMA_NAME')
        . ' JOIN RDB$FIELD_DIMENSIONS D ON D.RDB$FIELD_NAME = F.RDB$FIELD_NAME'
        . $and->('D.RDB$SCHEMA_NAME = F.RDB$SCHEMA_NAME')
        . ' WHERE RF.RDB$RELATION_NAME = ? AND RF.RDB$FIELD_NAME = ?';
    if ( $schemas && defined $schema && length $schema ) {
        $sql .= ' AND RF.RDB$SCHEMA_NAME = ?';
        push @bind, $schema;
    }
    elsif ($schemas) {    # the first table of that name on the search path
        $sql .= ' AND RF.RDB$SCHEMA_NAME = (SELECT FIRST 1 S.NAME'
            . ' FROM SYSTEM.RDB$SQL.PARSE_UNQUALIFIED_NAMES('
            . q{RDB$GET_CONTEXT('SYSTEM', 'SEARCH_PATH')) S}
            . ' JOIN RDB$RELATIONS R2 ON R2.RDB$SCHEMA_NAME = S.NAME'
            . ' AND R2.RDB$RELATION_NAME = RF.RDB$RELATION_NAME)';
    }
    my $rows = DBD::Firebird::Driver::db::_query( $dbh, "$sql ORDER BY D.RDB\$DIMENSION", @bind );
    return unless @$rows;

    my %d;
    @d{qw(type scale length chars dims rid fid)} = @{ $rows->[0] };
    $d{scale} ||= 0;
    $d{chars} = $d{length} unless defined $d{chars};
    return unless $d{dims} && $d{dims} == @$rows;
    $d{bounds} = [ map { [ @{$_}[ 7, 8 ] ] } @$rows ];
    $d{count}  = 1;
    $d{count} *= $_->[1] - $_->[0] + 1 for @{ $d{bounds} };
    return $c->{array} = \%d;
}

sub _sdl_literal {
    my ($v) = @_;
    return $v >= -128 && $v <= 127 ? pack( 'C c', isc_sdl_tiny_integer(), $v )
        : $v >= -32768 && $v <= 32767
        ? pack( 'C s<', isc_sdl_short_integer(), $v )
        : pack( 'C l<', isc_sdl_long_integer(), $v );
}

# the slice description (SDL) of a whole array, its elements exchanged as
# $blr (of $len bytes: text). With $ids the column is named by relation and
# field id, which writing needs; unlike names, ids are never cut and need no
# schema.
sub _array_sdl {
    my ( $d, $blr, $len, $ids ) = @_;
    my $sdl = pack 'C4', isc_sdl_version1(),
        isc_sdl_struct(), 1, $blr;
    $sdl .= $BLR_IS_INT{$blr} ? pack( 'c', $d->{scale} )
        : $blr == $BLR_VARYING ? pack( 'S<', $len ) : '';
    $sdl .= pack 'C S< C S<', isc_sdl_rid(), $d->{rid},
        isc_sdl_fid(), $d->{fid}
        if $ids;
    for my $k ( 0 .. $d->{dims} - 1 ) {
        my ( $lower, $upper ) = @{ $d->{bounds}[$k] };
        $sdl .= $lower == 1 ? pack( 'C2', isc_sdl_do1(), $k )
            : pack( 'C2', isc_sdl_do2(), $k ) . _sdl_literal($lower);
        $sdl .= _sdl_literal($upper);
    }
    return $sdl . pack 'C*', isc_sdl_element(), 1,
        isc_sdl_scalar(), 0, $d->{dims},
        ( map { ( isc_sdl_variable(), $_ ) } 0 .. $d->{dims} - 1 ),
        isc_sdl_eoc();
}

# what to ask for to read the ARRAY column $c: its description, the SDL, the
# type of a column that is converted like its elements (undef: they come as
# text) and the bytes of an element (of text: with its length of 2 bytes)
sub _array_request {
    my ( $sth, $dbh, $c ) = @_;
    my $d = _array_desc( $sth, $dbh, $c )
        or return $sth->set_err( 2,
            'Cannot read the ARRAY column: its table and column are not known', 'HY000' );

    # text, and what the server converts to text, as VARCHAR (CHAR elements
    # are padded to their length in characters)
    my $blr = $d->{type} == 11 ? 27 : $d->{type};    # D_FLOAT as DOUBLE
    my ( $size, $type ) = @{ $ELEMENT{$blr} || [] };
    my $len = 0;
    if ( !$type ) {
        $blr = $BLR_VARYING;
        $len = $BLR_IS_TEXT{ $d->{type} } ? 4 * $d->{chars} : 256;
        $len = 32765 if $len > 32765 || $len <= 0;
        $size = $len + 2;
    }
    return $sth->set_err( 2, 'Cannot read the ARRAY column: it is too large', 'HY000' )
        if $d->{count} * $size > 2147483647;
    return ( $d, _array_sdl( $d, $blr, $len ), $type, $size );
}

# make the values of elements that came as text
sub _array_text {
    my ( $sth, $dbh, $d, $flat ) = @_;
    my $utf8 = $dbh->{ib_enable_utf8};
    my $chop = $d->{type} == $BLR_TEXT && $sth->FETCH('ChopBlanks');
    my $big  = !$dbh->{ib_bignum} || !$BLR_IS_BIG{ $d->{type} } ? undef
        : $d->{type} == $BLR_INT128 && !$d->{scale} ? 'Math::BigInt' : 'Math::BigFloat';
    for my $v (@$flat) {
        if ($big) {
            $v = $big->new($v);
        }
        else {
            $v =~ s/ +\z// if $chop;
            utf8::decode($v) if $utf8;
        }
    }
    return;
}

# the elements as nested array references: the last dimension varies fastest
sub _array_nest {
    my ( $d, @flat ) = @_;
    for my $bound ( reverse @{ $d->{bounds} }[ 1 .. $d->{dims} - 1 ] ) {
        my $n = $bound->[1] - $bound->[0] + 1;
        my @nested;
        push @nested, [ splice @flat, 0, $n ] while @flat;
        @flat = @nested;
    }
    return \@flat;
}

# the elements of dimension $dim (and those below it) of a bound value, as
# text, to @$flat; returns what is wrong with the value, if anything
sub _flatten_array {
    my ( $d, $dim, $value, $flat ) = @_;
    my $n = $d->{bounds}[$dim][1] - $d->{bounds}[$dim][0] + 1;
    if ( defined $value ) {
        return 'dimension ' . ( $dim + 1 ) . ' must be an array reference (or undef)'
            if ref $value ne 'ARRAY';
        return scalar(@$value) . ' elements in dimension ' . ( $dim + 1 ) . ", the column has $n"
            if @$value > $n;
    }
    for my $k ( 0 .. $n - 1 ) {
        my $e = $value && $k < @$value ? $value->[$k] : undef;
        if ( $dim + 1 < $d->{dims} ) {
            my $wrong = _flatten_array( $d, $dim + 1, $e, $flat );
            return $wrong if $wrong;
            next;
        }
        my $s;
        if ( !defined $e ) {
            $s = $ELEMENT_ZERO{ $d->{type} };
            $s = '0' unless defined $s;
        }
        elsif ( ref $e && !overload::Overloaded($e) ) {
            return 'an element of dimension ' . ( $dim + 1 ) . ' is a reference, not a value';
        }
        elsif ( $d->{type} == $BLR_BOOL ) {
            $s = $e ? 'TRUE' : 'FALSE';
        }
        else {
            $s = "$e";
            utf8::encode($s) if utf8::is_utf8($s);
            return 'an element contains a NUL character' if $s =~ /\0/;
            return 'an element is longer than 32000 bytes' if length $s > 32000;
        }
        push @$flat, $s;
    }
    return;
}

# what to send to store nested array references for the parameter $v: the SDL,
# the elements and their bytes, as in _array_request. The elements go as text,
# which the server converts as it converts a string bound to a column of their
# type.
sub _array_param {
    my ( $sth, $dbh, $v, $value ) = @_;
    return $sth->set_err( 2, 'An ARRAY parameter takes an array reference', 'HY000' )
        unless ref $value eq 'ARRAY';
    my $d = _array_desc( $sth, $dbh, $v, 1 )
        or return $sth->set_err( 2,
            'Cannot write the ARRAY parameter: its table and column are not known', 'HY000' );

    my @flat;
    my $wrong = _flatten_array( $d, 0, $value, \@flat );
    my $max   = 0;
    for (@flat) { $max = length if length > $max }
    $wrong = 'the array is too large' if !$wrong && $d->{count} * ( $max + 2 ) > 2147483647;
    return $sth->set_err( 2, "ARRAY parameter: $wrong", 'HY000' ) if $wrong;
    return ( _array_sdl( $d, $BLR_VARYING, $max, 1 ), \@flat, $max + 2 );
}

# ---- the private methods of the XS driver: $sth->func(..., 'fb_...') ----

# the detailed (explained) plan needs Firebird 3.0
sub fb_plan {
    my ( $sth, $detailed ) = @_;
    return undef unless _statement($sth);
    my $plan = _sql_info_item( $sth, $detailed ? 26 : 22 );
    return defined $plan ? "$plan\n" : undef;
}

my @STMT_TYPE = ( undef, qw(select insert update delete ddl get_segment put_segment
    exec_procedure start_trans commit rollback select_for_upd set_generator savepoint) );

*ib_plan = \&fb_plan;

sub fb_statement_info {
    my ($sth) = @_;
    return undef unless _statement($sth);
    my $type = _statement($sth);
    my %info = ( type => defined $STMT_TYPE[$type] ? $STMT_TYPE[$type] : $type );

    # (what the server does not know stays away)
    for ( [ plan => 22 ], [ explain_plan => 26 ], [ timeout_user => 28, 1 ],
        [ timeout_run => 29, 1 ], [ exec_path_blr_text => 32 ] )
    {
        my ( $name, $item, $is_int ) = @$_;
        my $value = _sql_info_item( $sth, $item );
        return undef if $sth->err;
        next unless defined $value;
        if   ($is_int) { $value = DBD::Firebird::Driver::vax_int($value) }
        else           { $value =~ s/\A\n+// }
        $info{$name} = $value;
    }
    return \%info;
}

# ----------------------------------------------------------------------

package DBD::Firebird::Driver::Blob;

use strict;
use warnings;
use Scalar::Util ();

# A streamed BLOB. Each driver has a class of its own that inherits from this
# one and has the functions that reach the server; on an error they return
# nothing, with the error set:
#   _connected($dbh)               true while the handle is connected
#   _blob_create($dbh)             set $self->{id}
#   _blob_open($dbh)               set $self->{length}
#   _blob_get( $dbh, $max )        the next bytes, at most $max, or an empty
#                                  string and $self->{eof} true at the end
#   _blob_put( $dbh, $data )       at most 32768 bytes
#   _blob_close( $dbh, $h, $cancel )  errors go to $h
#   _blob_forget                   the server has closed it
# The driver counts the transactions of $dbh in fbdrv_tr_serial, and sets
# fbdrv_open_blobs to 0 when one starts.

# (this package has methods named as the functions length, read, write and
# close: the functions are called with CORE::)

# a connection is not shared with a new thread
sub CLONE_SKIP { 1 }

sub _new {
    my ( $class, $dbh, %self ) = @_;
    my ($outer) = DBI::_handles($dbh);    # which keeps the connection
    return bless {
        dbh    => $outer,
        pid    => $$,
        state  => 'new',
        serial => $dbh->{fbdrv_tr_serial},
        carry  => '',                     # the start of a character split by a read
        %self,
    }, $class;
}

sub _dbh { return tied %{ $_[0]{dbh} } }

# run $code with the error reporting of the handle off: outside a DBI method,
# set_err itself would raise or print the error
sub _quiet {
    my ( $dbh, $code ) = @_;
    my %was = map { $_ => $dbh->FETCH($_) } qw(RaiseError PrintError);
    $dbh->STORE( $_ => 0 ) for keys %was;
    my @r;
    my $done = eval { @r = $code->($dbh); 1 };
    my $died = $@;
    $dbh->STORE( $_ => $was{$_} ) for keys %was;
    die $died unless $done;
    return @r;
}

# a method: clear the error first and report one after, as DBI does for the
# methods of a handle
sub _method {
    my ( $self, $name, $code ) = @_;
    my $dbh = $self->_dbh;
    $dbh->set_err( undef, undef );
    my ( $ok, $value ) = _quiet( $dbh, $code );
    return $value if $ok;
    my $msg = ref($self) . "::${name} failed: " . $dbh->errstr;
    Carp::croak($msg) if $dbh->FETCH('RaiseError');
    Carp::carp($msg)  if $dbh->FETCH('PrintError');
    return undef;
}

sub _fail {
    my ( $h, $msg ) = @_;
    $h->set_err( 1, $msg, 'HY000' );
    return;
}

# the BLOB's transaction is still the current one
sub _live {
    my ( $self, $dbh ) = @_;
    return $self->_connected($dbh) && DBD::Firebird::Driver::db::_tr_active($dbh)
        && $self->{serial} == $dbh->{fbdrv_tr_serial};
}

sub _create {
    my ( $class, $dbh ) = @_;
    return _fail( $dbh, 'The database handle is not connected' ) unless $class->_connected($dbh);
    DBD::Firebird::Driver::db::_start_tx( $dbh, $dbh ) or return;

    my $self = $class->_new( $dbh, writer => 1, subtype => 0, length => 0 );
    $self->_blob_create($dbh) or return;
    $self->{state} = 'open';
    $dbh->{fbdrv_open_blobs}++;
    return $self;
}

# open a reader
sub _open {
    my ( $self, $dbh ) = @_;
    return _fail( $dbh, 'The database handle is not connected' ) unless $self->_connected($dbh);
    if ( !DBD::Firebird::Driver::db::_tr_active($dbh) ) {
        DBD::Firebird::Driver::db::_start_tx( $dbh, $dbh ) or return;
        $dbh->{fbdrv_blob_tr} = $dbh->{fbdrv_tr_serial} if $dbh->FETCH('AutoCommit');
    }
    $self->_blob_open($dbh) or return;
    $self->{state}  = 'open';
    $self->{serial} = $dbh->{fbdrv_tr_serial};
    $dbh->{fbdrv_open_blobs}++;
    return 1;
}

# close, or with $cancel drop, the BLOB handle; errors go to $h
sub _close {
    my ( $self, $dbh, $h, $cancel ) = @_;
    my $was_open = $self->{state} eq 'open';
    $self->{state} = 'closed';
    return 1 unless $was_open;

    if ( !$self->_live($dbh) ) {    # it went with its transaction
        $self->_blob_forget;
        return $cancel ? 1 : _fail( $h, "The BLOB's transaction has ended" );
    }

    my $ok = $self->_blob_close( $dbh, $h, $cancel );
    $dbh->{fbdrv_open_blobs}-- if $dbh->{fbdrv_open_blobs};
    return unless $ok || $cancel;

    # a reader started this transaction under AutoCommit: end it with the last
    # of its BLOBs, unless a statement is running in it now
    if (   !$self->{writer}
        && !$dbh->{fbdrv_open_blobs}
        && ( $dbh->{fbdrv_blob_tr} || 0 ) == $dbh->{fbdrv_tr_serial}
        && $dbh->FETCH('AutoCommit')
        && !$dbh->FETCH('ActiveKids') )
    {
        $dbh->{fbdrv_blob_tr} = 0;
        DBD::Firebird::Driver::db::_end_tx( $dbh, $h, 1 ) or return $cancel;
    }
    return 1;
}

# bound to a BLOB parameter of $sth: its id
sub _bind_id {
    my ( $self, $sth, $sth_dbh ) = @_;
    my $dbh = $self->_dbh;
    return $sth->set_err( 2, 'The BLOB belongs to another database handle', 'HY000' )
        if !$dbh || Scalar::Util::refaddr($dbh) != Scalar::Util::refaddr($sth_dbh);
    if ( $self->{writer} ) {
        if ( !$self->_live($dbh) ) {
            $self->_blob_forget if $self->{state} eq 'open';
            $self->{state} = 'closed';
            return $sth->set_err( 2, 'The BLOB was created in a transaction that has ended',
                'HY000' );
        }
        $self->_close( $dbh, $sth ) or return;
    }
    return $self->{id};
}

# bytes of an incomplete UTF-8 character at the end
sub _utf8_tail {
    for my $i ( 1 .. 3 ) {
        last if $i > CORE::length $_[0];
        my $c = ord substr( $_[0], -$i, 1 );
        next if ( $c & 0xC0 ) == 0x80;    # a continuation byte
        my $need = ( $c & 0xE0 ) == 0xC0 ? 2 : ( $c & 0xF0 ) == 0xE0 ? 3
            : ( $c & 0xF8 ) == 0xF0 ? 4 : 0;
        return $need > $i ? $i : 0;
    }
    return 0;
}

sub _get {
    my ( $self, $dbh, $want ) = @_;
    return _fail( $dbh, 'This BLOB is being written: it cannot be read' ) if $self->{writer};
    return ( 1, undef ) if $self->{eof};
    return _fail( $dbh, 'The BLOB is closed' ) if $self->{state} eq 'closed';
    if ( $self->{state} eq 'new' ) { $self->_open($dbh) or return }
    return _fail( $dbh, "The BLOB's transaction has ended" ) unless $self->_live($dbh);
    return ( 1, '' ) unless $want;

    my $utf8 = $self->{subtype} == 1 && $dbh->{ib_enable_utf8};
    $want = 4 if $utf8 && $want < 4;    # a whole character fits

    my $data = $self->{carry};
    $self->{carry} = '';
    while ( !$self->{eof} && CORE::length $data < $want ) {
        my $part = $self->_blob_get( $dbh, $want - CORE::length $data ) // return;
        $data .= $part;
    }

    # keep the start of a character split by this read for the next one
    if ( $utf8 && !$self->{eof} and my $tail = _utf8_tail($data) ) {
        $self->{carry} = substr( $data, -$tail, $tail, '' );
    }
    if ( $self->{eof} ) { $self->_close( $dbh, $dbh ) or return }
    return ( 1, undef ) if $self->{eof} && !CORE::length $data;
    utf8::decode($data) if $utf8;
    return ( 1, $data );
}

sub _put {
    my ( $self, $dbh, $data ) = @_;
    return _fail( $dbh, 'This BLOB was fetched: it can only be read' ) unless $self->{writer};
    return _fail( $dbh, 'The BLOB is closed' ) unless $self->{state} eq 'open';
    return _fail( $dbh, "The BLOB's transaction has ended" ) unless $self->_live($dbh);

    utf8::encode($data) if utf8::is_utf8($data);
    for ( my $pos = 0; $pos < CORE::length $data; $pos += 32768 ) {
        my $part = substr( $data, $pos, 32768 );
        $self->_blob_put( $dbh, $part ) or return;
        $self->{length} += CORE::length $part;
    }
    return ( 1, 1 );
}

sub read {
    my ( $self, $len ) = @_;
    $len = 65536 unless defined $len;
    Carp::croak('read: the length must not be negative') if $len < 0;
    return $self->_method( read => sub { $self->_get( $_[0], int $len ) } );
}

sub write {
    my ( $self, $data ) = @_;
    $data = defined $data ? "$data" : '';
    return $self->_method( write => sub { $self->_put( $_[0], $data ) } );
}

sub close {
    my ($self) = @_;
    return $self->_method( close => sub { $self->_close( $_[0], $_[0] ) ? ( 1, 1 ) : () } );
}

# of a reader the total length (opens it), of a writer the bytes written
sub length {
    my ($self) = @_;
    return $self->_method( length => sub {
        if ( $self->{state} eq 'new' ) { $self->_open( $_[0] ) or return }
        return ( 1, $self->{length} );
    } );
}

sub subtype   { return $_[0]{subtype} }
sub is_writer { return $_[0]{writer} ? 1 : 0 }

# the BLOB of a writer that was never bound is dropped
sub DESTROY {
    my ($self) = @_;
    return if $self->{state} ne 'open' || $self->{pid} != $$;    # (a forked child's copy)
    return if defined ${^GLOBAL_PHASE} && ${^GLOBAL_PHASE} eq 'DESTRUCT';
    my $dbh = $self->_dbh or return;
    local $@;
    _quiet( $dbh, sub { $self->_close( $dbh, $dbh, 1 ) } );
    return;
}

1;

__END__

=head1 NAME

DBD::Firebird::Driver - what the Firebird drivers written in Perl share

=head1 DESCRIPTION

The parts of L<DBD::FirebirdFFI> and L<DBD::FirebirdPP> that do not depend on
how they talk to the server: transaction parameters, the replies of the
database, transaction and statement information, the attributes of the columns,
the descriptions and elements of arrays, and streamed BLOBs. They are documented
in L<DBD::Firebird>.

=cut
