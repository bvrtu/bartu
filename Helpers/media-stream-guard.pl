#!/usr/bin/perl
# Bartu's launcher for the vendored mediaremote-adapter `stream` (BSD-3,
# unmodified). It ties the helper's lifetime to Bartu:
#
# Bartu starts this with stdin connected to a pipe whose write end only
# Bartu holds and never writes to. However Bartu ends — Quit, SIGTERM,
# SIGKILL, a crash, Stop in Xcode — the kernel closes that end, the watcher
# thread below reads EOF and the helper exits at once. Without it the
# adapter sits in its run loop until its next stdout write fails, which can
# be hours when nothing is playing.
#
# Usage (as Bartu runs it):
#   media-stream-guard.pl FRAMEWORK_PATH stream [OPTIONS...]   < lifeline pipe
# Arguments pass through to mediaremote-adapter.pl, found beside this file.
use strict;
use warnings;
use threads;
use POSIX ();
use File::Basename ();
use File::Spec ();

threads->create(sub {
    my $buffer;
    while (1) {
        my $read = sysread(STDIN, $buffer, 4096);
        next if !defined $read && $!{EINTR};
        last if !defined $read || $read == 0; # EOF: Bartu is gone (or stopped us)
    }
    POSIX::_exit(0);
})->detach;

my $adapter = File::Spec->catfile(File::Basename::dirname(File::Spec->rel2abs(__FILE__)), 'mediaremote-adapter.pl');
-r $adapter or die "mediaremote-adapter.pl not found beside $0\n";
do $adapter;
die $@ if $@;
exit 0;
