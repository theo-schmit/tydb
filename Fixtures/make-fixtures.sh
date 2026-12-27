#!/bin/bash
# Regenerates the deterministic test media: testsrc counter pattern, per-video hue, a white full-frame flash in
# the first 0.1 s of every second with a 1 kHz beep on exactly those frames (A/V sync check), faststart MP4s.
set -e
cd "$(dirname "$0")"
i=0
for spec in 720x1280:0 1280x720:60 720x720:120 720x900:180 720x1280:240 1280x720:300 720x1280:30 720x1280:200; do
  i=$((i+1)); size=${spec%%:*}; hue=${spec##*:}; d=$((8 + i % 4))
  ffmpeg -loglevel error -y -f lavfi -i "testsrc=s=${size}:r=30:d=${d}" -f lavfi -i "sine=frequency=1000:sample_rate=44100:duration=${d}" \
    -filter_complex "[0:v]hue=h=${hue},drawbox=x=0:y=0:w=iw:h=ih:color=white:t=fill:enable='lt(mod(t,1),0.1)'[v];[1:a]volume='if(lt(mod(t,1),0.1),1,0)':eval=frame[a]" \
    -map "[v]" -map "[a]" -c:v libx264 -preset veryfast -crf 32 -pix_fmt yuv420p -c:a aac -b:a 48k -movflags +faststart "fixture-v${i}.mp4"
done
for c in pink yellow; do
  ffmpeg -loglevel error -y -f lavfi -i "color=c=${c}:s=720x900" -frames:v 1 -vf "drawbox=x=100:y=100:w=520:h=700:color=black:t=20" "fixture-img-${c}.jpg"
done
