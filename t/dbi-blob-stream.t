#!perl
#
#   Streaming BLOBs: fb_blob_stream fetches BLOB columns as
#   DBD::Firebird::Blob objects read piece by piece; fb_blob_create makes a
#   BLOB written piece by piece and bound as a parameter value.
#

use strict;
use warnings;

use Test::More;
use DBI;

use lib 't', '.';

use TestFirebird;
my $T = TestFirebird->new;
$T->needs('blob_stream');
my $class = $T->dbd . '::Blob';

my ( $dbh, $error_str ) = $T->connect_to_database(
    {   RaiseError     => 1,
        PrintError     => 0,
        AutoCommit     => 1,
        LongReadLen    => 1000,
        fb_enable_utf8 => 1,
    }
);

if ($error_str) {
    BAIL_OUT("Unknown: $error_str!");
}

unless ( $dbh->isa('DBI::db') ) {
    plan skip_all => 'Connection to database failed, cannot continue testing';
}

my @warnings;
$SIG{__WARN__} = sub { push @warnings, @_ };

my $table = 'TEST_BLOB_STREAM';
eval { $dbh->do("DROP TABLE $table") };
$dbh->do("CREATE TABLE $table (id INTEGER, b BLOB, t BLOB SUB_TYPE TEXT)");

my $binary = join '', map { chr( $_ % 256 ) } 0 .. 300_000;
my $word   = "h\x{e9}llo \x{20ac} w\x{f6}rld \x{1F600} ";
my $text   = $word x 3000;

sub stream_sth {
    my ($sql) = @_;
    return $dbh->prepare( $sql, { fb_blob_stream => 1 } );
}

sub read_all {
    my ( $blob, $size ) = @_;
    my ( $data, $chunks ) = ( '', 0 );
    while ( defined( my $chunk = $blob->read($size) ) ) {
        $data .= $chunk;
        $chunks++;
    }
    return wantarray ? ( $data, $chunks ) : $data;
}

sub in_transaction {
    my $info = eval { $dbh->func('fb_tx_info') };
    return $info ? 1 : 0;
}

# --- writing --------------------------------------------------------------
{
    my $w = $dbh->func('fb_blob_create');
    isa_ok $w, $class, 'fb_blob_create';
    ok $w->is_writer, 'a writer';
    for ( my $i = 0; $i < length $binary; $i += 70_000 ) {
        $w->write( substr( $binary, $i, 70_000 ) );
    }
    is $w->length, length $binary, 'length counts the bytes written';

    my $tw = $dbh->func('fb_blob_create');
    $tw->write($word) for 1 .. 3000;

    ok $dbh->do( "INSERT INTO $table VALUES (1, ?, ?)", undef, $w, $tw ),
      'bind writers as parameter values';
    ok !in_transaction(), 'AutoCommit ends the transaction';

    eval { $w->write('more') };
    like $@, qr/${class}::write failed: The BLOB is closed/,
      'binding closed the writer';

    local $dbh->{LongReadLen} = 10_000_000;
    my ( $b, $t ) = $dbh->selectrow_array("SELECT b, t FROM $table WHERE id = 1");
    ok $b eq $binary, 'BLOB written in pieces reads back whole';
    is $t, $text, 'text BLOB written in pieces reads back whole';

    $dbh->do( "INSERT INTO $table VALUES (2, ?, ?)",
        undef, $dbh->func('fb_blob_create'), '' );
    $dbh->do("INSERT INTO $table VALUES (3, NULL, NULL)");
}

# --- reading --------------------------------------------------------------
{
    my $sth = stream_sth("SELECT id, b, t FROM $table ORDER BY id");
    is $sth->{fb_blob_stream}, 1, 'fb_blob_stream from prepare';
    $sth->execute;

    my $row = $sth->fetchrow_arrayref;
    my ( $b, $t ) = @$row[ 1, 2 ];
    isa_ok $b, $class, 'BLOB column';
    ok !$b->is_writer, 'a reader';
    is $b->subtype, 0, 'binary subtype';
    is $t->subtype, 1, 'text subtype';
    is $b->length, length $binary, 'length before reading';

    my ( $data, $chunks ) = read_all( $b, 65536 );
    ok $data eq $binary, 'binary BLOB read in pieces, bigger than LongReadLen';
    is $chunks, int( length($binary) / 65536 ) + 1, 'pieces of the size asked';
    is $b->read(10), undef, 'undef again after the end';
    is $dbh->err, undef, 'the end is not an error';

    is $t->read(0), '', 'read(0) is an empty string';
    my $s = read_all( $t, 5 );
    is $s, $text, 'UTF-8 text read in 5-byte pieces: characters are not split';
    ok utf8::is_utf8($s), 'decoded with fb_enable_utf8';

    $row = $sth->fetchrow_arrayref;
    is $row->[0], 2, 'second row';
    is $row->[1]->length, 0, 'empty BLOB length';
    is $row->[1]->read, undef, 'empty BLOB: undef at once';

    $row = $sth->fetchrow_arrayref;
    is_deeply [ @$row[ 1, 2 ] ], [ undef, undef ], 'NULL BLOBs are undef';
    ok !$sth->fetchrow_arrayref, 'end of rows';
    ok !in_transaction(), 'AutoCommit: no transaction left';
}

# --- read after the fetch committed (AutoCommit) ---------------------------
{
    my $sth = stream_sth("SELECT b, t FROM $table WHERE id = 1");
    $sth->execute;
    my $rows = $sth->fetchall_arrayref;
    ok !in_transaction(), 'fetchall committed';
    my ( $b, $t ) = @{ $rows->[0] };
    is $b->read(100), substr( $binary, 0, 100 ), 'read starts its own transaction';
    ok in_transaction(), 'which stays while the BLOB is open';
    is read_all( $t, 1000 ), $text, 'a second BLOB in the same transaction';
    ok in_transaction(), 'still open: the first BLOB is not finished';
    ok $b->close, 'close';
    ok !in_transaction(), 'closing the last BLOB commits it';
    eval { $b->read(1) };
    like $@, qr/The BLOB is closed/, 'read after close';
}

# --- copy a BLOB by binding a reader -----------------------------------------
{
    my $sth = stream_sth("SELECT b FROM $table WHERE id = 1");
    $sth->execute;
    my ($b) = $sth->fetchrow_array;
    $sth->finish;
    $dbh->do( "INSERT INTO $table (id, b) VALUES (4, ?)", undef, $b );
    my ($len) = $dbh->selectrow_array(
        "SELECT OCTET_LENGTH(b) FROM $table WHERE id = 4");
    is $len, length $binary, 'a fetched BLOB bound as a parameter is copied';
}

# --- reading inside the fetch loop, set by STORE -----------------------------
{
    my $sth = $dbh->prepare("SELECT id, b FROM $table WHERE b IS NOT NULL ORDER BY id");
    is $sth->{fb_blob_stream}, 0, 'fb_blob_stream off by default';
    $sth->{fb_blob_stream} = 1;
    $sth->execute;
    my %len;
    while ( my ( $id, $b ) = $sth->fetchrow_array ) {
        $len{$id} = length read_all( $b, 100_000 );
    }
    is_deeply \%len, { 1 => length $binary, 2 => 0, 4 => length $binary },
      'BLOBs read inside the fetch loop';
}

# --- small BLOBs (Firebird 5.0 sends them with the rows) ----------------------
{
    my $sql = 'SELECT CAST(? || n AS BLOB SUB_TYPE TEXT) FROM (SELECT 1 n FROM RDB$DATABASE '
      . 'UNION ALL SELECT 2 FROM RDB$DATABASE UNION ALL SELECT 3 FROM RDB$DATABASE) ORDER BY n';
    $sql =~ s/\?/'small $word'/;
    my $value = sub { my ($v) = @_; return ref $v ? scalar read_all( $v, 7 ) : $v };

    $dbh->{AutoCommit} = 0;        # (they are temporary: gone with the transaction)
    my $sth = $dbh->prepare($sql);
    $sth->execute;
    $sth->{fb_blob_stream} = 1;    # after execute, before the first fetch
    my @rows = map { $_->[0] } @{ $sth->fetchall_arrayref };
    is_deeply [ map { ref } @rows ], [ ($class) x 3 ], 'fb_blob_stream set after execute';
    is_deeply [ map { $value->($_) } @rows ], [ map { "small $word$_" } 1 .. 3 ], '... the values';

    $sth->{fb_blob_stream} = 0;
    $sth->execute;
    is_deeply [ map { @$_ } @{ $sth->fetchall_arrayref } ], [ map { "small $word$_" } 1 .. 3 ],
      'turned off: strings again';

    # between two rows it may be too late for the rows that follow, which
    # must be right all the same
    for my $on ( 1, 0 ) {
        $sth->{fb_blob_stream} = $on;
        $sth->execute;
        my @got = $value->( $sth->fetchrow_array );
        $sth->{fb_blob_stream} = !$on;
        while ( my ($v) = $sth->fetchrow_array ) { push @got, $value->($v) }
        is_deeply \@got, [ map { "small $word$_" } 1 .. 3 ], "changed between rows (from $on)";
    }
    undef $sth;
    $dbh->commit;
    $dbh->{AutoCommit} = 1;
}

# --- errors -------------------------------------------------------------------
{
    $dbh->{AutoCommit} = 0;

    my $sth = stream_sth("SELECT b FROM $table WHERE id = 1");
    $sth->execute;
    my ($b) = $sth->fetchrow_array;
    $sth->finish;
    is length $b->read(10), 10, 'read in a transaction';
    $dbh->commit;
    eval { $b->read(10) };
    like $@, qr/^${class}::read failed: The BLOB's transaction has ended/,
      'read after commit dies under RaiseError';

    {
        local $dbh->{RaiseError} = 0;
        local $dbh->{PrintError} = 1;
        my @warn;
        local $SIG{__WARN__} = sub { push @warn, @_ };
        is $b->read(10), undef, 'undef without RaiseError';
        ok $dbh->err, 'err set';
        like $dbh->errstr, qr/transaction has ended/, 'errstr';
        like $warn[0], qr/${class}::read failed/, 'PrintError warns';
    }

    my $w = $dbh->func('fb_blob_create');
    $w->write('abc');
    $dbh->rollback;
    eval { $dbh->do( "INSERT INTO $table (id, b) VALUES (5, ?)", undef, $w ) };
    like $@, qr/created in a transaction that has ended/,
      'a writer from a finished transaction cannot be bound';
    $dbh->rollback;

    $w = $dbh->func('fb_blob_create');
    eval { $w->read(1) };
    like $@, qr/being written: it cannot be read/, 'writer cannot read';
    $sth->execute;
    ($b) = $sth->fetchrow_array;
    $sth->finish;
    eval { $b->write('x') };
    like $@, qr/can only be read/, 'reader cannot write';

    my ( $dbh2, $err2 ) = $T->connect_to_database( { RaiseError => 1, PrintError => 0 } );
    eval { $dbh2->do( "INSERT INTO $table (id, b) VALUES (6, ?)", undef, $w ) };
    like $@, qr/another database handle/, 'a BLOB of another connection';
    $dbh2->disconnect;

    undef $w;    # dropped, never bound
    $dbh->rollback;

    my ($n) = $dbh->selectrow_array("SELECT COUNT(*) FROM $table WHERE id >= 5");
    is $n, 0, 'nothing written by the failed binds';
    $dbh->commit;
    $dbh->{AutoCommit} = 1;
}

$dbh->do("DROP TABLE $table");
is_deeply \@warnings, [], 'no warnings';
ok $dbh->disconnect, 'disconnect';

done_testing;
