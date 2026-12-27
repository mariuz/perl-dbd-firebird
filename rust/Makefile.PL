#
#   DBD::FirebirdRust: the driver on rsfbclient, the Firebird client written
#   in Rust (vendor/, with the changes of vendor/README.md), called through
#   FFI::Platypus.
#
#   The Makefile.PL of DBD::Firebird runs this one when cargo is there and
#   can fetch the crates of Cargo.lock, with the cargo it found in
#   $FB::CARGO, or with a library that was built before (--rust-lib) in
#   $FB::RUST_LIB, which needs no cargo. It also works on its own, with cargo:
#
#     perl Makefile.PL
#     make && make install
#
#   make runs "cargo build --release --locked", and puts the library
#   (libfbrust.so, .dylib on macOS) next to the module, in
#   auto/DBD/FirebirdRust. Its tests are t/rust-basic.t of DBD::Firebird, and
#   the whole suite with DBD_FIREBIRD_TEST_RUST=1.
#
use strict;
use warnings;
use ExtUtils::MakeMaker;

my $cargo = $FB::CARGO || $ENV{CARGO} || 'cargo';
my $lib   = $^O eq 'darwin' ? 'libfbrust.dylib' : 'libfbrust.so';

sub MY::postamble {
    if ( my $built = $FB::RUST_LIB ) {
        # for the shell, and for make
        $built =~ s/'/'\\''/g;
        $built =~ s/\$/\$\$/g;
        return <<"MAKE";
pure_all :: \$(INST_ARCHAUTODIR)/$lib
\t\$(NOECHO) \$(NOOP)

\$(INST_ARCHAUTODIR)/$lib : Makefile
\t\$(NOECHO) \$(MKPATH) \$(INST_ARCHAUTODIR)
\t\$(CP) '$built' \$(INST_ARCHAUTODIR)/$lib
\t\$(CHMOD) \$(PERM_RWX) \$(INST_ARCHAUTODIR)/$lib
MAKE
    }
    my $sources = join ' ', 'Cargo.toml', 'Cargo.lock', 'src/lib.rs',
        map { glob "vendor/$_/src/*.rs" } qw(rsfbclient-core rsfbclient-rust);
    return <<"MAKE";
pure_all :: \$(INST_ARCHAUTODIR)/$lib
\t\$(NOECHO) \$(NOOP)

\$(INST_ARCHAUTODIR)/$lib : $sources
\t$cargo build --release --locked --target-dir target
\t\$(NOECHO) \$(MKPATH) \$(INST_ARCHAUTODIR)
\t\$(CP) target/release/$lib \$(INST_ARCHAUTODIR)/$lib
\t\$(CHMOD) \$(PERM_RWX) \$(INST_ARCHAUTODIR)/$lib
MAKE
}

WriteMakefile(
    NAME         => 'DBD::FirebirdRust',
    VERSION_FROM => 'lib/DBD/FirebirdRust.pm',
    ABSTRACT     => 'DBI driver for Firebird on rsfbclient, the client written in Rust',
    AUTHOR       => 'Edwin Pratomo (edpratomo@users.sourceforge.net)',
    LICENSE      => 'perl',
    PREREQ_PM    => { DBI => 1.41, 'FFI::Platypus' => '2.00' },
    PM           => { 'lib/DBD/FirebirdRust.pm' => '$(INST_LIB)/DBD/FirebirdRust.pm' },
    clean        => { FILES => 'target' },
);
