#!/usr/bin/env bash
# Post-extraction fix for the Aeneas `ZeroablePrimitive` duplicate
# `markerCopyInst` field bug (same workaround as `../pool/postextract.sh`),
# reached through `NonZeroU64::new`/`get` in `pool_ops_aeneas::interest::global_sync`.
set -euo pipefail
dir=${1:?usage: postextract.sh <generated Lean library dir>}

perl -0 -i -e '
  my $types = "$ARGV[0]/Types.lean"; my $funs = "$ARGV[0]/Funs.lean";
  sub fix { my ($file, $from, $to) = @_;
    local $/; open my $fh, "<", $file or die "$file: $!"; my $s = <$fh>; close $fh;
    my $n = () = $s =~ /\Q$from\E/g;
    die "postextract.sh: expected exactly one match in $file, found $n:\n$from\n" unless $n == 1;
    $s =~ s/\Q$from\E/$to/;
    open $fh, ">", $file or die "$file: $!"; print $fh $s; close $fh; }
  fix($types,
    q{(parentClauses := ["markerCopyInst", "markerCopyInst"])},
    q{(parentClauses := ["markerCopyInst", "markerCopyInst1"])});
  fix($types,
    "  markerCopyInst : core.marker.Copy Self\n  markerCopyInst : core.marker.Copy Self_NonZeroInner\n",
    "  markerCopyInst : core.marker.Copy Self\n  markerCopyInst1 : core.marker.Copy Self_NonZeroInner\n");
  fix($funs,
    "  markerCopyInst := core.marker.CopyU64\n  markerCopyInst := core.num.niche_types.NonZeroU64Inner.Insts.CoreMarkerCopy\n",
    "  markerCopyInst := core.marker.CopyU64\n  markerCopyInst1 := core.num.niche_types.NonZeroU64Inner.Insts.CoreMarkerCopy\n");
' "$dir" </dev/null
echo "postextract.sh: renamed the duplicate ZeroablePrimitive field (Aeneas bug workaround)"
