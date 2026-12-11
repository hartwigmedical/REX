#!/bin/zsh
# Regenerates the GIFs in docs/how-it-works from the tour scripts beside this
# file. Build first with ./build.sh, then run with no arguments for every tour
# or name the ones to redo:
#
#   tools/tour/record.sh
#   tools/tour/record.sh tools/tour/03-bases-and-soft-clips.tour
#
# Each tour opens its own REX window, which closes itself when done.
set -euo pipefail

here=${0:A:h}
root=${here:h:h}
app=$root/REX.app
out=$root/docs/how-it-works
frames=${TOUR_FRAMES:-$root/.build/tour-frames}
width=${TOUR_WIDTH:-1200}

[[ -d $app ]] || { print "REX.app is missing. Run ./build.sh first."; exit 1 }
command -v ffmpeg >/dev/null || { print "ffmpeg is needed: brew install ffmpeg"; exit 1 }
mkdir -p $out

scripts=("$@")
(( $#scripts )) || scripts=($here/*.tour)

for script in $scripts; do
  script=${script:A}
  name=${script:t:r}
  dir=$frames/$name
  rm -rf $dir && mkdir -p $dir
  print "==> $name"
  # -g keeps REX in the background, so whatever is being typed elsewhere
  # stays there instead of landing in the tour's window. TOUR_LAUNCH=direct
  # runs the binary itself: a fresh build opened with open asks for the
  # Documents folder again, and a run from Terminal goes by Terminal's.
  if [[ ${TOUR_LAUNCH:-open} == direct ]]; then
    $app/Contents/MacOS/REX --tour $script --tour-out $dir --tour-root $root >/dev/null 2>&1
  else
    open -g -n -W $app --args --tour $script --tour-out $dir --tour-root $root
  fi

  if [[ -s $dir/problems.txt ]]; then
    print "   problems:"
    sed 's/^/     /' $dir/problems.txt
  fi
  if [[ ! -s $dir/frames.txt ]]; then
    print "   no frames written"
    continue
  fi

  # One palette per GIF, taken from every frame, and only changed rectangles
  # stored after the first, which is what keeps a mostly static UI small.
  # Without transdiff: ffmpeg 9 marked pixels it took to be unchanged as
  # transparent in frames that did not keep the one before, so a viewer
  # showed later frames with whole regions gone, the track names and the
  # Read pane among them.
  ffmpeg -y -loglevel error -f concat -safe 0 -i $dir/frames.txt \
    -vf "scale=${width}:-2:flags=lanczos,split[a][b];[a]palettegen=max_colors=192:stats_mode=full[p];[b][p]paletteuse=dither=sierra2_4a:diff_mode=rectangle" \
    -fps_mode vfr -gifflags -transdiff -loop 0 $out/$name.gif
  python3 $here/keepframes.py $out/$name.gif
  print "   $(du -h $out/$name.gif | cut -f1)  $(ls $dir/frame-*.png | wc -l | tr -d ' ') frames"
done
