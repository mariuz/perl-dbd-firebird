#
#   Copyright (c) 2011  Marius Popa <mapopa@gmail.com>
#   Copyright (c) 2011  Damyan Ivanov <dmn@debian.org>
#   Copyright (c) 1999-2008 Edwin Pratomo
#
#   You may distribute under the terms of either the GNU General Public
#   License or the Artistic License, as specified in the Perl README file

require 5.008001;

package DBD::Firebird;
use strict;
use warnings;
use Carp;

use vars qw($VERSION @ISA @EXPORT @EXPORT_OK $AUTOLOAD);
use DBI 1.41 ();
require Exporter;
require DynaLoader;

@ISA = qw(Exporter DynaLoader);
$VERSION = '1.64';

bootstrap DBD::Firebird $VERSION;

use vars qw($VERSION $err $errstr $drh);

$err = 0;
$errstr = "";
$drh = undef;

sub CLONE
{
    $drh = undef;
}


sub driver
{
    return $drh if $drh;
    my($class, $attr) = @_;

    $class .= "::dr";

    $drh = DBI::_new_drh($class, {'Name' => 'Firebird',
                                  'Version' => $VERSION,
                                  'Err'    => \$DBD::Firebird::err,
                                  'Errstr' => \$DBD::Firebird::errstr,
                                  'Attribution' => 'DBD::Firebird by Edwin Pratomo and Daniel Ritz'});
    $drh;
}

# taken from JWIED's DBD::mysql, with slight modification
sub _OdbcParse($$$) 
{
    my($class, $dsn, $hash, $args) = @_;
    my($var, $val);

    if (!defined($dsn))
       { return; }

    while (length($dsn)) 
    {
        if ($dsn =~ /([^;]*)[;]\r?\n?(.*)/s) 
        {
            $val = $1;
            $dsn = $2;
        } 
        else 
        {
            $val = $dsn;
            $dsn = '';
        }
        if ($val =~ /([^=]*)=(.*)/) 
        {
            $var = $1;
            $val = $2;
            if ($var eq 'hostname') 
                { $hash->{'host'} = $val; } 
            elsif ($var eq 'db'  ||  $var eq 'dbname') 
                { $hash->{'database'} = $val; } 
            else 
                { $hash->{$var} = $val; }
        } 
        else 
        {
            foreach $var (@$args) 
            {
                if (!defined($hash->{$var})) 
                {
                    $hash->{$var} = $val;
                    last;
                }
            }
        }
    }
    $hash->{host} = "$hash->{host}/$hash->{port}" if ($hash->{host} && $hash->{port});
    $hash->{database} = "$hash->{host}:$hash->{database}" if $hash->{host};
}

sub create_database {
    my ( $self, $params ) = ( shift, shift );
    $self and $params and ref($params) and ref($params) eq 'HASH' and not @_
        or croak 'Usage: '
        . __PACKAGE__
        . '->create_database( { params...} )';

    exists $params->{db_path} and defined( $params->{db_path} )
        or croak "Required parameter 'db_path' not supplied";

    for( qw(db_path user password character_set) ) {
        next unless exists $params->{$_};

        $params->{$_} =~ s/'/''/g if defined($params->{$_});
    }

    DBD::Firebird::db::_create_database($params);
}

sub gfix {
    my ( $self, $params ) = ( shift, shift );
    $self and $params and ref($params) and ref($params) eq 'HASH' and not @_
        or croak 'Usage: '
        . __PACKAGE__
        . '->gfix( { params...} )';

    DBD::Firebird::db::_gfix($params);
}

# a connection to the services manager: backup, restore, maintenance,
# trace
sub service {
    my ( $class, $params ) = @_;
    require DBD::Firebird::Service;
    return DBD::Firebird::Service->new( __PACKAGE__, $params );
}

# Driver attributes and DSN parameters are documented as fb_*; the old ib_*
# names still work. The XS code matches them by their ib_ name, so this
# returns a copy of a hash with fb_ keys renamed (an fb_ key wins over the
# ib_ key of the same name).
sub _ib_names
{
    my ($h) = @_;
    return $h unless $h and ref $h eq 'HASH' and grep { /^fb_/ } keys %$h;
    my %copy = %$h;
    for my $k ( grep { /^fb_/ } keys %copy ) {
        ( my $ib = $k ) =~ s/^fb_/ib_/;
        $copy{$ib} = delete $copy{$k};
    }
    return \%copy;
}

package DBD::Firebird::dr;

sub connect
{
    my($drh, $dsn, $dbuser, $dbpasswd, $attr) = @_;

    $dbuser   ||= $ENV{ISC_USER};       #"SYSDBA";
    $dbpasswd ||= $ENV{ISC_PASSWORD};   #"masterkey";

    my ($this, $private_attr_hash);

    $private_attr_hash = {
        'Name' => $dsn,
        'user' => $dbuser,
        'password' => $dbpasswd
    };

    DBD::Firebird->_OdbcParse($dsn, $private_attr_hash,
                               ['database', 'host', 'port', 'fb_role', 'fb_dbkey_scope',
                                'fb_charset', 'fb_dialect', 'fb_cache', 'fb_lc_time',
                                'fb_db_triggers', 'fb_session_time_zone',
                                'fb_set_bind', 'fb_decfloat_round',
                                'fb_decfloat_traps', 'fb_parallel_workers',
                                'fb_config', 'fb_max_inline_blob_size',
                                'fb_search_path']);
    $private_attr_hash = DBD::Firebird::_ib_names($private_attr_hash);
    $private_attr_hash->{database} ||= $ENV{ISC_DATABASE}; #"employee.fdb"

    my ($dbh_name) = ($dsn =~ /(db=[^;]+)/);
    $dbh_name ||= "db=$private_attr_hash->{database}";
    my $dbh = DBI::_new_dbh($drh,
                            { Name => $dbh_name },
                            $private_attr_hash);

    DBD::Firebird::db::_login($dbh, $dsn, $dbuser, $dbpasswd,
                              DBD::Firebird::_ib_names($attr))
        or return undef;

    $dbh;
}

package DBD::Firebird::db;
use strict;
use Carp;

sub do 
{
    my($dbh, $statement, $attr, @params) = @_;
    my $rows;
    # (the statement timeout is set on a prepared statement)
    # (... RETURNING: execute gives the number of rows changed)
    if (@params
        or $statement =~ /^\s*INSERT\b/i && $dbh->FETCH('ib_auto_returning')
        or $statement =~ /\bRETURNING\b/i
        or $dbh->FETCH('ib_timeout')
        or ref $attr eq 'HASH' && ( $attr->{fb_timeout} || $attr->{ib_timeout} ))
    {
        my $sth = $dbh->prepare($statement, $attr) or return undef;
        my $rv = $sth->execute(@params);
        defined($rv) or return undef;
        $rows = $statement =~ /\bRETURNING\b/i ? $rv : $sth->rows;
        # a RETURNING of several rows (Firebird 5.0+) leaves a cursor open:
        # close it, which also commits under AutoCommit
        $sth->finish if $sth->FETCH('Active');
    }
    else 
    {
        $rows = DBD::Firebird::db::_do($dbh, $statement, $attr);
        return undef unless defined($rows);
    }
    ($rows == 0) ? "0E0" : $rows;
}

sub prepare 
{
    my ($dbh, $statement, $attribs) = @_;
    $attribs = DBD::Firebird::_ib_names($attribs);

    my $sql = $statement;
    # (the inner handle: driver attributes need FETCH)
    if ( $statement =~ /^\s*INSERT\b/i && $dbh->FETCH('ib_auto_returning') ) {
        if ( defined( my $with_returning = _auto_returning_sql( $dbh, $statement ) ) ) {
            $sql = $with_returning;
            $attribs = { %{ $attribs || {} }, ib_auto_returning => 1 };
        }
    }

    my $sth = DBI::_new_sth($dbh, {'Statement' => $statement });
    DBD::Firebird::st::_prepare($sth, $sql, $attribs)
        or return undef;
    $sth;
}

# ib_auto_returning: "INSERT INTO t ... VALUES (...)" into a table with an
# identity column, without RETURNING -> the same with "RETURNING <identity>"
sub _auto_returning_sql
{
    my ( $dbh, $sql ) = @_;

    my $name = qr{ " (?: [^"] | "" )+ " | [A-Za-z] [\w\$]* }x;
    return undef unless $sql =~ m{
        ^ \s* INSERT \s+ INTO \s+
        (?: ( $name ) \s* \. \s* )?                    # schema (Firebird 6)
        ( $name )                                      # table
        \s* (?: \( [^)]* \) \s* )?                     # column list
        (?: OVERRIDING \s+ (?: SYSTEM | USER ) \s+ VALUE \s+ )?
        (?: DEFAULT \s+ )? VALUES \b
    }six;
    my ( $schema, $table ) = ( $1, $2 );
    return undef if $sql =~ /\bRETURNING\b/i;

    for ( $schema, $table ) {
        next unless defined;
        if (/^"(.*)"$/s) {
            ( $_ = $1 ) =~ s/""/"/g;
        }
        else {
            $_ = uc $_;
        }
    }

    my $column = DBD::Firebird::db::_identity_column( $dbh, $table, $schema );
    return undef unless defined $column;

    ( my $quoted = $column ) =~ s/"/""/g;
    ( my $stmt = $sql ) =~ s/;\s*\z//;
    return "$stmt\nRETURNING \"$quoted\"";
}

sub last_insert_id
{
    my ( $dbh, $cat, $schem, $table, $field ) = @_;

    my $rows = $dbh->FETCH('ib_last_returning') or return undef;
    my @r = @$rows;    # [ table, column, value, schema ]

    # the schema is known from Firebird 6 on
    if ( defined $schem && length $schem ) {
        @r = grep { !defined $_->[3] || $_->[3] eq $schem || $_->[3] eq uc $schem } @r;
    }
    if ( defined $table && length $table ) {
        @r = grep { $_->[0] eq $table || $_->[0] eq uc $table } @r;
    }
    if ( defined $field && length $field ) {
        @r = grep { $_->[1] eq $field || $_->[1] eq uc $field } @r;
        return @r ? $r[0][2] : undef;
    }
    return undef unless @r;
    return $r[0][2] if @r == 1;

    # several integer columns returned: take the table's identity column
    my %tables = map { $_->[0] => 1 } @r;
    return undef if keys %tables != 1;
    my $identity = DBD::Firebird::db::_identity_column( $dbh, @{ $r[0] }[ 0, 3 ] );
    return undef unless defined $identity;
    my ($hit) = grep { $_->[1] eq $identity } @r;
    return $hit ? $hit->[2] : undef;
}

sub primary_key_info
{
    my ($dbh, undef, $schem, $tbl) = @_;

    # Firebird 6: index names are unique within a schema only
    my $schemas = _has_schemas($dbh);
    my $schema_col = $schemas ? 'rc.rdb$schema_name' : 'CAST(NULL AS CHAR(1))';
    my $join = $schemas ? 'AND ix.rdb$schema_name = rc.rdb$schema_name' : '';
    my @bind = ($tbl);
    my $where = '';
    if ( $schemas && defined $schem && $schem ne '' ) {
        $where = 'AND rc.rdb$schema_name = ?';
        push @bind, $schem;
    }

    my $sth = $dbh->prepare(<<"__eosql");
    SELECT CAST(NULL AS CHAR(1))       AS TABLE_CAT,
           $schema_col                 AS TABLE_SCHEM,
           rc.rdb\$relation_name        AS TABLE_NAME,
           ix.rdb\$field_name           AS COLUMN_NAME,
           ix.rdb\$field_position + 1   AS KEY_SEQ,
           rc.rdb\$index_name           AS PK_NAME
      FROM rdb\$relation_constraints rc
           INNER JOIN
           rdb\$index_segments ix
             ON rc.rdb\$index_name = ix.rdb\$index_name $join
     WHERE rc.rdb\$relation_name = ? $where
           AND
           rc.rdb\$constraint_type = 'PRIMARY KEY'
  ORDER BY 1, 2, 3, 5
__eosql

    if ($sth) {
        $sth->{ChopBlanks} = 1;
        return unless $sth->execute(@bind);
    }

    $sth;
}

sub table_info
{
    my ($self, $cat, $schem, $name, $type, $attr) = @_;

    require DBD::Firebird::TableInfo;

    my $ti = ($self->{private_table_info}
               ||=
              DBD::Firebird::TableInfo->factory($self));

    no warnings 'uninitialized';
    if ($cat eq '%' and $schem eq '' and $name eq '') {
        return $ti->list_catalogs($self);
    } elsif ($cat eq '' and $schem eq '%' and $name eq '') {
        return $ti->list_schema($self);
    } elsif ($cat eq '' and $schem eq '' and $name eq '' and $type eq '%') {
        return $ti->list_types($self);
    } else {
        my %seen;
        $type = '' if $type eq '%';

        # normalize $type specifiers:  upcase, strip quote and uniqify
        my @types = grep { length and not $seen{$_}++ }
                        map { s/'//g; s/^\s+//; s/\s+$//; uc }
                            split(',' => $type);
        local $ti->{schema} = $schem;    # a pattern, used on Firebird 6
        return $ti->list_tables($self, $name, @types);
    }
}

# ------- catalog methods: column_info, foreign_key_info, statistics_info --- #

# run a catalog query and return all rows (BLOB text such as descriptions
# and default sources is read whole)
sub _catalog_rows
{
    my ($dbh, $sql, @bind) = @_;

    local $dbh->{LongReadLen} = 1 << 20;
    local $dbh->{LongTruncOk} = 1;
    my $sth = $dbh->prepare($sql) or return;
    $sth->{ChopBlanks} = 1;
    $sth->execute(@bind) or return;
    return $sth->fetchall_arrayref;
}

# a statement handle that returns the given rows
sub _catalog_sth
{
    my ($dbh, $name, $cols, $rows) = @_;

    # driver-specific FB_ columns are repeated at the end under their old
    # IB_ names
    my @fb = grep { $cols->[$_] =~ /^FB_/ } 0 .. $#$cols;
    if (@fb) {
        $cols = [ @$cols, map { ( my $c = $cols->[$_] ) =~ s/^FB_/IB_/; $c } @fb ];
        $rows = [ map { [ @$_, @$_[@fb] ] } @$rows ];
    }

    my $sponge = DBI->connect('dbi:Sponge:', '', '', { RaiseError => 1, PrintError => 0 })
      or return $dbh->set_err($DBI::err, "DBD::Sponge: $DBI::errstr");
    return $sponge->prepare( $name, {
        rows          => $rows,
        NUM_OF_FIELDS => scalar @$cols,
        NAME          => $cols,
    } ) || $dbh->set_err( $sponge->err, $sponge->errstr );
}

# WHERE conditions for optional search patterns on CHAR catalog columns
sub _catalog_like
{
    my ($cond, $bind, %pattern) = @_;
    for my $col ( sort keys %pattern ) {
        my $p = $pattern{$col};
        next if !defined $p || $p eq '' || $p eq '%';
        push @$cond, "TRIM($col) LIKE ? ESCAPE '\\'";    # get_info(14)
        push @$bind, $p;
    }
}

# RDB$FIELDS type -> [ DATA_TYPE, TYPE_NAME, COLUMN_SIZE, DECIMAL_DIGITS,
#                      NUM_PREC_RADIX, SQL_DATA_TYPE, SQL_DATETIME_SUB ]
sub _catalog_type
{
    my ($type, $sub, $prec, $scale, $chars) = @_;
    $sub ||= 0;
    $scale ||= 0;

    my %int = ( 7 => [ SMALLINT => 5, 4 ], 8 => [ INTEGER => 10, 9 ],
                16 => [ BIGINT => 19, 18 ], 26 => [ INT128 => 39, 38 ] );
    if ( my $i = $int{$type} ) {
        my %code = ( SMALLINT => DBI::SQL_SMALLINT(), INTEGER => DBI::SQL_INTEGER(),
                     BIGINT => DBI::SQL_BIGINT(), INT128 => DBI::SQL_DECIMAL() );
        if ( $sub == 1 || $sub == 2 || $scale < 0 ) {
            my ( $name, $code ) = $sub == 2
              ? ( DECIMAL => DBI::SQL_DECIMAL() ) : ( NUMERIC => DBI::SQL_NUMERIC() );
            return [ $code, $name, $prec || $i->[2], -$scale, 10, $code, undef ];
        }
        return [ $code{ $i->[0] }, $i->[0], $i->[1], 0, 10, $code{ $i->[0] }, undef ];
    }
    if ( $type == 27 && $scale < 0 ) {    # dialect 1 NUMERIC/DECIMAL
        my $code = $sub == 2 ? DBI::SQL_DECIMAL() : DBI::SQL_NUMERIC();
        return [ $code, $sub == 2 ? 'DECIMAL' : 'NUMERIC', $prec || 15, -$scale, 10, $code, undef ];
    }

    my $date = 9;    # SQL_DATETIME
    my %t = (
        10  => [ DBI::SQL_FLOAT(),   'FLOAT',             24, undef, 2 ],
        27  => [ DBI::SQL_DOUBLE(),  'DOUBLE PRECISION',  53, undef, 2 ],
        24  => [ DBI::SQL_DECIMAL(), 'DECFLOAT',          16, undef, 10 ],
        25  => [ DBI::SQL_DECIMAL(), 'DECFLOAT',          34, undef, 10 ],
        23  => [ DBI::SQL_BOOLEAN(), 'BOOLEAN',           1,  undef, undef ],
        14  => [ DBI::SQL_CHAR(),    'CHARACTER',         $chars, undef, undef ],
        37  => [ DBI::SQL_VARCHAR(), 'CHARACTER VARYING', $chars, undef, undef ],
        12  => [ 91, 'DATE',                     10, undef, undef, $date, 1 ],
        13  => [ 92, 'TIME',                     13, 4,     undef, $date, 2 ],
        35  => [ 93, 'TIMESTAMP',                24, 4,     undef, $date, 3 ],
        28  => [ 94, 'TIME WITH TIME ZONE',      21, 4,     undef, $date, 4 ],
        29  => [ 95, 'TIMESTAMP WITH TIME ZONE', 32, 4,     undef, $date, 5 ],
    );
    if ( $type == 261 ) {
        return $sub == 1
          ? [ DBI::SQL_LONGVARCHAR(),   'BLOB SUB_TYPE TEXT', 2147483647, undef, undef, DBI::SQL_LONGVARCHAR(),   undef ]
          : [ DBI::SQL_LONGVARBINARY(), 'BLOB',               2147483647, undef, undef, DBI::SQL_LONGVARBINARY(), undef ];
    }
    my $r = $t{$type} or return [ undef, "UNKNOWN($type)", undef, undef, undef, undef, undef ];
    return [ @$r[ 0 .. 4 ], ( defined $r->[5] ? $r->[5] : $r->[0] ), $r->[6] ];
}

sub _catalog_default
{
    my ($src) = @_;
    return undef unless defined $src;
    $src =~ s/^\s*DEFAULT\s+//i;
    $src =~ s/\s+$//;
    return $src;
}

my @COLUMN_INFO = qw(
  TABLE_CAT TABLE_SCHEM TABLE_NAME COLUMN_NAME DATA_TYPE TYPE_NAME COLUMN_SIZE
  BUFFER_LENGTH DECIMAL_DIGITS NUM_PREC_RADIX NULLABLE REMARKS COLUMN_DEF
  SQL_DATA_TYPE SQL_DATETIME_SUB CHAR_OCTET_LENGTH ORDINAL_POSITION IS_NULLABLE
  CHAR_SET_CAT CHAR_SET_SCHEM CHAR_SET_NAME COLLATION_CAT COLLATION_SCHEM
  COLLATION_NAME UDT_CAT UDT_SCHEM UDT_NAME DOMAIN_CAT DOMAIN_SCHEM DOMAIN_NAME
  SCOPE_CAT SCOPE_SCHEM SCOPE_NAME MAX_CARDINALITY DTD_IDENTIFIER IS_SELF_REF
  FB_COMPUTED_SOURCE FB_IDENTITY
);

sub column_info
{
    my ($dbh, $cat, $schem, $table, $column) = @_;

    my ($major) = ( _engine_version($dbh) || '' ) =~ /^(\d+)/;
    my $identity = ( $major && $major >= 3 ) ? 'rf.rdb$identity_type' : 'CAST(NULL AS SMALLINT)';

    my $schemas = _has_schemas($dbh);
    my ( $schema_col, $domain_schema, $domain_join ) = $schemas
      ? ( 'TRIM(rf.rdb$schema_name)', 'TRIM(rf.rdb$field_source_schema_name)',
          'AND f.rdb$schema_name = rf.rdb$field_source_schema_name' )
      : ( 'CAST(NULL AS CHAR(1))', 'CAST(NULL AS CHAR(1))', '' );

    my ( @cond, @bind );
    _catalog_like( \@cond, \@bind,
        'rf.rdb$relation_name' => $table, 'rf.rdb$field_name' => $column,
        ( $schemas ? ( 'rf.rdb$schema_name' => $schem ) : () ) );
    my $where = @cond ? 'WHERE ' . join( ' AND ', @cond ) : '';

    my $rows = _catalog_rows( $dbh, <<"__eosql", @bind ) or return;
SELECT $schema_col, TRIM(rf.rdb\$relation_name), TRIM(rf.rdb\$field_name),
       f.rdb\$field_type, f.rdb\$field_sub_type, f.rdb\$field_precision,
       f.rdb\$field_scale, f.rdb\$character_length, f.rdb\$field_length,
       COALESCE(rf.rdb\$null_flag, f.rdb\$null_flag, 0),
       rf.rdb\$description,
       COALESCE(rf.rdb\$default_source, f.rdb\$default_source),
       TRIM(cs.rdb\$character_set_name), TRIM(co.rdb\$collation_name),
       TRIM(rf.rdb\$field_source), f.rdb\$computed_source, $identity,
       $domain_schema
  FROM rdb\$relation_fields rf
       JOIN rdb\$fields f ON f.rdb\$field_name = rf.rdb\$field_source $domain_join
       LEFT JOIN rdb\$character_sets cs
         ON cs.rdb\$character_set_id = f.rdb\$character_set_id
       LEFT JOIN rdb\$collations co
         ON co.rdb\$character_set_id = f.rdb\$character_set_id
        AND co.rdb\$collation_id = COALESCE(rf.rdb\$collation_id, f.rdb\$collation_id)
 $where
 ORDER BY 1, 2, rf.rdb\$field_position
__eosql

    my ( @out, %pos );
    for my $r (@$rows) {
        my ( $schema, $tab, $col, $type, $sub, $prec, $scale, $chars, $octets,
             $notnull, $remarks, $default, $charset, $collation, $source,
             $computed, $ident, $source_schema ) = @$r;
        my $user_domain = $source !~ /^RDB\$/;
        my $t = _catalog_type( $type, $sub, $prec, $scale,
                               defined $chars ? $chars : $octets );
        my $text = defined $t->[0]
          && ( $t->[0] == DBI::SQL_CHAR() || $t->[0] == DBI::SQL_VARCHAR() );
        $charset = undef unless $text || ( $type == 261 && ( $sub || 0 ) == 1 );
        $collation = undef unless defined $charset;
        push @out, [
            undef, $schema, $tab, $col,
            $t->[0], $t->[1], $t->[2], $octets, $t->[3], $t->[4],
            $notnull ? 0 : 1, $remarks, _catalog_default($default),
            $t->[5], $t->[6], $text ? $octets : undef,
            ++$pos{ join "\0", grep { defined } $schema, $tab },
            $notnull ? 'NO' : 'YES',
            undef, undef, $charset, undef, undef, $collation,
            undef, undef, undef,
            undef, ( $user_domain ? ( $source_schema, $source ) : ( undef, undef ) ),
            undef, undef, undef, undef, undef, undef,
            $computed,
            ( !defined $ident ? undef : $ident == 0 ? 'ALWAYS' : 'BY DEFAULT' ),
        ];
    }
    return _catalog_sth( $dbh, 'column_info', \@COLUMN_INFO, \@out );
}

my %FK_RULE = ( 'CASCADE' => 0, 'RESTRICT' => 1, 'SET NULL' => 2,
                'NO ACTION' => 3, 'SET DEFAULT' => 4 );

my @FOREIGN_KEY_INFO = qw(
  UK_TABLE_CAT UK_TABLE_SCHEM UK_TABLE_NAME UK_COLUMN_NAME
  FK_TABLE_CAT FK_TABLE_SCHEM FK_TABLE_NAME FK_COLUMN_NAME
  ORDINAL_POSITION UPDATE_RULE DELETE_RULE FK_NAME UK_NAME
  DEFERABILITY UNIQUE_OR_PRIMARY
);

sub foreign_key_info
{
    my ( $dbh, $uk_cat, $uk_schem, $uk_table, $fk_cat, $fk_schem, $fk_table ) = @_;

    my $schemas = _has_schemas($dbh);

    my ( @cond, @bind );
    my $uk_given = defined $uk_table && $uk_table ne '';
    my %given = ( 'uk.rdb$relation_name' => $uk_table,
                  'fk.rdb$relation_name' => $fk_table );
    if ($schemas) {
        $given{'uk.rdb$schema_name'} = $uk_schem;
        $given{'fk.rdb$schema_name'} = $fk_schem;
    }
    for my $col ( sort keys %given ) {
        next unless defined $given{$col} && $given{$col} ne '';
        push @cond, "$col = ?";
        push @bind, $given{$col};
    }
    my $where = join '', map { " AND $_" } @cond;

    # only the referenced table given: order by the referencing table
    my $order = ( $uk_given && !( defined $fk_table && $fk_table ne '' ) )
      ? '6, 7, 12, 9' : '2, 3, 12, 9';

    # Firebird 6: constraint and index names are unique within a schema only
    my ( $uk_schema, $fk_schema ) = $schemas
      ? ( 'TRIM(uk.rdb$schema_name)', 'TRIM(fk.rdb$schema_name)' )
      : ( 'CAST(NULL AS CHAR(1))', 'CAST(NULL AS CHAR(1))' );
    my %same = map { $_ => '' } qw(rc uk fks uks);
    if ($schemas) {
        %same = (
            rc  => 'AND rc.rdb$schema_name = fk.rdb$schema_name',
            uk  => 'AND uk.rdb$schema_name = rc.rdb$const_schema_name_uq',
            fks => 'AND fks.rdb$schema_name = fk.rdb$schema_name',
            uks => 'AND uks.rdb$schema_name = uk.rdb$schema_name',
        );
    }

    my $rows = _catalog_rows( $dbh, <<"__eosql", @bind ) or return;
SELECT CAST(NULL AS CHAR(1)), $uk_schema,
       TRIM(uk.rdb\$relation_name), TRIM(uks.rdb\$field_name),
       CAST(NULL AS CHAR(1)), $fk_schema,
       TRIM(fk.rdb\$relation_name), TRIM(fks.rdb\$field_name),
       fks.rdb\$field_position + 1,
       TRIM(rc.rdb\$update_rule), TRIM(rc.rdb\$delete_rule),
       TRIM(fk.rdb\$constraint_name), TRIM(uk.rdb\$constraint_name),
       7, TRIM(uk.rdb\$constraint_type)
  FROM rdb\$relation_constraints fk
       JOIN rdb\$ref_constraints rc
         ON rc.rdb\$constraint_name = fk.rdb\$constraint_name $same{rc}
       JOIN rdb\$relation_constraints uk
         ON uk.rdb\$constraint_name = rc.rdb\$const_name_uq $same{uk}
       JOIN rdb\$index_segments fks ON fks.rdb\$index_name = fk.rdb\$index_name $same{fks}
       JOIN rdb\$index_segments uks ON uks.rdb\$index_name = uk.rdb\$index_name $same{uks}
                                   AND uks.rdb\$field_position = fks.rdb\$field_position
 WHERE fk.rdb\$constraint_type = 'FOREIGN KEY'$where
 ORDER BY $order
__eosql

    for my $r (@$rows) {
        $_ = undef for @$r[ 0, 4 ];
        for my $i ( 9, 10 ) {    # RESTRICT when unknown
            my $rule = defined $r->[$i] ? $FK_RULE{ $r->[$i] } : undef;
            $r->[$i] = defined $rule ? $rule : 1;
        }
        $r->[14] = $r->[14] eq 'PRIMARY KEY' ? 'PRIMARY' : 'UNIQUE';
    }
    return _catalog_sth( $dbh, 'foreign_key_info', \@FOREIGN_KEY_INFO, $rows );
}

my @STATISTICS_INFO = qw(
  TABLE_CAT TABLE_SCHEM TABLE_NAME NON_UNIQUE INDEX_QUALIFIER INDEX_NAME TYPE
  ORDINAL_POSITION COLUMN_NAME ASC_OR_DESC CARDINALITY PAGES FILTER_CONDITION
  FB_EXPRESSION FB_INACTIVE
);

sub statistics_info
{
    my ( $dbh, $cat, $schem, $table, $unique_only, $quick ) = @_;

    return $dbh->set_err( $DBI::stderr, 'statistics_info: a table name is required' )
      unless defined $table && $table ne '';

    my ($major) = ( _engine_version($dbh) || '' ) =~ /^(\d+)/;
    my $condition = ( $major && $major >= 5 )
      ? 'i.rdb$condition_source' : 'CAST(NULL AS BLOB SUB_TYPE TEXT)';
    my $unique = $unique_only ? 'AND i.rdb$unique_flag = 1' : '';

    # Firebird 6: without a schema, the table an unqualified name resolves to
    my ( @bind, $schema_cond, $segment_join ) = ($table);
    if ( _has_schemas($dbh) ) {
        $schem = _resolve_schema( $dbh, $table )
          unless defined $schem && $schem ne '';
        $schema_cond  = 'AND i.rdb$schema_name = ?';
        $segment_join = 'AND s.rdb$schema_name = i.rdb$schema_name';
        push @bind, $schem;
    }
    else {
        $schem = undef;
        $schema_cond = $segment_join = '';
    }

    my $rows = _catalog_rows( $dbh, <<"__eosql", @bind ) or return;
SELECT TRIM(i.rdb\$index_name), COALESCE(i.rdb\$unique_flag, 0),
       COALESCE(i.rdb\$index_type, 0), i.rdb\$statistics,
       s.rdb\$field_position + 1, TRIM(s.rdb\$field_name),
       i.rdb\$expression_source, $condition,
       COALESCE(i.rdb\$index_inactive, 0)
  FROM rdb\$indices i
       LEFT JOIN rdb\$index_segments s
         ON s.rdb\$index_name = i.rdb\$index_name $segment_join
 WHERE i.rdb\$relation_name = ? $schema_cond $unique
 ORDER BY 2 DESC, 1, 5
__eosql

    my @out;
    if ( !$quick ) {
        my $q = join '.', map { ( my $n = $_ ) =~ s/"/""/g; qq{"$n"} }
                          grep { defined } $schem, $table;
        my ($count) = $dbh->selectrow_array(qq{SELECT COUNT(*) FROM $q});
        push @out, [ undef, $schem, $table, undef, undef, undef, 'table',
                     undef, undef, undef, $count, undef, undef, undef, undef ];
    }
    for my $r (@$rows) {
        my ( $name, $uniq, $desc, $stat, $pos, $col, $expr, $cond, $inactive ) = @$r;
        my $card = ( $stat && $stat > 0 ) ? int( 1 / $stat + 0.5 ) : undef;
        $cond =~ s/^\s*WHERE\s+//i if defined $cond;
        push @out, [ undef, $schem, $table, $uniq ? 0 : 1, undef, $name, 'btree',
                     $pos, $col, $desc ? 'D' : 'A', $card, undef, $cond,
                     $expr, $inactive ? 1 : 0 ];
    }
    return _catalog_sth( $dbh, 'statistics_info', \@STATISTICS_INFO, \@out );
}

sub ping
{
    my($dbh) = @_;

    # returns false on a broken connection without setting err
    return DBD::Firebird::db::_ping($dbh);
}

# The get_info function was automatically generated by
# DBI::DBD::Metadata::write_getinfo_pm v1.05.

sub get_info {
    my($dbh, $info_type) = @_;
    require DBD::Firebird::GetInfo;
    my $v = $DBD::Firebird::GetInfo::info{int($info_type)};
    $v = $v->($dbh) if ref $v eq 'CODE';
    return $v;
}

# The type_info_all function was automatically generated by
# DBI::DBD::Metadata::write_typeinfo_pm v1.05.

sub type_info_all
{
    my ($dbh) = @_;
    require DBD::Firebird::TypeInfo;
    my @info = @$DBD::Firebird::TypeInfo::type_info_all;

    # Firebird 4.0+ stores NUMERIC/DECIMAL with precision 19..38 as INT128
    my ($major) = ( _engine_version($dbh) || '' ) =~ /^(\d+)/;
    if ( $major && $major >= 4 ) {
        my $size = $info[0]{COLUMN_SIZE};
        @info = map {
            ( ref $_ eq 'ARRAY' && $_->[0] =~ /^(?:NUMERIC|DECIMAL)$/ )
              ? do { my @row = @$_; $row[$size] = 38; \@row }
              : $_
        } @info;
    }
    return \@info;
}

# server engine version, e.g. "5.0.4" (cached per connection)
sub _engine_version
{
    my ($dbh) = @_;
    return $dbh->{private_dbd_firebird_engine_version}
      if exists $dbh->{private_dbd_firebird_engine_version};

    my $version = eval {
        local $dbh->{RaiseError} = 1;
        local $dbh->{PrintError} = 0;
        my ($v) = $dbh->selectrow_array(
            "SELECT rdb\$get_context('SYSTEM', 'ENGINE_VERSION') FROM rdb\$database");
        $v;
    };
    return $dbh->{private_dbd_firebird_engine_version} = $version;
}

# Firebird 6 and later have SQL schemas (RDB$SCHEMA_NAME)
sub _has_schemas
{
    my ($dbh) = @_;
    my ($major) = ( _engine_version($dbh) || '' ) =~ /^(\d+)/;
    return $major && $major >= 6 ? 1 : 0;
}

# the schema an unqualified table name resolves to: the first schema of the
# search path that has it
sub _resolve_schema
{
    my ( $dbh, $table ) = @_;

    my $rows = _catalog_rows( $dbh, <<'__eosql', $table ) or return undef;
SELECT TRIM(r.rdb$schema_name), RDB$GET_CONTEXT('SYSTEM', 'SEARCH_PATH')
  FROM rdb$relations r
 WHERE r.rdb$relation_name = ?
__eosql
    return undef unless @$rows;

    my %has = map { $_->[0] => 1 } @$rows;
    my @path;
    my $path = $rows->[0][1];
    while ( defined $path && $path =~ /"((?:[^"]|"")*)"/g ) {
        ( my $s = $1 ) =~ s/""/"/g;
        push @path, $s;
    }
    for (@path) { return $_ if $has{$_} }
    return @$rows == 1 ? $rows->[0][0] : undef;
}

1;

package DBD::Firebird::st;

# taken from DBI.pm, with this only change:
#  - remove the call to bind_param without value when $attr is set
#    * it fails when the column can't contain NULLs
#    * it is not necessary anyway, as we allocate param placeholder
#      structures according to Firebird's ananysis of the SQL, not
#      according to the datatype the supplied in $attr
sub bind_param_array {
    my $sth = shift;
    my ($p_id, $value_array, $attr) = @_;

    return $sth->set_err($DBI::stderr, "Value for parameter $p_id must be a scalar or an arrayref, not a ".ref($value_array))
        if defined $value_array and ref $value_array and ref $value_array ne 'ARRAY';

    return $sth->set_err($DBI::stderr, "Can't use named placeholder '$p_id' for non-driver supported bind_param_array")
        unless DBI::looks_like_number($p_id); # because we rely on execute(@ary) here

    return $sth->set_err($DBI::stderr, "Placeholder '$p_id' is out of range")
        if $p_id <= 0; # can't easily/reliably test for too big

    # get/create arrayref to hold params
    my $hash_of_arrays = $sth->{ParamArrays} ||= { };

    $$hash_of_arrays{$p_id} = $value_array;

    1;
}

1;

package DBD::Firebird::Blob;

# a BLOB handle belongs to its connection: not copied into new threads
sub CLONE_SKIP { 1 }

1;

__END__

=head1 NAME

DBD::Firebird - DBI driver for Firebird RDBMS server

=head1 SYNOPSIS

  use DBI;

  $dbh = DBI->connect("dbi:Firebird:db=$dbname", $user, $password);

  # See the DBI module documentation for full details

=head1 DESCRIPTION

DBD::Firebird is a Perl module which works with the DBI module to provide
access to Firebird databases.

=head1 MODULE DOCUMENTATION

This documentation describes driver specific behavior and restrictions. 
It is not supposed to be used as the only reference for the user. In any
case consult the DBI documentation first !

=head2 fb_ and ib_ names

Driver-specific DSN parameters, attributes and private methods are named
with the C<fb_> prefix, for example C<fb_charset>, C<< $dbh->{fb_enable_utf8} >>
and C<< $dbh->func('fb_database_info') >>. Before 1.49 they were named with
C<ib_> (from InterBase); the old names still work and mean the same thing,
so C<ib_charset>, C<< $dbh->{ib_enable_utf8} >> and
C<< $dbh->func('ib_database_info') >> are fine in existing code. If both
names of a DSN parameter or attribute are given, the C<fb_> one wins.

The driver-specific columns of C<table_info>, C<column_info> and
C<statistics_info> are named C<FB_...>; the same values follow at the end
of the row under their old C<IB_...> names.

=head1 THE DBI CLASS

=head2 DBI Class Methods

=over 4

=item B<connect>

To connect to a database with a minimum of parameters, use the 
following syntax: 

  $dbh = DBI->connect("dbi:Firebird:dbname=$dbname", $user, $password);

If omitted, C<$user> defaults to the ISC_USER environment variable
(or, failing that, the DBI-standard DBI_USER environment variable).
Similarly, C<$password> defaults to ISC_PASSWORD (or DBI_PASS).  If
C<$dbname> is blank, that is, I<"dbi:Firebird:dbname=">, the
environment variable ISC_DATABASE is substituted.

The DSN may take several optional parameters, which may be split
over multiple lines.  Here is an example of connect statement which
uses all possible parameters: 

   $dsn =<< "DSN";
 dbi:Firebird:dbname=$dbname;
 host=$host;
 port=$port;
 fb_dialect=$dialect;
 fb_role=$role;
 fb_charset=$charset;
 fb_cache=$cache;
 fb_db_triggers=0;
 timeout=$timeout
 DSN

 $dbh =  DBI->connect($dsn, $username, $password);

The C<$dsn> is prefixed by 'dbi:Firebird:', and consists of key-value
parameters separated by B<semicolons>. New line may be added after the
semicolon. The following is the list of valid parameters and their
respective meanings:

    parameter       meaning                                 optional?
    -----------------------------------------------------------------
    database        path to the database                    required
    dbname          path to the database
    db              path to the database
    hostname        hostname / IP address                   optional
    host            hostname / IP address
    port            port number                             optional
    timeout         connect timeout in seconds              optional
    fb_dialect      the SQL dialect to be used              optional
    fb_role         the role of the user                    optional
    fb_charset      character set to be used                optional
    fb_cache        number of database cache buffers        optional
    fb_dbkey_scope  change default duration of RDB$DB_KEY   optional
    fb_db_triggers  enable/disable database-level triggers  optional
                    defaults to 1 (enabled)
    fb_session_time_zone    session time zone (FB4)         optional
    fb_set_bind             SET BIND OF rules (FB4)         optional
    fb_decfloat_round       DECFLOAT rounding mode (FB4)    optional
    fb_decfloat_traps       DECFLOAT traps (FB4)            optional
    fb_parallel_workers     parallel workers (FB5)          optional
    fb_config               firebird.conf settings (FB3)    optional
    fb_max_inline_blob_size inline BLOB limit (FB5)         optional
    fb_search_path          schema search path (FB6)        optional

The B<fb_db_triggers> and B<fb_session_time_zone> to B<fb_search_path>
parameters can also be given as C<connect> attributes, which is the only
way to pass a value that contains a semicolon:

 $dbh = DBI->connect( $dsn, $user, $password, {
     fb_session_time_zone => 'Europe/Bucharest',
     fb_set_bind          => 'INT128 TO VARCHAR; DECFLOAT TO DOUBLE PRECISION',
     fb_config            => "WireCompression = true\nWireCrypt = Required",
 } );

A value in the DSN takes precedence over the attribute. These options are
passed to the server as they are; a server older than the version shown
ignores them. A string value can be at most 255 bytes long.

=over

=item B<fb_session_time_zone>

The session time zone, a region such as C<Europe/Bucharest> or an offset
such as C<+02:00>, as with C<SET TIME ZONE>. An unknown time zone makes the
connect fail.

=item B<fb_set_bind>

Rules in the form of C<SET BIND OF>, such as C<INT128 TO VARCHAR> or
C<TIME ZONE TO LEGACY>, separated by semicolons, that change the data type
the server sends for columns and expects for parameters.

=item B<fb_decfloat_round>, B<fb_decfloat_traps>

The DECFLOAT rounding mode (for example C<HALF_EVEN>) and the
comma-separated list of exceptions that raise an error (for example
C<Division_by_zero,Invalid_operation>), as with C<SET DECFLOAT>.

=item B<fb_parallel_workers>

The number of parallel workers the server may use for this connection, for
example for index creation or sweep. It is limited by C<MaxParallelWorkers>
in F<firebird.conf>.

=item B<fb_config>

F<firebird.conf> settings for this connection only, one C<Name = Value>
per line, for example C<WireCrypt>, C<WireCompression>, C<AuthClient> or
C<ConnectionTimeout>. Only one line fits in the DSN.

=item B<fb_max_inline_blob_size>

The largest BLOB, in bytes, the server sends together with the row instead
of on request; 0 turns inline BLOBs off.

=item B<fb_search_path>

The list of SQL schemas searched for unqualified names, for example
C<SYSTEM, PUBLIC>.

=back

B<database> could be used interchangebly with B<dbname> and B<db>. 
To connect to a remote host, use the B<host> parameter. 
Here is an example of DSN to connect to a remote Windows host:

 $dsn = "dbi:Firebird:db=C:/temp/test.gdb;host=example.com;fb_dialect=3";

Database file alias can be used too in connection string. In the following 
example, "billing" is defined in aliases.conf:

 $dsn = 'dbi:Firebird:hostname=192.168.88.5;db=billing;fb_dialect=3';

Firebird as of version 1.0 listens on port specified within the services
file. To connect to port other than the default 3050, add the port number at
the end of host name, separated by a slash. Example:

 $dsn = 'dbi:Firebird:db=/data/test.gdb;host=localhost/3060';

Firebird 1.0 introduces B<SQL dialect> to provide backward compatibility with
databases created by older versions of Firebird (pre 1.0). In short, SQL
dialect controls how Firebird interprets:

 - double quotes
 - the DATE datatype
 - decimal and numeric datatypes
 - new 1.0 reserved keywords

Valid values for B<fb_dialect> are 1 and 3 .The driver's default value is
3 (Currently it is possible to create databases in Dialect 1 and 3 only,
however it is recommended that you use Dialect 3 exclusively, since Dialect 1
will eventually be deprecated. Dialect 2 cannot be used to create a database
since it only serves to convert Dialect 1 to Dialect 3).

http://www.firebirdsql.org/file/documentation/reference_manuals/user_manuals/html/isql-dialects.html 

B<fb_role> specifies the role of the connecting user. B<SQL role> is
implemented by Firebird to make database administration easier when dealing
with lots of users. A detailed reading can be found at:

 http://www.ibphoenix.com/resources/documents/general/doc_59

If B<fb_cache> is not specified, the default database's cache size value will
be used. The Firebird Operation Guide discusses in full length the importance
of this parameter to gain the best performance.

=item B<available_drivers>

  @driver_names = DBI->available_drivers;

Implemented by DBI, no driver-specific impact.

=item B<data_sources>

This method is not yet implemented.

=item B<trace>

  DBI->trace($trace_level, $trace_file)

Implemented by DBI, no driver-specific impact.

=back


=head2 DBI Dynamic Attributes

See Common Methods. 

=head1 METHODS COMMON TO ALL DBI HANDLES

=over 4

=item B<err>

  $rv = $h->err;

Supported by the driver as proposed by DBI. 

=item B<errstr>

  $str = $h->errstr;

Supported by the driver as proposed by DBI. 

=item B<state>

This method is not yet implemented.

=item B<trace>

  $h->trace($trace_level, $trace_filename);

Implemented by DBI, no driver-specific impact.

=item B<trace_msg>

  $h->trace_msg($message_text);

Implemented by DBI, no driver-specific impact.

=item B<func>

See B<Transactions> section for information about invoking
C<fb_set_tx_param()> from func() method.

=back

=head1 ATTRIBUTES COMMON TO ALL DBI HANDLES

=over 4

=item B<Warn> (boolean, inherited)

Implemented by DBI, no driver-specific impact.

=item B<Active> (boolean, read-only)

Supported by the driver as proposed by DBI. A database 
handle is active while it is connected and  statement 
handle is active until it is finished. 

=item B<Kids> (integer, read-only)

Implemented by DBI, no driver-specific impact.

=item B<ActiveKids> (integer, read-only)

Implemented by DBI, no driver-specific impact.

=item B<CachedKids> (hash ref)

Implemented by DBI, no driver-specific impact.

=item B<CompatMode> (boolean, inherited)

Not used by this driver. 

=item B<InactiveDestroy> (boolean)

Implemented by DBI, no driver-specific impact.

=item B<PrintError> (boolean, inherited)

Implemented by DBI, no driver-specific impact.

=item B<RaiseError> (boolean, inherited)

Implemented by DBI, no driver-specific impact.

=item B<ChopBlanks> (boolean, inherited)

Supported by the driver as proposed by DBI. 

=item B<LongReadLen> (integer, inherited)

Supported by the driver as proposed by DBI.The default value is 80 bytes. 

=item B<LongTruncOk> (boolean, inherited)

Supported by the driver as proposed by DBI.

=item B<Taint> (boolean, inherited)

Implemented by DBI, no driver-specific impact.

=back

=head1 DATABASE HANDLE OBJECTS

=head2 Database Handle Methods

=over 4

=item B<selectrow_array>

  @row_ary = $dbh->selectrow_array($statement, \%attr, @bind_values);

Implemented by DBI, no driver-specific impact.

=item B<selectall_arrayref>

  $ary_ref = $dbh->selectall_arrayref($statement, \%attr, @bind_values);

Implemented by DBI, no driver-specific impact.

=item B<selectcol_arrayref>

  $ary_ref = $dbh->selectcol_arrayref($statement, \%attr, @bind_values);

Implemented by DBI, no driver-specific impact.

=item B<prepare>

  $sth = $dbh->prepare($statement, \%attr);

Supported by the driver as proposed by DBI.
When AutoCommit is On, this method implicitly starts a new transaction,
which will be automatically committed after the following execute() or the
last fetch(), depending on the statement type. For select statements,
commit automatically takes place after the last fetch(), or by explicitly 
calling finish() method if there are any rows remaining. For non-select
statements, execute() will implicitly commits the transaction. 

=item B<prepare_cached>

  $sth = $dbh->prepare_cached($statement, \%attr);

Implemented by DBI, no driver-specific impact. 

=item B<do>

  $rv  = $dbh->do($statement, \%attr, @bind_values);

Supported by the driver as proposed by DBI.
This should be used for non-select statements, where the driver doesn't take
the conservative prepare - execute steps, thereby speeding up the execution
time. But if this method is used with bind values, the speed advantage
diminishes as this method calls prepare() for binding the placeholders.
Instead of calling this method repeatedly with bind values, it would be
better to call prepare() once, and execute() many times.

See the notes for the execute method elsewhere in this document. Unlike the
execute method, currently this method doesn't return the number of affected
rows. 

=item B<commit>

  $rc  = $dbh->commit;

Supported by the driver as proposed by DBI. See also the 
notes about B<Transactions> elsewhere in this document. 

=item B<rollback>

  $rc  = $dbh->rollback;

Supported by the driver as proposed by DBI. See also the 
notes about B<Transactions> elsewhere in this document. 

=item B<disconnect>

  $rc  = $dbh->disconnect;

Supported by the driver as proposed by DBI. 

=item B<ping>

  $rc = $dbh->ping;

This driver supports the ping-method, which can be used to check the
validity of a database-handle. This is especially required by
C<Apache::DBI>.

C<ping> makes one round trip to the server with C<fb_ping> (Firebird 2.5+
client; with an older client or provider it asks for database information
instead). It runs no SQL and starts no transaction. It returns true if the
connection works, and false if it was disconnected, killed or lost; a false
C<ping> sets no error, so it neither dies under C<RaiseError> nor warns under
C<PrintError> (since 1.53).

=item B<column_info>

  $sth = $dbh->column_info(undef, $schema_pattern, $table_pattern,
                           $column_pattern);

Supported as proposed by DBI (since 1.46), for tables and views. Table and
column names are C<LIKE> patterns (C<%>, C<_>, escape character C<\>)
matched against the names as stored: unquoted identifiers are upper case.
The catalog is ignored and returned as C<undef>; so is the schema before
Firebird 6 (see L</table_info> for SQL schemas).

C<DATA_TYPE> uses the same codes as the C<TYPE> statement attribute with
L</fb_dbi_metadata>; C<COLUMN_SIZE> is the declared precision of
NUMERIC/DECIMAL columns and the length in characters of CHAR/VARCHAR
columns (C<CHAR_OCTET_LENGTH> is the length in bytes). C<COLUMN_DEF> is
the default as SQL text (column default, else domain default),
C<REMARKS> the column comment. Of the extra SQL/CLI columns,
C<CHAR_SET_NAME>, C<COLLATION_NAME> and C<DOMAIN_NAME> (for user-defined
domains, with C<DOMAIN_SCHEM> on Firebird 6) are filled in. Driver-specific columns: C<FB_COMPUTED_SOURCE>
(the expression of a C<COMPUTED BY> column) and C<FB_IDENTITY>
(C<'BY DEFAULT'> or C<'ALWAYS'> for identity columns, Firebird 3.0+).

=item B<foreign_key_info>

  $sth = $dbh->foreign_key_info(undef, $uk_schema, $uk_table,
                                undef, $fk_schema, $fk_table);

Supported as proposed by DBI (since 1.46), with the SQL/CLI column names
(C<UK_TABLE_NAME>, C<FK_TABLE_NAME>, ...). Give the referenced table, the
referencing table or both; names, and schemas on Firebird 6, are exact,
not patterns. A foreign key may reference a table in another schema.
C<UPDATE_RULE> / C<DELETE_RULE> are 0 (CASCADE), 1 (RESTRICT; Firebird's
default), 2 (SET NULL), 3 (NO ACTION) or 4 (SET DEFAULT); C<DEFERABILITY>
is always 7 (not deferrable).

=item B<statistics_info>

  $sth = $dbh->statistics_info(undef, $schema, $table, $unique_only, $quick);

Supported as proposed by DBI (since 1.46). Without C<$quick> the first row
(C<TYPE> C<'table'>) has the row count in C<CARDINALITY>, which runs
C<SELECT COUNT(*)> on the table. Index rows have C<TYPE> C<'btree'>,
C<ASC_OR_DESC> C<'A'> or C<'D'> and a C<CARDINALITY> estimated from the
index selectivity (updated by C<SET STATISTICS INDEX>). C<FILTER_CONDITION>
is the condition of a partial index (Firebird 5.0+). Driver-specific
columns: C<FB_EXPRESSION> (the expression of an expression index, which
has one row with C<COLUMN_NAME> C<undef>) and C<FB_INACTIVE> (1 for an
inactive index). On Firebird 6 without C<$schema> the table is the one an
unqualified name refers to, found through the search path.

=item B<last_insert_id>

  $id = $dbh->last_insert_id(undef, $schema, $table, $column);

Supported since 1.48. Firebird has no session-wide "last identity" value,
so the driver remembers the integer columns returned by the last
C<INSERT ... RETURNING> executed on the database handle (through
C<prepare>/C<execute>) and C<last_insert_id> returns one of them:
C<$column> if given, otherwise the only one, or the table's identity
column. C<$table> and C<$column> may be omitted; unquoted names may be
given in lower case. The value belongs to this connection only, so
concurrent inserts by other connections do not change it. C<$schema>
(since 1.58) may be omitted too; it is ignored before Firebird 6.0.

  my $sth = $dbh->prepare('INSERT INTO orders (item) VALUES (?) RETURNING id');
  $sth->execute('book');
  my ($id) = $sth->fetchrow_array;     # or, later:
  $id = $dbh->last_insert_id(undef, undef, 'ORDERS', 'ID');

An INSERT without C<RETURNING> clears the value (C<last_insert_id> returns
C<undef>), so a stale id is never reported. Set L</fb_auto_returning> to
have the driver add C<RETURNING> to plain INSERTs into tables with an
identity column, which is what generic code (such as C<DBIx::*> modules)
calling C<last_insert_id> after a plain INSERT needs. A RETURNING of
several rows (Firebird 5.0+) keeps the last row fetched; through C<do>,
which fetches none, it keeps nothing.

=item B<primary_key_info>

  $sth = $dbh->primary_key_info('', $schema, $table_name);
  @pks = $dbh->primary_key('', $schema, $table_name);

Supported by the driver as proposed by DBI. The catalog is ignored, and so
is the schema before Firebird 6. On Firebird 6 an empty or undefined
schema returns the keys of the tables of that name in every schema.

=item B<table_info>

  $sth = $dbh->table_info;

All Firebird versions support the basic DBI-specified columns
(TABLE_NAME, TABLE_TYPE, etc.) as well as C<FB_OWNER_NAME>, and from
Firebird 2.1 C<FB_RELATION_TYPE>. The same values follow under the old
names C<IB_OWNER_NAME> and C<IB_RELATION_TYPE>.

Table searching may not work as expected on older Interbase/Firebird engines
which do not natively offer a TRIM() function.  Some engines store TABLE_NAME
in a blank-padded CHAR field, and a search for table name is performed via a
SQL C<LIKE> predicate, which is sensitive to blanks.  That is:

  $dbh->table_info('', '', 'FOO');  # May not find table "FOO", depending on
                                    # FB version
  $dbh->table_info('', '', 'FOO%'); # Will always find "FOO", but also tables
                                    # "FOOD", "FOOT", etc.

Future versions of DBD::Firebird may attempt to work around this irritating
limitation, at the expense of efficiency.

Firebird has no catalogs: the catalog argument is ignored and
C<TABLE_CAT> is C<undef>.

B<SQL schemas> (Firebird 6.0+): C<TABLE_SCHEM> is the table's schema
(C<RDB$SCHEMA_NAME>; user tables are in C<PUBLIC> unless created
elsewhere, system tables in C<SYSTEM>), the schema argument is a pattern
like the table name, and C<table_info('', '%', '')> lists the schemas.
The other catalog methods (L</column_info>, L</primary_key_info>,
L</foreign_key_info>, L</statistics_info>) report and take schemas the same
way, and C<get_info> reports C<SQL_SCHEMA_TERM> (39) as C<'SCHEMA'>.
Before Firebird 6 C<TABLE_SCHEM> is C<undef> and the schema argument is
ignored.

=item B<tables>

  @names = $dbh->tables;

Returns a list of quoted table names, as built by DBI from
L</table_info>. On Firebird 6.0+ they are qualified with their schema,
for example C<"PUBLIC"."ORDERS">, and can be used in SQL as they are.

=item B<type_info_all>

  $type_info_all = $dbh->type_info_all;

Supported by the driver as proposed by DBI. 

For further details concerning the Firebird specific data-types 
please read the Firebird Data Definition Guide 

http://www.firebirdsql.org/en/reference-manuals/ 

=item B<type_info>

  @type_info = $dbh->type_info($data_type);

Implemented by DBI, no driver-specific impact. 

=item B<quote>

  $sql = $dbh->quote($value, $data_type);

Implemented by DBI, no driver-specific impact. 

=back

=head2 Database Handle Attributes

=over 4

=item B<AutoCommit>  (boolean)

Supported by the driver as proposed by DBI. According to the 
classification of DBI, Firebird is a database, in which a 
transaction must be explicitly started. Without starting a 
transaction, every change to the database becomes immediately 
permanent. The default of AutoCommit is on, which corresponds 
to the DBI's default. When setting AutoCommit to off, a transaction 
will be started and every commit or rollback 
will automatically start a new transaction. For details see the 
notes about B<Transactions> elsewhere in this document. 

=item B<Driver>  (handle)

Implemented by DBI, no driver-specific impact. 

=item B<Name>  (string, read-only)

Not yet implemented.

=item B<RowCacheSize>  (integer)

Implemented by DBI, not used by the driver.

=item B<fb_softcommit>  (driver-specific, boolean)

Set this attribute to TRUE to use Firebird's soft commit feature (default
to FALSE). Soft commit retains the internal transaction handle when
committing a transaction, while the default commit behavior always closes
and invalidates the transaction handle.

Since the transaction handle is still open, there is no need to start a new
transaction upon every commit, so applications can gain performance
improvement. Using soft commit is also desirable when dealing with nested
statement handles under AutoCommit on.

Switching the attribute's value from TRUE to FALSE will force hard commit thus
closing the current transaction. 

=item B<fb_enable_utf8>  (driver-specific, boolean)

Setting this attribute to TRUE will cause any Perl Unicode strings supplied as
statement parameters to be downgraded to octet sequences before passing them
to Firebird.

Also, any character data retrieved from the database (CHAR, VARCHAR, BLOB
sub_type TEXT) will be upgraded to Perl Unicode strings.

B<Caveat>: Currently this is supported only if the B<fb_charset> DSN parameter
is C<UTF8>. In the future, encoding and decoding to/from arbitrary character
set may be implemented.

Example:

    $dbh = DBI->connect( 'dbi:Firebird:db=database.fdb;fb_charset=UTF8',
        { fb_enable_utf8 => 1 } );

=item B<fb_bignum>  (driver-specific, boolean)

When TRUE, INT128, NUMERIC/DECIMAL with precision 19..38 and DECFLOAT values
(Firebird 4.0+) are fetched as C<Math::BigInt> (integers) or
C<Math::BigFloat> objects instead of decimal strings. Default FALSE. See
L</"INT128, NUMERIC(38) and DECFLOAT (Firebird 4.0+)">.

=item B<fb_dbi_metadata>  (driver-specific, boolean)

When TRUE, the statement attributes C<TYPE>, C<PRECISION> and C<SCALE>
follow the DBI specification. Default FALSE, which keeps the historical
values: C<PRECISION> is the column's length in bytes, C<SCALE> is
Firebird's negative scale and NUMERIC/DECIMAL columns report the type
they are stored as (C<SQL_INTEGER>, C<SQL_BIGINT>, ...).

  $dbh = DBI->connect( $dsn, $user, $pass, { fb_dbi_metadata => 1 } );
  my $sth = $dbh->prepare('SELECT price FROM items');  # NUMERIC(9,2)
  # $sth->{TYPE}[0]      == SQL_NUMERIC   (legacy: SQL_INTEGER)
  # $sth->{PRECISION}[0] == 9             (legacy: 4)
  # $sth->{SCALE}[0]     == 2             (legacy: -2)

With B<fb_dbi_metadata>:

=over 4

=item * C<TYPE>: NUMERIC and DECIMAL columns are C<SQL_NUMERIC> /
C<SQL_DECIMAL>; DATE, TIME and TIMESTAMP are C<SQL_TYPE_DATE>,
C<SQL_TYPE_TIME>, C<SQL_TYPE_TIMESTAMP>; the time zone types are
C<SQL_TYPE_TIME_WITH_TIMEZONE> / C<SQL_TYPE_TIMESTAMP_WITH_TIMEZONE>;
BLOB SUB_TYPE TEXT is C<SQL_LONGVARCHAR> and other BLOBs
C<SQL_LONGVARBINARY>.

=item * C<PRECISION>: the number of digits for numeric types. For a
NUMERIC/DECIMAL column of a table, view or selectable procedure this is
the declared precision (C<NUMERIC(5,2)> gives 5), read from
C<RDB$FIELDS> the first time C<PRECISION> is read (since 1.46). The lookup
runs in the connection's open transaction, or in a short read-only
transaction of its own; it does not commit anything or disturb open
cursors. For expressions (C<CAST(x AS NUMERIC(5,1))>, C<a * b>) Firebird
reports only the storage type, so the maximum for that storage is
returned: 4 (SMALLINT), 9 (INTEGER), 18 (BIGINT) or 38 (INT128). Plain SMALLINT, INTEGER, BIGINT
and INT128 give 5, 10, 19 and 39, FLOAT 7, DOUBLE PRECISION 15, DECFLOAT
16 or 34. CHAR and VARCHAR give their length in bytes (as DBI specifies),
BLOBs 2147483647, DATE 10, TIME 13, TIMESTAMP 24.

=item * C<SCALE>: the number of digits after the decimal point (0 for
integers, 4 for the fractional seconds of TIME and TIMESTAMP) and
C<undef> where scale does not apply (text, BLOB, DATE, FLOAT, DECFLOAT).

=back

The values are taken when an attribute is first read for a statement, so
set B<fb_dbi_metadata> before preparing (best: as a C<connect> attribute).

=item B<fb_auto_returning>  (driver-specific, boolean)

When TRUE, a plain C<INSERT INTO [schema.]table [(columns)] VALUES (...)> into a
table that has an identity column (Firebird 3.0+) is sent to the server
with C<RETURNING> I<identity column> added, so that L</last_insert_id>
works without changing the SQL (since 1.48). Default FALSE.

  $dbh = DBI->connect( $dsn, $user, $pass, { fb_auto_returning => 1 } );
  $dbh->do('INSERT INTO orders (item) VALUES (?)', undef, 'book');
  my $id = $dbh->last_insert_id(undef, undef, 'ORDERS', undef);

The statement otherwise behaves as written: C<execute> and C<do> return
the row count, C<NUM_OF_FIELDS> is 0, there is nothing to fetch and
C<AutoCommit> commits as usual; C<< $sth->{Statement} >> is the SQL as
given. Statements with their own C<RETURNING>, C<INSERT ... SELECT> and
tables without an identity column are left alone. Each such C<prepare>
(and C<do>) looks up the identity column in the system tables, one extra
round trip; C<prepare_cached> avoids repeating it.

=item B<fb_timeout>  (driver-specific, milliseconds)

The default statement timeout (see C<fb_timeout> under
L</Statement Handle Attributes>) for statements prepared after it is set,
and for C<do>. C<undef> or 0 is no
timeout. It can be given as a C<connect> attribute. Needs a Firebird 4.0
or later client library and server (since 1.50).

  $dbh = DBI->connect( $dsn, $user, $pass, { fb_timeout => 30_000 } );

For a timeout of the whole connection that also covers statements run by
other tools, there is the SQL statement C<SET STATEMENT TIMEOUT>; an idle
connection can be closed by the server with C<SET SESSION IDLE TIMEOUT>.

=back

=head1 STATEMENT HANDLE OBJECTS

=head2 Statement Handle Methods

=over 4

=item B<bind_param>

Supported by the driver as proposed by DBI. 
The SQL data type passed as the third argument is ignored. 

=item B<bind_param_array>

Supported by the driver as proposed by DBI.
The attributes, supplied in the optional third parameter are ignored.

=item B<bind_param_inout>

Not supported by this driver. 

=item B<execute>

  $rv = $sth->execute(@bind_values);

Supported by the driver as proposed by DBI. 

=item B<fetchrow_arrayref>

  $ary_ref = $sth->fetchrow_arrayref;

Supported by the driver as proposed by DBI. 

=item B<fetchrow_array>

  @ary = $sth->fetchrow_array;

Supported by the driver as proposed by DBI. 

=item B<fetchrow_hashref>

  $hash_ref = $sth->fetchrow_hashref;

Supported by the driver as proposed by DBI. 

=item B<fetchall_arrayref>

  $tbl_ary_ref = $sth->fetchall_arrayref;

Implemented by DBI, no driver-specific impact. 

=item B<finish>

  $rc = $sth->finish;

Supported by the driver as proposed by DBI. 

=item B<rows>

  $rv = $sth->rows;

Supported by the driver as proposed by DBI.
It returns the number of B<fetched> rows for select statements, otherwise
it returns -1 (unknown number of affected rows).

=item B<INSERT/UPDATE/DELETE/MERGE ... RETURNING>

A DML statement with C<RETURNING> is executed and its rows fetched like a
C<SELECT>; C<execute> (and C<do>) return the number of rows it changed
(since 1.56):

  my $sth = $dbh->prepare(
      'UPDATE orders SET status = ? WHERE customer = ? RETURNING id, total');
  my $n = $sth->execute( 'shipped', $customer );   # rows changed
  while ( my ( $id, $total ) = $sth->fetchrow_array ) { ... }

Firebird 5.0 and later return a row for each row changed. Before 5.0 the
statement may change at most one row ("multiple rows in singleton select"
otherwise). A statement that changed no row returns no row on every
version.

The server changes all the rows when C<execute> opens the cursor, not as
they are fetched, so C<< $sth->rows >> is right before the first fetch.
Under C<AutoCommit> the transaction is committed after the last row is
fetched, or by C<finish>. L</last_insert_id> comes from the last row
fetched.

=item B<bind_col>

  $rc = $sth->bind_col($column_number, \$var_to_bind, \%attr);

Supported by the driver as proposed by DBI. 

=item B<bind_columns>

  $rc = $sth->bind_columns(\%attr, @list_of_refs_to_vars_to_bind);

Supported by the driver as proposed by DBI. 

=item B<dump_results>

  $rows = $sth->dump_results($maxlen, $lsep, $fsep, $fh);

Implemented by DBI, no driver-specific impact.

=item B<cancel>

  $rc = $sth->cancel;

Cancels the operation running on the statement's connection, from a signal
handler or another thread: the C<execute>, C<fetch> or C<do> that is running
fails with an "operation was cancelled" error. The connection, the
transaction and the statement stay usable. Returns true if an operation was
cancelled, and false (without an error) if nothing was running.

Perl defers ordinary signal handlers (C<%SIG>) until the running C call
returns, which is too late; install the handler with C<POSIX::sigaction> and
make it unsafe:

  use POSIX ();
  my $action = POSIX::SigAction->new( sub { $sth->cancel } );
  $action->safe(0);
  POSIX::sigaction( POSIX::SIGALRM(), $action );
  alarm 10;
  eval { $sth->execute };
  alarm 0;

For a time limit, L</fb_timeout> (Firebird 4.0+) needs no signal handler.
Needs a Firebird 2.5 or later client library and server (since 1.52).
C<< $dbh->func('fb_cancel') >> does the same on a database handle.

=back

=head2 Statement Handle Attributes

The column attributes (C<NUM_OF_FIELDS>, C<NAME>, C<TYPE>, C<PRECISION>,
C<SCALE>, C<NULLABLE>) are available right after C<prepare>; there is no need
to call C<execute> first (since 1.44).

=over 4

=item B<NUM_OF_FIELDS>  (integer, read-only)

Implemented by DBI, no driver-specific impact. 

=item B<NUM_OF_PARAMS>  (integer, read-only)

Implemented by DBI, no driver-specific impact. 

=item B<NAME>  (array-ref, read-only)

Supported by the driver as proposed by DBI. Since 1.62 names of more than 31
bytes (possible since Firebird 4.0) are complete; before, they were cut. For
a statement with such names the server is asked once more.

=item B<NAME_lc>  (array-ref, read-only)

Implemented by DBI, no driver-specific impact. 

=item B<NAME_uc>  (array-ref, read-only)

Implemented by DBI, no driver-specific impact. 

=item B<TYPE>  (array-ref, read-only)

Supported by the driver as proposed by DBI, with 
the restriction, that the types are Firebird
specific data-types which do not correspond to 
international standards.

=item B<PRECISION>  (array-ref, read-only)

Supported by the driver as proposed by DBI. 

=item B<SCALE>  (array-ref, read-only)

Supported by the driver as proposed by DBI. 

=item B<NULLABLE>  (array-ref, read-only)

Supported by the driver as proposed by DBI. 

=item B<fb_table>  (driver-specific, array-ref, read-only)

=item B<fb_schema>  (driver-specific, array-ref, read-only)

The table, view or selectable procedure each column comes from, and its
SQL schema; C<undef> for an expression. Before Firebird 6.0 there are no
schemas and every C<fb_schema> is C<undef>. Reading C<fb_schema> asks the
server once per statement (since 1.58).

  $sth = $dbh->prepare('SELECT o.id, c.name, 1 + 1
                          FROM orders o, crm.customers c');
  # $sth->{fb_table}   [ 'ORDERS', 'CUSTOMERS', undef ]
  # $sth->{fb_schema}  [ 'PUBLIC', 'CRM', undef ]

=item B<CursorName>  (string, read-only)

Supported by the driver as proposed by DBI. 

=item B<Statement>  (string, read-only)

Supported by the driver as proposed by DBI. 

=item B<RowCache>  (integer, read-only)

Not supported by the driver. 

=item B<ParamValues> (hashref, read-only)

Supported by the driver as proposed by DBI.

=item B<fb_timeout>  (driver-specific, milliseconds)

The longest time each C<execute> of the statement may run, including
fetching its rows; when it is exceeded the server cancels the statement
and C<execute> (or C<fetch>) fails with a "timeout expired" error. C<undef>
or 0 is no timeout (except one set for the connection with C<SET STATEMENT
TIMEOUT>). The value comes from the database handle's L</fb_timeout> when
the statement is prepared, and can be changed as a C<prepare> attribute or
on the statement handle at any time before C<execute>:

  $sth = $dbh->prepare( $sql, { fb_timeout => 5000 } );
  $sth->{fb_timeout} = 10_000;

Needs a Firebird 4.0 or later client library and server; with an older
client library only 0 can be set (since 1.50).

=item B<fb_blob_stream>  (driver-specific, boolean)

Fetch BLOB columns as L</STREAMING BLOBS> objects, to be read piece by
piece, instead of as whole strings (and without the C<LongReadLen> limit).
Off by default; set it as a C<prepare> attribute or on the statement
handle before fetching:

  $sth = $dbh->prepare( $sql, { fb_blob_stream => 1 } );
  $sth->{fb_blob_stream} = 1;

(since 1.55)

=back

=head1 TRANSACTION SUPPORT

The transaction behavior is controlled with the attribute AutoCommit. 
For a complete definition of AutoCommit please refer to the DBI documentation. 

According to the DBI specification the default for AutoCommit is TRUE. 
In this mode, any change to the database becomes valid immediately. Any 
commit() or rollback() will be rejected. 

If AutoCommit is switched-off, immediately a transaction will be started.
A rollback() will rollback and close the active transaction, then implicitly 
start a new transaction. A disconnect will issue a rollback. 

Firebird provides fine control over transaction behavior, where users can
specify the access mode, the isolation level, the lock resolution, and the 
table reservation (for a specified table). For this purpose,
C<fb_set_tx_param()> database handle method is available. 

Upon a successful C<connect()>, these default parameter values will be used
for every SQL operation:

    Access mode:        read_write
    Isolation level:    snapshot
    Lock resolution:    wait

Any of the above value can be changed using C<fb_set_tx_param()>.

=over 4

=item B<fb_set_tx_param> 

 $dbh->func( 
    -access_mode     => 'read_write',
    -isolation_level => 'read_committed',
    -lock_resolution => 'wait',
    'fb_set_tx_param'
 );

Valid value for C<-access_mode> is C<read_write>, or C<read_only>. 

Valid value for C<-lock_resolution> is C<wait>, or C<no_wait>. 
In Firebird 2.0, a timeout value for wait is introduced. This can be 
specified using hash ref as lock_resolution value:

 $dbh->func(
    -lock_resolution => { wait => 5 }, # wait for 5 seconds
    'fb_set_tx_param'
 );

C<-isolation_level> may be: C<read_committed>, C<snapshot>,
C<snapshot_table_stability>. 

If C<read_committed> is to be used with C<record_version> or
C<no_record_version>, then they should be inside an anonymous array:

 $dbh->func( 
    -isolation_level => ['read_committed', 'record_version'],
    'fb_set_tx_param'
 );

Table reservation is supported since C<DBD::Firebird 0.30>. Names of the
tables to reserve as well as their reservation params/values are specified
inside a hashref, which is then passed as the value of C<-reserving>.

The following example reserves C<foo_table> with C<read> lock and C<bar_table>
with C<read> lock and C<protected> access:

 $dbh->func(
    -access_mode     => 'read_write',
    -isolation_level => 'read_committed',
    -lock_resolution => 'wait',
    -reserving       =>
        {
            foo_table => {
                lock    => 'read',
            },
            bar_table => {
                lock    => 'read',
                access  => 'protected',
            },
        },
    'fb_set_tx_param'
 );

Possible table reservation parameters are:

=over 4

=item C<access> (optional)

Valid values are C<shared> or C<protected>.

=item C<lock> (required)

Valid values are C<read> or C<write>.

=back

Under C<AutoCommit> mode, invoking this method doesn't only change the
transaction parameters (as with C<AutoCommit> off), but also commits the
current transaction. The new transaction parameters will be used in
any newly started transaction. 

C<fb_set_tx_param()> can also be invoked with no parameter in which it resets
transaction parameters to the default value.

=back

=head1 DATE, TIME, and TIMESTAMP FORMATTING SUPPORT

C<DBD::Firebird> supports various formats for query results of DATE, TIME,
and TIMESTAMP types. 

By default, it uses "%c" for TIMESTAMP, "%x" for DATE, and "%X" for TIME,
and pass them to ANSI C's strftime() function to format your query results.
These values are respectively stored in fb_timestampformat, fb_dateformat,
and fb_timeformat attributes, and may be changed in two ways:

=over 

=item * At $dbh level

This replaces the default values. Example:

 $dbh->{fb_timestampformat} = '%m-%d-%Y %H:%M';
 $dbh->{fb_dateformat} = '%m-%d-%Y';
 $dbh->{fb_timeformat} = '%H:%M';

=item * At $sth level

This overrides the default values only for the currently prepared statement.
Example:

 $attr = {
    fb_timestampformat => '%m-%d-%Y %H:%M',
    fb_dateformat => '%m-%d-%Y',
    fb_timeformat => '%H:%M',
 };
 # then, pass it to prepare() method. 
 $sth = $dbh->prepare($sql, $attr);

=back

Since locale settings affect the result of strftime(), if your application is
designed to be portable across different locales, you may consider using these
two special formats: 'TM' and 'ISO'. C<TM> returns a 9-element list, much like
Perl's localtime(). The C<ISO> format applies sprintf()'s pattern
"%04d-%02d-%02d %02d:%02d:%02d.%04d" for TIMESTAMP, "%04d-%02d-%02d" for DATE,
and "%02d:%02d:%02d.%04d" for TIME.

C<$dbh-E<gt>{fb_time_all}> can be used to specify all of the three formats at
once. Example:

 $dbh->{fb_time_all} = 'TM';


=head1 TIMESTAMP WITH TIME ZONE and TIME WITH TIME ZONE (Firebird 4.0+)

Firebird 4.0 introduced C<TIMESTAMP WITH TIME ZONE> and C<TIME WITH TIME ZONE>
data types. These types store the value in UTC together with a timezone
identifier (either a named timezone like C<America/New_York> or a fixed offset
like C<+05:30>).

=head2 Reading (fetching)

C<TIMESTAMP WITH TIME ZONE> and C<TIME WITH TIME ZONE> columns use the same
C<fb_timestampformat> and C<fb_timeformat> format attributes as their non-TZ
counterparts, with the following extensions:

=over

=item C<ISO> format (default for TZ types)

Returns the local time with timezone offset appended, e.g.:

  "2020-01-01 12:00:00.0000 +05:30"    # TIMESTAMP WITH TIME ZONE
  "12:00:00.0000 +05:30"               # TIME WITH TIME ZONE

For named timezone columns (e.g. C<America/New_York>), if the offset cannot be
decoded without the ICU timezone database, UTC time with C<+00:00> is returned.

=item C<TM> format

Returns an array reference with 11 elements: the standard 9 C<localtime()>
elements (sec, min, hour, mday, mon, year, wday, yday, isdst) plus two
additional elements:

  [9]  fractional seconds (0..9999)
  [10] timezone offset in minutes (signed integer, e.g. +330 for +05:30)

=back

=head2 Writing (binding)

Bind string values containing a timestamp and timezone identifier:

  $sth->execute('2020-02-03 20:00:00.0000 -05:00');
  $sth->execute('2020-02-03 20:00:00.0000 America/New_York');

Firebird's server-side parser interprets the timezone identifier.


=head1 INT128, NUMERIC(38) and DECFLOAT (Firebird 4.0+)

Firebird 4.0 added C<INT128>, raised the maximum precision of C<NUMERIC> and
C<DECIMAL> to 38 digits (values with more than 18 digits are stored as
128-bit integers), and added the decimal floating point types
C<DECFLOAT(16)> and C<DECFLOAT(34)>.

Perl has no native type for these values, so DBD::Firebird exchanges them
with the server as text and Firebird does the conversion. No precision is
lost in either direction.

=head2 Reading (fetching)

Values are returned as exact decimal strings:

  my ($i, $n, $d) = $dbh->selectrow_array(q{
      SELECT CAST(170141183460469231731687303715884105727 AS INT128),
             CAST(12345678901234567890.12345 AS NUMERIC(38,5)),
             CAST(1.5E+300 AS DECFLOAT(34))
      FROM RDB$DATABASE });
  # $i = '170141183460469231731687303715884105727'
  # $n = '12345678901234567890.12345'
  # $d = '1.5E+300'

Use L<Math::BigInt> or L<Math::BigFloat> to calculate with them in Perl:

  my $big = Math::BigInt->new($i);

or let the driver do it by setting the B<fb_bignum> database handle
attribute (also accepted by C<connect>):

  $dbh->{fb_bignum} = 1;
  my ($i, $n, $d) = $dbh->selectrow_array(...);   # same query as above
  # $i is a Math::BigInt (INT128, NUMERIC/DECIMAL(19..38) with scale 0)
  # $n and $d are Math::BigFloat (scaled NUMERIC/DECIMAL, DECFLOAT)
  print $i + 1;    # exact

DECFLOAT C<Infinity> and C<NaN> become the C<Math::BigFloat> infinity and
NaN values. NULL is still C<undef>, and columns of other types are not
affected.

The C<TYPE> attribute reports C<SQL_DECIMAL> for all of these columns.

=head2 Writing (binding)

Bind strings, Perl numbers or C<Math::BigInt> / C<Math::BigFloat> objects:

  $sth->execute('-170141183460469231731687303715884105728');
  $sth->execute(Math::BigInt->new(2) ** 100);
  $sth->execute('9.999999999999999999999999999999999E+6144');

A value that Firebird cannot convert fails with a conversion error. Values
longer than 64 characters are rejected with a "String truncation" error.

Note that a large integer written as a Perl number literal (without quotes)
is already rounded by Perl before it reaches the driver; quote it or use
C<Math::BigInt>.


=head1 ARRAYS

A column of an array type, such as C<INTEGER[0:2]> or C<CHAR(3)[2,3]>, is
fetched as a reference to a Perl array, nested once per dimension; a NULL
array is C<undef>. Bind such a reference to a parameter to store an array:

  $dbh->do('CREATE TABLE grid (id INTEGER, cells SMALLINT[2,3])');
  $dbh->do('INSERT INTO grid VALUES (1, ?)', undef,
           [ [ 1, 2, 3 ], [ 4, 5, 6 ] ]);

  my ($cells) = $dbh->selectrow_array('SELECT cells FROM grid WHERE id = 1');
  print $cells->[1][2];               # 6

Index 0 of each Perl array is the lower bound of its dimension: index C<$i>
is element C<$i> of C<INTEGER[0:2]>, element C<$i - 1> of
C<SMALLINT[-1:1]> and element C<$i + 1> of C<SMALLINT[2,3]> (whose bounds
are C<1:2> and C<1:3>). The bounds are in C<RDB$FIELD_DIMENSIONS>. Firebird
can also return one element as a plain value:
C<SELECT cells[2, 3] FROM grid>.

Elements are fetched like columns of their type: dates and times follow
L</"DATE, TIME, and TIMESTAMP FORMATTING SUPPORT">, C<CHAR> elements are
padded to their length unless C<ChopBlanks> is set, and C<INT128> and
C<DECFLOAT> elements are strings, or objects with B<fb_bignum>.

When binding, the elements are sent as text and the server converts them
the way it converts a string bound to a column of their type; C<BOOLEAN>
elements are Perl truth values. Firebird has no NULL elements: an element
that is C<undef> or left out (a Perl array may be shorter than its
dimension, and C<undef> stands for a whole missing sub-array too) is stored
as what Firebird puts in a new array: C<0>, an empty string, C<FALSE>, or
C<1858-11-17> and midnight for dates and times. More elements than the
dimension has is an error.

An array is always read and written whole. The driver reads the element
type and the bounds of each array column from the system tables, once per
statement, so the column must come from a table or a view, not from an
expression. C<TYPE> is C<SQL_ARRAY>.

=head1 STREAMING BLOBS

Normally a BLOB is fetched as one string (up to C<LongReadLen> bytes) and
bound as one string. To handle BLOBs too big to hold in memory, read and
write them piece by piece with C<DBD::Firebird::Blob> objects (since 1.55).

=head2 Reading

With the statement attribute L</fb_blob_stream>, each BLOB column is
fetched as a C<DBD::Firebird::Blob> object (C<undef> for NULL):

  my $sth = $dbh->prepare( 'SELECT id, data FROM files',
                           { fb_blob_stream => 1 } );
  $sth->execute;
  while ( my ( $id, $blob ) = $sth->fetchrow_array ) {
      open my $fh, '>:raw', "file$id" or die $!;
      while ( defined( my $chunk = $blob->read(65536) ) ) {
          print $fh $chunk;
      }
      close $fh;
  }

=over 4

=item C<< $blob->read($length) >>

The next piece, at most C<$length> bytes (default 65536), or C<undef> at the
end. The BLOB is opened by the first read. For a text BLOB
(C<SUB_TYPE TEXT>) with C<fb_enable_utf8>, a read does not split a
character: pieces are decoded strings, and may be a few bytes shorter than
asked.

=item C<< $blob->length >>

The BLOB's total length in bytes.

=item C<< $blob->subtype >>

The column's BLOB subtype: 0 binary, 1 text.

=item C<< $blob->close >>

Closes the BLOB before its end. Reading to the end closes it too.

=back

A BLOB is read in the database handle's transaction: under C<AutoCommit>
read it inside the fetch loop, or after the fetch has ended (a new
transaction is then started, and committed when the last BLOB open in it
is closed). Without C<AutoCommit>, read it before the transaction ends:
after C<commit> or C<rollback> a BLOB that was opened in it can no longer
be read.

A fetched BLOB can also be bound as a parameter value: the server copies it.

=head2 Writing

C<< $dbh->func('fb_blob_create') >> creates a new BLOB in the database
handle's transaction; write it in pieces, then bind it as the value of a
BLOB parameter (binding closes it):

  my $blob = $dbh->func('fb_blob_create');
  open my $fh, '<:raw', $file or die $!;
  while ( read $fh, my $chunk, 65536 ) {
      $blob->write($chunk);
  }
  $dbh->do( 'INSERT INTO files (id, data) VALUES (?, ?)', undef, $id, $blob );

=over 4

=item C<< $blob->write($data) >>

Appends C<$data> (bytes; a character string is written as its UTF-8
encoding).

=item C<< $blob->length >>

The number of bytes written so far.

=item C<< $blob->is_writer >>

True for a BLOB made by C<fb_blob_create>, false for a fetched one.

=back

Bind the new BLOB in the same transaction it was created in; a BLOB that is
never bound is dropped.

=head2 Errors

The methods report errors on the database handle: C<< $dbh->err >> and
C<< $dbh->errstr >> are set, C<RaiseError> makes the method die and
C<PrintError> makes it warn; without C<RaiseError> the method returns
C<undef>.


=head1 EVENT ALERT SUPPORT

Event alerter is used to notify client applications whenever something is
happened on the database. For this to work, a trigger should be created,
which then calls POST_EVENT to post the event notification to the interested
client. A client could behave in two ways: wait for the event synchronously,
or register a callback which will be invoked asynchronously each time a
posted event received.

=over

=item C<fb_init_event>

 $evh = $dbh->func(@event_names, 'fb_init_event');

Creates an event handle from a list of event names. 

=item C<fb_wait_event>

 $dbh->func($evh, 'fb_wait_event');

Wait synchronously for particular events registered via event handle $evh.
Returns a hashref containing pair(s) of posted event's name and its
corresponding count, or undef on failure.

=item C<fb_register_callback>

 my $cb = sub { my $posted_events = $_[0]; ++$::COUNT < 6 };
 $dbh->func($evh, $cb, 'fb_register_callback');

 sub inc_count { my $posted_events = shift; ++$::COUNT < 6 };
 $dbh->func($evh, \&inc_count, 'fb_register_callback');

 # or anonyomus subroutine
 $dbh->func(
   $evh, 
   sub { my ($pe) = @_; ++$::COUNT < 6 }, 
   'fb_register_callback'
 );

Associates an event handle with an asynchronous callback. A callback will be
passed a hashref as its argument, this hashref contains pair(s) of posted
event's name and its corresponding count.

It is safe to call C<fb_register_callback> multiple times for the same event
handle. In this case, the previously registered callback will be automatically
cancelled.

If the callback returns FALSE, the registered callback will be no longer
invoked, but internally it is still there until the event handle goes out of
scope (or undef-ed), or you call C<fb_cancel_callback> to actually
disassociate it from the event handle.

=item C<fb_cancel_callback>

 $dbh->func($evh, 'fb_cancel_callback');

Unregister a callback from an event handle. This function has a limitation,
however, that it can't be called from inside a callback. In many cases, you
won't need this function, since when an event handle goes out of scope, its
associated callback(s) will be automatically cancelled before it is cleaned
up.


=back

=head1 RETRIEVING FIREBIRD / INTERBASE SPECIFIC INFORMATION

=over

=item C<fb_tx_info>

 $hash_ref = $dbh->func('fb_tx_info');

Retrieve information about current active transaction: C<id>,
C<oldest_interesting>, C<oldest_active>, C<oldest_snapshot>, C<lock_timeout>,
C<access> (C<readonly> or C<readwrite>) and C<isolation>: C<consistency>,
C<snapshot (concurrency)>, or for read committed a hash
C<< { read_committed => $mode } >> with C<$mode> C<rec_version>,
C<no_rec_version> or C<read_consistency> (Firebird 4.0+ servers run read
committed transactions with read consistency by default). Since 1.54 also
C<dbpath> (Firebird 3.0+) and C<snapshot_number> (Firebird 4.0+).

=item C<fb_database_info>

 $hash_ref = $dbh->func(@info, 'fb_database_info');
 $hash_ref = $dbh->func([@info], 'fb_database_info');

Retrieve database information from current connection. C<@info> names the
items; the hash has a key for each item the server answered. Unknown names,
and items the server does not know, are left out.

Database characteristics: C<allocation>, C<base_level>, C<db_id>,
C<implementation>, C<no_reserve>, C<db_read_only>, C<ods_version>,
C<ods_minor_version>, C<page_size>, C<version>, C<firebird_version>,
C<db_sql_dialect>, C<creation_date>; environment: C<current_memory>,
C<forced_writes>, C<max_memory>, C<num_buffers>, C<sweep_interval>,
C<user_names>, C<active_tran_count>; statistics: C<fetches>, C<marks>,
C<reads>, C<writes>.

Since 1.54:

=over

=item * C<db_size_in_pages>, C<oldest_transaction>, C<oldest_active>,
C<oldest_snapshot>, C<next_transaction>

=item * Firebird 3.0: C<pages_used>, C<pages_free>

=item * Firebird 4.0: C<creation_timestamp_tz> (in UTC, as
C<YYYY-MM-DD HH:MM:SS.NNNN +00:00>), C<username>, C<sqlrole>, C<db_guid>,
C<protocol_version>, C<next_attachment>, C<next_statement>, C<wire_crypt>
(the wire encryption plugin, empty if the connection is not encrypted),
C<crypt_plugin> (database encryption plugin), C<conn_flags>
(C<< { compressed => 0|1, encrypted => 0|1 } >>), C<crypt_state>
(C<< { encrypted => 0|1, process => 0|1 } >>), C<replica_mode> (C<none>,
C<read_only> or C<read_write>), C<statement_timeout_db> and
C<statement_timeout_att> (milliseconds), C<ses_idle_timeout_db>,
C<ses_idle_timeout_att> and C<ses_idle_timeout_run> (seconds)

=item * Firebird 5.0: C<parallel_workers>; wire statistics of the client
library: C<wire_out_packets>, C<wire_in_packets>, C<wire_out_bytes>,
C<wire_in_bytes>, C<wire_snd_packets>, C<wire_rcv_packets>,
C<wire_snd_bytes>, C<wire_rcv_bytes>, C<wire_roundtrips>;
C<max_blob_cache_size>, C<max_inline_blob_size>

=back

 my $info = $dbh->func(qw(wire_crypt conn_flags username), 'fb_database_info');
 print "encrypted\n" if $info->{conn_flags}{encrypted};

=item C<fb_plan>

 $plan = $sth->func('fb_plan');
 $plan = $sth->func(1, 'fb_plan');

Retrieve query plan from a prepared SQL statement.

 my $sth = $dbh->prepare('SELECT * FROM foo');
 print $sth->func('fb_plan'); # PLAN (FOO NATURAL)

With a true argument it returns the detailed (explained) plan instead,
the one C<SET EXPLAIN> shows in C<isql> (Firebird 3.0+; undef with an older
server) (since 1.54):

 print $sth->func(1, 'fb_plan');
 # Select Expression
 #     -> Table "FOO" Full Scan

=item C<fb_statement_info>

 $hash_ref = $sth->func('fb_statement_info');

Information about a prepared statement (since 1.54): C<type> (C<select>,
C<insert>, C<update>, C<delete>, C<ddl>, C<exec_procedure>,
C<select_for_upd>, ...), C<plan>, C<explain_plan> (Firebird 3.0+), and
C<timeout_user> (the statement's own timeout) and C<timeout_run> (the
timeout of its last run) in milliseconds (Firebird 4.0+), and
C<exec_path_blr_text> when the server supports it.

=item C<fb_drop_database>

 $result = $dbh->func('fb_drop_database');

Drops the database, associated with the connection. The database handle is no
longer valid after calling this function.

Caution is advised as the drop is irrevocable.

=item C<fb_cancel>

 $result = $dbh->func('fb_cancel');

Cancels the operation running on the connection, like
L<< /cancel >> on a statement handle; use it from a signal handler while
C<< $dbh->do >> runs. Returns true if an operation was cancelled (since 1.52).

=item C<fb_prepare_transaction>

 $dbh->{AutoCommit} = 0;
 ...
 $dbh->func('fb_prepare_transaction') or die $dbh->errstr;
 $dbh->commit;    # or $dbh->rollback

The first phase of a two-phase commit: the transaction is written so that
it can still be committed after a crash, and C<commit> or C<rollback> then
ends it. Use it to commit together with other databases (also of other
kinds): prepare in all of them, then commit in all of them.

If the program dies or loses the connection between the two phases, the
transaction stays I<in limbo>: its changes are neither visible nor undone,
and the records it changed cannot be changed by others, until somebody
decides with L<DBD::Firebird::Service/limbo> and C<commit_limbo> or
C<rollback_limbo> (or C<gfix>). Needs C<AutoCommit> off. Since 1.64.

=back


=head1 UNSUPPORTED SQL STATEMENTS

Here is a list of SQL statements which can't be used. But this shouldn't be a 
problem, because their functionality are already provided by the DBI methods.

=over 4

=item * SET TRANSACTION

Use C<$dbh->func(..., 'set_tx_param')> instead.

=item * DESCRIBE

Provides information about columns that are retrieved by a DSQL statement,
or about placeholders in a statement. This functionality is supported by the
driver, and transparent for users. Column names are available via
$sth->{NAME} attributes.

=item * EXECUTE IMMEDIATE

Calling do() method without bind value(s) will do the same.

=item * CLOSE, OPEN, DECLARE CURSOR

$sth->{CursorName} is automagically available upon executing a "SELECT .. FOR
UPDATE" statement. A cursor is closed after the last fetch(), or by calling
$sth->finish(). 

=item * PREPARE, EXECUTE, FETCH

Similar functionalities are obtained by using prepare(), execute(), and 
fetch() methods.

=back

=head1 COMPATIBILITY WITH DBIx::* MODULES 

C<DBD::Firebird> is known to work with C<DBIx::Recordset> 0.21, and
C<Apache::DBI> 0.87. Yuri Vasiliev <I<yuri.vasiliev@targuscom.com>> reported 
successful usage with Apache::AuthDBI (part of C<Apache::DBI> 0.87 
distribution).

The driver is untested with C<Apache::Session::DBI>. Doesn't work with 
C<Tie::DBI>. C<Tie::DBI> calls $dbh->prepare("LISTFIELDS $table_name") on 
which Firebird fails to parse. I think that the call should be made within 
an eval block.

=head1 SERVICE METHODS

=head2 DBD::Firebird->create_database( { params... } )

A class method for creating empty databases.

The method croaks on error. Params may be:

=over

=item db_path (string, required)

Path to database, including host name if necessary.

Examples:

=over

=item server:/path/to/db.fdb

=item /srv/db/base.fdb

=back

=item user (string, optional)

User name to be used for the request.

=item password (string, optional)

Password to be used for the request.

=item page_size (integer, optional)

Page size of the newly created database. Should be something supported by the
server. Firebird 2.5 supports the following page sizes: 1024, 2048, 4096, 8192
and 16384 and defaults to 4096.

=item character_set (string, optional)

The default character set of the database. Firebird 2.5 defaults to C<NONE>.

=item dialect (integer, optional)

The dialect of the database. Defaults to 3.

=back

After creation, the new database can be used after connecting to it with the
usual DBI->connect(...)

=head2 DBD::Firebird->gfix( { params } )

A class method for simulating a subset of the functionality of the
Firebird's L<gfix(1)> utility.

Params is a hash reference, with the following keys:

=over

=item db_path (string, required)

The path to the database to connect to. Should include host name if
necessary.

=item user (string, optional)

User name to connect as. Must be SYSDBA or database owner.

=item password (string, optional)

Password to be used for the connection.

Note that user and password are not needed for embedded connections.

=item forced_writes (boolean, optional)

If given, sets the forced writes flag of the database, causing Firebird
to use synchronous writes when working with that database.

=item buffers (integer, optional)

If given, sets the default number of buffers for the database. Can
be overridden on connect time. Note that buffers are measured in database
pages, not bytes.


=back

=head2 DBD::Firebird->service( { params } )

Connects to the services manager of a server, to back up and restore
databases without C<gbak> (since 1.59), and for statistics, validation,
sweep and shutdown without C<gstat> and C<gfix> (since 1.60), and to trace
what happens on the server (since 1.61). See L<DBD::Firebird::Service>.

  my $service = DBD::Firebird->service(
      { host => 'server', user => 'SYSDBA', password => $password } );
  $service->backup( { database => '/srv/db/orders.fdb',
                      file     => '/srv/backup/orders.fbk' } );
  $service->sweep( { database => '/srv/db/orders.fdb' } );

=head1 FAQ

=head2 Why do some operations performing positioned update and delete fail when AutoCommit is on? 

For example, the following code snippet fails:

 $sth = $dbh->prepare(
 "SELECT * FROM ORDERS WHERE user_id < 5 FOR UPDATE OF comment");
 $sth->execute;
 while (@res = $sth->fetchrow_array) {
     $dbh->do("UPDATE ORDERS SET comment = 'Wonderful' WHERE 
     CURRENT OF $sth->{CursorName}");
 }

When B<AutoCommit is on>, a transaction is started within prepare(), and
committed automatically after the last fetch(), or within finish(). Within
do(), a transaction is started right before the statement is executed, and
gets committed right after the statement is executed. The transaction handle
is stored within the database handle. The driver is smart enough not to
override an active transaction handle with a new one. So, if you notice the
snippet above, after the first fetchrow_array(), the do() is still using the
same transaction context, but as soon as it has finished executing the
statement, it B<commits> the transaction, whereas the next fetchrow_array()
still needs the transaction context!

So the secret to make this work is B<to keep the transaction open>. This can
be done in two ways:

=over 4

=item * Using AutoCommit = 0

If yours is default to AutoCommit on, you can put the snippet within a block:

 {
     $dbh->{AutoCommit} = 0;
     # same actions like above ....
     $dbh->commit;
 }

=item * Using $dbh->{fb_softcommit} = 1

This is a driver-specific attribute,You may want to look at
t/70-nested-sth.t to see it in action.

=back

=head2 Why do nested statement handles break under AutoCommit mode?

The same explanation as above applies. The workaround is also
much alike:

 {
     $dbh->{AutoCommit} = 0;
     $sth1 = $dbh->prepare("SELECT * FROM $table");
     $sth2 = $dbh->prepare("SELECT * FROM $table WHERE id = ?");
     $sth1->execute;

     while ($row = $sth1->fetchrow_arrayref) {
        $sth2->execute($row->[0]);
        $res = $sth2->fetchall_arrayref;
     }
     $dbh->commit;
 }

You may also use $dbh->{fb_softcommit}  please check
t/70nested-sth.t for an example on how to use it.

=head2 Why do placeholders fail to bind, generating unknown datatype error message?

You can't bind a field name. The following example will fail:

 $sth = $dbh->prepare("SELECT (?) FROM $table");
 $sth->execute('user_id');

There are cases where placeholders can't be used in conjunction with COLLATE
clause, such as this:

 SELECT * FROM $table WHERE UPPER(author) LIKE UPPER(? COLLATE FR_CA);

This deals with the Firebird's SQL parser, not with C<DBD::Firebird>. The
driver just passes SQL statements through the engine.


=head2 How to do automatic increment for a specific field?

Create a sequence and a trigger to associate it with the field. The
following example creates a sequence named PROD_ID_SEQ, and a trigger for
table ORDERS which uses the generator to perform auto increment on field
PRODUCE_ID with increment size of 1.

 $dbh->do("create sequence PROD_ID_SEQ");
 $dbh->do(
 "CREATE TRIGGER INC_PROD_ID FOR ORDERS
 BEFORE INSERT POSITION 0
 AS BEGIN
   NEW.PRODUCE_ID = NEXT VALUE FOR PROD_ID_SEQ;
 END");

From Firebird 3.0 there are identity columns, which need no sequence or
trigger:

 $dbh->do("CREATE TABLE ORDERS (ID INTEGER GENERATED BY DEFAULT AS IDENTITY, ITEM VARCHAR(40))");

To get the generated value use C<INSERT ... RETURNING ID>, or
L</last_insert_id>, which with L</fb_auto_returning> also works after a
plain INSERT.

=head2 How can I perform LIMIT clause as I usually do in MySQL?

C<LIMIT> clause let users to fetch only a portion rather than the whole 
records as the result of a query. This is particularly efficient and useful 
for paging feature on web pages, where users can navigate back and forth 
between pages. 

Using Firebird 2.5.x this can be implemented by using C<ROWS> .

 http://www.firebirdsql.org/refdocs/langrefupd21-select.html#langrefupd21-select-rows

For example, to display a portion of table employee within your application:

 # fetch record 1 - 5:
 $res = $dbh->selectall_arrayref("SELECT * FROM employee rows 1 to 5)");

 # fetch record 6 - 10: 
 $res = $dbh->selectall_arrayref("SELECT * FROM employee rows 6 to 10)");

=head2 How can I use the date/time formatting attributes?

Those attributes take the same format as the C function strftime()'s.
Examples:

 $attr = {
    fb_timestampformat => '%m-%d-%Y %H:%M',
    fb_dateformat => '%m-%d-%Y',
    fb_timeformat => '%H:%M',
 };

Then, pass it to prepare() method. 

 $sth = $dbh->prepare($stmt, $attr);
 # followed by execute() and fetch(), or:

 $res = $dbh->selectall_arrayref($stmt, $attr);


=head2 Can I set the date/time formatting attributes between prepare and fetch?

No. C<fb_dateformat>, C<fb_timeformat>, and C<fb_timestampformat> can only
be set during $sth->prepare. If this is a problem to you, let me know, and
probably I'll add this capability for the next release.


=head2 Can I change fb_dialect after DBI->connect ?

No. If this is a problem to you, let me know, and probably I'll add this 
capability for the next release.


=head1 OBSOLETE FEATURES

=over 

=item Private Method

C<set_tx_param()> is obsoleted by C<fb_set_tx_param()>.

=item ib_ names

The C<ib_> names of DSN parameters, attributes, private methods and
catalog columns are kept as aliases of the C<fb_> names, see
L</fb_ and ib_ names>.

=back

=head1 TESTED PLATFORMS

=head2 Clients

=over 4

=item Linux

=item FreeBSD

=item Solaris

=item Win32

=back

=head2 Servers

Every change is tested on Linux (x86_64) against Firebird 3.0, 4.0, 5.0 and
6.0 development snapshots, with several Perl versions, see
L<https://github.com/mariuz/perl-dbd-firebird/actions>.

Firebird 2.5 (SuperServer, SuperClassic and Classic on Linux, Windows,
FreeBSD and Solaris) was tested in the past and is expected to keep working.

=head1 AUTHORS

=over 4

=item * DBI by Tim Bunce <Tim.Bunce@pobox.com>

=item * DBD::Firebird by Edwin Pratomo <edpratomo@cpan.org>, Daniel Ritz
<daniel.ritz@gmx.ch> and many others. See L</COPYRIGHT & LICENSE>.

This module is originally based on the work of Bill Karwin's IBPerl.

=back

=head1 BUGS/LIMITATIONS

Please report bugs and feature suggestions at
L<https://github.com/mariuz/perl-dbd-firebird/issues>. Planned work is listed
in F<ROADMAP.md> in the distribution and at
L<https://github.com/mariuz/perl-dbd-firebird/blob/master/ROADMAP.md>.

This module doesn't work with MSWin32 ActivePerl iThreads, and its emulated
fork. Tested with MSWin32 ActivePerl build 809 (Perl 5.8.3). The whole
process will block in unpredictable manner.

Under Linux, this module has been tested with several different iThreads
enabled Perl releases.

No problem occurred so far.. until you try to share a DBI handle ;-)

But if you plan to use thread, you'd better use the latest stable version of
Perl

On FreeBSD you need a Perl compiled with thread support. 

Limitations:

=over 4

=item * C<< $sth->blob_read >> is not supported; see L</STREAMING BLOBS>
for reading BLOBs piece by piece.

=item * Of the services API all but user management is supported (see
L<DBD::Firebird::Service>); C<CREATE USER> and the other SQL statements
for users work instead (Firebird 3.0+).

=back

=head1 SEE ALSO

DBI(3).

=head1 COPYRIGHT & LICENSE

=over

=item Copyright (c) 2010- 2012  Popa Adrian Marius <mapopa@gmail.com>

=item Copyright (c) 2011- 2012  Stefan Suciu <stefbv70@gmail.com>

=item Copyright (c) 2011-2015, 2017, 2024, 2025  Damyan Ivanov <dmn@debian.org>

=item Copyright (c) 2011  Alexandr Ciornii <alexchorny@gmail.com>

=item Copyright (c) 2010, 2011  Mike Pomraning <mjp@pilcrow.madison.wi.us>

=item Copyright (c) 1999-2008  Edwin Pratomo

=item Portions Copyright (c) 2001-2005  Daniel Ritz

=back

The DBD::Firebird module is free software. 
You may distribute under the terms of either the GNU General Public
License or the Artistic License, as specified in the Perl README file.

=head1 ACKNOWLEDGEMENTS

An attempt to enumerate all who have contributed patches (may misses some):
Michael Moehle, Igor Klingen, Sergey Skvortsov, Ilya Verlinsky, Pavel
Zheltouhov, Peter Wilkinson, Mark D. Anderson, Michael Samanov, Michael
Arnett, Flemming Frandsen, Mike Shoyher, Christiaan Lademann.


=cut
