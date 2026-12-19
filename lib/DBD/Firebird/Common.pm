#
#   DBD::Firebird::Common - the Perl side shared by the Firebird drivers
#
#   You may distribute under the terms of either the GNU General Public
#   License or the Artistic License, as specified in the Perl README file.
#

package DBD::Firebird::Common;

use strict;
use warnings;

use DBI ();
use POSIX ();

# the database handle methods written in Perl only: they run SQL through
# prepare and execute, so DBD::Firebird and DBD::FirebirdFFI share them
our @DB_METHODS = qw(
  primary_key_info table_info column_info foreign_key_info statistics_info
  get_info type_info_all
  last_insert_id _auto_returning_sql
  _catalog_rows _catalog_sth _catalog_like _catalog_type _catalog_default
  _engine_version _has_schemas _resolve_schema
);

# install them in a driver's ::db package
sub install_db {
    my ( $class, $pkg ) = @_;
    no strict 'refs';
    *{"${pkg}::$_"} = \&{"DBD::Firebird::Common::db::$_"} for @DB_METHODS;
    return;
}

# the same for the statement handle methods, in a driver's ::st package
sub install_st {
    my ( $class, $pkg ) = @_;
    no strict 'refs';
    *{"${pkg}::$_"} = \&{"DBD::Firebird::Common::st::$_"}
      for qw(bind_param_array execute_for_fetch);
    *{"${pkg}::fb_scroll"} = *{"${pkg}::ib_scroll"} = \&DBD::Firebird::Common::st::fb_scroll;
    return;
}

# the DSN parameters, in the order of values given without a name
our @DSN_KEYS = qw(
  database host port fb_role fb_dbkey_scope fb_charset fb_dialect fb_cache
  fb_lc_time fb_db_triggers fb_session_time_zone fb_set_bind
  fb_decfloat_round fb_decfloat_traps fb_parallel_workers fb_config
  fb_max_inline_blob_size fb_search_path
);

# taken from JWIED's DBD::mysql, with slight modification
sub _OdbcParse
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

# ---- values, as DBD::FirebirdFFI and DBD::FirebirdPP read them ----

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

package DBD::Firebird::Common::db;

use strict;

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

    my $column = _driver_identity_column( $dbh, $table, $schema );
    return undef unless defined $column;

    ( my $quoted = $column ) =~ s/"/""/g;
    ( my $stmt = $sql ) =~ s/;\s*\z//;
    return "$stmt\nRETURNING \"$quoted\"";
}

# the driver's own _identity_column: no DBI method, so not called as one
sub _driver_identity_column
{
    my ( $dbh, @args ) = @_;
    my $code = $dbh->FETCH('ImplementorClass')->can('_identity_column');
    return $code->( $dbh, @args );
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
    my $identity = _driver_identity_column( $dbh, @{ $r[0] }[ 0, 3 ] );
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

package DBD::Firebird::Common::st;

use strict;
use warnings;

# $sth->func($where, $n, 'fb_scroll'): move a scrollable cursor and fetch
my %SCROLL = ( next => 0, prior => 1, first => 2, last => 3,
               absolute => 4, relative => 5 );

sub fb_scroll
{
    my ( $sth, $where, $n ) = @_;
    my $op = defined $where ? $SCROLL{ lc $where } : undef;
    return $sth->set_err( $DBI::stderr, "fb_scroll: unknown direction '"
          . ( $where // '' ) . "' (next, prior, first, last, absolute or relative)" )
      unless defined $op;
    return $sth->set_err( $DBI::stderr, "fb_scroll: $where needs a number of rows" )
      if $op >= 4 and !( defined $n and $n =~ /^[-+]?\d+\z/ );
    # (a handle is a DBI::st: the driver's own functions are in its class)
    my $set = $sth->{ImplementorClass}->can('_scroll_set');
    $set->( $sth, $op, $op >= 4 ? $n : 0 ) or return undef;
    return $sth->fetch;
}

# execute_array (and execute_for_fetch): the rows of an INSERT, UPDATE or
# DELETE go to the server in batches (Firebird 4.0+); see BATCH EXECUTION
my $BATCH_ROWS = 1000;

sub execute_for_fetch
{
    my ( $sth, $fetch_tuple_sub, $tuple_status ) = @_;

    my $class = $sth->{ImplementorClass};    # with the driver's own functions
    return DBD::_::st::execute_for_fetch( $sth, $fetch_tuple_sub, $tuple_status )
      unless $class->can('_batch_usable')->($sth);
    my $batch_execute = $class->can('_batch_execute');

    ($tuple_status) ? @$tuple_status = () : $tuple_status = [];
    my ( $rc_total, $err_count ) = ( 0, 0 );
    my $more = 1;
    while ($more) {
        my @rows;
        while ( @rows < $BATCH_ROWS ) {
            my $tuple = $fetch_tuple_sub->();
            unless ($tuple) { $more = 0; last }
            push @rows, [@$tuple];
        }
        last unless @rows;

        my $status = $batch_execute->( $sth, \@rows ) or return undef;
        for my $k ( 0 .. $#rows ) {
            my $rc = $status->[$k];
            # a row the batch could not take: on its own
            $rc = $sth->execute( @{ $rows[$k] } ) || [ $sth->err, $sth->errstr, $sth->state ]
              unless defined $rc;
            $rc = '0E0' if !ref $rc and $rc eq '0';    # as execute
            push @$tuple_status, $rc;
            if ( ref $rc ) { $err_count++ }
            else { $rc_total = ( $rc >= 0 && $rc_total >= 0 ) ? $rc_total + $rc : -1 }
        }
    }

    my $tuples = @$tuple_status;
    return $sth->set_err( $DBI::stderr, "executing $tuples generated $err_count errors" )
      if $err_count;
    $tuples ||= "0E0";
    return $tuples unless wantarray;
    return ( $tuples, $rc_total );
}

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

__END__

=head1 NAME

DBD::Firebird::Common - the Perl side shared by the drivers of DBD::Firebird

=head1 DESCRIPTION

The database handle methods that are written in Perl only (C<table_info>,
C<column_info>, C<primary_key_info>, C<foreign_key_info>,
C<statistics_info>, C<get_info>, C<type_info_all>, C<last_insert_id>) run SQL queries through
C<prepare> and C<execute>, so L<DBD::Firebird>,
L<DBD::FirebirdFFI> and L<DBD::FirebirdPP> use them:
C<< DBD::Firebird::Common->install_db($package) >> puts them in a driver's
C<::db> package. C<install_st> does the same for the statement handle
methods (C<bind_param_array>, C<execute_for_fetch>, C<fb_scroll>). They are
documented in L<DBD::Firebird>.

=cut
