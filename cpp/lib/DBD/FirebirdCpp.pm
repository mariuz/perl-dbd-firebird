#
#   DBD::FirebirdCpp - a prototype of a DBI driver for Firebird on fb-cpp
#
#   You may distribute under the terms of either the GNU General Public
#   License or the Artistic License, as specified in the Perl README file.
#

package DBD::FirebirdCpp;

use 5.010;
use strict;
use warnings;

use DBI 1.41 ();
use Scalar::Util ();
use DBD::Firebird::Common ();

our $VERSION = '0.01';

require XSLoader;
XSLoader::load( 'DBD::FirebirdCpp', $VERSION );

our $drh;
our $err    = 0;
our $errstr = q{};
our $state  = q{};

sub driver {
    return $drh if $drh;
    my ( $class, $attr ) = @_;
    $drh = DBI::_new_drh(
        "${class}::dr",
        {   Name        => 'FirebirdCpp',
            Version     => $VERSION,
            Err         => \$err,
            Errstr      => \$errstr,
            State       => \$state,
            Attribution => 'DBD::FirebirdCpp (prototype)',
        }
    );
    return $drh;
}

sub CLONE { undef $drh }

sub client_version { return DBD::FirebirdCpp::API::version() }

# run a call of the API; an error goes to $h, and the call returns nothing
sub _call {
    my ( $h, $code ) = @_;
    my @r = eval { $code->() };
    return wantarray ? @r : $r[0] unless $@;
    my $e = $@;
    if ( ref $e && ref $e eq 'DBD::FirebirdCpp::API::Error' ) {
        ( my $msg = $e->{message} ) =~ s/\s+\z//;
        $h->set_err( $e->{code} || -1, $msg, $e->{state} || 'HY000' );
    }
    else {
        $h->set_err( -1, "$e", 'HY000' );
    }
    return;
}

# ----------------------------------------------------------------------

package DBD::FirebirdCpp::dr;

use strict;
use warnings;

our $imp_data_size = 0;

sub connect {
    my ( $drh, $dsn, $user, $pass, $attr ) = @_;
    $attr = DBD::Firebird::Common::_ib_names( $attr || {} );

    # the DSN as the other drivers read it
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
    utf8::encode($_) for grep { defined && utf8::is_utf8($_) } $db, $user, $pass;

    my $att = DBD::FirebirdCpp::_call(
        $drh,
        sub {
            DBD::FirebirdCpp::API::attach( $db, $user, $pass, $option->('ib_role'),
                $charset, $dialect, undef, 0 );
        }
    ) or return;

    my ($name) = $dsn =~ /(db=[^;]+)/;
    $name ||= "db=$db";
    my ( $outer, $dbh ) = DBI::_new_dbh( $drh, { Name => $name } );
    $dbh->{fbcpp_att}      = $att;
    $dbh->{fbcpp_dialect}  = $dialect;
    $dbh->{ib_charset}     = $charset;
    $dbh->{ib_enable_utf8} = 0;
    $dbh->STORE( Active => 1 );
    return $outer;
}

sub data_sources { return () }

sub disconnect_all { }

# ----------------------------------------------------------------------

package DBD::FirebirdCpp::db;

use strict;
use warnings;

our $imp_data_size = 0;

# the transaction; one is started when none is
sub _tr {
    my ($dbh) = @_;
    return $dbh->{fbcpp_tr} if $dbh->{fbcpp_tr};
    my $tr = DBD::FirebirdCpp::_call( $dbh,
        sub { DBD::FirebirdCpp::API::Tr->start( $dbh->{fbcpp_att}, undef ) } )
        or return;
    return $dbh->{fbcpp_tr} = $tr;
}

sub _end {
    my ( $dbh, $commit ) = @_;
    my $tr = $dbh->{fbcpp_tr} or return 1;

    # the cursors of the transaction go with it
    for my $sth ( grep {defined} values %{ $dbh->{fbcpp_sths} || {} } ) {
        $sth->finish if $sth->{fbcpp_open};
    }
    my $ok = DBD::FirebirdCpp::_call( $dbh, sub { $commit ? $tr->commit(0) : $tr->rollback(0); 1 } );
    delete $dbh->{fbcpp_tr} if $ok;
    return $ok;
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
    my $ib = DBD::Firebird::Common::_ib_names( $attr || {} );    # fb_scrollable is ib_scrollable
    my $scrollable = $ib->{ib_scrollable} ? 1 : 0;
    my $tr = _tr($dbh) or return;
    my $sql = $statement;
    utf8::encode($sql) if utf8::is_utf8($sql);
    my $st = DBD::FirebirdCpp::_call( $dbh,
        sub { DBD::FirebirdCpp::API::St->prepare( $dbh->{fbcpp_att}, $tr, $sql, $dbh->{fbcpp_dialect}, $scrollable ) } )
        or return;
    return $dbh->set_err( 2, 'fb_scrollable needs a SELECT statement (without FOR UPDATE)', 'HY000' )
        if $scrollable && $st->type != 1;

    my ( $outer, $sth ) = DBI::_new_sth( $dbh, { Statement => $statement } );
    my $cols = $st->columns;
    $sth->{fbcpp_st}     = $st;
    $sth->{fbcpp_dbh}    = $dbh;
    $sth->{fbcpp_cols}   = $cols;
    $sth->{fbcpp_params} = [];
    $sth->{fbcpp_nparams} = @{ $st->params };
    $sth->{fbcpp_ptypes}  = [ map { $_->{type} } @{ $st->params } ];
    $sth->{ib_scrollable} = $scrollable;
    $sth->STORE( NUM_OF_PARAMS => $sth->{fbcpp_nparams} );
    $sth->STORE( NUM_OF_FIELDS => scalar @$cols );
    $sth->{NAME}     = [ map { length $_->{alias} ? $_->{alias} : $_->{name} } @$cols ];
    $sth->{NULLABLE} = [ map { $_->{nullable} } @$cols ];
    Scalar::Util::weaken( $dbh->{fbcpp_sths}{"$sth"} = $sth );

    # the attributes of DBI (ChopBlanks, ...) given to prepare
    for my $name ( grep {/^[A-Z]/} keys %{ $attr || {} } ) {
        $outer->{$name} = $attr->{$name};
    }
    return $outer;
}

sub ping {
    my ($dbh) = @_;
    return 0 unless $dbh->FETCH('Active') && $dbh->{fbcpp_att};
    my $ok = eval { $dbh->{fbcpp_att}->info( "\x{1b}\x{01}", 16 ); 1 };    # isc_info_ods_version
    return $ok ? 1 : 0;
}

sub disconnect {
    my ($dbh) = @_;
    return 1 unless $dbh->FETCH('Active');
    my $ok = 1;
    if ( $dbh->{fbcpp_tr} ) {
        $ok = _end( $dbh, $dbh->FETCH('AutoCommit') ? 1 : 0 );
    }
    $ok &&= DBD::FirebirdCpp::_call( $dbh, sub { $dbh->{fbcpp_att}->detach; 1 } );
    $dbh->STORE( Active => 0 );
    return $ok;
}

sub STORE {
    my ( $dbh, $attr, $value ) = @_;
    if ( $attr eq 'AutoCommit' ) {
        my $on = $value ? 1 : 0;

        # turning AutoCommit on commits what is open
        _end( $dbh, 1 ) or return if $on && !$dbh->{fbcpp_autocommit} && $dbh->FETCH('Active');
        $dbh->{fbcpp_autocommit} = $on;
        $dbh->{AutoCommit}       = $on;
        return 1;
    }
    if ( $attr =~ /^(?:fbcpp_|ib_)/ ) {
        $dbh->{$attr} = $value;
        return 1;
    }
    return $dbh->SUPER::STORE( $attr, $value );
}

sub FETCH {
    my ( $dbh, $attr ) = @_;
    return $dbh->{fbcpp_autocommit} if $attr eq 'AutoCommit';
    return $dbh->{$attr} if $attr =~ /^(?:fbcpp_|ib_)/;
    return $dbh->SUPER::FETCH($attr);
}

sub DESTROY {
    my ($dbh) = @_;
    if ( $dbh->FETCH('Active') ) {
        eval { $dbh->disconnect };
    }
    return;
}

# ----------------------------------------------------------------------

package DBD::FirebirdCpp::st;

use strict;
use warnings;

our $imp_data_size = 0;

# fb_scroll and execute_array (in batches), from DBD::Firebird::Common: they
# call _scroll_set, _batch_usable and _batch_execute
DBD::Firebird::Common->install_st(__PACKAGE__);

sub bind_param {
    my ( $sth, $n, $value, $attr ) = @_;
    return $sth->set_err( -1, "Illegal parameter number $n", 'HY000' )
        unless $n =~ /^\d+\z/ && $n >= 1 && $n <= $sth->{fbcpp_nparams};
    $sth->{fbcpp_params}[ $n - 1 ] = $value;
    return 1;
}

# called for each row of an insert: no method of DBI and no closure on the
# way to the call of the API
sub execute {
    my ( $sth, @values ) = @_;
    my $dbh = $sth->{fbcpp_dbh};
    if (@values) {
        return $sth->set_err( -1,
            sprintf( 'called with %d bind variables when %d are needed', scalar @values, $sth->{fbcpp_nparams} ),
            'HY000' )
            unless @values == $sth->{fbcpp_nparams};
    }
    else {
        @values = @{ $sth->{fbcpp_params} };
    }
    $sth->finish if $sth->{fbcpp_open};
    my $tr = $dbh->{fbcpp_tr} || DBD::FirebirdCpp::db::_tr($dbh) or return;
    my $st = $sth->{fbcpp_st};
    for (@values) {
        utf8::encode($_) if defined && utf8::is_utf8($_);    # a copy: @values is ours
    }

    my $rows;
    my $fields = @{ $sth->{fbcpp_cols} };
    $rows = eval { $st->execute( $tr, \@values ); $fields && _is_select($st) ? -1 : $st->affected };
    unless ( defined $rows ) {
        my $e = $@;
        return DBD::FirebirdCpp::_call( $sth, sub { die $e } );
    }
    if ($fields) {

        # what fetch reads each row, read once: the transaction and the options
        $sth->{fbcpp_tr}   = $tr;
        $sth->{fbcpp_utf8} = $dbh->{ib_enable_utf8} ? 1 : 0;
        $sth->{fbcpp_chop} = $sth->FETCH('ChopBlanks');
        $sth->{fbcpp_open} = 1;
        $sth->STORE( Active => 1 );
    }
    elsif ( $dbh->{fbcpp_autocommit} ) {
        DBD::FirebirdCpp::db::_end( $dbh, 1 ) or return;
    }
    $sth->{fbcpp_rows} = $rows;
    return $rows == 0 ? '0E0' : $rows;
}

# isc_info_sql_stmt_select, isc_info_sql_stmt_select_for_upd
sub _is_select { my $t = $_[0]->type; return $t == 1 || $t == 12 }

# a row: no method of DBI and no closure here, it is called for each row
sub fetch {
    my ($sth) = @_;
    return unless $sth->{fbcpp_open};
    my $row;
    if ( $sth->{ib_scrollable} ) {

        # where fb_scroll moves the cursor, or the next row; at the end the
        # cursor stays open, and can move back
        my ( $op, $n ) = @{ delete $sth->{fbcpp_scroll_to} || [ 0, 0 ] };
        $row = eval { $sth->{fbcpp_st}->scroll( $sth->{fbcpp_tr}, $op, $n, $sth->{fbcpp_utf8} ) };
        unless ($row) {
            my $e = $@;
            DBD::FirebirdCpp::_call( $sth, sub { die $e } ) if $e;
            return;
        }
    }
    else {
        $row = eval { $sth->{fbcpp_st}->fetch( $sth->{fbcpp_tr}, $sth->{fbcpp_utf8} ) };
    }
    unless ($row) {
        my $e = $@;
        DBD::FirebirdCpp::_call( $sth, sub { die $e } ) if $e;
        $sth->finish;
        return;
    }
    $sth->{fbcpp_rows} = $sth->{fbcpp_rows} < 0 ? 1 : $sth->{fbcpp_rows} + 1;
    if ( $sth->{fbcpp_chop} ) {
        s/\s+\z// for grep {defined} @$row;
    }
    return $sth->_set_fbav($row);
}
*fetchrow_arrayref = \&fetch;

sub rows { return $_[0]{fbcpp_rows} // -1 }

# fb_scroll: where the next fetch goes (an operation of Common's %SCROLL)
sub _scroll_set {
    my ( $sth, $op, $n ) = @_;
    return $sth->set_err( 2, $sth->{ib_scrollable}
        ? 'fb_scroll: the statement has no open cursor (execute it first)'
        : 'fb_scroll: the statement was not prepared with fb_scrollable', 'HY000' )
        unless $sth->{ib_scrollable} && $sth->{fbcpp_open};
    $sth->{fbcpp_scroll_to} = [ $op, $op >= 4 ? $n : 0 ];
    return 1;
}

# INSERT, UPDATE and DELETE (types 2, 3 and 4) with parameters and without
# BLOBs (520) or arrays (540) among them, nor RETURNING
sub _batch_usable {
    my ($sth) = @_;
    my $dbh = $sth->{fbcpp_dbh};
    return 0 if $dbh->{fbcpp_no_batch} || @{ $sth->{fbcpp_cols} } || !$sth->{fbcpp_nparams};
    my $type = $sth->{fbcpp_st}->type;
    return 0 unless $type == 2 || $type == 3 || $type == 4;
    return 0 if grep { $_ == 520 || $_ == 540 } @{ $sth->{fbcpp_ptypes} };
    return 1;
}

# the rows through IBatch: for each, its count, [ err, errstr, state ], or
# undef for a row to run alone. A server older than 4.0 has no batches: all
# rows run alone, from then on.
sub _batch_execute {
    my ( $sth, $tuples ) = @_;
    my $dbh = $sth->{fbcpp_dbh};
    my $tr  = $dbh->{fbcpp_tr} || DBD::FirebirdCpp::db::_tr($dbh) or return;
    my @rows = map {
        ref eq 'ARRAY'
            ? [ map { defined && utf8::is_utf8($_) ? do { my $c = $_; utf8::encode($c); $c } : $_ } @$_ ]
            : $_
    } @$tuples;
    my $result = eval { $sth->{fbcpp_st}->batch( $tr, \@rows ) };
    unless ($result) {
        $dbh->{fbcpp_no_batch} = 1;
        return [ (undef) x @$tuples ];
    }
    $#$result = $#$tuples;
    DBD::FirebirdCpp::db::_end( $dbh, 1 ) or return if $dbh->{fbcpp_autocommit};
    return $result;
}

sub finish {
    my ($sth) = @_;
    return 1 unless $sth->{fbcpp_open};
    $sth->{fbcpp_open} = 0;
    DBD::FirebirdCpp::_call( $sth, sub { $sth->{fbcpp_st}->close; 1 } );
    $sth->STORE( Active => 0 );
    my $dbh = $sth->{fbcpp_dbh};

    # under AutoCommit a cursor's end is the transaction's
    DBD::FirebirdCpp::db::_end( $dbh, 1 )
        if $dbh->{fbcpp_autocommit} && !grep { $_ && $_ != $sth && $_->{fbcpp_open} }
        values %{ $dbh->{fbcpp_sths} };
    return 1;
}

sub fb_plan { my ($sth) = @_; return DBD::FirebirdCpp::_call( $sth, sub { $sth->{fbcpp_st}->plan } ) }

sub FETCH {
    my ( $sth, $attr ) = @_;
    return $sth->{$attr} if $attr =~ /^(?:fbcpp_|ib_)/ || $attr eq 'NAME' || $attr eq 'NULLABLE';
    return $sth->{ib_scrollable} if $attr eq 'fb_scrollable';
    return $sth->SUPER::FETCH($attr);
}

sub STORE {
    my ( $sth, $attr, $value ) = @_;
    if ( $attr =~ /^fbcpp_/ || $attr eq 'NAME' || $attr eq 'NULLABLE' ) {
        $sth->{$attr} = $value;
        return 1;
    }
    return $sth->SUPER::STORE( $attr, $value );
}

sub DESTROY {
    my ($sth) = @_;
    my $dbh = $sth->{fbcpp_dbh};
    delete $dbh->{fbcpp_sths}{"$sth"} if $dbh;
    return;
}

1;

__END__

=head1 NAME

DBD::FirebirdCpp - a prototype of a DBI driver for Firebird on fb-cpp

=head1 SYNOPSIS

    use DBI;
    my $dbh = DBI->connect( 'dbi:FirebirdCpp:db=/data/test.fdb', $user, $password );

=head1 DESCRIPTION

A prototype, for item 10 of the road map of DBD::Firebird: the calls of the
driver go to L<fb-cpp|https://github.com/asfernandes/fb-cpp>, a C++ wrapper
of the OO API of Firebird 3.0 and later, instead of the ISC API that the XS
driver uses. It is not installed with DBD::Firebird.

It has attachments, transactions (AutoCommit, commit, rollback), statements
with parameters, and BLOBs (read whole, written from a value). The DSN and
the names of the connection attributes are those of DBD::Firebird. Values
come as text, as from the XS driver, but dates are always ISO 8601: the
C<ib_*format> attributes are not read.

=head1 BUILDING

    sh build-fb-cpp.sh /path/to/fb-cpp $FIREBIRD_HOME/include
    perl Makefile.PL FBCPP_DIR=/path/to/fb-cpp FIREBIRD_HOME=$FIREBIRD_HOME
    make && make test

A C++20 compiler is needed (GCC 12 or later, Clang 15 or later). Boost is not.

=cut
