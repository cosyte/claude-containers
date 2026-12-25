#!/usr/bin/perl
# claude-pane-shell, the default shell of the container's tmux server (bin/claude-tmux): bash, with SIGTERM unblocked
# again. The server runs with it blocked, a blocked signal is inherited, and bash cannot unblock
# one. No arguments: a login shell, as tmux starts one.
use strict;
use warnings;
use POSIX ();
POSIX::sigprocmask(POSIX::SIG_UNBLOCK(), POSIX::SigSet->new(POSIX::SIGTERM()))
  or die "claude-pane-shell: sigprocmask: $!\n";
$ENV{SHELL} = '/bin/bash';
exec { '/bin/bash' } 'bash', (@ARGV ? @ARGV : '-l');
die "claude-pane-shell: bash: $!\n";
