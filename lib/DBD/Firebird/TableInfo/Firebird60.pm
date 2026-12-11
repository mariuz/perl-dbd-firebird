package DBD::Firebird::TableInfo::Firebird60;

# Firebird 6 and later: tables live in SQL schemas (RDB$SCHEMA_NAME)

use strict;
use warnings;

use DBD::Firebird::TableInfo::Firebird21;
use vars qw(@ISA);
@ISA = qw(DBD::Firebird::TableInfo::Firebird21);

sub list_schema {
    my ($self, $dbh) = @_;

    my $sth = $dbh->prepare(<<'__eosql');
  SELECT CAST(NULL AS CHAR(1))  AS TABLE_CAT,
         TRIM(rdb$schema_name)  AS TABLE_SCHEM,
         CAST(NULL AS CHAR(1))  AS TABLE_NAME,
         CAST(NULL AS CHAR(1))  AS TABLE_TYPE,
         TRIM(rdb$description)  AS REMARKS
    FROM rdb$schemas
   ORDER BY 2
__eosql

    if ($sth) {
        $sth->{ChopBlanks} = 1;
        $sth->execute or return undef;
    }
    $sth;
}

sub schema_column { 'TRIM(rdb$schema_name)' }

# $self->{schema} is the schema search pattern given to table_info
sub schema_conditions {
    my ($self, $conditions, $bindvars) = @_;
    my $schema = $self->{schema};

    return unless defined($schema) and length($schema) and $schema ne '%';
    push @$conditions, ($schema =~ /[_%]/
                        ? 'TRIM(rdb$schema_name) LIKE ?'
                        : 'rdb$schema_name = ?');
    push @$bindvars, $schema;
}

1;
__END__
# vim:set et ts=4:
