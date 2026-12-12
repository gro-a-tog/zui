#!/bin/sh
# Makes the sample videos of this directory with the system's ffmpeg
# (written against ffmpeg 8.1). They are committed, so nothing runs this
# but a person who wants other samples.
#
# Each clip is 320 by 180 at 25 pictures a second for four seconds, with
# a tone. Its left half says which picture it is, for a test to read: the
# top patch is gray level 20 + 20 * (n mod 10) and the bottom patch
# 20 + 20 * (n / 10), in luma of the narrow range, for picture n from 0 to
# 99. Its right half is ffmpeg's test pattern, for a person to look at.
#
#   clip.mp4   H.264 and AAC in MP4
#   clip.mkv   H.264 and Opus in Matroska, since this ffmpeg has no HEVC
#              encoder in software
#   clip.webm  VP9 and Opus in WebM
#   phone.mp4  clip.mp4 with the display matrix of a phone held upright,
#              which says to turn each picture a quarter turn clockwise
#   hd.mp4     ten seconds of 1920 by 1080 H.264 at 30 pictures a second
#              with no sound, for the measurements of the probe
set -eu
cd "$(dirname "$0")"

numbered="nullsrc=s=160x180:r=25,format=yuv420p,geq=lum='if(lt(Y,90),20+20*mod(N,10),20+20*floor(N/10))':cb=128:cr=128[n];testsrc2=s=160x180:r=25,format=yuv420p[p];[n][p]hstack,setparams=range=tv:colorspace=smpte170m[out0]"
make() {
    out=$1
    shift
    ffmpeg -loglevel error -y -f lavfi -i "$numbered" -f lavfi -i "sine=frequency=440:sample_rate=48000" \
        -map 0:v -map 1:a -t 4 -pix_fmt yuv420p -g 25 "$@" "$out"
}
make clip.mp4 -c:v libx264 -preset slow -crf 20 -c:a aac -b:a 64k -movflags +faststart
make clip.mkv -c:v libx264 -preset slow -crf 20 -bf 2 -c:a libopus -b:a 48k
make clip.webm -c:v libvpx-vp9 -crf 30 -b:v 0 -c:a libopus -b:a 48k
ffmpeg -loglevel error -y -display_rotation -90 -i clip.mp4 -c copy -movflags +faststart phone.mp4
ffmpeg -loglevel error -y -f lavfi -i "testsrc2=s=1920x1080:r=30,format=yuv420p,setparams=range=tv:colorspace=bt709" \
    -t 10 -c:v libx264 -preset slow -crf 36 -g 60 -movflags +faststart hd.mp4
