#
#   DBD::FirebirdRust - a prototype of a DBI driver for Firebird on rsfbclient
#
#   You may distribute under the terms of either the GNU General Public
#   License or the Artistic License, as specified in the Perl README file.
#

package DBD::FirebirdRust;

use 5.010;
use strict;
use warnings;

use DBI 1.41 ();
use Scalar::Util ();
use File::Spec ();
use FFI::Platypus 2.00;
use DBD::Firebird::Common ();

our $VERSION = '0.01';

our $drh;
our $err    = 0;
our $errstr = q{};
our $state  = q{};

# the library of rust/: $DBD_FIREBIRD_RUST_LIB, or the one cargo built next
# to this file (rust/target/release)
our $LIB = $ENV{DBD_FIREBIRD_RUST_LIB} || do {
    my ( $vol, $dir ) = File::Spec->splitpath( File::Spec->rel2abs(__FILE__) );
    File::Spec->catpath( $vol, File::Spec->catdir( $dir, File::Spec->updir, File::Spec->updir,
        qw(target release) ), $^O eq 'darwin' ? 'libfbrust.dylib' : 'libfbrust.so' );
};

our $ffi = FFI::Platypus->new( api => 2, lib => $LIB );
$ffi->attach( [ fbr_error => '_error' ] => ['int*'] => 'string' );
$ffi->attach( [ fbr_connect => '_connect' ] => [qw(string uint16 string string string string int int)] => 'opaque' );
$ffi->attach( [ fbr_disconnect => '_disconnect' ] => ['opaque'] => 'int' );
$ffi->attach( [ fbr_end => '_end_tr' ] => [qw(opaque int)] => 'int' );
$ffi->attach( [ fbr_in_tr => '_in_tr' ] => ['opaque'] => 'int' );
$ffi->attach( [ fbr_prepare => '_prepare' ] => [qw(opaque string size_t)] => 'opaque' );
$ffi->attach( [ fbr_stmt_info => '_stmt_info' ] => [qw(opaque int* int*)] => 'int' );
$ffi->attach( [ fbr_describe => '_describe' ] => [qw(opaque int int int[5] opaque* size_t* opaque* size_t*)] => 'int' );
$ffi->attach( [ fbr_execute => '_execute' ] => [qw(opaque string size_t)] => 'sint64' );
$ffi->attach( [ fbr_fetch => '_fetch' ] => [qw(opaque opaque* size_t*)] => 'int' );
$ffi->attach( [ fbr_close => '_close' ] => ['opaque'] => 'int' );
$ffi->attach( [ fbr_free => '_free' ] => [qw(opaque int)] => 'void' );
$ffi->attach( [ fbr_immediate => '_immediate' ] => [qw(opaque string size_t)] => 'int' );

sub driver {
    return $drh if $drh;
    my ( $class, $attr ) = @_;
    $drh = DBI::_new_drh(
        "${class}::dr",
        {   Name        => 'FirebirdRust',
            Version     => $VERSION,
            Err         => \$err,
            Errstr      => \$errstr,
            State       => \$state,
            Attribution => 'DBD::FirebirdRust (prototype)',
        }
    );
    return $drh;
}

sub CLONE { undef $drh }

sub client_version { return 'rsfbclient (pure Rust)' }

# the error of the last call that failed, to $h; returns nothing
sub _fail {
    my ($h) = @_;
    my $code = 0;
    my $msg  = _error( \$code ) // 'unknown error';
    $msg =~ s/\s+\z//;
    $h->set_err( $code || -1, $msg, 'HY000' );
    return;
}

# the bytes at an address
sub _bytes {
    my ( $p, $len ) = @_;
    return q{} unless $len;
    return $ffi->cast( opaque => "string($len)", $p );
}

# ----------------------------------------------------------------------

package DBD::FirebirdRust::dr;

use strict;
use warnings;

our $imp_data_size = 0;

sub connect {
    my ( $drh, $dsn, $user, $pass, $attr ) = @_;
    $attr = DBD::Firebird::Common::_ib_names( $attr || {} );

    my $p = {};
    DBD::Firebird::Common->_OdbcParse( $dsn, $p, \@DBD::Firebird::Common::DSN_KEYS );
    $p = DBD::Firebird::Common::_ib_names($p);
    my $db = $p->{database} || $ENV{ISC_DATABASE};
    return $drh->set_err( -1, 'no database in the DSN', 'HY000' )
        unless defined $db && length $db;

    # the client speaks TCP only: host[/port]:path, host= and port=, or localhost
    my ( $host, $port ) = ( $p->{host}, $p->{port} );
    if ( $db =~ m{^([^:/\\]{2,})(?:/(\d+))?:(.+)\z}s ) {
        ( $host, $port, $db ) = ( $1, $2 // $port, $3 );
    }
    $host = 'localhost' unless defined $host && length $host;

    $user = $ENV{ISC_USER}     unless defined $user && length $user;
    $pass = $ENV{ISC_PASSWORD} unless defined $pass && length $pass;
    my $option  = sub { defined $p->{ $_[0] } ? $p->{ $_[0] } : $attr->{ $_[0] } };
    my $dialect = $option->('ib_dialect') || 3;
    utf8::encode($_) for grep { defined && utf8::is_utf8($_) } $db, $user, $pass;

    my $conn = DBD::FirebirdRust::_connect( $host, $port || 0, $db, $user // 'SYSDBA', $pass // q{},
        $option->('ib_role'), $dialect, 1 )
        or return DBD::FirebirdRust::_fail($drh);

    my ($name) = $dsn =~ /(db=[^;]+)/;
    $name ||= "db=$db";
    my ( $outer, $dbh ) = DBI::_new_dbh( $drh, { Name => $name } );
    $dbh->{fbrs_conn}      = $conn;
    $dbh->{ib_charset}     = 'UTF8';
    $dbh->{ib_enable_utf8} = $option->('ib_enable_utf8') ? 1 : 0;
    $dbh->STORE( Active => 1 );
    return $outer;
}

sub data_sources { return () }

sub disconnect_all { }

# ----------------------------------------------------------------------

package DBD::FirebirdRust::db;

use strict;
use warnings;

our $imp_data_size = 0;

sub _end {
    my ( $dbh, $commit ) = @_;
    my $conn = $dbh->{fbrs_conn} or return 1;
    return 1 unless DBD::FirebirdRust::_in_tr($conn);

    # the cursors of the transaction go with it
    for my $sth ( grep {defined} values %{ $dbh->{fbrs_sths} || {} } ) {
        $sth->finish if $sth->{fbrs_open};
    }
    return DBD::FirebirdRust::_end_tr( $conn, $commit ? 1 : 0 ) < 0 ? DBD::FirebirdRust::_fail($dbh) : 1;
}

sub commit {
    my ($dbh) = @_;
    if ( $dbh->FETCH('AutoCommit') ) {
        warn "commit ineffective with AutoCommit enabled\n" if $dbh->FETCH('Warn');
        return 1;
    }
    return _end( $dbh, 1 );
}

sub rollback {
    my ($dbh) = @_;
    if ( $dbh->FETCH('AutoCommit') ) {
        warn "rollback ineffective with AutoCommit enabled\n" if $dbh->FETCH('Warn');
        return 1;
    }
    return _end( $dbh, 0 );
}

sub prepare {
    my ( $dbh, $statement, $attr ) = @_;
    my $sql = $statement;
    utf8::encode($sql) if utf8::is_utf8($sql);
    my $st = DBD::FirebirdRust::_prepare( $dbh->{fbrs_conn}, $sql, length $sql )
        or return DBD::FirebirdRust::_fail($dbh);

    my ( $nparams, $ncols ) = ( 0, 0 );
    my $type = DBD::FirebirdRust::_stmt_info( $st, \$nparams, \$ncols );
    my @cols;
    for my $i ( 0 .. $ncols - 1 ) {
        my @d = (0) x 5;
        my ( $np, $nl, $rp, $rl );
        DBD::FirebirdRust::_describe( $st, 0, $i, \@d, \$np, \$nl, \$rp, \$rl );
        push @cols, {
            type => $d[0], subtype => $d[1], scale => $d[2], len => $d[3], nullable => $d[4],
            name => DBD::FirebirdRust::_bytes( $np, $nl ), relname => DBD::FirebirdRust::_bytes( $rp, $rl ),
        };
    }

    my ( $outer, $sth ) = DBI::_new_sth( $dbh, { Statement => $statement } );
    $sth->{fbrs_st}      = $st;
    $sth->{fbrs_dbh}     = $dbh;
    $sth->{fbrs_type}    = $type;
    $sth->{fbrs_cols}    = \@cols;
    $sth->{fbrs_ncols}   = $ncols;
    $sth->{fbrs_nparams} = $nparams;
    $sth->{fbrs_params}  = [];
    $sth->STORE( NUM_OF_PARAMS => $nparams );
    $sth->STORE( NUM_OF_FIELDS => $ncols );
    $sth->{NAME}     = [ map { $_->{name} } @cols ];
    $sth->{NULLABLE} = [ map { $_->{nullable} } @cols ];
    Scalar::Util::weaken( $dbh->{fbrs_sths}{"$sth"} = $sth );

    for my $name ( grep {/^[A-Z]/} keys %{ $attr || {} } ) {
        $outer->{$name} = $attr->{$name};
    }
    return $outer;
}

sub ping {
    my ($dbh) = @_;
    return 0 unless $dbh->FETCH('Active') && $dbh->{fbrs_conn};
    my $sth = $dbh->prepare('SELECT 1 FROM RDB$DATABASE') or return 0;
    my $ok = $sth->execute && $sth->fetch ? 1 : 0;
    $sth->finish;
    return $ok;
}

sub disconnect {
    my ($dbh) = @_;
    return 1 unless $dbh->FETCH('Active');
    my $ok = _end( $dbh, $dbh->FETCH('AutoCommit') ? 1 : 0 );
    for my $sth ( grep {defined} values %{ $dbh->{fbrs_sths} || {} } ) {
        DBD::FirebirdRust::_free( delete $sth->{fbrs_st}, 1 ) if $sth->{fbrs_st};
    }
    my $conn = delete $dbh->{fbrs_conn};
    $ok &&= DBD::FirebirdRust::_disconnect($conn) < 0 ? DBD::FirebirdRust::_fail($dbh) : 1;
    $dbh->STORE( Active => 0 );
    return $ok;
}

sub STORE {
    my ( $dbh, $attr, $value ) = @_;
    if ( $attr eq 'AutoCommit' ) {
        my $on = $value ? 1 : 0;
        _end( $dbh, 1 ) or return if $on && !$dbh->{fbrs_autocommit} && $dbh->FETCH('Active');
        $dbh->{fbrs_autocommit} = $on;
        return 1;
    }
    if ( $attr =~ /^(?:fbrs_|ib_)/ ) {
        $dbh->{$attr} = $value;
        return 1;
    }
    return $dbh->SUPER::STORE( $attr, $value );
}

sub FETCH {
    my ( $dbh, $attr ) = @_;
    return $dbh->{fbrs_autocommit} if $attr eq 'AutoCommit';
    return $dbh->{$attr} if $attr =~ /^(?:fbrs_|ib_)/;
    return $dbh->SUPER::FETCH($attr);
}

sub DESTROY {
    my ($dbh) = @_;
    eval { $dbh->disconnect } if $dbh->FETCH('Active');
    return;
}

# ----------------------------------------------------------------------

package DBD::FirebirdRust::st;

use strict;
use warnings;

our $imp_data_size = 0;

sub bind_param {
    my ( $sth, $n, $value, $attr ) = @_;
    return $sth->set_err( -1, "Illegal parameter number $n", 'HY000' )
        unless $n =~ /^\d+\z/ && $n >= 1 && $n <= $sth->{fbrs_nparams};
    $sth->{fbrs_params}[ $n - 1 ] = $value;
    return 1;
}

sub execute {
    my ( $sth, @values ) = @_;
    my $dbh = $sth->{fbrs_dbh};
    if (@values) {
        return $sth->set_err( -1,
            sprintf( 'called with %d bind variables when %d are needed', scalar @values, $sth->{fbrs_nparams} ),
            'HY000' )
            unless @values == $sth->{fbrs_nparams};
    }
    else {
        @values = @{ $sth->{fbrs_params} };
        $#values = $sth->{fbrs_nparams} - 1;
    }
    $sth->finish if $sth->{fbrs_open};

    # the parameters in one buffer: the NULL flags, then each value with its length
    my $buf = join q{}, map { defined ? "\0" : "\1" } @values;
    for (@values) {
        my $v = $_ // q{};
        utf8::encode($v) if utf8::is_utf8($v);
        $buf .= pack 'V/a*', $v;
    }
    my $rows = DBD::FirebirdRust::_execute( $sth->{fbrs_st}, $buf, length $buf );
    return DBD::FirebirdRust::_fail($sth) if $rows < 0;

    if ( $sth->{fbrs_ncols} ) {
        my $select = $sth->{fbrs_type} == 1 || $sth->{fbrs_type} == 12;
        $rows = -1 if $select;
        $sth->{fbrs_utf8} = $dbh->{ib_enable_utf8};
        $sth->{fbrs_chop} = $sth->FETCH('ChopBlanks');
        $sth->{fbrs_unpack} = "a$sth->{fbrs_ncols} (V/a*)$sth->{fbrs_ncols}";
        $sth->{fbrs_open} = 1;
        $sth->STORE( Active => 1 );
    }
    elsif ( $dbh->{fbrs_autocommit} ) {
        DBD::FirebirdRust::db::_end( $dbh, 1 ) or return;
    }
    $sth->{fbrs_rows} = $rows;
    return $rows == 0 ? '0E0' : $rows;
}

sub fetch {
    my ($sth) = @_;
    return unless $sth->{fbrs_open};
    my ( $p, $len );
    my $r = DBD::FirebirdRust::_fetch( $sth->{fbrs_st}, \$p, \$len );
    if ( $r <= 0 ) {

        # (finish first: DBI clears the error of the handle in each method)
        $sth->finish;
        DBD::FirebirdRust::_fail($sth) if $r < 0;
        return;
    }
    my ( $nulls, @row ) = unpack $sth->{fbrs_unpack}, $DBD::FirebirdRust::ffi->cast( opaque => "string($len)", $p );
    if ( $nulls =~ tr/\1// ) {
        $row[$_] = undef for grep { vec( $nulls, $_, 8 ) } 0 .. $#row;
    }
    if ( $sth->{fbrs_utf8} ) {
        for my $i ( 0 .. $#row ) {
            next unless defined $row[$i];
            my $c = $sth->{fbrs_cols}[$i];
            utf8::decode( $row[$i] ) unless $c->{type} == 520 && $c->{subtype} != 1;
        }
    }
    if ( $sth->{fbrs_chop} ) {
        s/\s+\z// for grep {defined} @row;
    }
    $sth->{fbrs_rows} = $sth->{fbrs_rows} < 0 ? 1 : $sth->{fbrs_rows} + 1;
    return $sth->_set_fbav( \@row );
}
*fetchrow_arrayref = \&fetch;

sub rows { return $_[0]{fbrs_rows} // -1 }

sub finish {
    my ($sth) = @_;
    return 1 unless $sth->{fbrs_open};
    $sth->{fbrs_open} = 0;
    DBD::FirebirdRust::_close( $sth->{fbrs_st} ) if $sth->{fbrs_st};
    $sth->STORE( Active => 0 );
    my $dbh = $sth->{fbrs_dbh};
    DBD::FirebirdRust::db::_end( $dbh, 1 )
        if $dbh->{fbrs_autocommit} && !grep { $_ && $_ != $sth && $_->{fbrs_open} }
        values %{ $dbh->{fbrs_sths} };
    return 1;
}

sub FETCH {
    my ( $sth, $attr ) = @_;
    return $sth->{$attr} if $attr =~ /^fbrs_/ || $attr eq 'NAME' || $attr eq 'NULLABLE';
    return $sth->SUPER::FETCH($attr);
}

sub STORE {
    my ( $sth, $attr, $value ) = @_;
    if ( $attr =~ /^fbrs_/ || $attr eq 'NAME' || $attr eq 'NULLABLE' ) {
        $sth->{$attr} = $value;
        return 1;
    }
    return $sth->SUPER::STORE( $attr, $value );
}

sub DESTROY {
    my ($sth) = @_;
    my $dbh = $sth->{fbrs_dbh};
    delete $dbh->{fbrs_sths}{"$sth"} if $dbh;
    DBD::FirebirdRust::_free( delete $sth->{fbrs_st}, $dbh && $dbh->{fbrs_conn} ? 1 : 0 )
        if $sth->{fbrs_st};
    return;
}

1;

__END__

=head1 NAME

DBD::FirebirdRust - a prototype of a DBI driver for Firebird on rsfbclient

=head1 SYNOPSIS

    use DBI;
    my $dbh = DBI->connect( 'dbi:FirebirdRust:db=localhost:/data/test.fdb', $user, $password );

=head1 DESCRIPTION

A prototype, for item 11 of the road map of DBD::Firebird: the calls of the
driver go to L<rsfbclient|https://github.com/fernandobatels/rsfbclient>, a
Firebird client in Rust that speaks the wire protocol itself, through a
small library with a C ABI (F<rust/src/lib.rs>) that L<FFI::Platypus>
calls. It needs no Firebird client library, and it is not installed with
DBD::Firebird.

It has attachments, transactions (AutoCommit, commit, rollback), statements
with parameters, and BLOBs (read whole, written from a value). The DSN and
the names of the connection attributes are those of DBD::Firebird; the
database is reached over TCP (C<host[/port]:path>, C<localhost> by default),
in UTF8. Values come as text; dates are ISO 8601.

=head1 BUILDING

    cd rust && cargo build --release

=cut
