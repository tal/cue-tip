#!/bin/bash
# yapsody Stop hook: forwards the last assistant message to the cue-tip app over a Unix socket.
# Never fails the Claude turn: always exits 0 and prints nothing.
exec 2>/dev/null
/usr/bin/perl -MJSON::PP -MSocket -MPOSIX -e '
use strict; use warnings;
$SIG{ALRM} = sub { exit 0 };
$SIG{PIPE} = "IGNORE";
alarm 1;

my $raw = do { local $/; <STDIN> };
my $in = eval { decode_json($raw // "") };
exit 0 if !$in || ref($in) ne "HASH";

my $agent = $in->{agent_id};
exit 0 if defined $agent && !ref($agent) && length $agent;
my $text = $in->{last_assistant_message};
exit 0 if !defined $text || ref($text) || $text !~ /\S/;

# Truncate on a UTF-8 boundary.
my $json = JSON::PP->new->utf8->canonical;
my $bytes = $text;
utf8::encode($bytes);
my $limit = 900000;
my $line;
for (1 .. 8) {
  if (length($bytes) > $limit) {
    my $cut = $limit;
    $cut-- while $cut > 0 && (ord(substr($bytes, $cut, 1)) & 0xC0) == 0x80;
    $bytes = substr($bytes, 0, $cut);
  }
  my $t = $bytes;
  utf8::decode($t);
  my $msg = {
    version         => 1,
    source          => "claude-code",
    session_id      => $in->{session_id},
    project_dir     => $in->{cwd},
    transcript_path => $in->{transcript_path},
    text            => $t,
    created_at      => strftime("%Y-%m-%dT%H:%M:%SZ", gmtime),
  };
  $line = $json->encode($msg) . "\n";
  last if length($line) <= 1000000;
  $limit = int(length($bytes) / 2);   # heavy escaping: shrink and retry
}
exit 0 if !defined $line || length($line) > 1000000;

my $home = $ENV{HOME} // "";
my @paths = (
  "$home/Library/Containers/by.tal.cue-tip/Data/Library/Application Support/CueTip/cuetip.sock",
  "$home/Library/Application Support/CueTip/cuetip.sock",
  "/tmp/cuetip-$</cuetip.sock",
);
for my $p (@paths) {
  next unless -S $p && length($p) < 104;
  my $s;
  my $ok = eval {
    socket($s, PF_UNIX, SOCK_STREAM, 0) or die;
    connect($s, sockaddr_un($p)) or die;
    1;
  };
  next unless $ok;
  my $off = 0;
  while ($off < length($line)) {
    my $n = syswrite($s, $line, length($line) - $off, $off);
    last unless defined $n;
    $off += $n;
  }
  shutdown($s, 1);
  my $buf;
  sysread($s, $buf, 4096);
  close $s;
  last;
}
exit 0;
' 
exit 0
