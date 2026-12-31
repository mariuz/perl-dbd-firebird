#
#   DBD::FirebirdCpp: the driver on fb-cpp (cpp/fb-cpp, vendored), a C++20
#   wrapper of the OO API of Firebird.
#
#   The Makefile.PL of DBD::Firebird runs this one when a C++20 compiler and
#   the headers of Firebird 4.0 or later are there, with what it found in
#   $FB::INC, $FB::CPP_CXX, $FB::CPP_LIBS and $FB::CPP_LDDLFLAGS. It also
#   works on its own:
#
#     perl Makefile.PL FIREBIRD_HOME=/opt/firebird
#     make && make install
#
#   Its tests are t/cpp-*.t of DBD::Firebird.
#
#   fb-cpp needs the headers of Firebird 4.0 or later; it runs on the client
#   library of 3.0 too. For a 3.0 client give the newer headers apart:
#   FIREBIRD_INCLUDE=/path/to/firebird-5/include.
#
use strict;
use warnings;
use Config;
use File::Spec;
use ExtUtils::MakeMaker;

my %arg;
@ARGV = grep { /^(FIREBIRD_HOME|FIREBIRD_INCLUDE|FIREBIRD_LIB)=(.*)\z/ ? do { $arg{$1} = $2; 0 } : 1 } @ARGV;
my $fbhome = $arg{FIREBIRD_HOME} // $FB::HOME // $ENV{FIREBIRD_HOME} // '/opt/firebird';
my $fbinc  = $arg{FIREBIRD_INCLUDE} // $FB::INC // $ENV{FIREBIRD_INCLUDE} // "$fbhome/include";
my $fblib  = $arg{FIREBIRD_LIB} // $FB::LIB // $ENV{FIREBIRD_LIB} // "$fbhome/lib";

die "No Firebird headers in $fbinc: give FIREBIRD_HOME or FIREBIRD_INCLUDE\n"
    unless -f "$fbinc/firebird/Interface.h";
die "The headers in $fbinc are older than Firebird 4.0: give FIREBIRD_INCLUDE\n"
    unless do { local ( @ARGV, $/ ) = "$fbinc/firebird/IdlFbInterfaces.h"; <> =~ /class IInt128\b/ };

my $cxx = $FB::CPP_CXX || $ENV{CXX} || 'g++';

# the sources of fb-cpp: each to an object of its own name here
my $src = File::Spec->catdir( 'fb-cpp', 'src', 'fb-cpp' );
opendir my $dir, $src or die "$src: $!";
# (not the services API, which this driver does not use yet, and which
# needs the headers of Firebird 5.0)
my @fbcpp = sort grep { /\.cpp\z/ && !/^(?:Backup|Database|Service)Manager\.cpp\z/ } readdir $dir;
closedir $dir;
my @objects = map { ( my $o = "fbcpp_$_" ) =~ s/\.cpp\z/\$(OBJ_EXT)/; $o } @fbcpp;

my $define = '-DFB_CPP_USE_BOOST_DLL=0 -DFB_CPP_USE_BOOST_MULTIPRECISION=0 -DFB_CPP_USE_BOOST_DECIMAL=0';

sub MY::postamble {
    # (not $(CCCMD): its -DVERSION would clash with fb-cpp)
    my $rules = '';
    for my $i ( 0 .. $#fbcpp ) {
        my $cpp = File::Spec->catfile( $src, $fbcpp[$i] );
        $rules .= "$objects[$i] : $cpp\n"
            . "\t\$(CC) -c \$(CCFLAGS) \$(OPTIMIZE) \$(CCCDLFLAGS) \$(DEFINE) \$(INC) -o $objects[$i] $cpp\n\n";
    }
    return $rules;
}

# link with the C++ compiler, which adds its standard library: the main
# Makefile may pass its own LD, the C compiler, to this one (the MakeMaker of
# Debian and Ubuntu has LD in PASTHRU), but not its CC
{
    package MY;    # (for SUPER)

    sub dynamic_lib {
        my $rules = shift->SUPER::dynamic_lib(@_);
        $rules =~ s/\$\(LD\)/\$(CC)/g;
        return $rules;
    }
}

WriteMakefile(
    NAME         => 'DBD::FirebirdCpp',
    VERSION_FROM => 'lib/DBD/FirebirdCpp.pm',
    ABSTRACT     => 'DBI driver for Firebird on fb-cpp, the C++ wrapper of the OO API',
    AUTHOR       => 'Edwin Pratomo (edpratomo@users.sourceforge.net)',
    LICENSE      => 'perl',
    CC           => $cxx,
    LD           => $cxx,
    CCFLAGS      => "$Config{ccflags} -std=c++20",
    OPTIMIZE     => $Config{optimize},
    INC          => qq(-Icompat -I"$src" -I") . File::Spec->catdir( 'fb-cpp', 'src' ) . qq(" -I"$fbinc"),
    DEFINE       => $define,
    OBJECT       => join( ' ', 'FirebirdCpp$(OBJ_EXT)', @objects ),
    XSOPT        => '-C++',
    LIBS         => [ $FB::CPP_LIBS || "-L$fblib -lfbclient" ],
    ( $FB::CPP_LDDLFLAGS ? ( LDDLFLAGS => $FB::CPP_LDDLFLAGS ) : () ),
    PREREQ_PM    => { DBI => 1.41 },
    PM           => { 'lib/DBD/FirebirdCpp.pm' => '$(INST_LIB)/DBD/FirebirdCpp.pm' },
    clean        => { FILES => 'fbcpp_*$(OBJ_EXT)' },
);
