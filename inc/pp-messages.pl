#!perl
#
#   Makes lib/DBD/FirebirdPP/Messages.pm from the message headers of the
#   Firebird sources:
#
#     perl inc/pp-messages.pl DIR5 DIR6 > lib/DBD/FirebirdPP/Messages.pm
#
#   DIR5 and DIR6: src/include/firebird/impl/msg of Firebird 5.0 and of 6.0.
#   The text of 5.0 is taken where both have one: they differ mostly in the
#   quotes around names, which a server of 6.0 sends with the names.
#

use strict;
use warnings;

my @dirs = @ARGV or die "Usage: $0 <directories of jrd.h, dsql.h ...>\n";

# the facilities whose messages a server sends (firebird/impl/msg_helper.h),
# also those of the services: gbak, gstat, fbsvcmgr, utl, nbackup, fbtracemgr
my %FACILITY = (
    jrd => 0, gfix => 3, dsql => 7, dyn => 8, gbak => 12, sqlerr => 13, sqlwarn => 14, gsec => 18,
    gstat => 21, fbsvcmgr => 22, utl => 23, nbackup => 24, fbtracemgr => 25,
);

my %row;
for my $dir (@dirs) {
  for my $file ( sort keys %FACILITY ) {
    open my $fh, '<', "$dir/$file.h" or die "$dir/$file.h: $!\n";
    while (<$fh>) {
        next unless /^FB_IMPL_MSG/;
        /^FB_IMPL_MSG(?:_SYMBOL|_NO_SYMBOL)?\(\w+,\s*(\d+),\s*(.*)\)\s*\z/
            or die "$file.h, line $.: $_";
        my ( $number, $rest ) = ( $1, $2 );
        my ( $sqlcode, $state ) = ( '', '' );
        ( $sqlcode, $state ) = ( $1, "$2$3" )
            if $rest =~ s/^\w+,\s*(-?\d+),\s*"(\w+)",\s*"(\w+)",\s*//;
        $rest =~ /"((?:[^"\\]|\\.)*)"\s*\z/ or die "$file.h, line $.: $_";
        ( my $text = $1 ) =~ s/\\(.)/$1 eq 'n' ? ' ' : $1 eq 't' ? ' ' : $1/ge;
        next unless length $text;
        my $code = 0x14000000 | $FACILITY{$file} << 16 | $number;
        $row{$code} = "$code|$sqlcode|$state|$text\n" unless exists $row{$code};
    }
  }
}

binmode STDOUT;
print <<'EOT', map( { $row{$_} } sort { $a <=> $b } keys %row );
#
#   DBD::FirebirdPP::Messages - the texts of Firebird's error codes
#
#   Made by inc/pp-messages.pl: do not edit. The server sends codes; their
#   texts, SQLCODEs and SQLSTATEs, which the client library has in
#   firebird.msg, are from the Firebird sources (src/include/firebird/impl/msg).
#
#   The contents below __DATA__ are subject to the Initial Developer's Public
#   License Version 1.0; you may obtain a copy of the License at
#   http://www.ibphoenix.com/main.nfs?a=ibphoenix&page=ibp_idpl.
#   The Original Code was created by Adriano dos Santos Fernandes for the
#   Firebird Open Source RDBMS project. Copyright (c) 2021 Adriano dos Santos
#   Fernandes and all contributors. All Rights Reserved.
#

package DBD::FirebirdPP::Messages;

use strict;
use warnings;

# (read when the module loads, which is at the first error: not later, as a
# forked process would share the file position)
my %messages;
{
    local ( $_, $/ ) = ( undef, "\n" );
    while (<DATA>) {
        chomp;
        my ( $code, @m ) = split /\|/, $_, 4;
        $messages{$code} = \@m;
    }
    close DATA;
}

# [ SQLCODE, SQLSTATE, text ] of a code, or nothing
sub get { return $messages{ $_[0] } }

1;

__DATA__
EOT
