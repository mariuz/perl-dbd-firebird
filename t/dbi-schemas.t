#!perl
#
#   Firebird 6 SQL schemas in the catalog methods: TABLE_SCHEM and the
#   schema arguments of table_info, tables, primary_key_info, column_info,
#   foreign_key_info and statistics_info
#

use strict;
use warnings;

use Test::More;
use DBI;

use lib 't', '.';

use TestFirebird;
my $T = TestFirebird->new;

my ( $dbh, $error_str ) = $T->connect_to_database( { RaiseError => 1, PrintError => 0 } );

if ($error_str) {
    BAIL_OUT("Unknown: $error_str!");
}

unless ( $dbh->isa('DBI::db') ) {
    plan skip_all => 'Connection to database failed, cannot continue testing';
}

my $orig_ver = $dbh->func( version => 'fb_database_info' )->{version};
( my $ver = $orig_ver ) =~ s/.*\bFirebird\s*//;
my ($major) = $ver =~ /^(\d+)\./;

unless ( $major && $major >= 6 ) {
    # older servers: no schemas, TABLE_SCHEM stays NULL
    my $sth = $dbh->table_info( '', '%', '' );
    ok !defined $sth->fetch, 'no schemas before Firebird 6';
    is $dbh->get_info(39), '', 'SQL_SCHEMA_TERM is empty';
    my $any = $dbh->table_info( undef, undef, 'RDB$DATABASE' )->fetchrow_hashref;
    ok !defined $any->{TABLE_SCHEM}, 'TABLE_SCHEM is NULL';
    done_testing;
    exit;
}

my $base   = find_new_table($dbh);
my $schema = "${base}_S";
my $parent = "${base}_P";
my $child  = "${base}_C";
my $domain = "${base}_DM";

$dbh->do("CREATE SCHEMA $schema");
$dbh->do("CREATE DOMAIN $schema.$domain AS VARCHAR(20)");

# the same table name in PUBLIC and in the new schema
$dbh->do("CREATE TABLE PUBLIC.$parent (ID INTEGER NOT NULL PRIMARY KEY, A INTEGER)");
$dbh->do(<<"SQL");
CREATE TABLE $schema.$parent (
  K    INTEGER NOT NULL,
  NAME $schema.$domain,
  CONSTRAINT ${base}_PK PRIMARY KEY (K)
)
SQL
$dbh->do(<<"SQL");
CREATE TABLE $schema.$child (
  ID   INTEGER NOT NULL,
  PID  INTEGER REFERENCES PUBLIC.$parent (ID),
  SPID INTEGER REFERENCES $schema.$parent (K)
)
SQL
$dbh->do("CREATE INDEX ${base}_IX ON $schema.$parent (NAME)");
$dbh->do("INSERT INTO PUBLIC.$parent (ID) VALUES ($_)") for 1 .. 2;
$dbh->do("INSERT INTO $schema.$parent (K) VALUES ($_)") for 1 .. 5;

is $dbh->get_info(39), 'SCHEMA', 'SQL_SCHEMA_TERM';
is $dbh->get_info(91), 31, 'SQL_SCHEMA_USAGE';

# -- table_info

my $schemas = $dbh->table_info( '', '%', '' )->fetchall_arrayref( {} );
my %schemas = map { $_->{TABLE_SCHEM} => 1 } @$schemas;
ok $schemas{$_}, "schema $_ listed" for 'PUBLIC', 'SYSTEM', $schema;
ok !grep( { defined $_->{TABLE_NAME} } @$schemas ), 'schema rows have no TABLE_NAME';

my $rows = $dbh->table_info( undef, undef, $parent, 'TABLE' )->fetchall_arrayref( {} );
is_deeply [ sort map { $_->{TABLE_SCHEM} } @$rows ], [ sort 'PUBLIC', $schema ],
  'table_info: one row per schema';

$rows = $dbh->table_info( undef, $schema, '%', 'TABLE' )->fetchall_arrayref( {} );
is_deeply [ sort map { $_->{TABLE_NAME} } @$rows ], [ sort $child, $parent ],
  'table_info: tables of one schema';
ok !grep( { $_->{TABLE_SCHEM} ne $schema } @$rows ), 'table_info: TABLE_SCHEM';

$rows = $dbh->table_info( undef, 'SYS%', 'RDB$DATABASE' )->fetchall_arrayref( {} );
is scalar @$rows, 1, 'table_info: schema pattern';
is $rows->[0]{TABLE_SCHEM}, 'SYSTEM', 'system tables are in SYSTEM';

# -- tables: schema-qualified, quoted names

my @tables = $dbh->tables( undef, $schema, $parent, 'TABLE' );
is_deeply \@tables, [qq{"$schema"."$parent"}], 'tables: schema-qualified name';
my ($n) = $dbh->selectrow_array("SELECT COUNT(*) FROM $tables[0]");
is $n, 5, 'the name from tables can be used in SQL';

# -- primary_key_info

$rows = $dbh->primary_key_info( undef, $schema, $parent )->fetchall_arrayref( {} );
is scalar @$rows, 1, 'primary_key_info: one schema';
is $rows->[0]{TABLE_SCHEM}, $schema, 'primary_key_info: TABLE_SCHEM';
is $rows->[0]{COLUMN_NAME}, 'K', 'primary_key_info: column';
is $rows->[0]{PK_NAME}, "${base}_PK", 'primary_key_info: name';
is_deeply [ $dbh->primary_key( undef, 'PUBLIC', $parent ) ], ['ID'],
  'primary_key: PUBLIC';

$rows = $dbh->primary_key_info( undef, undef, $parent )->fetchall_arrayref( {} );
is_deeply [ map { "$_->{TABLE_SCHEM}.$_->{COLUMN_NAME}" } @$rows ],
  [ sort "PUBLIC.ID", "$schema.K" ], 'primary_key_info: all schemas';

# -- column_info

$rows = $dbh->column_info( undef, $schema, $parent, '%' )->fetchall_arrayref( {} );
is_deeply [ map { $_->{COLUMN_NAME} } @$rows ], [qw(K NAME)], 'column_info: one schema';
is_deeply [ map { $_->{ORDINAL_POSITION} } @$rows ], [ 1, 2 ], 'column_info: positions';
ok !grep( { $_->{TABLE_SCHEM} ne $schema } @$rows ), 'column_info: TABLE_SCHEM';
is $rows->[1]{DOMAIN_NAME}, $domain, 'column_info: DOMAIN_NAME';
is $rows->[1]{DOMAIN_SCHEM}, $schema, 'column_info: DOMAIN_SCHEM';
is $rows->[1]{COLUMN_SIZE}, 20, 'column_info: domain type';

$rows = $dbh->column_info( undef, '%', $parent, '%' )->fetchall_arrayref( {} );
is_deeply [ map { "$_->{TABLE_SCHEM}.$_->{COLUMN_NAME}.$_->{ORDINAL_POSITION}" } @$rows ],
  [ "PUBLIC.ID.1", "PUBLIC.A.2", "$schema.K.1", "$schema.NAME.2" ],
  'column_info: positions per schema';

# -- foreign_key_info

$rows = $dbh->foreign_key_info( undef, undef, undef, undef, $schema, $child )
  ->fetchall_arrayref( {} );
is_deeply [ map { "$_->{UK_TABLE_SCHEM}.$_->{UK_TABLE_NAME}.$_->{UK_COLUMN_NAME}"
                  . " <- $_->{FK_TABLE_SCHEM}.$_->{FK_COLUMN_NAME}" } @$rows ],
  [ sort( "PUBLIC.$parent.ID <- $schema.PID", "$schema.$parent.K <- $schema.SPID" ) ],
  'foreign_key_info: across schemas';

$rows = $dbh->foreign_key_info( undef, 'PUBLIC', $parent, undef, undef, undef )
  ->fetchall_arrayref( {} );
is_deeply [ map { "$_->{FK_TABLE_SCHEM}.$_->{FK_COLUMN_NAME}" } @$rows ],
  ["$schema.PID"], 'foreign_key_info: by referenced schema';
is $rows->[0]{UNIQUE_OR_PRIMARY}, 'PRIMARY', 'foreign_key_info: UNIQUE_OR_PRIMARY';

# -- statistics_info

$rows = $dbh->statistics_info( undef, $schema, $parent, 0, 0 )->fetchall_arrayref( {} );
is $rows->[0]{TYPE}, 'table', 'statistics_info: table row first';
is $rows->[0]{CARDINALITY}, 5, 'statistics_info: rows of the schema table';
ok !grep( { $_->{TABLE_SCHEM} ne $schema } @$rows ), 'statistics_info: TABLE_SCHEM';
is_deeply [ sort map { $_->{INDEX_NAME} } grep { defined $_->{INDEX_NAME} } @$rows ],
  [ sort "${base}_IX", "${base}_PK" ], 'statistics_info: indexes of the schema table';

$rows = $dbh->statistics_info( undef, undef, $parent, 0, 0 )->fetchall_arrayref( {} );
is $rows->[0]{TABLE_SCHEM}, 'PUBLIC', 'statistics_info: unqualified name -> search path';
is $rows->[0]{CARDINALITY}, 2, 'statistics_info: rows of the PUBLIC table';

# -- cleanup

$dbh->do("DROP TABLE $schema.$child");
$dbh->do("DROP TABLE $schema.$parent");
$dbh->do("DROP TABLE PUBLIC.$parent");
$dbh->do("DROP DOMAIN $schema.$domain");
$dbh->do("DROP SCHEMA $schema");
$dbh->disconnect;

done_testing;
