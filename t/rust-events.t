#!perl
#
#   DBD::FirebirdRust: events. Its event handles are those of
#   DBD::FirebirdPP, so this is t/pp-events.t with the other driver.
#

use strict;
use warnings;

use Test::More;

plan skip_all => "DBD::FirebirdRust was not built: " . ( split /\n| \(/, $@ )[0]
  unless eval { require DBD::FirebirdRust; 1 };

our $DRIVER = "FirebirdRust";
do "./t/pp-events.t";
die $@ if $@;
