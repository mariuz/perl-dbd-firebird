package DBD::Firebird::TableInfo;

use strict;
use warnings;

sub factory {
    my (undef, $dbh) = @_;
    my ($vers, $klass);

    # "5.0.4" (RDB$GET_CONTEXT, Firebird 2.1 and later; else undef)
    require DBD::Firebird::Common;
    $vers = DBD::Firebird::Common::db::_engine_version($dbh);

    $dbh->trace_msg( "TableInfo factory($dbh [" . ( defined $vers ? $vers : 'before 2.1' ) . "])" );

    if (defined $vers and $vers =~ /^(\d+\.\d+)/ and $1 >= 6) {
        $klass = 'DBD::Firebird::TableInfo::Firebird60';
    } elsif (defined $vers and $vers =~ /^(\d+\.\d+)/ and $1 >= 2.1) {
        $klass = 'DBD::Firebird::TableInfo::Firebird21';
    } else {
        $klass = 'DBD::Firebird::TableInfo::Basic';
    }

    eval "require $klass";
    if ($@) {
        $dbh->set_err(1, "DBD::Firebird::TableInfo factory: $@");
        return undef;
    }
    $klass->new() if $klass;
}

1;
