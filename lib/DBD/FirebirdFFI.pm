#
#   DBD::FirebirdFFI - DBI driver for Firebird through FFI::Platypus
#
#   Copyright (c) 2026 the DBD::Firebird authors
#
#   You may distribute under the terms of either the GNU General Public
#   License or the Artistic License, as specified in the Perl README file.
#

package DBD::FirebirdFFI;

use 5.010;
use strict;
use warnings;

use DBI 1.41 ();
use Config ();
use Carp ();

our $VERSION = '0.02';

our $drh;
our ( $err, $errstr, $sqlstate ) = ( 0, '', '' );

sub driver {
    return $drh if $drh;
    my ( $class, $attr ) = @_;

    DBD::FirebirdFFI::API::load();

    $drh = DBI::_new_drh(
        "${class}::dr",
        {   Name        => 'FirebirdFFI',
            Version     => $VERSION,
            Err         => \$err,
            Errstr      => \$errstr,
            State       => \$sqlstate,
            Attribution => "DBD::FirebirdFFI $VERSION (FFI::Platypus)",
        }
    );
    return $drh;
}

sub CLONE { undef $drh }

# ---- class methods, as those of DBD::Firebird ----

sub create_database {
    my ( $class, $params ) = @_;
    Carp::croak("Usage: $class->create_database( { params...} )")
        unless @_ == 2 && ref $params eq 'HASH';
    Carp::croak("Required parameter 'db_path' not supplied") unless defined $params->{db_path};
    DBD::FirebirdFFI::API::load();

    my %p = %$params;
    defined and s/'/''/g for @p{qw(db_path user password)};
    my $sql = "CREATE DATABASE '$p{db_path}'";
    $sql .= " USER '$p{user}'"                          if defined $p{user};
    $sql .= " PASSWORD '$p{password}'"                  if defined $p{password};
    $sql .= ' PAGE_SIZE ' . int $p{page_size}           if defined $p{page_size};
    $sql .= " DEFAULT CHARACTER SET $p{character_set}" if defined $p{character_set};
    utf8::encode($sql) if utf8::is_utf8($sql);
    $sql .= "\0";

    _with_attachment( '', sub {
        my ( $status, $db, $tr ) = @_;
        return DBD::FirebirdFFI::API::isc_dsql_execute_immediate( $status, $db, $tr, 0,
            DBD::FirebirdFFI::API::addr($sql), $p{dialect} || 3, 0 );
    } );
    return;
}

sub gfix {
    my ( $class, $params ) = @_;
    Carp::croak("Usage: $class->gfix( { params...} )")
        unless @_ == 2 && ref $params eq 'HASH';
    Carp::croak('Missing db_path') unless defined $params->{db_path};
    DBD::FirebirdFFI::API::load();

    my $dpb = chr DBD::FirebirdFFI::API::isc_dpb_version1();
    for ( [ user => DBD::FirebirdFFI::API::isc_dpb_user_name() ],
        [ password => DBD::FirebirdFFI::API::isc_dpb_password() ] )
    {
        my ( $name, $item ) = @$_;
        $dpb .= pack 'C C/a*', $item, $params->{$name} if defined $params->{$name};
    }
    $dpb .= pack 'C C l<', DBD::FirebirdFFI::API::isc_dpb_num_buffers(), 4, $params->{buffers}
        if $params->{buffers};
    $dpb .= pack 'C C l<', DBD::FirebirdFFI::API::isc_dpb_force_write(), 4,
        $params->{forced_writes} ? 1 : 0
        if defined $params->{forced_writes};
    my $path = "$params->{db_path}";
    utf8::encode($path) if utf8::is_utf8($path);

    _with_attachment( 'gfix: ', sub {
        my ( $status, $db ) = @_;
        return DBD::FirebirdFFI::API::isc_attach_database( $status, length $path,
            DBD::FirebirdFFI::API::addr($path), $db, length $dpb,
            DBD::FirebirdFFI::API::addr($dpb) );
    } );
    return;
}

# attach with $code (which gets the addresses of the status vector, the
# database and the transaction handle), then detach; croaks on an error
sub _with_attachment {
    my ( $prefix, $code ) = @_;
    my $status = DBD::FirebirdFFI::API::alloc($DBD::FirebirdFFI::API::STATUS_LEN);
    my ( $db, $tr ) = map { DBD::FirebirdFFI::API::alloc(8) } 1, 2;
    my ( $error, $warning );
    if ( $code->( $status, $db, $tr ) ) {
        ($error) = DBD::FirebirdFFI::API::status_error($status);
    }
    elsif ( DBD::FirebirdFFI::API::isc_detach_database( $status, $db ) ) {
        ($warning) = DBD::FirebirdFFI::API::status_error($status);
    }
    DBD::FirebirdFFI::API::mfree($_) for $status, $db, $tr;
    Carp::croak( $prefix . $error ) if defined $error;
    Carp::carp( $prefix . $warning ) if defined $warning;
    return;
}

# whether fb_register_callback works with this Perl
sub event_callbacks { return DBD::FirebirdFFI::Event::_has_callbacks() }

# a connection to the services manager: backup, restore, maintenance, trace
sub service {
    my ( $class, $params ) = @_;
    require DBD::Firebird::Service;
    DBD::FirebirdFFI::API::load();
    return DBD::Firebird::Service->new( $class, $params );
}

# What DBD::Firebird::Service needs of its driver: it makes the parameter
# buffers and reads the replies. The handle is a string of its bytes. Errors
# are thrown.

sub _service_attach {
    my ( $name, $spb ) = @_;
    Carp::croak('service parameters too long') if length $name > 32767 || length $spb > 32767;
    my $handle = "\0" x 8;
    _service_call( \&DBD::FirebirdFFI::API::isc_service_attach, length $name,
        DBD::FirebirdFFI::API::addr($name), DBD::FirebirdFFI::API::addr($handle),
        length $spb, DBD::FirebirdFFI::API::addr($spb) );
    return $handle;
}

sub _service_detach {
    my ($handle) = @_;
    return _service_call( \&DBD::FirebirdFFI::API::isc_service_detach,
        DBD::FirebirdFFI::API::addr($handle) );
}

sub _service_start {
    my ( $handle, $spb ) = @_;
    Carp::croak('service parameters too long') if length $spb > 65535;
    return _service_call( \&DBD::FirebirdFFI::API::isc_service_start,
        DBD::FirebirdFFI::API::addr($handle), 0, length $spb, DBD::FirebirdFFI::API::addr($spb) );
}

sub _service_query {
    my ( $handle, $send, $items, $size ) = @_;
    Carp::croak('service query: bad size')
        if length $send > 65535 || length $items > 255 || $size < 16 || $size > 65535;
    my $reply = "\0" x $size;
    _service_call( \&DBD::FirebirdFFI::API::isc_service_query,
        DBD::FirebirdFFI::API::addr($handle), 0,
        length $send, length $send ? DBD::FirebirdFFI::API::addr($send) : 0,
        length $items, DBD::FirebirdFFI::API::addr($items),
        $size, DBD::FirebirdFFI::API::addr($reply) );
    return $reply;
}

sub _service_call {
    my ( $function, @args ) = @_;
    my $status = DBD::FirebirdFFI::API::alloc($DBD::FirebirdFFI::API::STATUS_LEN);
    my $error;
    ($error) = DBD::FirebirdFFI::API::status_error($status) if $function->( $status, @args );
    DBD::FirebirdFFI::API::mfree($status);
    Carp::croak($error) if defined $error;
    return;
}

# "LI-V6.3.4.1812 Firebird 5.0"
sub client_version {
    DBD::FirebirdFFI::API::load();
    return DBD::FirebirdFFI::API::client_version_string();
}

# InterBase-compatible numbers: 6 and 3 for Firebird 3.0 and later
sub client_major_version {
    DBD::FirebirdFFI::API::load();
    return DBD::FirebirdFFI::API::isc_get_client_major_version();
}

sub client_minor_version {
    DBD::FirebirdFFI::API::load();
    return DBD::FirebirdFFI::API::isc_get_client_minor_version();
}

# as FB_API_VER of the headers: 50 is Firebird 5.0
sub fb_api_ver {
    DBD::FirebirdFFI::API::load();
    my ( $major, $minor ) = split /\./, DBD::FirebirdFFI::API::client_version() || '0.0';
    return $major * 10 + $minor;
}

# ----------------------------------------------------------------------
# The client library through FFI::Platypus: the legacy ISC API, as the XS
# driver uses it.

package DBD::FirebirdFFI::API;

use strict;
use warnings;

our ( $ffi, $lib, $P, $PTR, $loaded );

# sizes of the C structures (XSQLDA, XSQLVAR, TEB) for this platform
our ( $VAR_SIZE, $DA_HEAD, $STATUS_LEN );

use constant {
    SQL_TEXT      => 452,
    SQL_VARYING   => 448,
    SQL_SHORT     => 500,
    SQL_LONG      => 496,
    SQL_FLOAT     => 482,
    SQL_DOUBLE    => 480,
    SQL_D_FLOAT   => 530,
    SQL_TIMESTAMP => 510,
    SQL_BLOB      => 520,
    SQL_ARRAY     => 540,
    SQL_QUAD      => 550,
    SQL_TYPE_TIME => 560,
    SQL_TYPE_DATE => 570,
    SQL_INT64     => 580,
    SQL_TIMESTAMP_TZ_EX => 32748,
    SQL_TIME_TZ_EX      => 32750,
    SQL_INT128          => 32752,
    SQL_TIMESTAMP_TZ    => 32754,
    SQL_TIME_TZ         => 32756,
    SQL_DEC16           => 32760,
    SQL_DEC34           => 32762,
    SQL_BOOLEAN         => 32764,
    SQL_NULL            => 32766,

    DSQL_close => 1,
    DSQL_drop  => 2,

    isc_info_end              => 1,
    isc_info_truncated        => 2,
    isc_info_sql_stmt_type    => 21,
    isc_info_sql_records      => 23,
    isc_info_req_select_count => 13,
    isc_info_req_insert_count => 14,
    isc_info_req_update_count => 15,
    isc_info_req_delete_count => 16,
    isc_info_ods_version      => 32,

    isc_info_sql_stmt_select         => 1,
    isc_info_sql_stmt_insert         => 2,
    isc_info_sql_stmt_update         => 3,
    isc_info_sql_stmt_delete         => 4,
    isc_info_sql_stmt_ddl            => 5,
    isc_info_sql_stmt_exec_procedure => 8,
    isc_info_sql_stmt_select_for_upd => 12,

    isc_info_error               => 3,
    isc_info_sql_select          => 4,
    isc_info_sql_describe_vars   => 7,
    isc_info_sql_describe_end    => 8,
    isc_info_sql_sqlda_seq       => 9,
    isc_info_sql_field           => 16,
    isc_info_sql_relation        => 17,
    isc_info_sql_alias           => 19,
    isc_info_sql_sqlda_start     => 20,
    isc_info_sql_get_plan        => 22,
    isc_info_sql_explain_plan    => 26,
    isc_info_sql_relation_schema => 33,

    fb_cancel_raise       => 3,
    isc_nothing_to_cancel => 335544933,
    isc_unavailable       => 335544375,
    isc_wish_list         => 335544378,

    isc_dpb_version1        => 1,
    isc_dpb_num_buffers     => 5,
    isc_dpb_force_write     => 24,
    isc_dpb_dbkey_scope     => 13,
    isc_dpb_connect_timeout => 57,
    isc_dpb_no_db_triggers  => 72,
    isc_dpb_user_name     => 28,
    isc_dpb_password      => 29,
    isc_dpb_lc_ctype      => 48,
    isc_dpb_sql_role_name => 60,
    isc_dpb_sql_dialect   => 63,

    isc_segment     => 335544366,    # isc_get_segment: part of a segment
    isc_segstr_eof  => 335544367,    # isc_get_segment: the end of the BLOB

    isc_info_blob_total_length => 6,
    isc_info_sql_bind => 5,

    # slice descriptions (ARRAY columns)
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

# the functions: [ arguments, return type ]
my %FUNCS = (
    isc_attach_database         => [ [qw(opaque sint16 opaque opaque sint16 opaque)] ],
    isc_detach_database         => [ [qw(opaque opaque)] ],
    isc_start_multiple          => [ [qw(opaque opaque sint16 opaque)] ],
    isc_commit_transaction      => [ [qw(opaque opaque)] ],
    isc_rollback_transaction    => [ [qw(opaque opaque)] ],
    isc_dsql_allocate_statement => [ [qw(opaque opaque opaque)] ],
    isc_dsql_prepare            => [ [qw(opaque opaque opaque uint16 opaque uint16 opaque)] ],
    isc_dsql_describe           => [ [qw(opaque opaque uint16 opaque)] ],
    isc_dsql_describe_bind      => [ [qw(opaque opaque uint16 opaque)] ],
    isc_dsql_execute            => [ [qw(opaque opaque opaque uint16 opaque)] ],
    isc_dsql_execute2           => [ [qw(opaque opaque opaque uint16 opaque opaque)] ],
    isc_dsql_fetch              => [ [qw(opaque opaque uint16 opaque)] ],
    isc_dsql_free_statement     => [ [qw(opaque opaque uint16)] ],
    isc_dsql_sql_info           => [ [qw(opaque opaque sint16 opaque sint16 opaque)] ],
    isc_database_info           => [ [qw(opaque opaque sint16 opaque sint16 opaque)] ],
    isc_open_blob2              => [ [qw(opaque opaque opaque opaque opaque uint16 opaque)] ],
    isc_create_blob2            => [ [qw(opaque opaque opaque opaque opaque sint16 opaque)] ],
    isc_get_segment             => [ [qw(opaque opaque opaque uint16 opaque)] ],
    isc_put_segment             => [ [qw(opaque opaque uint16 opaque)] ],
    isc_close_blob              => [ [qw(opaque opaque)] ],
    isc_cancel_blob             => [ [qw(opaque opaque)] ],
    isc_blob_info               => [ [qw(opaque opaque sint16 opaque sint16 opaque)] ],
    isc_get_slice               => [ [qw(opaque opaque opaque opaque sint16 opaque sint16 opaque
                sint32 opaque opaque)] ],
    isc_put_slice               => [ [qw(opaque opaque opaque opaque sint16 opaque sint16 opaque
                sint32 opaque)] ],
    isc_wait_for_event          => [ [qw(opaque opaque uint16 opaque opaque)] ],
    isc_que_events              => [ [qw(opaque opaque opaque uint16 opaque opaque opaque)] ],
    isc_cancel_events           => [ [qw(opaque opaque opaque)] ],
    isc_commit_retaining        => [ [qw(opaque opaque)] ],
    isc_rollback_retaining      => [ [qw(opaque opaque)] ],
    isc_prepare_transaction     => [ [qw(opaque opaque)] ],
    isc_transaction_info        => [ [qw(opaque opaque sint16 opaque sint16 opaque)] ],
    isc_dsql_set_cursor_name    => [ [qw(opaque opaque opaque uint16)] ],
    isc_drop_database           => [ [qw(opaque opaque)] ],
    fb_cancel_operation         => [ [qw(opaque opaque uint16)] ],
    fb_interpret                => [ [qw(opaque uint32 opaque)], 'sint32' ],
    isc_sqlcode                 => [ [qw(opaque)], 'sint32' ],
    isc_sql_interprete          => [ [qw(sint16 opaque sint16)], 'void' ],
    fb_sqlstate                 => [ [qw(opaque opaque)], 'void' ],
    isc_get_client_version       => [ [qw(opaque)], 'void' ],
    isc_get_client_major_version => [ [], 'sint32' ],
    isc_get_client_minor_version => [ [], 'sint32' ],
    isc_service_attach           => [ [qw(opaque uint16 opaque opaque uint16 opaque)] ],
    isc_service_detach           => [ [qw(opaque opaque)] ],
    isc_service_start            => [ [qw(opaque opaque opaque uint16 opaque)] ],
    isc_service_query            =>
        [ [qw(opaque opaque opaque uint16 opaque uint16 opaque uint16 opaque)] ],
    isc_dsql_execute_immediate   => [ [qw(opaque opaque opaque uint16 opaque uint16 opaque)] ],
);

# not in every client library
my %OPTIONAL = (
    fb_dsql_set_timeout => [ [qw(opaque opaque uint32)] ],    # Firebird 4.0
    fb_ping             => [ [qw(opaque opaque)] ],           # Firebird 2.5

    # the way to the object-oriented API, Firebird 3.0 and (the others) 4.0
    fb_get_master_interface      => [ [], 'opaque' ],
    fb_get_statement_interface   => [ [qw(opaque opaque opaque)] ],
    fb_get_transaction_interface => [ [qw(opaque opaque opaque)] ],
);

# The methods of the object-oriented API: [ place in the table of functions of
# the interface (firebird/fb_c_api.h), arguments after the object, return
# type ]. A status argument is an IStatus.
our %METHODS = (
    'IMaster.getStatus'        => [ 0, [], 'opaque' ],
    'IMaster.getUtilInterface' => [ 9, [], 'opaque' ],

    'IUtil.getXpbBuilder' => [ 11, [qw(opaque uint32 opaque uint32)], 'opaque' ],

    'IXpbBuilder.dispose'         => [ 0,  [], 'void' ],
    'IXpbBuilder.insertInt'       => [ 3,  [qw(opaque uint8 sint32)], 'void' ],
    'IXpbBuilder.getBufferLength' => [ 19, ['opaque'], 'uint32' ],
    'IXpbBuilder.getBuffer'       => [ 20, ['opaque'], 'opaque' ],

    'IStatus.dispose'   => [ 0, [], 'void' ],
    'IStatus.init'      => [ 1, [], 'void' ],
    'IStatus.getState'  => [ 2, [], 'uint32' ],
    'IStatus.getErrors' => [ 7, [], 'opaque' ],

    'ITransaction.release' => [ 1, [], 'sint32' ],

    'IStatement.release'           => [ 1, [], 'sint32' ],
    'IStatement.getInputMetadata'  => [ 6, ['opaque'], 'opaque' ],
    'IStatement.getOutputMetadata' => [ 7, ['opaque'], 'opaque' ],
    'IStatement.openCursor'        =>
        [ 9, [qw(opaque opaque opaque opaque opaque uint32)], 'opaque' ],
    'IStatement.createBatch'       => [ 15, [qw(opaque opaque uint32 opaque)], 'opaque' ],

    'IMessageMetadata.release'          => [ 1,  [], 'sint32' ],
    'IMessageMetadata.getOffset'        => [ 13, [qw(opaque uint32)], 'uint32' ],
    'IMessageMetadata.getNullOffset'    => [ 14, [qw(opaque uint32)], 'uint32' ],
    'IMessageMetadata.getBuilder'       => [ 15, ['opaque'], 'opaque' ],
    'IMessageMetadata.getMessageLength' => [ 16, ['opaque'], 'uint32' ],
    'IMessageMetadata.getAlignedLength' => [ 18, ['opaque'], 'uint32' ],

    'IMetadataBuilder.release'     => [ 1,  [], 'sint32' ],
    'IMetadataBuilder.setType'     => [ 2,  [qw(opaque uint32 uint32)], 'void' ],
    'IMetadataBuilder.setSubType'  => [ 3,  [qw(opaque uint32 sint32)], 'void' ],
    'IMetadataBuilder.setLength'   => [ 4,  [qw(opaque uint32 uint32)], 'void' ],
    'IMetadataBuilder.setCharSet'  => [ 5,  [qw(opaque uint32 uint32)], 'void' ],
    'IMetadataBuilder.setScale'    => [ 6,  [qw(opaque uint32 sint32)], 'void' ],
    'IMetadataBuilder.getMetadata' => [ 11, ['opaque'], 'opaque' ],

    'IResultSet.release'         => [ 1,  [], 'sint32' ],
    'IResultSet.fetchNext'       => [ 2,  [qw(opaque opaque)], 'sint32' ],
    'IResultSet.fetchPrior'      => [ 3,  [qw(opaque opaque)], 'sint32' ],
    'IResultSet.fetchFirst'      => [ 4,  [qw(opaque opaque)], 'sint32' ],
    'IResultSet.fetchLast'       => [ 5,  [qw(opaque opaque)], 'sint32' ],
    'IResultSet.fetchAbsolute'   => [ 6,  [qw(opaque sint32 opaque)], 'sint32' ],
    'IResultSet.fetchRelative'   => [ 7,  [qw(opaque sint32 opaque)], 'sint32' ],
    'IResultSet.deprecatedClose' => [ 11, ['opaque'], 'void' ],
    'IResultSet.close'           => [ 13, ['opaque'], 'void' ],

    'IBatch.release'         => [ 1,  [], 'sint32' ],
    'IBatch.add'             => [ 2,  [qw(opaque uint32 opaque)], 'void' ],
    'IBatch.execute'         => [ 7,  [qw(opaque opaque)], 'opaque' ],
    'IBatch.deprecatedClose' => [ 12, ['opaque'], 'void' ],
    'IBatch.close'           => [ 13, ['opaque'], 'void' ],

    'IBatchCompletionState.dispose'   => [ 0, [], 'void' ],
    'IBatchCompletionState.getState'  => [ 2, [qw(opaque uint32)], 'sint32' ],
    'IBatchCompletionState.getStatus' => [ 4, [qw(opaque opaque uint32)], 'void' ],
);
my %METHOD;    # those called so far, by the address of their table

# where the client library is: DBD_FIREBIRDFFI_LIB, else FIREBIRD_HOME or
# FIREBIRD, else the system's places (FFI::CheckLib)
sub find_lib {
    return $ENV{DBD_FIREBIRDFFI_LIB} if $ENV{DBD_FIREBIRDFFI_LIB};

    require FFI::CheckLib;
    my @dirs;
    for my $home ( grep { defined && length } @ENV{qw(FIREBIRD_HOME FIREBIRD)} ) {
        push @dirs, grep { -d } "$home/lib", $home;
    }
    push @dirs, '/Library/Frameworks/Firebird.framework/Libraries'
        if $^O eq 'darwin';
    my ($found) = FFI::CheckLib::find_lib( lib => 'fbclient', libpath => \@dirs );
    return $found;
}

sub load {
    return 1 if $loaded;

    eval { require FFI::Platypus; FFI::Platypus->VERSION('1.00'); 1 }
        or Carp::croak("DBD::FirebirdFFI needs FFI::Platypus 1.00 or later: $@");
    require FFI::Platypus::Memory;
    require FFI::Platypus::Buffer;

    $lib = find_lib()
        or Carp::croak( 'DBD::FirebirdFFI: the Firebird client library (fbclient) was '
            . 'not found; set DBD_FIREBIRDFFI_LIB to its path' );

    $ffi = FFI::Platypus->new( api => 2, lib => [$lib] );
    no strict 'refs';
    for my $name ( sort keys %FUNCS, keys %OPTIONAL ) {
        next if $OPTIONAL{$name} && !$ffi->find_symbol($name);
        my ( $args, $ret ) = @{ $FUNCS{$name} || $OPTIONAL{$name} };
        *{"DBD::FirebirdFFI::API::$name"} =
            $ffi->function( $name => $args => ( $ret || 'ssize_t' ) )->sub_ref;
    }

    # pointers: XSQLVAR is 4 shorts, 2 pointers, 4 x (short + char[32])
    $P   = $Config::Config{ptrsize};
    $PTR = $P == 8 ? 'Q' : 'L';
    $VAR_SIZE   = _align( 8 + 2 * $P + 4 * 34, $P );
    $DA_HEAD    = _align( 20, $P );
    $STATUS_LEN = 20 * $P;
    $loaded     = 1;
    return 1;
}

sub _align { my ( $n, $a ) = @_; return int( ( $n + $a - 1 ) / $a ) * $a }

# "LI-V6.3.4.1812 Firebird 5.0": the version after "Firebird "
# (isc_get_client_major_version() is the InterBase-compatible 6)
sub client_version {
    return client_version_string() =~ /Firebird (\d+\.\d+)/ ? $1 : undef;
}

sub client_version_string {
    my $buf = alloc(256);
    isc_get_client_version($buf);
    ( my $v = peek( $buf, 256 ) ) =~ s/\0.*//s;
    mfree($buf);
    return $v;
}

# whether the client library can bridge to the object-oriented API
sub has_oo {
    return defined &fb_get_statement_interface && defined &fb_get_transaction_interface
        && ( client_version() || 0 ) >= 4;
}

# an object is { a pointer not used here, a pointer to its table }; the table
# { a pointer not used here, the version of the interface, the functions }
sub _table { return unpack( $PTR, peek( $_[0] + $P, $P ) ) }
sub oo_version { return unpack( $PTR, peek( _table( $_[0] ) + $P, $P ) ) }

# call a method: oo( 'IStatus.init', $object, arguments )
sub oo {
    my ( $name, $object, @args ) = @_;
    my $table = _table($object);
    my $code = $METHOD{$table}{$name} ||= do {
        my ( $place, $types, $ret ) = @{ $METHODS{$name} };
        my $address = unpack( $PTR, peek( $table + ( 2 + $place ) * $P, $P ) );
        $ffi->function( $address => [ 'opaque', @$types ] => $ret )->sub_ref;
    };
    return $code->( $object, @args );
}

# memory outside Perl, for what the client library keeps a pointer to
sub alloc { return FFI::Platypus::Memory::calloc( $_[0], 1 ) }
sub mfree { FFI::Platypus::Memory::free( $_[0] ) if $_[0] }
sub peek  { return FFI::Platypus::Buffer::buffer_to_scalar( $_[0], $_[1] ) }

sub poke {
    my ( $ptr, $bytes ) = @_;
    my ( $src, $size ) = FFI::Platypus::Buffer::scalar_to_buffer($bytes);
    FFI::Platypus::Memory::memcpy( $ptr, $src, $size ) if $size;
    return;
}

# the address of a Perl string's buffer (valid while it is not changed)
sub addr { my ($p) = FFI::Platypus::Buffer::scalar_to_buffer( $_[0] ); return $p }

# a status vector: [ message, sqlcode, sqlstate ] of the error in it
sub status_error {
    my ($status) = @_;

    my $msg = '';
    my $pv  = alloc($P);
    my $buf = alloc(1024);
    poke( $pv, pack( $PTR, $status ) );
    my @lines;

    # as the XS driver: the message of the SQLCODE first
    my $code = isc_sqlcode($status);
    if ($code) {
        isc_sql_interprete( $code, $buf, 1024 );
        ( my $line = peek( $buf, 1024 ) ) =~ s/\0.*//s;
        push @lines, $line;
    }
    while ( fb_interpret( $buf, 1024, $pv ) > 0 ) {
        my $line = peek( $buf, 1024 );
        $line =~ s/\0.*//s;
        push @lines, $line;
    }
    mfree($pv);
    poke( $buf, "\0" x 8 );
    fb_sqlstate( $buf, $status );
    ( my $state = peek( $buf, 6 ) ) =~ s/\0.*//s;
    mfree($buf);

    $msg = join "\n-", @lines;
    return ( $msg, $code, $state || 'HY000' );
}

# little-endian integers (1 to 8 bytes, signed) of the info calls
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
        return \@items if $item == isc_info_end();
        return if $item == isc_info_truncated() || $pos + 3 > length $buf;
        my $len = unpack( 'S<', substr( $buf, $pos + 1, 2 ) );
        push @items, [ $item, substr( $buf, $pos + 3, $len ) ];
        $pos += 3 + $len;
    }
    return;
}

# call an info function (a code reference that gets the size and the address
# of the buffer and returns the status) with a growing buffer: the items, or
# nothing on an error, which is then in the status vector
sub info_call {
    my ( $size, $call ) = @_;
    while (1) {
        my $buf = "\0" x $size;
        $call->( $size, addr($buf) ) and return;
        my $items = info_items($buf);
        return $items if $items;
        return [] if $size >= 32767;
        $size = $size * 4 > 32767 ? 32767 : $size * 4;
    }
}

# ----------------------------------------------------------------------

package DBD::FirebirdFFI::dr;

use strict;
use warnings;

our $imp_data_size = 0;

use DBD::Firebird::Common ();

# connection options of the DSN or connect(): [ DPB item, is a number ]
my %DPB_OPTIONS = (
    ib_session_time_zone    => [ 91,  0 ],
    ib_set_bind             => [ 93,  0 ],
    ib_decfloat_round       => [ 94,  0 ],
    ib_decfloat_traps       => [ 95,  0 ],
    ib_parallel_workers     => [ 100, 1 ],
    ib_config               => [ 87,  0 ],
    ib_max_inline_blob_size => [ 104, 1 ],
    ib_search_path          => [ 105, 0 ],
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

    $user = $ENV{ISC_USER}     unless defined $user && length $user;
    $pass = $ENV{ISC_PASSWORD} unless defined $pass && length $pass;
    my $option  = sub { defined $p->{ $_[0] } ? $p->{ $_[0] } : $attr->{ $_[0] } };
    my $charset = $option->('ib_charset');
    my $dialect = $option->('ib_dialect') || 3;

    my $dpb = chr( DBD::FirebirdFFI::API::isc_dpb_version1() );
    my $add = sub {
        my ( $item, $value ) = @_;
        return unless defined $value && length $value;
        utf8::encode($value) if utf8::is_utf8($value);
        $dpb .= chr($item) . chr( length $value ) . $value;
    };
    my $int = sub { $dpb .= chr( $_[0] ) . chr(4) . pack( 'l<', $_[1] ) };
    $add->( DBD::FirebirdFFI::API::isc_dpb_user_name(),     $user );
    $add->( DBD::FirebirdFFI::API::isc_dpb_password(),      $pass );
    $add->( DBD::FirebirdFFI::API::isc_dpb_lc_ctype(),      $charset );
    $add->( DBD::FirebirdFFI::API::isc_dpb_sql_role_name(), $option->('ib_role') );
    $int->( DBD::FirebirdFFI::API::isc_dpb_sql_dialect(),   $dialect );
    if ( my $cache = $option->('ib_cache') ) {
        $int->( DBD::FirebirdFFI::API::isc_dpb_num_buffers(), $cache > 10000 ? 10000 : $cache );
    }
    if ( my $scope = $option->('ib_dbkey_scope') ) {
        $int->( DBD::FirebirdFFI::API::isc_dpb_dbkey_scope(), $scope );
    }
    if ( defined $p->{timeout} ) {
        Carp::croak('Positive timeout required') unless $p->{timeout} > 0;
        $int->( DBD::FirebirdFFI::API::isc_dpb_connect_timeout(), $p->{timeout} );
    }
    my $triggers = $option->('ib_db_triggers');
    $dpb .= chr( DBD::FirebirdFFI::API::isc_dpb_no_db_triggers() ) . chr(1) . chr(1)
        if defined $triggers && !$triggers;
    for my $name ( sort keys %DPB_OPTIONS ) {
        defined( my $value = $option->($name) ) or next;
        my ( $item, $is_int ) = @{ $DPB_OPTIONS{$name} };
        if ($is_int) { $int->( $item, $value ); next }
        ( my $fb = $name ) =~ s/^ib_/fb_/;
        Carp::croak( sprintf '%s: value too long (%d bytes, at most 255)', $fb, length $value )
            if length $value > 255;
        $add->( $item, $value );
    }

    my $status = DBD::FirebirdFFI::API::alloc($DBD::FirebirdFFI::API::STATUS_LEN);
    my $dbp    = DBD::FirebirdFFI::API::alloc(4);
    my $trp    = DBD::FirebirdFFI::API::alloc(4);
    my $dbname = $db;
    utf8::encode($dbname) if utf8::is_utf8($dbname);

    if ( DBD::FirebirdFFI::API::isc_attach_database( $status, length $dbname, DBD::FirebirdFFI::API::addr($dbname), $dbp,
            length $dpb, DBD::FirebirdFFI::API::addr($dpb) ) )
    {
        my ( $msg, $code, $state ) = DBD::FirebirdFFI::API::status_error($status);
        DBD::FirebirdFFI::API::mfree($_) for $status, $dbp, $trp;
        return $drh->set_err( $code, $msg, $state );
    }

    my ($name) = $dsn =~ /(db=[^;]+)/;
    $name ||= "db=$db";
    my ( $outer, $dbh ) = DBI::_new_dbh( $drh, { Name => $name } );
    $dbh->{fbffi_status}  = $status;
    $dbh->{fbffi_db}      = $dbp;
    $dbh->{fbffi_tr}      = $trp;
    $dbh->{fbffi_dialect} = $dialect;
    $dbh->{fbffi_sths}    = {};
    $dbh->{ib_charset}    = $charset;
    $dbh->{fbffi_ddl}     = 0;
    $dbh->{fbffi_tpb}     = '';

    # for the streaming BLOBs: the number of the transaction, the BLOBs open
    # in it, and the transaction that a BLOB started under AutoCommit
    $dbh->{fbffi_tr_serial} = $dbh->{fbffi_open_blobs} = $dbh->{fbffi_blob_tr} = 0;

    $dbh->{ib_enable_utf8}     = 0;
    $dbh->{ib_bignum}          = 0;
    $dbh->{ib_softcommit}      = 0;
    $dbh->{ib_dbi_metadata}    = 0;
    $dbh->{ib_auto_returning}  = 0;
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

package DBD::FirebirdFFI::db;

use strict;
use warnings;
use Scalar::Util ();

# the catalog methods, get_info, type_info_all and last_insert_id of
# DBD::Firebird
use DBD::Firebird::Common ();
BEGIN { DBD::Firebird::Common->install_db(__PACKAGE__) }

our $imp_data_size = 0;

# an error in the handle's status vector
sub _error {
    my ( $h, $status ) = @_;
    my ( $msg, $code, $state ) = DBD::FirebirdFFI::API::status_error($status);
    $h->set_err( $code, $msg, $state );
    return;
}

sub _tr_active {
    my ($dbh) = @_;
    return unpack( 'L', DBD::FirebirdFFI::API::peek( $dbh->{fbffi_tr}, 4 ) ) != 0;
}

sub _start_tx {
    my ( $dbh, $h ) = @_;
    return 1 if _tr_active($dbh);

    # a TEB: { db handle pointer, int tpb length, tpb pointer }
    my $len = length $dbh->{fbffi_tpb};    # from fb_set_tx_param
    my $teb = pack( $DBD::FirebirdFFI::API::PTR, $dbh->{fbffi_db} )
        . pack( 'l', $len ) . ( "\0" x ( $DBD::FirebirdFFI::API::P - 4 ) )
        . pack( $DBD::FirebirdFFI::API::PTR,
            $len ? DBD::FirebirdFFI::API::addr( $dbh->{fbffi_tpb} ) : 0 );
    DBD::FirebirdFFI::API::isc_start_multiple( $dbh->{fbffi_status}, $dbh->{fbffi_tr}, 1, DBD::FirebirdFFI::API::addr($teb) )
        and return _error( $h || $dbh, $dbh->{fbffi_status} );
    $dbh->{fbffi_tr_serial}++;
    $dbh->{fbffi_open_blobs} = 0;
    return 1;
}

# the transaction ends: the open cursors with it, and after DDL also the
# prepared statements, which would keep their tables in use. fb_softcommit
# keeps the transaction (unless $hard).
sub _end_tx {
    my ( $dbh, $h, $commit, $hard ) = @_;
    my $st  = $dbh->{fbffi_status};
    my $tr  = $dbh->{fbffi_tr};
    my $ddl = $dbh->{fbffi_ddl};
    $dbh->{fbffi_ddl} = 0;
    return 1 unless _tr_active($dbh);

    if ( $dbh->{ib_softcommit} && !$ddl && !$hard ) {
        my $rc = $commit
            ? DBD::FirebirdFFI::API::isc_commit_retaining( $st, $tr )
            : DBD::FirebirdFFI::API::isc_rollback_retaining( $st, $tr );
        return $rc ? _error( $h || $dbh, $st ) : 1;
    }

    for my $sth ( grep { defined } values %{ $dbh->{fbffi_sths} } ) {
        if ($ddl) {
            DBD::FirebirdFFI::st::_drop($sth);
            $sth->STORE( Active => 0 );
        }
        elsif ( $sth->{fbffi_open} ) {
            $sth->STORE( Active => 0 );
            DBD::FirebirdFFI::st::_close_cursor( $sth, $dbh );
        }
    }
    my $rc = $commit
        ? DBD::FirebirdFFI::API::isc_commit_transaction( $st, $tr )
        : DBD::FirebirdFFI::API::isc_rollback_transaction( $st, $tr );
    return $rc ? _error( $h || $dbh, $st ) : 1;
}

# under AutoCommit: commit once no cursor is open (after DDL: at once)
sub _auto_commit {
    my ( $dbh, $h ) = @_;
    return 1 unless $dbh->FETCH('AutoCommit');
    return 1 if $dbh->{fbffi_hold};    # a query of the driver within a statement
    if ( !$dbh->{fbffi_ddl} && !$dbh->{ib_softcommit} ) {
        for my $sth ( values %{ $dbh->{fbffi_sths} } ) {
            return 1 if $sth && $sth->{fbffi_open};
        }
    }
    return _end_tx( $dbh, $h, 1 );
}

sub commit {
    my ($dbh) = @_;
    if ( $dbh->FETCH('AutoCommit') ) {
        warn "commit ineffective with AutoCommit enabled" if $dbh->FETCH('Warn');
        return 1;
    }
    return _end_tx( $dbh, $dbh, 1 );
}

sub rollback {
    my ($dbh) = @_;
    if ( $dbh->FETCH('AutoCommit') ) {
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

    # a RETURNING: execute gives the number of rows changed; its row or
    # cursor is dropped, which also commits under AutoCommit
    $sth->finish if $sth->FETCH('Active');
    return $rv;
}

sub prepare {
    my ( $dbh, $statement, $attr ) = @_;
    return $dbh->set_err( -1, 'Database disconnected', 'HY000' ) unless $dbh->{fbffi_db};
    $attr = DBD::Firebird::Common::_ib_names( ref $attr eq 'HASH' ? $attr : {} );
    return $dbh->set_err( 2, 'fb_scrollable needs a Firebird 4.0 or later client library', 'HY000' )
        if $attr->{ib_scrollable} && !DBD::FirebirdFFI::API::has_oo();

    my $sql = $statement;
    my $auto;
    if ( $dbh->{ib_auto_returning} && $statement =~ /^\s*INSERT\b/i ) {
        my $with = _auto_returning_sql( $dbh, $statement );
        ( $sql, $auto ) = ( $with, 1 ) if defined $with;
    }

    my ( $outer, $sth ) = DBI::_new_sth( $dbh, { Statement => $statement } );
    $sth->{fbffi_dbh} = $dbh;
    Scalar::Util::weaken( $sth->{fbffi_dbh} );
    for my $name (qw(ib_dateformat ib_timeformat ib_timestampformat)) {
        $sth->{$name} = $dbh->{$name};
        for my $value ( $attr->{ib_time_all}, $attr->{$name} ) {
            $sth->{$name} = $value if _is_format($value);
        }
    }
    $sth->{ib_timeout} =
        exists $attr->{ib_timeout} ? _timeout( $attr->{ib_timeout} ) : $dbh->{ib_timeout};
    $sth->{ib_scrollable}  = $attr->{ib_scrollable}  ? 1 : 0;
    $sth->{ib_blob_stream} = $attr->{ib_blob_stream} ? 1 : 0;
    $sth->{fbffi_auto} = $auto;
    for my $k ( grep { !/^ib_/ } keys %$attr ) {    # ChopBlanks ...
        $sth->STORE( $k, $attr->{$k} );
    }

    DBD::FirebirdFFI::st::_prepare( $sth, $dbh, $sql ) or return;
    $dbh->{fbffi_sths}{ Scalar::Util::refaddr($sth) } = $sth;
    Scalar::Util::weaken( $dbh->{fbffi_sths}{ Scalar::Util::refaddr($sth) } );
    return $outer;
}

# a date or time format, as the XS driver takes it
sub _is_format { return defined $_[0] && length $_[0] >= 2 && length $_[0] <= 30 }

# fb_timeout in milliseconds
sub _timeout {
    my $ms = int( $_[0] || 0 );
    Carp::croak('fb_timeout: the timeout must not be negative') if $ms < 0;
    Carp::croak('fb_timeout needs a Firebird 4.0 or later client library')
        if $ms > 0 && !defined &DBD::FirebirdFFI::API::fb_dsql_set_timeout;
    return $ms;
}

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
    if ( !$dbh->{fbffi_ods} ) {
        my $info = fb_database_info( $dbh, 'ods_version' );
        $dbh->{fbffi_ods} = $info && $info->{ods_version} || 0;
    }
    return $dbh->{fbffi_ods};
}

# ---- the private methods of the XS driver: $dbh->func(..., 'fb_...') ----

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
    int     => \&DBD::FirebirdFFI::API::vax_int,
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
        return DBD::FirebirdFFI::st::_datetime( 'timestamp', '%c', unpack 'l< L<', $_[0] );
    },
    utc => sub {
        return undef if length $_[0] < 8;
        return DBD::FirebirdFFI::st::_datetime( 'timestamp', 'ISO', unpack( 'l< L<', $_[0] ), 0 );
    },
    conn_flags => sub {
        my $f = DBD::FirebirdFFI::API::vax_int( $_[0] );
        return { compressed => $f & 1 ? 1 : 0, encrypted => $f & 2 ? 1 : 0 };
    },
    crypt_state => sub {
        my $f = DBD::FirebirdFFI::API::vax_int( $_[0] );
        return { encrypted => $f & 1 ? 1 : 0, process => $f & 2 ? 1 : 0 };
    },
    replica => sub {
        my $m = DBD::FirebirdFFI::API::vax_int( $_[0] );
        return $m == 1 ? 'read_only' : $m == 2 ? 'read_write' : 'none';
    },
);

sub fb_database_info {
    my ( $dbh, @names ) = @_;
    @names = @{ $names[0] } if @names == 1 && ref $names[0] eq 'ARRAY';

    my $request = join '', ( map { chr $DB_INFO{$_}[0] } grep { $DB_INFO{$_} } @names ),
        chr DBD::FirebirdFFI::API::isc_info_end();
    my $items = DBD::FirebirdFFI::API::info_call( 2048, sub {
        my ( $size, $buf ) = @_;
        return DBD::FirebirdFFI::API::isc_database_info( $dbh->{fbffi_status},
            $dbh->{fbffi_db}, length $request, DBD::FirebirdFFI::API::addr($request),
            $size, $buf );
    } ) or return _error( $dbh, $dbh->{fbffi_status} );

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

    my $request = pack 'C*', 4 .. 12, DBD::FirebirdFFI::API::isc_info_end();
    my $items = DBD::FirebirdFFI::API::info_call( 512, sub {
        my ( $size, $buf ) = @_;
        return DBD::FirebirdFFI::API::isc_transaction_info( $dbh->{fbffi_status},
            $dbh->{fbffi_tr}, length $request, DBD::FirebirdFFI::API::addr($request),
            $size, $buf );
    } ) or return _error( $dbh, $dbh->{fbffi_status} );

    my %info;
    for (@$items) {
        my ( $item, $bytes ) = @$_;
        if ( my $name = $TX_INFO{$item} ) {
            $info{$name} = DBD::FirebirdFFI::API::vax_int($bytes);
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
    $dbh->{fbffi_tpb} = $tpb;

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

# the first phase of a two-phase commit: commit or rollback ends it
sub fb_prepare_transaction {
    my ($dbh) = @_;
    my $why = $dbh->FETCH('AutoCommit') ? 'AutoCommit is on'
        : !_tr_active($dbh) ? 'no transaction is active' : undef;
    if ($why) {
        $dbh->set_err( 2, "fb_prepare_transaction: $why", 'HY000' );
        return 0;
    }
    return 1 unless DBD::FirebirdFFI::API::isc_prepare_transaction( $dbh->{fbffi_status},
        $dbh->{fbffi_tr} );
    _error( $dbh, $dbh->{fbffi_status} );
    return 0;
}

# cancel what runs on the connection, from a signal handler: with a status
# vector of its own, the other one is in use by the running call
sub _cancel {
    my ( $dbh, $h ) = @_;
    return 0 unless $dbh && $dbh->{fbffi_db};
    my $status = DBD::FirebirdFFI::API::alloc($DBD::FirebirdFFI::API::STATUS_LEN);
    my $rc = DBD::FirebirdFFI::API::fb_cancel_operation( $status, $dbh->{fbffi_db},
        DBD::FirebirdFFI::API::fb_cancel_raise() );
    # nothing running: not an error, but nothing was cancelled either
    _error( $h, $status )
        if $rc && $rc != DBD::FirebirdFFI::API::isc_nothing_to_cancel();
    DBD::FirebirdFFI::API::mfree($status);
    return $rc ? 0 : 1;
}

sub fb_cancel { return _cancel( $_[0], $_[0] ) }

sub fb_drop_database {
    my ($dbh) = @_;
    return 0 unless $dbh->{fbffi_db};
    $_->_disconnected for grep { defined } values %{ $dbh->{fbffi_events} || {} };
    $dbh->STORE( Active => 0 );
    _end_tx( $dbh, $dbh, 0, 1 ) or return 0;
    for my $sth ( grep { defined } values %{ $dbh->{fbffi_sths} } ) {
        DBD::FirebirdFFI::st::_drop($sth);
    }
    if ( DBD::FirebirdFFI::API::isc_drop_database( $dbh->{fbffi_status}, $dbh->{fbffi_db} ) ) {
        _error( $dbh, $dbh->{fbffi_status} );
        return 0;
    }
    DBD::FirebirdFFI::API::mfree( delete $dbh->{$_} ) for qw(fbffi_db fbffi_tr fbffi_status);
    return 1;
}

# a new BLOB, to write piece by piece and bind as a value
sub fb_blob_create { return DBD::FirebirdFFI::Blob->_create( $_[0] ) }

# events: wait for them, or have a callback called
sub fb_init_event {
    my ( $dbh, @names ) = @_;
    return $dbh->set_err( 2, 'The database handle is not connected', 'HY000' )
        unless $dbh->{fbffi_db};
    return DBD::FirebirdFFI::Event->_new( $dbh, @names );
}

# an event handle of this connection
sub _event {
    my ( $dbh, $event ) = @_;
    Carp::croak('Not a DBD::FirebirdFFI::Event object')
        unless Scalar::Util::blessed($event) && $event->isa('DBD::FirebirdFFI::Event');
    return $event if $dbh->{fbffi_db} && $event->{dbh} && $event->_mine
        && Scalar::Util::refaddr( $event->{dbh} ) == Scalar::Util::refaddr($dbh);
    return $dbh->set_err( 2, 'The event handle belongs to another or a closed connection', 'HY000' );
}

sub fb_wait_event {
    my ( $dbh, $event ) = @_;
    _event( $dbh, $event ) or return;
    return $event->_wait || _error( $dbh, $event->{status} );
}

sub fb_register_callback {
    my ( $dbh, $event, $code ) = @_;
    _event( $dbh, $event ) or return;
    return $event->_register( $dbh, $code );
}

sub fb_cancel_callback {
    my ( $dbh, $event ) = @_;
    _event( $dbh, $event ) or return;
    return $event->_cancel($dbh);
}

# the old names
*ib_init_event        = \&fb_init_event;
*ib_wait_event        = \&fb_wait_event;
*ib_register_callback = \&fb_register_callback;
*ib_cancel_callback   = \&fb_cancel_callback;
*ib_blob_create   = \&fb_blob_create;
*ib_database_info = \&fb_database_info;
*ib_tx_info       = \&fb_tx_info;
*ib_set_tx_param  = \&fb_set_tx_param;
*set_tx_param     = \&fb_set_tx_param;
*ib_drop_database = \&fb_drop_database;

sub ping {
    my ($dbh) = @_;
    return 0 unless $dbh->FETCH('Active');

    # writing to a connection that the server closed is an error, not a
    # signal that ends the program (macOS)
    local $SIG{PIPE} = 'IGNORE';
    if ( defined &DBD::FirebirdFFI::API::fb_ping ) {
        my $rc = DBD::FirebirdFFI::API::fb_ping( $dbh->{fbffi_status}, $dbh->{fbffi_db} );
        return 1 unless $rc;

        # a server without it: ask for database info instead
        return 0 unless $rc == DBD::FirebirdFFI::API::isc_unavailable()
            || $rc == DBD::FirebirdFFI::API::isc_wish_list();
    }
    my $item = chr( DBD::FirebirdFFI::API::isc_info_ods_version() );
    my $buf  = "\0" x 32;
    return DBD::FirebirdFFI::API::isc_database_info( $dbh->{fbffi_status}, $dbh->{fbffi_db},
        1, DBD::FirebirdFFI::API::addr($item), 32, DBD::FirebirdFFI::API::addr($buf) ) ? 0 : 1;
}

sub disconnect {
    my ($dbh) = @_;
    return 1 unless $dbh->{fbffi_db};
    local $SIG{PIPE} = 'IGNORE';    # as in ping
    $_->_disconnected for grep { defined } values %{ $dbh->{fbffi_events} || {} };
    $dbh->STORE( Active => 0 );
    _end_tx( $dbh, $dbh, 0, 1 );    # as the XS driver: roll back
    for my $sth ( values %{ $dbh->{fbffi_sths} } ) {
        DBD::FirebirdFFI::st::_drop($sth) if $sth;
    }
    DBD::FirebirdFFI::API::oo( 'IStatus.dispose', delete $dbh->{fbffi_oo_status} )
        if $dbh->{fbffi_oo_status};
    my $rc = DBD::FirebirdFFI::API::isc_detach_database( $dbh->{fbffi_status}, $dbh->{fbffi_db} );
    my $ok = $rc ? _error( $dbh, $dbh->{fbffi_status} ) : 1;
    DBD::FirebirdFFI::API::mfree( delete $dbh->{$_} ) for qw(fbffi_db fbffi_tr fbffi_status);
    return $ok;
}

sub STORE {
    my ( $dbh, $attr, $value ) = @_;
    if ( $attr eq 'AutoCommit' ) {
        my $on = $value ? 1 : 0;
        if ( $on && !$dbh->{AutoCommit} && $dbh->{fbffi_db} ) {
            _end_tx( $dbh, $dbh, 1 ) or return;
        }
        $dbh->{AutoCommit} = $on;
        return 1;
    }
    if ( my $key = _attr_key($attr) ) {
        if ( $key eq 'ib_enable_utf8' ) {    # only with the UTF8 charset
            my $cs = $dbh->{ib_charset};
            Carp::croak( 'fb_enable_utf8 requires fb_charset=UTF8 in DSN (you gave '
                    . ( defined $cs ? $cs : '<nothing>' ) . ')' )
                if $value && !( defined $cs && uc $cs eq 'UTF8' );
            $value = $value ? 1 : 0;
        }
        elsif ( $key eq 'ib_softcommit' ) {
            my $was = $dbh->{$key};
            $dbh->{$key} = $value ? 1 : 0;
            return $was && !$value ? _end_tx( $dbh, $dbh, 1 ) : 1;
        }
        elsif ( $key =~ /^ib_(?:bignum|dbi_metadata|auto_returning)$/ ) {
            require Math::BigFloat if $value && $key eq 'ib_bignum';
            $value = $value ? 1 : 0;
        }
        elsif ( $key eq 'ib_timeout' ) {
            $value = _timeout($value);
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

# fb_x and ib_x are one attribute: its key in the handle
sub _attr_key { return $_[0] =~ /^(?:ib|fb)_(\w+)/ ? "ib_$1" : undef }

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
    $dbh->disconnect if $dbh->{fbffi_db};
}

# ----------------------------------------------------------------------

# A streaming BLOB, as DBD::Firebird::Blob of the XS driver. A reader comes
# from a fetch with fb_blob_stream and holds the BLOB id; it opens the BLOB on
# its first read, in the database handle's transaction (under AutoCommit it
# starts one if the fetch already committed, which ends with its last BLOB).
# A writer comes from $dbh->func('fb_blob_create') and is bound as the value
# of a BLOB parameter. A BLOB handle, and the id of a new BLOB, are only valid
# in the transaction they were made in: fbffi_tr_serial tells which one.

package DBD::FirebirdFFI::Blob;

use strict;
use warnings;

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
        serial => $dbh->{fbffi_tr_serial},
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
    return $dbh->{fbffi_db} && DBD::FirebirdFFI::db::_tr_active($dbh)
        && $self->{serial} == $dbh->{fbffi_tr_serial};
}

sub _create {
    my ( $class, $dbh ) = @_;
    return _fail( $dbh, 'The database handle is not connected' ) unless $dbh->{fbffi_db};
    DBD::FirebirdFFI::db::_start_tx( $dbh, $dbh ) or return;

    my $self = $class->_new( $dbh, writer => 1, subtype => 0, length => 0 );
    my $bh   = DBD::FirebirdFFI::API::alloc(4);
    my $id   = DBD::FirebirdFFI::API::alloc(8);
    my $rc   = DBD::FirebirdFFI::API::isc_create_blob2( $dbh->{fbffi_status}, $dbh->{fbffi_db},
        $dbh->{fbffi_tr}, $bh, $id, 0, 0 );
    $self->{id} = DBD::FirebirdFFI::API::peek( $id, 8 );
    DBD::FirebirdFFI::API::mfree($id);
    if ($rc) {
        DBD::FirebirdFFI::API::mfree($bh);
        return DBD::FirebirdFFI::db::_error( $dbh, $dbh->{fbffi_status} );
    }
    $self->{handle} = $bh;
    $self->{state}  = 'open';
    $dbh->{fbffi_open_blobs}++;
    return $self;
}

# open a reader
sub _open {
    my ( $self, $dbh ) = @_;
    return _fail( $dbh, 'The database handle is not connected' ) unless $dbh->{fbffi_db};
    if ( !DBD::FirebirdFFI::db::_tr_active($dbh) ) {
        DBD::FirebirdFFI::db::_start_tx( $dbh, $dbh ) or return;
        $dbh->{fbffi_blob_tr} = $dbh->{fbffi_tr_serial} if $dbh->FETCH('AutoCommit');
    }

    my $st = $dbh->{fbffi_status};
    my $bh = DBD::FirebirdFFI::API::alloc(4);
    if ( DBD::FirebirdFFI::API::isc_open_blob2( $st, $dbh->{fbffi_db}, $dbh->{fbffi_tr}, $bh,
            DBD::FirebirdFFI::API::addr( $self->{id} ), 0, 0 ) )
    {
        DBD::FirebirdFFI::API::mfree($bh);
        return DBD::FirebirdFFI::db::_error( $dbh, $st );
    }
    $self->{handle} = $bh;
    $self->{state}  = 'open';
    $self->{serial} = $dbh->{fbffi_tr_serial};
    $dbh->{fbffi_open_blobs}++;

    # the length, for $blob->length
    my $item  = chr( DBD::FirebirdFFI::API::isc_info_blob_total_length() );
    my $reply = DBD::FirebirdFFI::API::alloc(32);
    if ( !DBD::FirebirdFFI::API::isc_blob_info( $st, $bh, 1, DBD::FirebirdFFI::API::addr($item),
            32, $reply ) )
    {
        my $items = DBD::FirebirdFFI::API::info_items( DBD::FirebirdFFI::API::peek( $reply, 32 ) );
        for ( @{ $items || [] } ) {
            $self->{length} = DBD::FirebirdFFI::API::vax_int( $_->[1] )
                if $_->[0] == DBD::FirebirdFFI::API::isc_info_blob_total_length();
        }
    }
    DBD::FirebirdFFI::API::mfree($reply);
    return 1;
}

# close, or with $cancel drop, the BLOB handle; errors go to $h
sub _close {
    my ( $self, $dbh, $h, $cancel ) = @_;
    my $was_open = $self->{state} eq 'open';
    $self->{state} = 'closed';
    return 1 unless $was_open;

    my $bh = delete $self->{handle};
    if ( !$self->_live($dbh) ) {    # the client library has dropped the handle
        DBD::FirebirdFFI::API::mfree($bh);
        return $cancel ? 1 : _fail( $h, "The BLOB's transaction has ended" );
    }

    my $st = $dbh->{fbffi_status};
    my $rc = $cancel
        ? DBD::FirebirdFFI::API::isc_cancel_blob( $st, $bh )
        : DBD::FirebirdFFI::API::isc_close_blob( $st, $bh );
    DBD::FirebirdFFI::API::mfree($bh);
    $dbh->{fbffi_open_blobs}-- if $dbh->{fbffi_open_blobs};
    return DBD::FirebirdFFI::db::_error( $h, $st ) if $rc && !$cancel;

    # a reader started this transaction under AutoCommit: end it with the last
    # of its BLOBs, unless a statement is running in it now
    if (   !$self->{writer}
        && !$dbh->{fbffi_open_blobs}
        && $dbh->{fbffi_blob_tr} == $dbh->{fbffi_tr_serial}
        && $dbh->FETCH('AutoCommit')
        && !$dbh->FETCH('ActiveKids') )
    {
        $dbh->{fbffi_blob_tr} = 0;
        DBD::FirebirdFFI::db::_end_tx( $dbh, $h, 1 ) or return $cancel;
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
            DBD::FirebirdFFI::API::mfree( delete $self->{handle} );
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

    my $st   = $dbh->{fbffi_status};
    my $size = $want > 65535 ? 65535 : $want;
    my $seg  = DBD::FirebirdFFI::API::alloc($size);
    my $got  = DBD::FirebirdFFI::API::alloc(2);
    my $data = $self->{carry};
    $self->{carry} = '';
    my $failed;
    while ( CORE::length $data < $want ) {
        my $chunk = $want - CORE::length $data;
        $chunk = $size if $chunk > $size;
        my $rc = DBD::FirebirdFFI::API::isc_get_segment( $st, $self->{handle}, $got, $chunk, $seg );
        if ( $rc == DBD::FirebirdFFI::API::isc_segstr_eof() ) {
            $self->{eof} = 1;
            last;
        }
        if ( $rc && $rc != DBD::FirebirdFFI::API::isc_segment() ) {
            $failed = 1;
            last;
        }
        $data .= DBD::FirebirdFFI::API::peek( $seg,
            unpack( 'S', DBD::FirebirdFFI::API::peek( $got, 2 ) ) );
    }
    DBD::FirebirdFFI::API::mfree($_) for $seg, $got;
    return DBD::FirebirdFFI::db::_error( $dbh, $st ) if $failed;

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
        DBD::FirebirdFFI::API::isc_put_segment( $dbh->{fbffi_status}, $self->{handle},
            CORE::length $part, DBD::FirebirdFFI::API::addr($part) )
            and return DBD::FirebirdFFI::db::_error( $dbh, $dbh->{fbffi_status} );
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

# ----------------------------------------------------------------------

# An event handle, as DBD::Firebird::Event of the XS driver, from
# $dbh->func( @names, 'fb_init_event' ).
#
# Firebird calls the function given to isc_que_events from a thread of its
# own, where no Perl code can run. So that function is the C library's
# fflush(), for a stream with one byte waiting in it: this writes the byte to
# a pipe, which sends SIGIO, and Perl runs the handler of a signal in its own
# thread, between two operations. The handler gets the counts and calls the
# callback.

package DBD::FirebirdFFI::Event;

use strict;
use warnings;
use Config ();
use Fcntl ();

use constant MAX_EVENTS => 15;

my %ACTIVE;       # the handles with a callback queued, by address (weak)
my @RETIRED;      # channels not in use: [ time, channel ]
my $FFLUSH;       # its address
my $PREVIOUS;     # the program's own handler of SIGIO
my $INSTALLED;    # ours

# A new thread and a forked child have a copy of an event handle, which is
# not theirs to use or to free. (No CLONE_SKIP: Perl panics on the weak
# references to an object that was not cloned.)
sub CLONE { %ACTIVE = (); @RETIRED = (); $INSTALLED = undef }
sub _tid { return $INC{'threads.pm'} ? threads->tid : 0 }
sub _mine { return $_[0]{pid} == $$ && $_[0]{tid} == _tid() }

# Whether callbacks are possible. The signal must not be handled in the
# thread of Firebird, where a Perl with threads crashes: Linux can send it to
# one thread. Windows has no such signal.
sub _has_callbacks {
    return $^O eq 'linux' || ( $^O ne 'MSWin32' && $^O ne 'cygwin' && !$Config::Config{useithreads} )
        ? 1 : 0;
}

sub _new {
    my ( $class, $dbh, @names ) = @_;
    Carp::croak('Names of the events in interest are not specified') unless @names;
    Carp::croak('Max number of events exceeded.') if @names > MAX_EVENTS;

    # the event block: version 1, then each name with its count
    my $epb = chr 1;
    for (@names) {
        my $name = defined $_ ? "$_" : '';
        utf8::encode($name) if utf8::is_utf8($name);
        $name =~ s/ +\z//;
        Carp::croak('The name of an event is too long') if length $name > 255;
        $epb .= pack( 'C/a* V', $name, 0 );
    }
    my $self = bless {
        dbh    => $dbh,
        pid    => $$,
        tid    => _tid(),
        names  => [ map { defined $_ ? "$_" : '' } @names ],
        size   => length $epb,
        status => DBD::FirebirdFFI::API::alloc($DBD::FirebirdFFI::API::STATUS_LEN),
        events => DBD::FirebirdFFI::API::alloc( length $epb ),
        result => DBD::FirebirdFFI::API::alloc( length $epb ),
        id     => DBD::FirebirdFFI::API::alloc(4),
    }, $class;
    Scalar::Util::weaken( $self->{dbh} );
    DBD::FirebirdFFI::API::poke( $self->{events}, $epb );

    # the server answers the first wait at once, with the counts so far
    $self->_wait or return DBD::FirebirdFFI::db::_error( $dbh, $self->{status} );
    $dbh->{fbffi_events}{ Scalar::Util::refaddr($self) } = $self;
    Scalar::Util::weaken( $dbh->{fbffi_events}{ Scalar::Util::refaddr($self) } );
    return $self;
}

# wait for the events; returns { name => times posted since the last time }
sub _wait {
    my ($self) = @_;
    my $dbh = $self->{dbh};
    local $SIG{PIPE} = 'IGNORE';    # as in ping
    return if DBD::FirebirdFFI::API::isc_wait_for_event( $self->{status}, $dbh->{fbffi_db},
        $self->{size}, $self->{events}, $self->{result} );
    my $new = DBD::FirebirdFFI::API::peek( $self->{result}, $self->{size} );
    my @old = $self->_counts( DBD::FirebirdFFI::API::peek( $self->{events}, $self->{size} ) );
    my @now = $self->_counts($new);
    DBD::FirebirdFFI::API::poke( $self->{events}, $new );
    my %posted;
    for my $i ( 0 .. $#now ) {
        my $n = ( $now[$i] - $old[$i] ) & 0xffffffff;
        $posted{ $self->{names}[$i] } = $n if $n;
    }
    return \%posted;
}

sub _counts {
    my ( $self, $epb ) = @_;
    my @fields = unpack 'x (C/a* V)*', $epb;
    return @fields[ grep { $_ % 2 } 0 .. $#fields ];
}

# ---- callbacks

sub _libc {
    return if $FFLUSH;
    my $libc = FFI::Platypus->new( api => 2, lib => [undef] );
    no strict 'refs';
    *{'_fdopen'} = $libc->function( fdopen => [ 'int', 'string' ] => 'opaque' )->sub_ref;
    *{'_fputc'}  = $libc->function( fputc  => [ 'int', 'opaque' ] => 'int' )->sub_ref;
    *{'_fflush'} = $libc->function( fflush => ['opaque'] => 'int' )->sub_ref;
    *{'_gettid'} = $libc->function( gettid => [] => 'int' )->sub_ref
        if $^O eq 'linux' && $libc->find_symbol('gettid');
    $FFLUSH = $libc->find_symbol('fflush');
    return;
}

# a pipe that sends SIGIO, with a C stream to write to it
sub _channel {
    _libc();

    # Firebird may still call fflush() for a short time after its event was
    # cancelled: never close a stream, and use it again only later
    return ( shift @RETIRED )->[1] if @RETIRED && $RETIRED[0][0] + 10 < time;

    pipe( my $r, my $w ) or return;
    $r->blocking(0);
    my $stream = _fdopen( fileno $w, 'w' ) or return;
    return { pid => $$, read => $r, write => $w, stream => $stream };
}

sub _async {
    my ( $channel, $on ) = @_;
    my $r = $channel->{read};
    my $flags = fcntl( $r, Fcntl::F_GETFL(), 0 ) or return 0;
    $flags = $on ? $flags | Fcntl::O_ASYNC() : $flags & ~Fcntl::O_ASYNC();
    if ($on) {
        if ( $^O eq 'linux' ) {    # F_SETOWN_EX, { F_OWNER_TID, thread id }
            my $tid = defined &_gettid ? _gettid()
                : $INC{'threads.pm'} && _tid() ? return 0 : $$;
            my $owner = pack 'i i', 0, $tid;
            fcntl( $r, 15, $owner ) or return 0;
        }
        else {                     # (+ 0: fcntl takes $$ for a string)
            fcntl( $r, Fcntl::F_SETOWN(), $$ + 0 ) or return 0;
        }
    }
    return fcntl( $r, Fcntl::F_SETFL(), $flags ) ? 1 : 0;
}

# the bytes in the pipe
sub _drain {
    my ($channel) = @_;
    my $n = sysread( $channel->{read}, my $bytes, 64 );
    return $n || 0;
}

sub _on_signal {
    my $ours;
    for my $self ( grep { defined } values %ACTIVE ) {
        $ours = 1 if $self->_wake;
    }
    $PREVIOUS->(@_) if !$ours && ref $PREVIOUS eq 'CODE';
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

sub _register {
    my ( $self, $dbh, $code ) = @_;
    return $dbh->set_err( 2, 'fb_register_callback: DBD::FirebirdFFI has no event callbacks '
            . "with this Perl on $^O; use fb_wait_event", 'HY000' )
        unless _has_callbacks();
    if ( $self->{callback} ) { $self->_cancel($dbh) or return }

    _install();
    $self->_open_channel
        or return $dbh->set_err( 2, "fb_register_callback: no signal from a pipe: $!", 'HY000' );
    $self->{callback} = $code;
    return 1 if $self->_queue;
    $self->_stop;
    delete $self->{callback};
    return DBD::FirebirdFFI::db::_error( $dbh, $self->{status} );
}

sub _open_channel {
    my ($self) = @_;
    my $channel = _channel() or return 0;
    _async( $channel, 1 ) or return 0;
    $self->{channel} = $channel;
    return 1;
}

# have Firebird call fflush() at the next event
sub _queue {
    my ($self) = @_;
    my $addr = Scalar::Util::refaddr($self);
    $ACTIVE{$addr} = $self;
    Scalar::Util::weaken( $ACTIVE{$addr} );
    my $stream = $self->{channel}{stream};
    _fputc( 1, $stream );
    local $SIG{PIPE} = 'IGNORE';
    return !DBD::FirebirdFFI::API::isc_que_events( $self->{status}, $self->{dbh}{fbffi_db},
        $self->{id}, $self->{size}, $self->{events}, $FFLUSH, $stream );
}

# Cancel it. Firebird calls fflush() for that too: the signal ends first.
sub _dequeue {
    my ($self) = @_;
    return 1 unless $self->{channel};
    $self->_stop;
    my $dbh = $self->{dbh};
    return 1 unless $dbh && $dbh->{fbffi_db};
    local $SIG{PIPE} = 'IGNORE';
    return !DBD::FirebirdFFI::API::isc_cancel_events( $self->{status}, $dbh->{fbffi_db},
        $self->{id} );
}

# no more callbacks: leave nothing that sends a signal
sub _stop {
    my ($self) = @_;
    delete $ACTIVE{ Scalar::Util::refaddr($self) };
    my $channel = delete $self->{channel} or return;
    _async( $channel, 0 );
    _fflush( $channel->{stream} );
    _drain($channel);
    push @RETIRED, [ time, $channel ];
    return;
}

# the signal came: if it is for this handle call the callback
sub _wake {
    my ($self) = @_;
    my $channel = $self->{channel};
    return 0 if !$channel || !$self->{callback} || !$self->_mine || $self->{running};
    _drain($channel) or return 0;

    # The byte is still in the stream? Then it was not Firebird: a forked
    # child writes its copy of the stream when it exits. Start again, with
    # another stream.
    _fflush( $channel->{stream} );
    if ( _drain($channel) ) {
        $self->_dequeue;
        $self->_open_channel && $self->_queue or $self->_lost;
        return 1;
    }

    my $posted = $self->_wait;    # (at once: they were posted)
    if ( !$posted ) { $self->_lost; return 1 }
    if (%$posted) {
        my $callback = $self->{callback};
        my $go_on;
        {
            local $self->{running} = 1;
            local $@;
            eval { $go_on = $callback->($posted); 1 }
                or warn "DBD::FirebirdFFI: the event callback died: $@";
        }
        if ( !$go_on ) { $self->_stop; return 1 }
    }
    $self->_queue or $self->_lost;
    return 1;
}

sub _lost {
    my ($self) = @_;
    my ($msg) = DBD::FirebirdFFI::API::status_error( $self->{status} );
    $self->_stop;
    warn "DBD::FirebirdFFI: no more event callbacks: $msg\n";
    return;
}

sub _cancel {
    my ( $self, $dbh ) = @_;
    Carp::croak(q{Can't be called from inside a callback}) if $self->{running};
    Carp::croak('No callback found for this event handle. Have you called fb_register_callback?')
        unless $self->{callback};
    delete $self->{callback};
    return $self->_dequeue ? 1 : DBD::FirebirdFFI::db::_error( $dbh, $self->{status} );
}

# the connection ends
sub _disconnected {
    my ($self) = @_;
    $self->_dequeue if $self->_mine;
    delete $self->{callback};
    return;
}

sub DESTROY {
    my ($self) = @_;
    local $@;
    return unless $self->_mine;
    $self->_dequeue;
    delete $self->{dbh}{fbffi_events}{ Scalar::Util::refaddr($self) } if $self->{dbh};
    DBD::FirebirdFFI::API::mfree( delete $self->{$_} ) for qw(status events result id);
    return;
}

# no signal while Perl ends
END {
    $_->_dequeue for grep { defined && $_->_mine } values %ACTIVE;
}

# ----------------------------------------------------------------------

package DBD::FirebirdFFI::st;

use strict;
use warnings;
use overload ();
use POSIX ();

our $imp_data_size = 0;

my %STMT_IS_SELECT = map { $_ => 1 } DBD::FirebirdFFI::API::isc_info_sql_stmt_select(),
    DBD::FirebirdFFI::API::isc_info_sql_stmt_select_for_upd();

# DBI type codes, as the XS driver has them
my %DBI_TYPE = (
    DBD::FirebirdFFI::API::SQL_TEXT()            => DBI::SQL_CHAR(),
    DBD::FirebirdFFI::API::SQL_VARYING()         => DBI::SQL_VARCHAR(),
    DBD::FirebirdFFI::API::SQL_SHORT()           => DBI::SQL_SMALLINT(),
    DBD::FirebirdFFI::API::SQL_LONG()            => DBI::SQL_INTEGER(),
    DBD::FirebirdFFI::API::SQL_INT64()           => DBI::SQL_BIGINT(),
    DBD::FirebirdFFI::API::SQL_FLOAT()           => DBI::SQL_FLOAT(),
    DBD::FirebirdFFI::API::SQL_DOUBLE()          => DBI::SQL_DOUBLE(),
    DBD::FirebirdFFI::API::SQL_TIMESTAMP()       => DBI::SQL_TIMESTAMP(),
    DBD::FirebirdFFI::API::SQL_TYPE_DATE()       => DBI::SQL_DATE(),
    DBD::FirebirdFFI::API::SQL_TYPE_TIME()       => DBI::SQL_TIME(),
    DBD::FirebirdFFI::API::SQL_TIMESTAMP_TZ()    => DBI::SQL_TIMESTAMP(),
    DBD::FirebirdFFI::API::SQL_TIMESTAMP_TZ_EX() => DBI::SQL_TIMESTAMP(),
    DBD::FirebirdFFI::API::SQL_TIME_TZ()         => DBI::SQL_TYPE_TIME(),
    DBD::FirebirdFFI::API::SQL_TIME_TZ_EX()      => DBI::SQL_TYPE_TIME(),
    DBD::FirebirdFFI::API::SQL_ARRAY()           => DBI::SQL_ARRAY(),
    DBD::FirebirdFFI::API::SQL_INT128()          => DBI::SQL_DECIMAL(),
    DBD::FirebirdFFI::API::SQL_DEC16()           => DBI::SQL_DECIMAL(),
    DBD::FirebirdFFI::API::SQL_DEC34()           => DBI::SQL_DECIMAL(),
    DBD::FirebirdFFI::API::SQL_BOOLEAN()         => DBI::SQL_BOOLEAN(),
);

# with fb_dbi_metadata: [ PRECISION, TYPE if another one, SCALE ]
my %DBI_META = (
    DBD::FirebirdFFI::API::SQL_SHORT()     => [5],
    DBD::FirebirdFFI::API::SQL_LONG()      => [10],
    DBD::FirebirdFFI::API::SQL_INT64()     => [19],
    DBD::FirebirdFFI::API::SQL_INT128()    => [39],
    DBD::FirebirdFFI::API::SQL_FLOAT()     => [7],
    DBD::FirebirdFFI::API::SQL_DOUBLE()    => [15],
    DBD::FirebirdFFI::API::SQL_DEC16()     => [16],
    DBD::FirebirdFFI::API::SQL_DEC34()     => [34],
    DBD::FirebirdFFI::API::SQL_BOOLEAN()   => [1],
    DBD::FirebirdFFI::API::SQL_TYPE_DATE() => [ 10, DBI::SQL_TYPE_DATE() ],
    DBD::FirebirdFFI::API::SQL_TYPE_TIME() => [ 13, DBI::SQL_TYPE_TIME(), 4 ],
    DBD::FirebirdFFI::API::SQL_TIMESTAMP() => [ 24, DBI::SQL_TYPE_TIMESTAMP(), 4 ],
    DBD::FirebirdFFI::API::SQL_TIME_TZ()    => [ 21, DBI::SQL_TYPE_TIME_WITH_TIMEZONE(), 4 ],
    DBD::FirebirdFFI::API::SQL_TIME_TZ_EX() => [ 21, DBI::SQL_TYPE_TIME_WITH_TIMEZONE(), 4 ],
    DBD::FirebirdFFI::API::SQL_TIMESTAMP_TZ()    => [ 32, DBI::SQL_TYPE_TIMESTAMP_WITH_TIMEZONE(), 4 ],
    DBD::FirebirdFFI::API::SQL_TIMESTAMP_TZ_EX() => [ 32, DBI::SQL_TYPE_TIMESTAMP_WITH_TIMEZONE(), 4 ],
);

# the integer types: the precision of a NUMERIC stored in one
my %NUMERIC_PRECISION = (
    DBD::FirebirdFFI::API::SQL_SHORT() => 4,
    DBD::FirebirdFFI::API::SQL_LONG()  => 9,
    DBD::FirebirdFFI::API::SQL_INT64() => 18,
    DBD::FirebirdFFI::API::SQL_INT128() => 38,
);

# the types read as text, which the server formats: the text length
my %AS_TEXT = (
    DBD::FirebirdFFI::API::SQL_INT128()          => 48,
    DBD::FirebirdFFI::API::SQL_DEC16()           => 32,
    DBD::FirebirdFFI::API::SQL_DEC34()           => 48,
);

# bytes per character of the multi-byte character sets (RDB$CHARACTER_SETS)
my %BYTES_PER_CHAR = ( 3 => 3, 4 => 4, 5 => 2, 6 => 2, 44 => 2, 56 => 2, 57 => 2,
    67 => 2, 68 => 2, 69 => 4 );

# the time zone types: [ kind, with the offset in minutes ]
my %TIME_ZONE = (
    DBD::FirebirdFFI::API::SQL_TIMESTAMP_TZ()    => [ 'timestamp', 0 ],
    DBD::FirebirdFFI::API::SQL_TIMESTAMP_TZ_EX() => [ 'timestamp', 1 ],
    DBD::FirebirdFFI::API::SQL_TIME_TZ()         => [ 'time', 0 ],
    DBD::FirebirdFFI::API::SQL_TIME_TZ_EX()      => [ 'time', 1 ],
);

# the count that is the number of rows of a statement
my %COUNT_ITEM = (
    DBD::FirebirdFFI::API::isc_info_sql_stmt_insert() => DBD::FirebirdFFI::API::isc_info_req_insert_count(),
    DBD::FirebirdFFI::API::isc_info_sql_stmt_update() => DBD::FirebirdFFI::API::isc_info_req_update_count(),
    DBD::FirebirdFFI::API::isc_info_sql_stmt_delete() => DBD::FirebirdFFI::API::isc_info_req_delete_count(),
);

my $GONE = 'statement handle is no longer valid: prepared statements are dropped when a '
    . 'transaction that ran DDL ends; prepare it again';

sub _dbh { return $_[0]->{fbffi_dbh} }

sub _error { my ( $sth, $status ) = @_; return DBD::FirebirdFFI::db::_error( $sth, $status ) }

# execute failed: end the transaction under AutoCommit, keep the error
sub _failed {
    my ( $sth, $dbh, $status ) = @_;
    my ( $msg, $code, $state ) =
        DBD::FirebirdFFI::API::status_error( $status || $dbh->{fbffi_status} );
    DBD::FirebirdFFI::db::_auto_commit( $dbh, $sth );
    $sth->set_err( $code, $msg, $state );
    return;
}

# an XSQLDA for n variables
sub _new_sqlda {
    my ($n) = @_;
    $n = 1 if $n < 1;
    my $len = $DBD::FirebirdFFI::API::DA_HEAD + $n * $DBD::FirebirdFFI::API::VAR_SIZE;
    my $da  = DBD::FirebirdFFI::API::alloc($len);
    DBD::FirebirdFFI::API::poke( $da, pack( 's', 1 ) );                     # SQLDA_VERSION1
    DBD::FirebirdFFI::API::poke( $da + 12, pack( 'l s', $len, $n ) );       # sqldabc, sqln
    return $da;
}

sub _sqld { return unpack( 's', DBD::FirebirdFFI::API::peek( $_[0] + 18, 2 ) ) }

# the description of variable i: type, scale, subtype, length, names
sub _describe_var {
    my ( $da, $i ) = @_;
    my $var = $da + $DBD::FirebirdFFI::API::DA_HEAD + $i * $DBD::FirebirdFFI::API::VAR_SIZE;
    my ( $type, $scale, $sub, $len ) = unpack( 's4', DBD::FirebirdFFI::API::peek( $var, 8 ) );
    my $names = DBD::FirebirdFFI::API::peek( $var + 8 + 2 * $DBD::FirebirdFFI::API::P, 4 * 34 );
    my ( $nl, $name, $rl, $rel, $ol, $own, $al, $alias ) = unpack( '(s a32)4', $names );
    return {
        var      => $var,
        type     => $type & ~1,
        nullable => $type & 1,
        scale    => $scale,
        subtype  => $sub,
        len      => $len,
        name     => substr( $name, 0, $nl ),
        relname  => substr( $rel, 0, $rl ),
        alias    => substr( $alias, 0, $al ),
    };
}

sub _set_var {
    my ( $v, $type, $sub, $len, $data, $ind ) = @_;
    DBD::FirebirdFFI::API::poke( $v->{var}, pack( 's s s s', $type, $v->{scale}, $sub, $len ) );
    DBD::FirebirdFFI::API::poke( $v->{var} + 8, pack( $DBD::FirebirdFFI::API::PTR x 2, $data, $ind ) );
}

sub _info {
    my ( $sth, $dbh, $items, $size ) = @_;
    my $buf = "\0" x $size;
    DBD::FirebirdFFI::API::isc_dsql_sql_info( $dbh->{fbffi_status}, $sth->{fbffi_stmt}, length $items,
        DBD::FirebirdFFI::API::addr($items), $size, DBD::FirebirdFFI::API::addr($buf) )
        and return _error( $sth, $dbh->{fbffi_status} );
    return $buf;
}

# parse an info buffer into { item => value }; isc_info_sql_records has
# sub-items, added up by kind
sub _parse_info {
    my ($buf) = @_;
    my %r;
    my $pos = 0;
    while ( $pos < length $buf ) {
        my $item = ord substr( $buf, $pos, 1 );
        last if $item == DBD::FirebirdFFI::API::isc_info_end() || $item == DBD::FirebirdFFI::API::isc_info_truncated();
        my $len = unpack( 's<', substr( $buf, $pos + 1, 2 ) );
        my $val = substr( $buf, $pos + 3, $len );
        if ( $item == DBD::FirebirdFFI::API::isc_info_sql_records() ) {
            my $p = 0;
            while ( $p < length $val ) {
                my $sub = ord substr( $val, $p, 1 );
                last if $sub == DBD::FirebirdFFI::API::isc_info_end();
                my $l = unpack( 's<', substr( $val, $p + 1, 2 ) );
                $r{"records_$sub"} = DBD::FirebirdFFI::API::vax_int( substr( $val, $p + 3, $l ) );
                $p += 3 + $l;
            }
        }
        else {
            $r{$item} = DBD::FirebirdFFI::API::vax_int($val);
        }
        $pos += 3 + $len;
    }
    return \%r;
}

sub _prepare {
    my ( $sth, $dbh, $statement ) = @_;

    DBD::FirebirdFFI::db::_start_tx( $dbh, $sth ) or return;

    my $st   = $dbh->{fbffi_status};
    my $stmt = DBD::FirebirdFFI::API::alloc(4);
    $sth->{fbffi_stmt} = $stmt;
    DBD::FirebirdFFI::API::isc_dsql_allocate_statement( $st, $dbh->{fbffi_db}, $stmt )
        and return _error( $sth, $st );

    # (length 0: up to the NUL, so longer than 64 KB as well)
    my $sql = "$statement\0";
    utf8::encode($sql) if utf8::is_utf8($sql);
    my $out = _new_sqlda(1);
    $sth->{fbffi_out} = $out;
    DBD::FirebirdFFI::API::isc_dsql_prepare( $st, $dbh->{fbffi_tr}, $stmt, 0, DBD::FirebirdFFI::API::addr($sql),
        $dbh->{fbffi_dialect}, $out )
        and return _error( $sth, $st );

    my $info = _info( $sth, $dbh, chr( DBD::FirebirdFFI::API::isc_info_sql_stmt_type() ), 16 ) // return;
    $sth->{fbffi_type} = _parse_info($info)->{ DBD::FirebirdFFI::API::isc_info_sql_stmt_type() } || 0;

    return $sth->set_err( 2, 'fb_scrollable needs a SELECT statement (without FOR UPDATE)', 'HY000' )
        if $sth->{ib_scrollable}
        && $sth->{fbffi_type} != DBD::FirebirdFFI::API::isc_info_sql_stmt_select();

    # INSERT/UPDATE/DELETE/MERGE ... RETURNING: of one row (run like a
    # procedure) or of several rows (a cursor, Firebird 5.0+)
    my $dml  = $statement =~ /^\s*(?:INSERT|UPDATE|DELETE|MERGE)(?![A-Za-z0-9])/i;
    my $type = $sth->{fbffi_type};
    $sth->{fbffi_returning}  = $dml && $type == DBD::FirebirdFFI::API::isc_info_sql_stmt_exec_procedure();
    $sth->{fbffi_dml_cursor} = $dml && $type == DBD::FirebirdFFI::API::isc_info_sql_stmt_select();
    $sth->{fbffi_auto}       = 0 unless $sth->{fbffi_returning};

    # the columns
    my $n = _sqld($out);
    if ( $n > 1 ) {
        DBD::FirebirdFFI::API::mfree($out);
        $out = $sth->{fbffi_out} = _new_sqlda($n);
        DBD::FirebirdFFI::API::isc_dsql_describe( $st, $stmt, 1, $out ) and return _error( $sth, $st );
    }
    _setup_columns( $sth, $out, $n );

    # the parameters
    my $in = _new_sqlda(1);
    $sth->{fbffi_in} = $in;
    DBD::FirebirdFFI::API::isc_dsql_describe_bind( $st, $stmt, 1, $in ) and return _error( $sth, $st );
    my $np = _sqld($in);
    if ( $np > 1 ) {
        DBD::FirebirdFFI::API::mfree($in);
        $in = $sth->{fbffi_in} = _new_sqlda($np);
        DBD::FirebirdFFI::API::isc_dsql_describe_bind( $st, $stmt, 1, $in ) and return _error( $sth, $st );
    }
    $sth->{fbffi_params} = [ map { _describe_var( $in, $_ ) } 0 .. $np - 1 ];
    $sth->{fbffi_bind}   = [];
    $sth->{fbffi_values} = {};

    $sth->STORE( NUM_OF_PARAMS => $np );
    $sth->STORE( NUM_OF_FIELDS => $sth->{fbffi_auto} ? 0 : $n );
    return 1;
}

# one buffer for a row: each value at an aligned offset, then its indicator
sub _setup_columns {
    my ( $sth, $out, $n ) = @_;
    my @cols;
    my $size = 0;
    for my $i ( 0 .. $n - 1 ) {
        my $c = _describe_var( $out, $i );
        $c->{as} = $c->{type};
        $c->{bytes} = $c->{len};
        if ( $c->{type} == DBD::FirebirdFFI::API::SQL_TEXT() ) {
            my $cs = $c->{subtype} & 0xff;
            my $bpc = $BYTES_PER_CHAR{$cs};
            $c->{bpc}    = $bpc if $bpc && $bpc > 1;
            $c->{utf8cs} = 1    if $cs == 3 || $cs == 4;
        }
        if ( my $tlen = $AS_TEXT{ $c->{type} } ) {
            $c->{as} = DBD::FirebirdFFI::API::SQL_VARYING();
            $c->{bytes} = $tlen;
        }
        my $data_len = $c->{bytes} + ( $c->{as} == DBD::FirebirdFFI::API::SQL_VARYING() ? 2 : 0 );
        $c->{off}     = $size;
        $c->{ind_off} = DBD::FirebirdFFI::API::_align( $size + $data_len, 2 );
        $size = DBD::FirebirdFFI::API::_align( $c->{ind_off} + 2, 8 );
        push @cols, $c;
    }
    my $row = DBD::FirebirdFFI::API::alloc( $size || 8 );
    $sth->{fbffi_row}      = $row;
    $sth->{fbffi_row_size} = $size;
    for my $c (@cols) {
        _set_var( $c, ( $c->{as} | 1 ), ( $c->{as} == $c->{type} ? $c->{subtype} : 0 ),
            $c->{bytes}, $row + $c->{off}, $row + $c->{ind_off} );
    }
    $sth->{fbffi_cols} = \@cols;

    # an XSQLVAR has room for 31 bytes of a name (Firebird 4.0+: up to 63
    # characters): ask the server for the whole names
    _load_names($sth)
        if grep { length $_ >= 31 } map { @{$_}{qw(alias name relname)} } @cols;
    $sth->{NAME} =
        [ map { length $cols[$_]{alias} ? $cols[$_]{alias} : "COLUMN$_" } 0 .. $#cols ];
}

my %NAME_ITEM = (
    DBD::FirebirdFFI::API::isc_info_sql_alias()           => 'alias',
    DBD::FirebirdFFI::API::isc_info_sql_field()           => 'name',
    DBD::FirebirdFFI::API::isc_info_sql_relation()        => 'relname',
    DBD::FirebirdFFI::API::isc_info_sql_relation_schema() => 'schema',
);

# the whole names of the columns, and their schemas (Firebird 6.0), from the
# server, once per statement; errors are not reported
sub _load_names {
    my ( $sth, $input ) = @_;
    return if $sth->{ $input ? 'fbffi_names_in' : 'fbffi_names' }++;
    my $dbh = _dbh($sth) or return;
    return unless $sth->{fbffi_stmt};
    my $cols = $sth->{ $input ? 'fbffi_params' : 'fbffi_cols' };
    my $ods  = DBD::FirebirdFFI::db::_ods($dbh);
    return if $ods < 13;

    my $vars = DBD::FirebirdFFI::API::isc_info_sql_describe_vars();
    my $end  = DBD::FirebirdFFI::API::isc_info_sql_describe_end();
    my $seqi = DBD::FirebirdFFI::API::isc_info_sql_sqlda_seq();
    my $sel  = $input ? DBD::FirebirdFFI::API::isc_info_sql_bind()
        : DBD::FirebirdFFI::API::isc_info_sql_select();
    my @ask  = grep { $ods >= 14 || $NAME_ITEM{$_} ne 'schema' } sort keys %NAME_ITEM;
    my $size = 32000;
    my $seen = 0;

    # a reply that does not fit is continued from the next column
    while ( $seen < @$cols ) {
        my $request = pack 'C C v C*', DBD::FirebirdFFI::API::isc_info_sql_sqlda_start(), 2,
            $seen + 1, $sel, $vars, $seqi, @ask, $end;
        my $buf = "\0" x $size;
        DBD::FirebirdFFI::API::isc_dsql_sql_info( $dbh->{fbffi_status}, $sth->{fbffi_stmt},
            length $request, DBD::FirebirdFFI::API::addr($request), $size, DBD::FirebirdFFI::API::addr($buf) )
            and return;
        my ( $pos, $seq, $before, %name ) = ( 0, 0, $seen );
        while ( $pos < $size ) {
            my $item = ord substr( $buf, $pos++, 1 );
            next if $item == $sel;
            if ( $item == $end ) {
                if ( $seq > 0 && $seq <= @$cols ) {
                    @{ $cols->[ $seq - 1 ] }{ keys %name } = values %name;
                    $seen = $seq;
                }
                %name = ();
                $seq  = 0;
                next;
            }
            my $name = $NAME_ITEM{$item};
            last unless $name || $item == $vars || $item == $seqi;    # end or cut
            last if $pos + 2 > $size;
            my $len = unpack( 'S<', substr( $buf, $pos, 2 ) );
            my $val = substr( $buf, $pos + 2, $len );
            $pos += 2 + $len;
            last if $pos > $size;
            if    ($name)           { $name{$name} = $val if $len }
            elsif ( $item == $seqi ) { $seq = DBD::FirebirdFFI::API::vax_int($val) }
        }
        last if $seen == $before;    # no progress
    }
    return;
}

BEGIN { DBD::Firebird::Common->install_st(__PACKAGE__) }    # bind_param_array, execute_for_fetch

# the parts (date, time) of a localtime() style list that a type takes
my %DATE_PART = (
    DBD::FirebirdFFI::API::SQL_TIMESTAMP() => [ 0, 1 ],
    DBD::FirebirdFFI::API::SQL_TYPE_DATE() => [0],
    DBD::FirebirdFFI::API::SQL_TYPE_TIME() => [1],
);

sub bind_param {
    my ( $sth, $param, $value, $attr ) = @_;
    return $sth->set_err( -1, "bind_param: parameter $param out of range", 'HY000' )
        if $param !~ /^\d+$/ || $param < 1 || $param > @{ $sth->{fbffi_params} };
    return _bind( $sth, $param - 1, $value );
}

# check a value as the XS driver does, and keep it for execute
sub _bind {
    my ( $sth, $i, $value ) = @_;
    my $v = $sth->{fbffi_params}[$i];
    if ( !defined $value ) {
        return $sth->set_err( 1, "You have not provided a value for non-nullable parameter #$i.", 'HY000' )
            unless $v->{nullable};
        delete $sth->{fbffi_values}{ $i + 1 };
        $sth->{fbffi_bind}[$i] = undef;
        return 1;
    }

    my $type = $v->{type};
    if (   $type == DBD::FirebirdFFI::API::SQL_BLOB()
        && Scalar::Util::blessed($value)
        && $value->isa('DBD::FirebirdFFI::Blob') )
    {
        # a streamed BLOB: bind its id (and do not keep the object, which
        # would keep the connection)
        my $id = $value->_bind_id( $sth, _dbh($sth) ) // return;
        $sth->{fbffi_values}{ $i + 1 } = "$value";
        $sth->{fbffi_bind}[$i] = \$id;
        return 1;
    }
    $sth->{fbffi_values}{ $i + 1 } = $value;
    if ( $DATE_PART{$type} && ref $value eq 'ARRAY' ) {    # as localtime() gives it
        return $sth->set_err( 2, 'Cannot bind date/time value. Not enough'
                . ' items in localtime() style array', 'HY000' )
            if @$value < 6;
        my ( $s, $m, $h, $day, $mon, $year ) = @$value;
        my @part = ( sprintf( '%04d-%02d-%02d', $year + 1900, $mon + 1, $day ),
            sprintf( '%02d:%02d:%02d.%04d', $h, $m, $s, ( $value->[9] || 0 ) % 10000 ) );
        $value = join ' ', @part[ @{ $DATE_PART{$type} } ];
    }
    elsif ( $type == DBD::FirebirdFFI::API::SQL_TEXT() || $type == DBD::FirebirdFFI::API::SQL_VARYING()
        || $AS_TEXT{$type} )
    {
        my $len   = $AS_TEXT{$type} ? 64 : $v->{len};    # (the XS driver's limit)
        my $bytes = "$value";
        utf8::encode($bytes) if utf8::is_utf8($bytes);
        return $sth->set_err( 2, sprintf(
                'String truncation (%s): attempted to bind %d octets to column sized %d',
                $type == DBD::FirebirdFFI::API::SQL_TEXT() ? 'SQL_TEXT' : 'SQL_VARYING',
                length $bytes, $len ), 'HY000' )
            if length $bytes > $len;
    }
    $sth->{fbffi_bind}[$i] = $value;
    return 1;
}

# bind the values: a text value for most, which the server converts
sub _bind_params {
    my ( $sth, $dbh ) = @_;
    my $params = $sth->{fbffi_params};
    my @vals   = @{ $sth->{fbffi_bind} };
    my $utf8   = $dbh->{ib_enable_utf8};

    # first the values in one Perl string, then their addresses
    my $buf = '';
    my @set;
    for my $i ( 0 .. $#$params ) {
        my $v   = $params->[$i];
        my $val = $vals[$i];
        my ( $type, $sub, $len, $bytes );
        if ( !defined $val ) {
            ( $type, $sub, $len, $bytes ) = ( $v->{type}, $v->{subtype}, $v->{len}, undef );
        }
        elsif ( $v->{type} == DBD::FirebirdFFI::API::SQL_BLOB() ) {
            my $quad = ref $val eq 'SCALAR' ? $$val    # the id of a streamed BLOB
                : _write_blob( $sth, $dbh, $val, $v->{subtype} == 1 && $utf8 ) // return;
            ( $type, $sub, $len, $bytes ) = ( DBD::FirebirdFFI::API::SQL_BLOB(), $v->{subtype}, 8, $quad );
        }
        elsif ( $v->{type} == DBD::FirebirdFFI::API::SQL_ARRAY() ) {
            my $quad = _write_array( $sth, $dbh, $v, $val ) // return;
            ( $type, $sub, $len, $bytes ) = ( DBD::FirebirdFFI::API::SQL_ARRAY(), $v->{subtype}, 8, $quad );
        }
        elsif ( $v->{type} == DBD::FirebirdFFI::API::SQL_BOOLEAN() ) {
            my $b = $val ? 1 : 0;    # as Perl sees it, like the XS driver
            ( $type, $sub, $len, $bytes ) = ( DBD::FirebirdFFI::API::SQL_BOOLEAN(), 0, 1, chr $b );
        }
        else {
            $bytes = "$val";
            utf8::encode($bytes) if utf8::is_utf8($bytes);
            return $sth->set_err( -1, 'a value of more than 32767 bytes for parameter '
                    . ( $i + 1 ), 'HY000' )
                if length $bytes > 32767;
            my $is_text = $v->{type} == DBD::FirebirdFFI::API::SQL_TEXT() || $v->{type} == DBD::FirebirdFFI::API::SQL_VARYING();
            ( $type, $sub, $len ) = ( DBD::FirebirdFFI::API::SQL_TEXT(), $is_text ? $v->{subtype} : 0,
                length $bytes );
        }
        my $off = length $buf;
        $buf .= defined $bytes ? $bytes : '';
        $buf .= "\0" x ( DBD::FirebirdFFI::API::_align( length $buf, 8 ) - length $buf );
        my $ind_off = length $buf;
        $buf .= pack( 's', defined $bytes ? 0 : -1 ) . "\0" x 6;
        push @set, [ $v, $type, $sub, $len, $off, $ind_off ];
    }
    my $base = DBD::FirebirdFFI::API::addr($buf);
    for (@set) {
        my ( $v, $type, $sub, $len, $off, $ind_off ) = @$_;
        _set_var( $v, $type | 1, $sub, $len, $base + $off, $base + $ind_off );
    }
    return \$buf;    # the caller keeps it until the statement ran
}

sub execute {
    my ( $sth, @bind ) = @_;
    my $dbh = _dbh($sth) or return $sth->set_err( -1, 'the database handle is gone', 'HY000' );

    if (@bind) {
        return $sth->set_err( -1, sprintf( 'execute: %d values for %d parameters',
                scalar @bind, scalar @{ $sth->{fbffi_params} } ), 'HY000' )
            if @bind != @{ $sth->{fbffi_params} };
        for my $i ( 0 .. $#bind ) {
            _bind( $sth, $i, $bind[$i] ) or return;
        }
    }

    if ( $sth->FETCH('Active') ) {
        my $values = $sth->{fbffi_values};
        $sth->finish;
        $sth->{fbffi_values} = $values;
    }
    return $sth->set_err( 2, $GONE, 'HY000' ) unless $sth->{fbffi_stmt} && $dbh->{fbffi_db};
    my $st = $dbh->{fbffi_status};
    DBD::FirebirdFFI::db::_start_tx( $dbh, $sth ) or return;

    my $keep = @{ $sth->{fbffi_params} } ? ( _bind_params( $sth, $dbh ) // return ) : undef;
    my $in   = @{ $sth->{fbffi_params} } ? $sth->{fbffi_in} : 0;
    my $type = $sth->{fbffi_type};
    $sth->{fbffi_rows}    = 0;
    $sth->{fbffi_pending} = undef;
    $dbh->{fbffi_ddl}++ if $type == DBD::FirebirdFFI::API::isc_info_sql_stmt_ddl();

    if ( defined $sth->{ib_timeout} && defined &DBD::FirebirdFFI::API::fb_dsql_set_timeout ) {
        DBD::FirebirdFFI::API::fb_dsql_set_timeout( $st, $sth->{fbffi_stmt}, $sth->{ib_timeout} )
            and return _error( $sth, $st );
    }

    if ( $STMT_IS_SELECT{$type} ) {
        if ( $sth->{ib_scrollable} ) {
            my $error = _scroll_open( $sth, $dbh );
            return _failed( $sth, $dbh, $error ) if $error;
        }
        else {
            DBD::FirebirdFFI::API::isc_dsql_execute( $st, $dbh->{fbffi_tr}, $sth->{fbffi_stmt},
                $dbh->{fbffi_dialect}, $in )
                and return _failed( $sth, $dbh );
        }
        $sth->{fbffi_open} = 1;
        $sth->STORE( Active => 1 );
        _name_cursor( $sth, $st ) or return
            if $type == DBD::FirebirdFFI::API::isc_info_sql_stmt_select_for_upd();
        return '0E0' unless $sth->{fbffi_dml_cursor};

        # the server runs the whole statement when the cursor opens: the
        # rows it changed are known now, before any fetch
        $dbh->{ib_last_returning} = undef;
        my $rows = _changed( $sth, $dbh );
        $sth->{fbffi_rows} = $rows < 0 ? 0 : $rows;
        return $sth->{fbffi_rows} || '0E0';
    }

    my $out = @{ $sth->{fbffi_cols} } ? $sth->{fbffi_out} : 0;
    DBD::FirebirdFFI::API::isc_dsql_execute2( $st, $dbh->{fbffi_tr}, $sth->{fbffi_stmt},
        $dbh->{fbffi_dialect}, $in, $out )
        and return _failed( $sth, $dbh );

    my $rows = $sth->{fbffi_returning} ? _changed( $sth, $dbh )
        : $COUNT_ITEM{$type} ? _changed( $sth, $dbh, $COUNT_ITEM{$type} ) : -1;
    $dbh->{ib_last_returning} = undef
        if $type == DBD::FirebirdFFI::API::isc_info_sql_stmt_insert()
        || $sth->{fbffi_returning} && !$rows;

    # EXECUTE PROCEDURE or RETURNING: the one row is already there (a
    # RETURNING that changed nothing has none, not the NULLs the server sends)
    if ($out) {
        my $row;
        if ( $rows || !$sth->{fbffi_returning} ) {
            $row = _read_row( $sth, $dbh ) or return;
            _keep_returning( $sth, $dbh, $row ) if $sth->{fbffi_returning};
        }
        if ( !$sth->{fbffi_auto} ) {
            $sth->{fbffi_pending} = $row;
            $sth->STORE( Active => 1 );
            return $rows || '0E0';
        }
    }
    $sth->{fbffi_rows} = $rows;
    DBD::FirebirdFFI::db::_auto_commit( $dbh, $sth ) or return;
    $sth->FETCH('Active');    # (again the last handle used, for $DBI::rows)
    return $rows || '0E0';
}

# ---- the object-oriented API: scrollable cursors and batches, as the XS driver

# the IStatus of the connection, without an error
sub _oo_status {
    my ($dbh) = @_;
    my $status = $dbh->{fbffi_oo_status} ||= DBD::FirebirdFFI::API::oo( 'IMaster.getStatus',
        DBD::FirebirdFFI::API::fb_get_master_interface() );
    DBD::FirebirdFFI::API::oo( 'IStatus.init', $status );
    return $status;
}

# the status vector of the error in an IStatus, or nothing
sub _oo_failed {
    my ($status) = @_;
    return unless DBD::FirebirdFFI::API::oo( 'IStatus.getState', $status ) & 2;
    return DBD::FirebirdFFI::API::oo( 'IStatus.getErrors', $status );
}

# the layout of a message with the types that the driver gave the XSQLVARs:
# [ its metadata, its length, the offsets of each value and its indicator ]
sub _message {
    my ( $call, $base, $vars ) = @_;
    my $builder = $call->( 'IMessageMetadata.getBuilder', $base );
    my $meta = eval {
        for my $i ( 0 .. $#$vars ) {
            my ( $type, $scale, $sub, $len ) =
                unpack( 's4', DBD::FirebirdFFI::API::peek( $vars->[$i]{var}, 8 ) );
            $type &= ~1;
            $call->( 'IMetadataBuilder.setType', $builder, $i, $type );
            $call->( 'IMetadataBuilder.setSubType', $builder, $i, $sub )    # (else the charset)
                unless $type == DBD::FirebirdFFI::API::SQL_TEXT()
                || $type == DBD::FirebirdFFI::API::SQL_VARYING();
            $call->( 'IMetadataBuilder.setLength', $builder, $i, $len );
            $call->( 'IMetadataBuilder.setScale', $builder, $i, $scale );
        }
        $call->( 'IMetadataBuilder.getMetadata', $builder );
    };
    my $error = $@;
    DBD::FirebirdFFI::API::oo( 'IMetadataBuilder.release', $builder );
    die $error unless $meta;
    return $meta;
}

# the IStatement and the ITransaction of the statement, to release; nothing
# on an error, which is then in the status vector of the connection
sub _interfaces {
    my ( $sth, $dbh ) = @_;
    my $st = $dbh->{fbffi_status};
    my ( $P, $PTR ) = ( $DBD::FirebirdFFI::API::P, $DBD::FirebirdFFI::API::PTR );

    my $stmt = "\0" x $P;
    my $tr   = "\0" x $P;
    DBD::FirebirdFFI::API::fb_get_statement_interface( $st, DBD::FirebirdFFI::API::addr($stmt),
        $sth->{fbffi_stmt} ) and return;
    if ( DBD::FirebirdFFI::API::fb_get_transaction_interface( $st,
            DBD::FirebirdFFI::API::addr($tr), $dbh->{fbffi_tr} ) )
    {
        DBD::FirebirdFFI::API::oo( 'IStatement.release', unpack( $PTR, $stmt ) );
        return;
    }
    return ( unpack( $PTR, $stmt ), unpack( $PTR, $tr ) );
}

# a function that calls a method with the status as its first argument; on an
# error it puts the status vector in $$failed and dies
sub _caller {
    my ( $dbh, $failed ) = @_;
    my $status = _oo_status($dbh);
    return sub {
        my ( $name, $object, @args ) = @_;
        my $result = DBD::FirebirdFFI::API::oo( $name, $object, $status, @args );
        $$failed = _oo_failed($status) and die "$name\n";
        return $result;
    };
}

# open the cursor; returns the status vector of an error
sub _scroll_open {
    my ( $sth, $dbh ) = @_;
    my ( $P, $PTR ) = ( $DBD::FirebirdFFI::API::P, $DBD::FirebirdFFI::API::PTR );
    my ( $stmt, $tr ) = _interfaces( $sth, $dbh ) or return $dbh->{fbffi_status};
    my $failed;
    my $call = _caller( $dbh, \$failed );
    my @meta;    # to release
    local ( $@, $SIG{__DIE__} );
    my $ok = eval {
        # the parameters: from the XSQLVARs, as _bind_params left them
        my $params = $sth->{fbffi_params};
        my $in = $call->( 'IStatement.getInputMetadata', $stmt );
        push @meta, $in;
        my $message = '';
        if (@$params) {
            $in = _message( $call, $in, $params );
            push @meta, $in;
            $message = "\0" x $call->( 'IMessageMetadata.getMessageLength', $in );
            for my $i ( 0 .. $#$params ) {
                my $var = $params->[$i]{var};
                my $len = unpack( 'x6 s', DBD::FirebirdFFI::API::peek( $var, 8 ) );
                my ( $data, $ind ) =
                    unpack( $PTR x 2, DBD::FirebirdFFI::API::peek( $var + 8, 2 * $P ) );
                my $null = DBD::FirebirdFFI::API::peek( $ind, 2 );
                substr( $message, $call->( 'IMessageMetadata.getNullOffset', $in, $i ), 2 ) = $null;
                substr( $message, $call->( 'IMessageMetadata.getOffset', $in, $i ), $len ) =
                    DBD::FirebirdFFI::API::peek( $data, $len )
                    if $len && !unpack( 's', $null );
            }
        }

        # the columns: the row buffer gets the layout of the message
        my $cols = $sth->{fbffi_cols};
        my $out  = $call->( 'IStatement.getOutputMetadata', $stmt );
        push @meta, $out;
        $out = _message( $call, $out, $cols );
        push @meta, $out;
        my $size = $call->( 'IMessageMetadata.getMessageLength', $out );
        if ( !$sth->{fbffi_scroll_layout} ) {
            my @layout = map {
                [   $call->( 'IMessageMetadata.getOffset', $out, $_ ),
                    $call->( 'IMessageMetadata.getNullOffset', $out, $_ )
                ]
            } 0 .. $#$cols;
            @{ $cols->[$_] }{qw(off ind_off)} = @{ $layout[$_] } for 0 .. $#$cols;
            DBD::FirebirdFFI::API::mfree( $sth->{fbffi_row} );
            $sth->{fbffi_row}           = DBD::FirebirdFFI::API::alloc($size);
            $sth->{fbffi_row_size}      = $size;
            $sth->{fbffi_scroll_layout} = 1;
        }

        $sth->{fbffi_scroll} = $call->( 'IStatement.openCursor', $stmt, $tr, $in,
            length $message ? DBD::FirebirdFFI::API::addr($message) : undef, $out, 1 );
        $sth->{fbffi_scroll_to} = undef;
        1;
    };
    my $error = $@;
    DBD::FirebirdFFI::API::oo( 'IMessageMetadata.release', $_ ) for @meta;
    DBD::FirebirdFFI::API::oo( 'ITransaction.release', $tr );
    DBD::FirebirdFFI::API::oo( 'IStatement.release', $stmt );
    return if $ok;
    return $failed || Carp::croak("fb_scrollable: $error");
}

# fb_scroll: where the next fetch goes (the places in @SCROLL)
my @SCROLL = qw(fetchNext fetchPrior fetchFirst fetchLast fetchAbsolute fetchRelative);

sub _scroll_set {
    my ( $sth, $op, $n ) = @_;
    return $sth->set_err( 2, $sth->{ib_scrollable}
        ? 'fb_scroll: the statement has no open cursor (execute it first)'
        : 'fb_scroll: the statement was not prepared with fb_scrollable', 'HY000' )
        unless $sth->{fbffi_scroll};
    $sth->{fbffi_scroll_to} = [ $SCROLL[$op], $op >= 4 ? $n + 0 : () ];
    return 1;
}

# move the cursor and get the row there: 0 a row, 1 none, -1 an error
sub _scroll_fetch {
    my ( $sth, $dbh ) = @_;
    my ( $method, @n ) = @{ delete $sth->{fbffi_scroll_to} || [ $SCROLL[0] ] };
    my $status = _oo_status($dbh);
    my $rc = DBD::FirebirdFFI::API::oo( "IResultSet.$method", $sth->{fbffi_scroll}, $status, @n,
        $sth->{fbffi_row} );
    if ( my $error = _oo_failed($status) ) {
        _error( $sth, $error );
        return -1;
    }
    return $rc ? 1 : 0;
}

# close the cursor of a SELECT, scrollable or not
sub _close_cursor {
    my ( $sth, $dbh ) = @_;
    $sth->{fbffi_open} = 0;
    if ( my $cursor = delete $sth->{fbffi_scroll} ) {
        # (an error leaves the object to release; a client before 4.0.1 has
        # only the older method)
        my $status = _oo_status($dbh);
        DBD::FirebirdFFI::API::oo(
            DBD::FirebirdFFI::API::oo_version($cursor) >= 4
            ? 'IResultSet.close' : 'IResultSet.deprecatedClose', $cursor, $status );
        DBD::FirebirdFFI::API::oo( 'IResultSet.release', $cursor ) if _oo_failed($status);
        return;
    }
    DBD::FirebirdFFI::API::isc_dsql_free_statement( $dbh->{fbffi_status}, $sth->{fbffi_stmt},
        DBD::FirebirdFFI::API::DSQL_close() );
    return;
}

# ---- batches (execute_array), through IBatch. A row is bound as for execute
# and goes into the batch as text, which the server converts. A batch runs in
# a savepoint: a server before 6.0 fails the whole batch on a conversion error
# (after applying the rows before it); then the savepoint is rolled back and
# the rows are left to the caller, which executes them one by one.
my $BATCH_TEXT      = 255;                 # bytes of a value converted from text
my $BATCH_BUFFER    = 16 * 1024 * 1024;    # the buffer of a batch
my $BATCH_FLUSH     = 8 * 1024 * 1024;     # execute when there is this much
my $BATCH_DETAILS   = 256;                 # errors with a message (the most there can be)
my $BATCH_SAVEPOINT = 'DBD_FB_BATCH';

# can execute_array send this statement's rows in batches?
sub _batch_usable {
    my ($sth) = @_;
    my $dbh = _dbh($sth) or return 0;
    return 0 if $dbh->{fbffi_no_batch} || !$sth->{fbffi_stmt} || !$dbh->{fbffi_db}
        || !DBD::FirebirdFFI::API::has_oo();
    return 0 if $sth->{fbffi_returning} || $sth->{fbffi_dml_cursor} || $sth->{ib_timeout};
    return 0 unless $COUNT_ITEM{ $sth->{fbffi_type} } && @{ $sth->{fbffi_params} };

    # BLOBs and arrays are written before the statement runs
    return 0 if grep { $_->{type} == DBD::FirebirdFFI::API::SQL_BLOB()
            || $_->{type} == DBD::FirebirdFFI::API::SQL_ARRAY() } @{ $sth->{fbffi_params} };
    return 1;
}

# the layout of the rows, the same for all: [ the metadata, the length of a
# row, the template for pack, for each parameter its kind and most bytes ]
sub _batch_layout {
    my ( $sth, $call, $stmt ) = @_;
    my $params = $sth->{fbffi_params};

    my $base = $call->( 'IStatement.getInputMetadata', $stmt );
    my ( $builder, $meta, @kind, @place );
    my $ok = eval {
        $builder = $call->( 'IMessageMetadata.getBuilder', $base );
        for my $i ( 0 .. $#$params ) {
            my $type = $params->[$i]{type};
            my $len  = $params->[$i]{len};
            if ( $type == DBD::FirebirdFFI::API::SQL_NULL() ) {    # "? IS NULL"
                push @kind, [ 'null', 32767 ];
                $len = 0;
            }
            elsif ( $type == DBD::FirebirdFFI::API::SQL_BOOLEAN() ) {
                push @kind, [ 'boolean', 32767 ];
                $len = 1;
            }
            else {
                if (   $type != DBD::FirebirdFFI::API::SQL_TEXT()
                    && $type != DBD::FirebirdFFI::API::SQL_VARYING() )
                {
                    $len = $BATCH_TEXT;
                    $call->( 'IMetadataBuilder.setCharSet', $builder, $i, 0 );
                }
                push @kind, [ 'text', $len ];

                # not the length of the column: a server before 6.0 checks a
                # value that it need not convert in the first row of a batch
                # only, and stores longer or malformed ones of the other rows
                $len++ if $type == DBD::FirebirdFFI::API::SQL_VARYING();
                $type = DBD::FirebirdFFI::API::SQL_VARYING();
            }
            $call->( 'IMetadataBuilder.setType', $builder, $i, $type );
            $call->( 'IMetadataBuilder.setLength', $builder, $i, $len );
            $call->( 'IMetadataBuilder.setScale', $builder, $i, 0 );
        }
        $meta = $call->( 'IMetadataBuilder.getMetadata', $builder );

        # "@8 S/a*": a length and the bytes at offset 8
        for my $i ( 0 .. $#$params ) {
            my $code = { text => 'S/a*', boolean => 'C' }->{ $kind[$i][0] };
            push @place, [ $call->( 'IMessageMetadata.getOffset', $meta, $i ), $code, 2 * $i ]
                if $code;
            push @place,
                [ $call->( 'IMessageMetadata.getNullOffset', $meta, $i ), 's', 2 * $i + 1 ];
        }
        1;
    };
    my $error = $@;
    DBD::FirebirdFFI::API::oo( 'IMetadataBuilder.release', $builder ) if $builder;
    DBD::FirebirdFFI::API::oo( 'IMessageMetadata.release', $base );
    my $size = $ok && eval { $call->( 'IMessageMetadata.getAlignedLength', $meta ) };
    if ( !$size ) {
        $error = $@ unless $ok && !$@;
        DBD::FirebirdFFI::API::oo( 'IMessageMetadata.release', $meta ) if $meta;
        die $error || "IMessageMetadata.getAlignedLength\n";
    }
    @place = sort { $a->[0] <=> $b->[0] } @place;
    return {
        meta     => $meta,
        size     => $size,
        template => join( ' ', map( {"\@$_->[0] $_->[1]"} @place ), "\@$size" ),
        order    => [ map { $_->[2] } @place ],
        kind     => \@kind,
    };
}

# the row for the batch from the bound values; nothing if one does not fit
sub _batch_row {
    my ( $sth, $layout ) = @_;
    my @item;    # value, null indicator, value ...
    for my $i ( 0 .. $#{ $layout->{kind} } ) {
        my ( $kind, $most ) = @{ $layout->{kind}[$i] };
        my $value = $sth->{fbffi_bind}[$i];
        my $null  = defined $value ? 0 : -1;
        if ( $kind eq 'boolean' ) { $value = $value ? 1 : 0 }
        elsif ( $kind eq 'text' ) {
            $value = $null ? '' : "$value";
            utf8::encode($value) if utf8::is_utf8($value);
            return if length $value > $most;
        }
        push @item, $value, $null;
    }
    return pack( $layout->{template}, @item[ @{ $layout->{order} } ] );
}

# the parameters of a batch
my $BATCH_PARAMS;

sub _batch_params {
    my ($call) = @_;
    return $BATCH_PARAMS if defined $BATCH_PARAMS;
    my $util = DBD::FirebirdFFI::API::oo( 'IMaster.getUtilInterface',
        DBD::FirebirdFFI::API::fb_get_master_interface() );
    my $builder = $call->( 'IUtil.getXpbBuilder', $util, 5, undef, 0 );    # BATCH
    my $params = eval {
        $call->( 'IXpbBuilder.insertInt', $builder, @$_ )
            for [ 1, 1 ],              # MULTIERROR
            [ 2, 1 ],                  # RECORD_COUNTS
            [ 3, $BATCH_BUFFER ],      # BUFFER_BYTES_SIZE
            [ 5, $BATCH_DETAILS ];     # DETAILED_ERRORS
        DBD::FirebirdFFI::API::peek( $call->( 'IXpbBuilder.getBuffer', $builder ),
            $call->( 'IXpbBuilder.getBufferLength', $builder ) );
    };
    my $error = $@;
    DBD::FirebirdFFI::API::oo( 'IXpbBuilder.dispose', $builder );
    die $error unless defined $params;
    return $BATCH_PARAMS = $params;
}

sub _batch_savepoint {
    my ( $sth, $dbh, $sql ) = @_;
    $sql .= "\0";
    DBD::FirebirdFFI::API::isc_dsql_execute_immediate( $dbh->{fbffi_status}, $dbh->{fbffi_db},
        $dbh->{fbffi_tr}, 0, DBD::FirebirdFFI::API::addr($sql), $dbh->{fbffi_dialect}, undef )
        and return _failed( $sth, $dbh );
    return 1;
}

# run rows (the numbers in @$numbers, the messages in $$messages) and set
# their results in @$result, or leave them undefined; false on an error that
# ends it all (set on the handle)
sub _batch_run {
    my ( $sth, $dbh, $stmt, $tr, $layout, $numbers, $messages, $result ) = @_;
    my $failed;
    my $call = _caller( $dbh, \$failed );

    my ( $batch, $savepoint, $state );
    my $ok = eval {
        my $params = _batch_params($call);
        $batch = $call->( 'IStatement.createBatch', $stmt, $layout->{meta}, length $params,
            DBD::FirebirdFFI::API::addr($params) );
        1;
    };
    if ( !$ok ) {
        my $error = $@;
        Carp::croak("execute_array: $error") unless $failed;

        # a Firebird 3 server: "feature is not supported"
        my ($code) = unpack( $DBD::FirebirdFFI::API::PTR, DBD::FirebirdFFI::API::peek(
                $failed + $DBD::FirebirdFFI::API::P, $DBD::FirebirdFFI::API::P ) );
        $dbh->{fbffi_no_batch} = 1 if $code == DBD::FirebirdFFI::API::isc_wish_list();
        return 1;
    }

    $ok = eval {
        $call->( 'IBatch.add', $batch, scalar @$numbers, DBD::FirebirdFFI::API::addr($$messages) );
        $savepoint = _batch_savepoint( $sth, $dbh, "SAVEPOINT $BATCH_SAVEPOINT" ) ? 1 : -1;
        $state = $call->( 'IBatch.execute', $batch, $tr ) if $savepoint > 0;
        1;
    };
    my $error = $@;
    if ($state) {
        my $one = DBD::FirebirdFFI::API::oo( 'IMaster.getStatus',
            DBD::FirebirdFFI::API::fb_get_master_interface() );
        my $status = _oo_status($dbh);
        for my $j ( 0 .. $#$numbers ) {
            my $rows = DBD::FirebirdFFI::API::oo( 'IBatchCompletionState.getState', $state,
                $status, $j );
            if ( $rows != -1 ) {    # (-2: it ran, the count is not known)
                $result->[ $numbers->[$j] ] = $rows < 0 ? -1 : $rows;
                next;
            }

            # no message: there are too many errors. The caller executes the
            # row, which gives its error
            DBD::FirebirdFFI::API::oo( 'IStatus.init', $one );
            DBD::FirebirdFFI::API::oo( 'IBatchCompletionState.getStatus', $state, $status,
                $one, $j );
            my $vector = _oo_failed($one) or next;
            my ( $message, $code, $sqlstate ) = DBD::FirebirdFFI::API::status_error($vector);
            $result->[ $numbers->[$j] ] = [ $code, $message, $sqlstate ];
        }
        DBD::FirebirdFFI::API::oo( 'IStatus.dispose', $one );
        DBD::FirebirdFFI::API::oo( 'IBatchCompletionState.dispose', $state );
    }

    # (as with a cursor: an error leaves the object to release)
    my $status = _oo_status($dbh);
    DBD::FirebirdFFI::API::oo( DBD::FirebirdFFI::API::oo_version($batch) >= 4
        ? 'IBatch.close' : 'IBatch.deprecatedClose', $batch, $status );
    DBD::FirebirdFFI::API::oo( 'IBatch.release', $batch ) if _oo_failed($status);

    Carp::croak("execute_array: $error") unless $ok || $failed;
    return 1 unless $savepoint;      # the rows did not go in
    return if $savepoint < 0;
    return _batch_savepoint( $sth, $dbh, $ok ? "RELEASE SAVEPOINT $BATCH_SAVEPOINT ONLY"
        : "ROLLBACK TO SAVEPOINT $BATCH_SAVEPOINT" );
}

# execute the rows (array references) in batches: for each the number of
# rows it changed, an error [ err, errstr, state ], or undef for a row that
# the caller must execute itself; nothing on an error that stops it all
sub _batch_execute {
    my ( $sth, $tuples ) = @_;
    my $dbh = _dbh($sth);
    DBD::FirebirdFFI::db::_start_tx( $dbh, $sth ) or return;
    my ( $stmt, $tr ) = _interfaces( $sth, $dbh ) or return _failed( $sth, $dbh );

    my @result;
    $#result = $#$tuples;
    my $np = @{ $sth->{fbffi_params} };
    my ( $layout, $failed );
    local ( $@, $SIG{__DIE__} );
    my $done = eval {
        $layout = eval { _batch_layout( $sth, _caller( $dbh, \$failed ), $stmt ) };
        die $@ unless $layout || $failed;

        my ( @numbers, $messages );
        $messages = '';
        my $ok = 1;
        for my $k ( $layout ? 0 .. $#$tuples : () ) {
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
            my $row = _batch_row( $sth, $layout ) // next;
            if ( length($messages) + length($row) > $BATCH_FLUSH && @numbers ) {
                $ok = _batch_run( $sth, $dbh, $stmt, $tr, $layout, \@numbers, \$messages, \@result )
                    or last;
                @numbers  = ();
                $messages = '';
            }
            last if $dbh->{fbffi_no_batch};
            push @numbers, $k;
            $messages .= $row;
        }
        $ok = _batch_run( $sth, $dbh, $stmt, $tr, $layout, \@numbers, \$messages, \@result )
            if $ok && @numbers;
        $ok ? 1 : 0;
    };
    my $error = $@;
    DBD::FirebirdFFI::API::oo( 'IMessageMetadata.release', $layout->{meta} ) if $layout;
    DBD::FirebirdFFI::API::oo( 'ITransaction.release', $tr );
    DBD::FirebirdFFI::API::oo( 'IStatement.release', $stmt );
    die $error unless defined $done;
    return unless $done;

    # as after execute
    $dbh->{ib_last_returning} = undef
        if $sth->{fbffi_type} == DBD::FirebirdFFI::API::isc_info_sql_stmt_insert();
    DBD::FirebirdFFI::db::_auto_commit( $dbh, $sth ) or return;
    return \@result;
}

# SELECT ... FOR UPDATE: a name for UPDATE ... WHERE CURRENT OF
sub _name_cursor {
    my ( $sth, $st ) = @_;
    return 1 if $sth->{CursorName};
    my $name = sprintf 'perl%16.16X',
        unpack( 'L', DBD::FirebirdFFI::API::peek( $sth->{fbffi_stmt}, 4 ) );
    my $cstr = "$name\0";
    DBD::FirebirdFFI::API::isc_dsql_set_cursor_name( $st, $sth->{fbffi_stmt},
        DBD::FirebirdFFI::API::addr($cstr), 0 )
        and return _error( $sth, $st );
    $sth->{CursorName} = $name;
    return 1;
}

# the rows the statement changed, of one kind or of all; -1 if not known
sub _changed {
    my ( $sth, $dbh, $kind ) = @_;
    my $info = _info( $sth, $dbh, chr( DBD::FirebirdFFI::API::isc_info_sql_records() ), 64 )
        // return -1;
    my $r = _parse_info($info);
    my @n = grep { defined } map { $r->{"records_$_"} } $kind ? $kind : values %COUNT_ITEM;
    my $sum = @n ? 0 : -1;
    $sum += $_ for @n;
    return $sum;
}

# remember the integer columns of a returned row for last_insert_id:
# [ table, column, value, schema ]
sub _keep_returning {
    my ( $sth, $dbh, $row ) = @_;
    my $cols = $sth->{fbffi_cols};
    _load_names($sth) if DBD::FirebirdFFI::db::_ods($dbh) >= 14;    # the schemas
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

sub fetch {
    my ($sth) = @_;
    my $dbh = _dbh($sth) or return;

    my $row;
    if ( $sth->{fbffi_scroll} ) {

        # it stays open after its last row, and can move back
        return if _scroll_fetch( $sth, $dbh );
        $row = _read_row( $sth, $dbh ) or return;
        $sth->{fbffi_rows}++;
    }
    elsif ( $sth->{fbffi_open} ) {
        my $rc = DBD::FirebirdFFI::API::isc_dsql_fetch( $dbh->{fbffi_status}, $sth->{fbffi_stmt},
            $dbh->{fbffi_dialect}, $sth->{fbffi_out} );
        if ( $rc == 100 ) {
            $sth->finish;
            return;
        }
        if ($rc) {
            my @err = DBD::FirebirdFFI::API::status_error( $dbh->{fbffi_status} );
            $sth->finish;    # (which clears the error)
            return $sth->set_err( $err[1], $err[0], $err[2] );
        }
        $row = _read_row( $sth, $dbh );
        if ( !$row ) {
            my @err = ( $sth->err, $sth->errstr, $sth->state );
            $sth->finish;
            return $sth->set_err(@err);
        }
        if   ( $sth->{fbffi_dml_cursor} ) { _keep_returning( $sth, $dbh, $row ) }
        else                              { $sth->{fbffi_rows}++ }
    }
    else {    # the row of EXECUTE PROCEDURE or RETURNING
        $row = $sth->{fbffi_pending};
        $sth->finish if $sth->FETCH('Active');
        return unless $row;
        $sth->{fbffi_rows} = 1;
    }
    if ( $sth->FETCH('ChopBlanks') ) {
        s/ +\z// for grep { defined && !ref } @$row;
    }
    return $sth->_set_fbav($row);
}

*fetchrow_arrayref = \&fetch;

my %INT_FMT = ( DBD::FirebirdFFI::API::SQL_SHORT() => 's', DBD::FirebirdFFI::API::SQL_LONG() => 'l', DBD::FirebirdFFI::API::SQL_INT64() => 'q' );

# (or of an ARRAY element: its description and its bytes)
sub _read_row {
    my ( $sth, $dbh, $cols, $raw ) = @_;
    if ( !$cols ) {
        $cols = $sth->{fbffi_cols};
        $raw  = DBD::FirebirdFFI::API::peek( $sth->{fbffi_row}, $sth->{fbffi_row_size} );
    }
    my $utf8 = $dbh->{ib_enable_utf8};
    my @row;
    for my $c (@$cols) {
        if ( unpack( 's', substr( $raw, $c->{ind_off}, 2 ) ) < 0 ) {
            push @row, undef;
            next;
        }
        my $t = $c->{as};
        my $v;
        if ( $t == DBD::FirebirdFFI::API::SQL_VARYING() ) {
            my $l = unpack( 's', substr( $raw, $c->{off}, 2 ) );
            $v = substr( $raw, $c->{off} + 2, $l );
            if ( $c->{type} != $t ) {    # INT128, DECFLOAT: digits
                my $class = $c->{type} == DBD::FirebirdFFI::API::SQL_INT128() && !$c->{scale}
                    ? 'Math::BigInt' : 'Math::BigFloat';
                $v = $class->new($v) if $dbh->{ib_bignum};
            }
            elsif ($utf8) {
                utf8::decode($v);
            }
        }
        elsif ( $t == DBD::FirebirdFFI::API::SQL_TEXT() ) {
            $v = substr( $raw, $c->{off}, $c->{bytes} );
            if ( my $bpc = $c->{bpc} ) {
                # padded to bytes: cut to the declared length in characters
                my $chars = $c->{bytes} / $bpc;
                if ( $c->{utf8cs} ) {
                    utf8::decode($v);
                    $v = substr( $v, 0, $chars ) if length $v > $chars;
                    utf8::encode($v) unless $utf8;
                }
                else {
                    $v = substr( $v, 0, $chars );    # as the XS driver
                }
            }
            elsif ($utf8) {
                utf8::decode($v);
            }
        }
        elsif ( my $f = $INT_FMT{$t} ) {
            $v = unpack( $f, substr( $raw, $c->{off}, 8 ) );
            $v = _scaled( $v, $c->{scale} ) if $c->{scale} < 0;
        }
        elsif ( $t == DBD::FirebirdFFI::API::SQL_DOUBLE() || $t == DBD::FirebirdFFI::API::SQL_D_FLOAT() ) {
            $v = unpack( 'd', substr( $raw, $c->{off}, 8 ) );
        }
        elsif ( $t == DBD::FirebirdFFI::API::SQL_FLOAT() ) {
            $v = unpack( 'f', substr( $raw, $c->{off}, 4 ) );
        }
        elsif ( $t == DBD::FirebirdFFI::API::SQL_TIMESTAMP() ) {
            my ( $d, $tm ) = unpack( 'l L', substr( $raw, $c->{off}, 8 ) );
            $v = _datetime( 'timestamp', $sth->{ib_timestampformat}, $d, $tm );
        }
        elsif ( $t == DBD::FirebirdFFI::API::SQL_TYPE_DATE() ) {
            # dates repeat: format each once per statement
            my $days = unpack( 'l', substr( $raw, $c->{off}, 4 ) );
            my $dates = $sth->{fbffi_dates} ||= {};
            %$dates = () if keys %$dates > 4096;
            $v = $dates->{$days};
            if ( !defined $v ) {
                $v = _datetime( 'date', $sth->{ib_dateformat}, $days, 0 );
                $dates->{$days} = $v unless ref $v;
            }
        }
        elsif ( $t == DBD::FirebirdFFI::API::SQL_TYPE_TIME() ) {
            $v = _datetime( 'time', $sth->{ib_timeformat}, 0, unpack( 'L', substr( $raw, $c->{off}, 4 ) ) );
        }
        elsif ( my $tz = $TIME_ZONE{$t} ) {
            # in UTC, with the zone: an offset + 1439 minutes, or the number
            # of a named one (shown in UTC unless the server sent its offset)
            my ( $kind, $ext ) = @$tz;
            my ( $days, $ticks, $zone, $offset ) = $kind eq 'time'
                ? ( 0, unpack 'L S s', substr( $raw, $c->{off}, 8 ) )
                : unpack 'l L S s', substr( $raw, $c->{off}, 12 );
            $offset = $zone <= 2878 ? $zone - 1439 : 0 unless $ext;
            $ticks += $offset * 600_000;
            if    ( $ticks < 0 )            { $ticks += 864_000_000; $days-- }
            elsif ( $ticks >= 864_000_000 ) { $ticks -= 864_000_000; $days++ }
            $v = _datetime( $kind, $sth->{ $kind eq 'time' ? 'ib_timeformat' : 'ib_timestampformat' },
                $days, $ticks, $offset );
        }
        elsif ( $t == DBD::FirebirdFFI::API::SQL_BOOLEAN() ) {
            # as the XS driver: a boolean from Perl 5.36, else 1 or 0
            my $b = ord( substr( $raw, $c->{off}, 1 ) ) ? 1 : 0;
            $v = $] >= 5.036 ? !!$b : $b;
        }
        elsif ( $t == DBD::FirebirdFFI::API::SQL_BLOB() ) {
            my $id = substr( $raw, $c->{off}, 8 );
            if ( $sth->{ib_blob_stream} ) {
                $v = DBD::FirebirdFFI::Blob->_new( $dbh, id => $id, subtype => $c->{subtype} );
            }
            else {
                $v = _read_blob( $sth, $dbh, $id, $c->{subtype} == 1 && $utf8 );
                return unless defined $v || !$sth->err;
            }
        }
        elsif ( $t == DBD::FirebirdFFI::API::SQL_ARRAY() ) {
            $v = _read_array( $sth, $dbh, $c, substr( $raw, $c->{off}, 8 ) ) // return;
        }
        push @row, $v;
    }
    return \@row;
}

# an integer with a scale: a decimal string with -scale digits
sub _scaled {
    my ( $n, $scale ) = @_;
    my $neg = $n < 0;
    my $s = $neg ? substr( "$n", 1 ) : "$n";
    my $digits = -$scale;
    $s = ( '0' x ( $digits + 1 - length $s ) ) . $s if length $s <= $digits;
    substr( $s, -$digits, 0 ) = '.';
    return ( $neg ? '-' : '' ) . $s;
}

# a Firebird date (days since 1858-11-17) and time (1/10000 s) in a format:
# 'ISO', 'TM' (a list like localtime()'s) or one of strftime. With an offset
# in minutes for the time zone types.
sub _datetime {
    my ( $kind, $fmt, $days, $ticks, $offset ) = @_;

    my $secs = int( $ticks / 10000 );
    my @time = ( $secs % 60, int( $secs / 60 ) % 60, int( $secs / 3600 ) );
    my ( $y, $m, $d ) = ( 1900, 1, 0 );    # a time alone: no date
    if ( $kind ne 'time' ) {
        my $l = $days + 2400001 + 68569;
        my $n = int( 4 * $l / 146097 );
        $l = $l - int( ( 146097 * $n + 3 ) / 4 );
        my $i = int( 4000 * ( $l + 1 ) / 1461001 );
        $l = $l - int( 1461 * $i / 4 ) + 31;
        my $j = int( 80 * $l / 2447 );
        $d = $l - int( 2447 * $j / 80 );
        $l = int( $j / 11 );
        $m = $j + 2 - 12 * $l;
        $y = 100 * ( $n - 49 ) + $i + $l;
    }

    if ( $fmt eq 'ISO' || $fmt eq 'iso' ) {
        my $date = sprintf '%04d-%02d-%02d', $y, $m, $d;
        my $time = sprintf '%02d:%02d:%02d.%04d', @time[ 2, 1, 0 ], $ticks % 10000;
        my $v = $kind eq 'date' ? $date : $kind eq 'time' ? $time : "$date $time";
        $v .= sprintf ' %s%02d:%02d', $offset < 0 ? '-' : '+',
            int( abs($offset) / 60 ), abs($offset) % 60
            if defined $offset;
        return $v;
    }
    if ( $fmt eq 'TM' || $fmt eq 'tm' ) {
        my ( $wday, $yday ) = ( 0, 0 );
        if ( $kind ne 'time' ) {
            my $leap = $y % 4 == 0 && $y % 100 != 0 || $y % 400 == 0;
            $wday = ( $days + 3 ) % 7;
            $yday = ( 0, 31, 59, 90, 120, 151, 181, 212, 243, 273, 304, 334 )[ $m - 1 ]
                + $d - 1 + ( $leap && $m > 2 ? 1 : 0 );
        }
        return [ @time, $d, $m - 1, $y - 1900, $wday, $yday, 0,
            ( defined $offset ? ( $ticks % 10000, $offset ) : () ) ];
    }
    return POSIX::strftime( $fmt, @time, $d || 1, $m - 1, $y - 1900 );
}

sub _read_blob {
    my ( $sth, $dbh, $quad, $utf8 ) = @_;
    my $st  = $dbh->{fbffi_status};
    my $bh  = DBD::FirebirdFFI::API::alloc(4);
    my $max = $sth->FETCH('LongReadLen');

    if ( DBD::FirebirdFFI::API::isc_open_blob2( $st, $dbh->{fbffi_db}, $dbh->{fbffi_tr},
            $bh, DBD::FirebirdFFI::API::addr($quad), 0, 0 ) )
    {
        DBD::FirebirdFFI::API::mfree($bh);
        return _error( $sth, $st );
    }

    my $seg  = DBD::FirebirdFFI::API::alloc(65535);
    my $got  = DBD::FirebirdFFI::API::alloc(2);
    my $data = '';
    my $failed;
    while ( length $data <= $max ) {
        my $rc = DBD::FirebirdFFI::API::isc_get_segment( $st, $bh, $got, 65535, $seg );
        last if $rc == DBD::FirebirdFFI::API::isc_segstr_eof();
        if ( $rc && $rc != DBD::FirebirdFFI::API::isc_segment() ) {
            $failed = 1;
            last;
        }
        $data .= DBD::FirebirdFFI::API::peek( $seg,
            unpack( 'S', DBD::FirebirdFFI::API::peek( $got, 2 ) ) );
    }
    DBD::FirebirdFFI::API::mfree($_) for $seg, $got;
    if ($failed) {
        _error( $sth, $st );
        DBD::FirebirdFFI::API::isc_close_blob( $st, $bh );
        DBD::FirebirdFFI::API::mfree($bh);
        return;
    }
    DBD::FirebirdFFI::API::isc_close_blob( $st, $bh );
    DBD::FirebirdFFI::API::mfree($bh);

    if ( length $data > $max ) {
        return $sth->set_err( -1, "Not enough LongReadLen buffer ($max bytes)", 'HY000' )
            unless $sth->FETCH('LongTruncOk');
        $data = substr( $data, 0, $max );
    }
    utf8::decode($data) if $utf8;
    return $data;
}

sub _write_blob {
    my ( $sth, $dbh, $value, $utf8 ) = @_;
    my $st    = $dbh->{fbffi_status};
    my $bh    = DBD::FirebirdFFI::API::alloc(4);
    my $quad  = "\0" x 8;
    my $bytes = "$value";
    utf8::encode($bytes) if utf8::is_utf8($bytes);

    if ( DBD::FirebirdFFI::API::isc_create_blob2( $st, $dbh->{fbffi_db}, $dbh->{fbffi_tr}, $bh,
            DBD::FirebirdFFI::API::addr($quad), 0, 0 ) )
    {
        DBD::FirebirdFFI::API::mfree($bh);
        return _error( $sth, $st );
    }
    for ( my $pos = 0; $pos < length $bytes; $pos += 32768 ) {
        my $part = substr( $bytes, $pos, 32768 );
        if ( DBD::FirebirdFFI::API::isc_put_segment( $st, $bh, length $part, DBD::FirebirdFFI::API::addr($part) ) ) {
            DBD::FirebirdFFI::API::mfree($bh);
            return _error( $sth, $st );
        }
    }
    my $rc = DBD::FirebirdFFI::API::isc_close_blob( $st, $bh );
    DBD::FirebirdFFI::API::mfree($bh);
    return $rc ? _error( $sth, $st ) : $quad;
}

# ---- ARRAY columns ----------------------------------------------------

# the blr type codes (also RDB$FIELD_TYPE) that elements are read as:
# [ bytes, the type of a column that is converted the same way ]
my %ELEMENT = (
    7  => [ 2,  DBD::FirebirdFFI::API::SQL_SHORT() ],
    8  => [ 4,  DBD::FirebirdFFI::API::SQL_LONG() ],
    16 => [ 8,  DBD::FirebirdFFI::API::SQL_INT64() ],
    10 => [ 4,  DBD::FirebirdFFI::API::SQL_FLOAT() ],
    27 => [ 8,  DBD::FirebirdFFI::API::SQL_DOUBLE() ],
    12 => [ 4,  DBD::FirebirdFFI::API::SQL_TYPE_DATE() ],
    13 => [ 4,  DBD::FirebirdFFI::API::SQL_TYPE_TIME() ],
    35 => [ 8,  DBD::FirebirdFFI::API::SQL_TIMESTAMP() ],
    28 => [ 8,  DBD::FirebirdFFI::API::SQL_TIME_TZ() ],
    29 => [ 12, DBD::FirebirdFFI::API::SQL_TIMESTAMP_TZ() ],
    23 => [ 1,  DBD::FirebirdFFI::API::SQL_BOOLEAN() ],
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
    local $dbh->{fbffi_hold} = 1;
    _load_names( $sth, $input );
    my ( $table, $column, $schema ) = @{$c}{qw(relname name schema)};
    return unless length $table && length $column;

    my $schemas = DBD::FirebirdFFI::db::_ods($dbh) >= 14;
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
    my $rows = DBD::FirebirdFFI::db::_query( $dbh, "$sql ORDER BY D.RDB\$DIMENSION", @bind );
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
    return $v >= -128 && $v <= 127 ? pack( 'C c', DBD::FirebirdFFI::API::isc_sdl_tiny_integer(), $v )
        : $v >= -32768 && $v <= 32767
        ? pack( 'C s<', DBD::FirebirdFFI::API::isc_sdl_short_integer(), $v )
        : pack( 'C l<', DBD::FirebirdFFI::API::isc_sdl_long_integer(), $v );
}

# the slice description (SDL) of a whole array, its elements exchanged as
# $blr (of $len bytes: text). With $ids the column is named by relation and
# field id, which writing needs; unlike names, ids are never cut and need no
# schema.
sub _array_sdl {
    my ( $d, $blr, $len, $ids ) = @_;
    my $sdl = pack 'C4', DBD::FirebirdFFI::API::isc_sdl_version1(),
        DBD::FirebirdFFI::API::isc_sdl_struct(), 1, $blr;
    $sdl .= $BLR_IS_INT{$blr} ? pack( 'c', $d->{scale} )
        : $blr == $BLR_VARYING ? pack( 'S<', $len ) : '';
    $sdl .= pack 'C S< C S<', DBD::FirebirdFFI::API::isc_sdl_rid(), $d->{rid},
        DBD::FirebirdFFI::API::isc_sdl_fid(), $d->{fid}
        if $ids;
    for my $k ( 0 .. $d->{dims} - 1 ) {
        my ( $lower, $upper ) = @{ $d->{bounds}[$k] };
        $sdl .= $lower == 1 ? pack( 'C2', DBD::FirebirdFFI::API::isc_sdl_do1(), $k )
            : pack( 'C2', DBD::FirebirdFFI::API::isc_sdl_do2(), $k ) . _sdl_literal($lower);
        $sdl .= _sdl_literal($upper);
    }
    return $sdl . pack 'C*', DBD::FirebirdFFI::API::isc_sdl_element(), 1,
        DBD::FirebirdFFI::API::isc_sdl_scalar(), 0, $d->{dims},
        ( map { ( DBD::FirebirdFFI::API::isc_sdl_variable(), $_ ) } 0 .. $d->{dims} - 1 ),
        DBD::FirebirdFFI::API::isc_sdl_eoc();
}

# the array with the id $quad as nested array references
sub _read_array {
    my ( $sth, $dbh, $c, $quad ) = @_;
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
    my $bytes = $d->{count} * $size;
    return $sth->set_err( 2, 'Cannot read the ARRAY column: it is too large', 'HY000' )
        if $bytes > 2147483647;

    my $st  = $dbh->{fbffi_status};
    my $sdl = _array_sdl( $d, $blr, $len );
    my $got = DBD::FirebirdFFI::API::alloc(4);
    my $buf = DBD::FirebirdFFI::API::alloc($bytes);
    my $rc  = $buf && DBD::FirebirdFFI::API::isc_get_slice( $st, $dbh->{fbffi_db}, $dbh->{fbffi_tr},
        DBD::FirebirdFFI::API::addr($quad), length $sdl, DBD::FirebirdFFI::API::addr($sdl),
        0, 0, $bytes, $buf, $got );
    my $data = $buf && !$rc ? DBD::FirebirdFFI::API::peek( $buf, $bytes ) : undef;
    DBD::FirebirdFFI::API::mfree($_) for $buf, $got;
    return $sth->set_err( 2, 'Cannot read the ARRAY column: out of memory', 'HY000' ) unless $buf;
    return _error( $sth, $st ) if $rc;

    my @flat;
    if ($type) {    # like a row of one column of that type
        my @col = ( { as => $type, type => $type, scale => $d->{scale}, subtype => 0,
                bytes => $size, off => 0, ind_off => $size } );
        for my $i ( 0 .. $d->{count} - 1 ) {
            my $row = _read_row( $sth, $dbh, \@col, substr( $data, $i * $size, $size ) . "\0\0" );
            push @flat, $row->[0];
        }
    }
    else {
        my $utf8 = $dbh->{ib_enable_utf8};
        my $chop = $d->{type} == $BLR_TEXT && $sth->FETCH('ChopBlanks');
        my $big  = !$dbh->{ib_bignum} || !$BLR_IS_BIG{ $d->{type} } ? undef
            : $d->{type} == $BLR_INT128 && !$d->{scale} ? 'Math::BigInt' : 'Math::BigFloat';
        for my $i ( 0 .. $d->{count} - 1 ) {
            my $v = unpack 'Z*', substr( $data, $i * $size, $size );
            if ($big) {
                $v = $big->new($v);
            }
            else {
                $v =~ s/ +\z// if $chop;
                utf8::decode($v) if $utf8;
            }
            push @flat, $v;
        }
    }

    # the last dimension varies fastest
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

# store nested array references as a new array; returns its id. The elements
# go as text, which the server converts as it converts a string bound to a
# column of their type.
sub _write_array {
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
    my $size  = $max + 2;
    my $bytes = $d->{count} * $size;
    $wrong = 'the array is too large' if !$wrong && $bytes > 2147483647;
    return $sth->set_err( 2, "ARRAY parameter: $wrong", 'HY000' ) if $wrong;

    my $data = pack "(a$size)*", @flat;
    my $sdl  = _array_sdl( $d, $BLR_VARYING, $max, 1 );
    my $id   = DBD::FirebirdFFI::API::alloc(8);
    my $rc   = DBD::FirebirdFFI::API::isc_put_slice( $dbh->{fbffi_status}, $dbh->{fbffi_db},
        $dbh->{fbffi_tr}, $id, length $sdl, DBD::FirebirdFFI::API::addr($sdl), 0, 0, $bytes,
        DBD::FirebirdFFI::API::addr($data) );
    my $quad = DBD::FirebirdFFI::API::peek( $id, 8 );
    DBD::FirebirdFFI::API::mfree($id);
    return $rc ? _error( $sth, $dbh->{fbffi_status} ) : $quad;
}

# (through FETCH: $DBI::rows calls this with the outer handle)
sub rows {
    my ($sth) = @_;
    my $rows = $sth->FETCH('fbffi_rows');
    return defined $rows ? $rows : -1;
}

sub finish {
    my ($sth) = @_;
    my $dbh = _dbh($sth);
    $sth->{fbffi_pending} = undef;
    $sth->{fbffi_values}  = {};
    _close_cursor( $sth, $dbh ) if $sth->{fbffi_open} && $dbh && $dbh->{fbffi_db};
    $sth->{fbffi_open} = 0;
    $sth->STORE( Active => 0 );
    DBD::FirebirdFFI::db::_auto_commit( $dbh, $sth ) if $dbh && $dbh->{fbffi_db};
    return 1;
}

# the attributes of the columns; $meta: with fb_dbi_metadata
my %ATTR = (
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
    return $c->{type} == DBD::FirebirdFFI::API::SQL_DOUBLE() && $c->{scale} < 0;
}

sub _type {
    my ( $c, $meta ) = @_;
    my $type = $c->{type};
    if ($meta) {
        return $c->{subtype} == 1 ? DBI::SQL_LONGVARCHAR() : DBI::SQL_LONGVARBINARY()
            if $type == DBD::FirebirdFFI::API::SQL_BLOB();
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
        _load_names($sth) if DBD::FirebirdFFI::db::_ods($dbh) >= 14;
        my $declared = DBD::FirebirdFFI::db::_declared_precision( $dbh,
            map { defined && length ? $_ : undef } @{$c}{qw(relname name schema)} );
        return $declared if $declared;
        return $NUMERIC_PRECISION{$type} if $NUMERIC_PRECISION{$type};
    }
    return $c->{len}  if $type == DBD::FirebirdFFI::API::SQL_TEXT() || $type == DBD::FirebirdFFI::API::SQL_VARYING();
    return 2147483647 if $type == DBD::FirebirdFFI::API::SQL_BLOB();
    return $DBI_META{$type} ? $DBI_META{$type}[0] : undef;
}

sub FETCH {
    my ( $sth, $attr ) = @_;
    $attr =~ s/^fb_/ib_/;
    if ( my $code = $ATTR{$attr} ) {
        my $dbh  = _dbh($sth);
        my $cols = $sth->{fbffi_auto} ? [] : $sth->{fbffi_cols} || [];
        return $code->( $sth, $cols, $dbh && $dbh->{ib_dbi_metadata} );
    }
    if ( $attr eq 'ParamValues' ) {
        my $values = $sth->{fbffi_values} || {};
        return %$values ? {%$values} : undef;
    }
    return $sth->{$attr} if $attr =~ /^(?:NAME|CursorName|fbffi_rows|ib_\w+)$/;
    return $sth->SUPER::FETCH($attr);
}

sub STORE {
    my ( $sth, $attr, $value ) = @_;
    if ( $attr =~ /^(?:fb|ib)_(\w+)/ ) {
        my $name = $1;
        return $sth->set_err( 2, 'fb_scrollable is an attribute for prepare', 'HY000' )
            if $name eq 'scrollable';
        $value = $value ? 1 : 0 if $name eq 'blob_stream';
        $value = DBD::FirebirdFFI::db::_timeout($value) if $name eq 'timeout';
        delete $sth->{fbffi_dates} if $name eq 'dateformat';
        $sth->{"ib_$name"} = $value;
        return 1;
    }
    return $sth->SUPER::STORE( $attr, $value );
}

# ---- the private methods of the XS driver: $sth->func(..., 'fb_...') ----

sub cancel { return DBD::FirebirdFFI::db::_cancel( _dbh( $_[0] ), $_[0] ) }

# one item of isc_dsql_sql_info, or undef when the server does not know it
sub _sql_info_item {
    my ( $sth, $item ) = @_;
    my $dbh     = _dbh($sth) or return undef;
    my $request = chr($item) . chr( DBD::FirebirdFFI::API::isc_info_end() );
    my $items   = DBD::FirebirdFFI::API::info_call( 1024, sub {
        my ( $size, $buf ) = @_;
        return DBD::FirebirdFFI::API::isc_dsql_sql_info( $dbh->{fbffi_status},
            $sth->{fbffi_stmt}, length $request, DBD::FirebirdFFI::API::addr($request),
            $size, $buf );
    } );
    if ( !$items ) {
        _error( $sth, $dbh->{fbffi_status} );
        return undef;
    }
    return @$items && $items->[0][0] == $item ? $items->[0][1] : undef;
}

# the detailed (explained) plan needs Firebird 3.0
sub fb_plan {
    my ( $sth, $detailed ) = @_;
    return undef unless $sth->{fbffi_stmt};
    my $plan = _sql_info_item( $sth, $detailed
        ? DBD::FirebirdFFI::API::isc_info_sql_explain_plan()
        : DBD::FirebirdFFI::API::isc_info_sql_get_plan() );
    return defined $plan ? "$plan\n" : undef;
}
*ib_plan = \&fb_plan;

my @STMT_TYPE = ( undef, qw(select insert update delete ddl get_segment put_segment
    exec_procedure start_trans commit rollback select_for_upd set_generator savepoint) );

sub fb_statement_info {
    my ($sth) = @_;
    return undef unless $sth->{fbffi_stmt};
    my $type = $sth->{fbffi_type};
    my %info = ( type => defined $STMT_TYPE[$type] ? $STMT_TYPE[$type] : $type );

    # (what the server does not know stays away)
    for ( [ plan => 22 ], [ explain_plan => 26 ], [ timeout_user => 28, 1 ],
        [ timeout_run => 29, 1 ], [ exec_path_blr_text => 32 ] )
    {
        my ( $name, $item, $is_int ) = @$_;
        my $value = _sql_info_item( $sth, $item );
        return undef if $sth->err;
        next unless defined $value;
        if   ($is_int) { $value = DBD::FirebirdFFI::API::vax_int($value) }
        else           { $value =~ s/\A\n+// }
        $info{$name} = $value;
    }
    return \%info;
}

# free the statement on the server and the memory of its descriptors
sub _drop {
    my ($sth) = @_;
    my $dbh = $sth->{fbffi_dbh};
    if ( $sth->{fbffi_stmt} && $dbh && $dbh->{fbffi_db} ) {
        _close_cursor( $sth, $dbh ) if $sth->{fbffi_scroll};
        DBD::FirebirdFFI::API::isc_dsql_free_statement( $dbh->{fbffi_status}, $sth->{fbffi_stmt},
            DBD::FirebirdFFI::API::DSQL_drop() );
    }
    DBD::FirebirdFFI::API::mfree( delete $sth->{$_} ) for qw(fbffi_stmt fbffi_in fbffi_out fbffi_row);
    $sth->{fbffi_open} = 0;
}

sub DESTROY {
    my ($sth) = @_;
    my $dbh = $sth->{fbffi_dbh};
    return if $sth->FETCH('InactiveDestroy');    # a forked child's copy
    if ($dbh) {
        # (commits under AutoCommit, as finish does)
        $sth->finish if $dbh->{fbffi_db} && $sth->FETCH('Active');
        delete $dbh->{fbffi_sths}{ Scalar::Util::refaddr($sth) };
    }
    _drop($sth);
}

1;

__END__

=head1 NAME

DBD::FirebirdFFI - DBI driver for Firebird through FFI (prototype)

=head1 SYNOPSIS

  use DBI;

  my $dbh = DBI->connect(
      'dbi:FirebirdFFI:db=/var/lib/firebird/data/test.fdb;host=localhost;fb_charset=UTF8',
      'SYSDBA', 'masterkey', { RaiseError => 1, fb_enable_utf8 => 1 } );

  my $sth = $dbh->prepare('SELECT id, name FROM people WHERE id > ?');
  $sth->execute(10);
  while ( my $row = $sth->fetchrow_arrayref ) { ... }

=head1 DESCRIPTION

B<This is a prototype.> DBD::FirebirdFFI is a second backend for
L<DBD::Firebird>: it calls the Firebird client library (F<libfbclient> or
F<fbclient.dll>) at run time through L<FFI::Platypus>, so it needs neither a
C compiler nor the Firebird headers, only the client library and
FFI::Platypus. It uses the same calls as the XS driver (the ISC API:
C<isc_attach_database>, C<isc_dsql_*>, BLOB segments).

The two drivers share their Perl side (F<DBD/Firebird/Common.pm>), and the
test suite of the XS driver runs through this one too. What
L<DBD::Firebird> documents works here, with the same C<fb_> (or C<ib_>)
names: the DSN and connection options, the attributes of database and
statement handles, the date and time formats, the catalog methods,
C<get_info>, C<last_insert_id>, C<RETURNING>, and the methods
C<fb_database_info>, C<fb_tx_info>, C<fb_set_tx_param>,
C<fb_prepare_transaction>, C<fb_cancel>, C<fb_drop_database>, C<fb_plan>,
C<fb_statement_info> and C<cancel>. Only the name of the driver in the DSN
changes. The class methods C<create_database>, C<gfix>, C<service> (the
services API, L<DBD::Firebird::Service>), C<fb_api_ver>,
C<client_version>, C<client_major_version> and C<client_minor_version> are
there too, as in C<< DBD::FirebirdFFI->create_database( { ... } ) >>.

=head2 Installing it without a compiler

DBD::FirebirdFFI is installed with DBD::Firebird. Where that cannot be
built, because there is no C compiler or no Firebird headers, install only
this driver:

  cpanm --configure-args=--ffi DBD::Firebird

or, in the unpacked distribution, C<perl Makefile.PL --ffi>.

=head2 Scrollable cursors

L<DBD::Firebird/SCROLLABLE CURSORS> work, with a Firebird 4.0 or later client
library (no headers are needed) and, over the network, a Firebird 5.0 or later
server. They use the object-oriented API of the client library.

=head2 Batches

C<execute_array> sends the rows in batches, as in
L<DBD::Firebird/BATCH EXECUTION>, with a Firebird 4.0 or later client library
(no headers are needed) and server; otherwise one by one. (since 1.78)

=head2 Events

L<DBD::Firebird/EVENT ALERT SUPPORT> works, with event handles of the class
C<DBD::FirebirdFFI::Event>. C<fb_wait_event> works everywhere.

C<fb_register_callback> works on Linux, and on other Unix systems with a Perl
built without threads; not on Windows, where it is an error.
C<< DBD::FirebirdFFI->event_callbacks >> is true where it works.

A callback runs in the thread of the program, between two Perl operations,
and not in a thread of Firebird as with the XS driver. It comes with the
signal C<SIGIO>: the driver sets C<$SIG{IO}> (a handler set before is still
called for other signals) and the program must not change it after that. A
long call, such as a query, ends before the callback runs, and C<sleep> ends
early. A callback may run in the middle of a method of a database handle: do
not use the same connection in it. If it dies, that is a warning and it is
not called again.

=head2 Differences

The objects of L<DBD::Firebird/STREAMING BLOBS> are of the class
C<DBD::FirebirdFFI::Blob>, with the same methods.

A C<NUMERIC> or C<DECIMAL> value, also as an element of an array, is always
a string with all the digits of its scale, such as C<-3.50>. The XS driver
returns those of up to 9 digits as a floating point number, C<-3.5>.

Most parameter values go to the server as text, which converts them to the
column's type, so an invalid number or date is the server's error, with its
message.

=head1 THE CLIENT LIBRARY

The driver looks for it in this order: the C<DBD_FIREBIRDFFI_LIB>
environment variable (the path of the library file); the F<lib> directory
under C<FIREBIRD_HOME> or C<FIREBIRD>; the system's places, as
L<FFI::CheckLib> finds them (C<PATH> on Windows).

=head1 SPEED

Each call to the client library costs more through FFI than from C, and
the values are converted in Perl. F<eg/ffi-bench.pl> compares the two
drivers; see F<ROADMAP.md> for its results.

=head1 SEE ALSO

L<DBD::Firebird>, L<FFI::Platypus>

=cut
