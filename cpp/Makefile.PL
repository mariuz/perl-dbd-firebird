#
#   DBD::FirebirdCpp - a prototype of a driver on fb-cpp, a C++ wrapper of
#   the OO API of Firebird. It is not built with the rest of DBD::Firebird:
#
#     sh build-fb-cpp.sh /path/to/fb-cpp $FIREBIRD_HOME/include
#     perl Makefile.PL FBCPP_DIR=/path/to/fb-cpp FIREBIRD_HOME=/opt/firebird
#     make && make test
#
#   fb-cpp needs the headers of Firebird 4.0 or later; it runs on the client
#   library of 3.0 too. For a 3.0 client give the newer headers apart:
#   FIREBIRD_INCLUDE=/path/to/firebird-5/include.
#
use strict;
use warnings;
use Config;
use ExtUtils::MakeMaker;

my %arg;
@ARGV = grep { /^(FBCPP_DIR|FIREBIRD_HOME|FIREBIRD_INCLUDE)=(.*)\z/ ? do { $arg{$1} = $2; 0 } : 1 } @ARGV;
my $fbcpp  = $arg{FBCPP_DIR}     // $ENV{FBCPP_DIR};
my $fbhome = $arg{FIREBIRD_HOME} // $ENV{FIREBIRD_HOME} // '/opt/firebird';
my $fbinc  = $arg{FIREBIRD_INCLUDE} // $ENV{FIREBIRD_INCLUDE} // "$fbhome/include";
die "Give FBCPP_DIR, a checkout of fb-cpp built with build-fb-cpp.sh\n"
    unless $fbcpp && -f "$fbcpp/libfb-cpp.a";
die "No Firebird headers in $fbinc: give FIREBIRD_HOME or FIREBIRD_INCLUDE\n"
    unless -f "$fbinc/firebird/Interface.h";
die "The headers in $fbinc are older than Firebird 4.0: give FIREBIRD_INCLUDE\n"
    unless do { local ( @ARGV, $/ ) = "$fbinc/firebird/IdlFbInterfaces.h"; <> =~ /class IInt128\b/ };

my $cxx = $ENV{CXX} || 'g++';

WriteMakefile(
    NAME          => 'DBD::FirebirdCpp',
    VERSION_FROM  => 'lib/DBD/FirebirdCpp.pm',
    ABSTRACT      => 'DBI driver for Firebird on fb-cpp (prototype)',
    LICENSE       => 'perl',
    CC            => $cxx,
    LD            => $cxx,
    CCFLAGS       => "$Config{ccflags} -std=c++20",
    INC           => "-I$fbcpp/src -I$fbcpp/src/fb-cpp -I$fbinc",
    DEFINE        => '-DFB_CPP_USE_BOOST_DLL=0 -DFB_CPP_USE_BOOST_MULTIPRECISION=0 -DFB_CPP_USE_BOOST_DECIMAL=0',
    MYEXTLIB      => "$fbcpp/libfb-cpp.a",
    LIBS          => ["-L$fbhome/lib -lfbclient"],
    XSOPT         => '-C++',
    PREREQ_PM     => { DBI => 1.41 },
    PM            => { 'lib/DBD/FirebirdCpp.pm' => '$(INST_LIB)/DBD/FirebirdCpp.pm' },
    test          => { TESTS => 't/*.t' },
);
