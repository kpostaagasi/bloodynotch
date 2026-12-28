# Runs now.dylib inside Apple's own perl, which may ask macOS what every app is playing.
# Usage: /usr/bin/perl now.pl /path/to/now.dylib
use strict;
use warnings;
use DynaLoader;

my $lib = DynaLoader::dl_load_file($ARGV[0], 0) or die DynaLoader::dl_error();
my $main = DynaLoader::dl_find_symbol($lib, 'now_main') or die 'now_main is missing';
DynaLoader::dl_install_xsub('main::now_main', $main);
&main::now_main();
