#!/bin/sh
# Makes the files of compat/, the set that zui's player is played against
# mpv with (.audit/probes/video-compat/run.py), with the system's ffmpeg
# (written against ffmpeg 8.1) and aomenc, since this ffmpeg has no
# software encoder for AV1. The files are committed, so nothing runs this
# but a person who wants other files. The GPU encodes the HEVC through
# Vulkan, as make.sh says, and another GPU writes other bytes.
#
# Each file is two seconds, 160 by 120 at 25 pictures a second unless its
# name says otherwise. The left half of a picture says which one it is, as
# make.sh has it: the top patch is gray level 20 + 20 * (n mod 10) and the
# bottom patch 20 + 20 * (n / 10 mod 10), in luma of the narrow range.
# The right half is colour bars at full strength, which a wrong matrix or
# range shows as wrong colours. The sound is a tone of 440 Hz in the first
# second and 550 Hz in the second, at an eighth of full level.
#
# The name of a file says its case:
#
#   av1.mp4 av1.webm vp8.webm h264.mov h264.avi h264.ts h264.flv
#   mpeg4.avi mpeg2.mpg mjpeg.mov wmv2.wmv prores.mov anim.gif
#                    a codec in a container
#   h264-10.mp4 hevc-10.mkv hevc-10-wide.mkv vp9-10.webm av1-10.mp4 vp9-12.webm
#                    10 and 12 bits a sample
#   h264-422.mp4 h264-444.mp4 h264-422-10.mkv h264-444-10.mkv h264-rgb.mkv
#                    colour differences for every two samples, for every
#                    sample, and red, green and blue with no matrix
#   range-full.mp4 range-limited.mp4
#                    the range of the samples, named
#   matrix-601.mp4 matrix-709.mp4 matrix-2020.mp4
#                    the matrix, named
#   unnamed-480.mp4 unnamed-720.mp4 unnamed-scope.mp4
#                    640 by 480, 1280 by 720 and 1280 by 536, the size of
#                    a wide film, at 10 pictures a second, that name no
#                    matrix and no range. The two of 1280 across were made
#                    with BT.709, which a player takes for them by their
#                    size
#   hdr10.mkv        10 bits with the primaries, the transfer and the
#                    matrix of HDR10
#   sar-dvd-wide.mp4 sar-dvd-narrow.mp4 sar-hdv.mp4 sar-container.mkv
#   sar-turned.mp4   pixels that are not square: 180 by 120 with pixels of
#                    32:27 and of 8:9, 240 by 180 with pixels of 4:3, 160 by
#                    120 that the container says shows as 320 by 120, and
#                    180 by 120 with pixels of 32:27 that a phone's matrix
#                    turns a quarter turn
#   turn-180.mp4 turn-270.mp4
#                    a display matrix of a half turn and of three quarters
#   size-213x120.mp4 size-161x121.webm
#                    an odd width, and an odd width and height
#   times-uneven.mkv times-uneven.mp4
#                    40 pictures, each fifth one 120 ms after the one
#                    before it and the others 40 ms
#   times-rates.mkv  a second of 25 pictures and then a second of 50
#   fps-23976.mp4 fps-50.mp4 fps-60.mp4
#                    another number of pictures a second
#   late-pictures.mkv late-pictures.mp4 late-sound.mkv
#                    pictures that start half a second after the sound,
#                    and sound that starts half a second after them
#   bframes.mp4      three B-frames between two others
#   interlaced.mpg   MPEG-2 of two fields a picture
#   only-pictures.mp4
#   only-sound.mp3 only-sound.m4a only-sound.opus only-sound.flac
#   only-sound.wav   no pictures
#   cover.mp3        four seconds of sound, longer than a player's ring
#                    of two, with a picture attached as its cover, and
#                    440, 550, 660 and 770 Hz in its four seconds
#   two-tracks.mkv   a track "Main" in English at 440 and 550 Hz, and a
#                    track "Kommentar" in German an octave above it,
#                    which the file marks as the default
#   two-tracks.mp4   the same two, neither marked
#   sound-mp3-44-2.mkv sound-mp3-48-1.avi sound-aac-48-6.mp4
#   sound-aac-44-1.mp4 sound-opus-48-6.mkv sound-vorbis-48-6.mkv
#   sound-flac-44-6.mkv sound-pcm-48-1.mov sound-pcm24-44-2.mkv
#                    a codec of sound, a rate in kHz and a count of
#                    channels
#   cut.mkv cut.mp4 cut.ts
#                    the first six tenths of h264.mkv's like, of a file
#                    with its index first, and of h264.ts
#   cut-index.mp4    the same of a file whose index is at its end
#   damaged.mkv damaged.mp4
#                    4000 bytes of zeros from the middle on
#   not-video.mp4 empty.mp4
#                    a text, and nothing
#   size-change.ts   a second of 160 by 120 and then a second of 240 by 180
set -eu
cd "$(dirname "$0")"
mkdir -p compat
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# pictures WIDTH HEIGHT RATE: the pictures as a filter graph that ends in
# [out0], with no format, range or matrix set.
pictures() {
    half=$(($1 / 2))
    echo "nullsrc=s=${half}x$2:r=$3,format=yuv444p,geq=lum='if(lt(Y,H/2),20+20*mod(N,10),20+20*mod(floor(N/10),10))':cb=128:cr=128,setparams=range=tv:colorspace=smpte170m[n];pal100bars=s=$(($1 - half))x$2:r=$3,format=yuv444p,setparams=range=tv:colorspace=smpte170m[p];[n][p]hstack"
}
tone="aevalsrc=exprs='0.125*sin(2*PI*(440+110*floor(t))*t)':sample_rate=48000"
high="aevalsrc=exprs='0.125*sin(2*PI*(880+220*floor(t))*t)':sample_rate=48000"
x264="-c:v libx264 -preset slow -crf 18 -g 25"

# make OUT FILTER ARGS...: OUT from the pictures of FILTER and the tone.
make() {
    out=$1
    filter=$2
    shift 2
    ffmpeg -loglevel error -y -f lavfi -i "$filter" -f lavfi -i "$tone" \
        -map 0:v -map 1:a -t 2 "$@" "compat/$out"
}
plain="$(pictures 160 120 25),format=yuv420p,setparams=range=tv:colorspace=smpte170m[out0]"

# AV1 by aomenc, which reads a file of raw pictures.
av1() {
    out=$1
    format=$2
    depth=$3
    shift 3
    ffmpeg -loglevel error -y -f lavfi -i "$(pictures 160 120 25),format=$format[out0]" \
        -t 2 -strict -1 "$work/av1.y4m"
    aomenc --quiet --bit-depth="$depth" --cpu-used=6 --end-usage=q --cq-level=16 \
        --kf-max-dist=25 --passes=1 --ivf -o "$work/av1.ivf" "$work/av1.y4m"
    ffmpeg -loglevel error -y -i "$work/av1.ivf" -f lavfi -i "$tone" -map 0:v -map 1:a -t 2 \
        -c:v copy "$@" "compat/$out"
}

# Codecs and containers.
av1 av1.mp4 yuv420p 8 -c:a aac -b:a 64k -movflags +faststart
av1 av1.webm yuv420p 8 -c:a libopus -b:a 48k
make vp8.webm "$plain" -c:v libvpx -crf 8 -b:v 400k -g 25 -c:a libvorbis -q:a 3
make h264.mov "$plain" $x264 -c:a aac -b:a 64k
make h264.avi "$plain" $x264 -bf 0 -c:a libmp3lame -b:a 64k
make h264.ts "$plain" $x264 -c:a aac -b:a 64k
make h264.flv "$plain" $x264 -c:a aac -b:a 64k -ar 44100
make mpeg4.avi "$plain" -c:v mpeg4 -q:v 3 -g 25 -c:a libmp3lame -b:a 64k
make mpeg2.mpg "$plain" -c:v mpeg2video -q:v 3 -g 12 -c:a mp2 -b:a 96k
make mjpeg.mov "$(pictures 160 120 25),scale=out_range=full:out_color_matrix=bt601,format=yuvj420p[out0]" \
    -c:v mjpeg -q:v 3 -c:a pcm_s16le
make wmv2.wmv "$plain" -c:v wmv2 -q:v 3 -g 25 -c:a wmav2 -b:a 64k
make prores.mov "$(pictures 160 120 25),format=yuv422p10le[out0]" -c:v prores_ks -profile:v 2 -c:a pcm_s16le
ffmpeg -loglevel error -y -f lavfi -i "$(pictures 160 120 10)[out0]" -t 2 compat/anim.gif

# Depth and chroma.
make h264-10.mp4 "$(pictures 160 120 25),format=yuv420p10le[out0]" $x264 -c:a aac -b:a 64k -movflags +faststart
ffmpeg -loglevel error -y -init_hw_device vulkan=gpu -filter_hw_device gpu \
    -f lavfi -i "$(pictures 160 120 25),format=yuv420p10le[out0]" -f lavfi -i "$tone" -map 0:v -map 1:a -t 2 \
    -vf "format=p010,hwupload" -c:v hevc_vulkan -qp 14 -g 25 -c:a libopus -b:a 48k compat/hevc-10.mkv
# A picture large enough for a GPU to decode: the one this was made on
# decodes no HEVC under 144 rows.
ffmpeg -loglevel error -y -init_hw_device vulkan=gpu -filter_hw_device gpu \
    -f lavfi -i "$(pictures 320 180 25),format=yuv420p10le[out0]" -f lavfi -i "$tone" -map 0:v -map 1:a -t 2 \
    -vf "format=p010,hwupload" -c:v hevc_vulkan -qp 14 -g 25 -c:a libopus -b:a 48k compat/hevc-10-wide.mkv
make vp9-10.webm "$(pictures 160 120 25),format=yuv420p10le[out0]" -c:v libvpx-vp9 -crf 16 -b:v 0 -g 25 -c:a libopus -b:a 48k
av1 av1-10.mp4 yuv420p10le 10 -c:a aac -b:a 64k -movflags +faststart
make vp9-12.webm "$(pictures 160 120 25),format=yuv420p12le[out0]" -c:v libvpx-vp9 -crf 16 -b:v 0 -g 25 -c:a libopus -b:a 48k
make h264-422.mp4 "$(pictures 160 120 25),format=yuv422p[out0]" $x264 -c:a aac -b:a 64k -movflags +faststart
make h264-444.mp4 "$(pictures 160 120 25),format=yuv444p[out0]" $x264 -c:a aac -b:a 64k -movflags +faststart
make h264-422-10.mkv "$(pictures 160 120 25),format=yuv422p10le[out0]" $x264 -c:a libopus -b:a 48k
make h264-444-10.mkv "$(pictures 160 120 25),format=yuv444p10le[out0]" $x264 -c:a libopus -b:a 48k
make h264-rgb.mkv "$(pictures 160 120 25),format=gbrp[out0]" -c:v libx264rgb -preset slow -crf 18 -g 25 -c:a libopus -b:a 48k

# Colour. The matrix is named where the pictures are made with it.
make range-full.mp4 "$(pictures 160 120 25),scale=out_range=full,format=yuv420p,setparams=range=pc:colorspace=smpte170m[out0]" \
    $x264 -c:a aac -b:a 64k -movflags +faststart
make range-limited.mp4 "$plain" $x264 -c:a aac -b:a 64k -movflags +faststart
make matrix-601.mp4 "$plain" $x264 -c:a aac -b:a 64k -movflags +faststart
make matrix-709.mp4 "$(pictures 160 120 25),scale=out_color_matrix=bt709,format=yuv420p,setparams=range=tv:colorspace=bt709[out0]" \
    $x264 -c:a aac -b:a 64k -movflags +faststart
make matrix-2020.mp4 "$(pictures 160 120 25),scale=out_color_matrix=bt2020,format=yuv420p,setparams=range=tv:colorspace=bt2020nc[out0]" \
    $x264 -c:a aac -b:a 64k -movflags +faststart
make unnamed-480.mp4 "$(pictures 640 480 10),format=yuv420p,setparams=range=unknown:colorspace=unknown[out0]" \
    $x264 -crf 26 -c:a aac -b:a 64k -movflags +faststart
make unnamed-720.mp4 "$(pictures 1280 720 10),scale=out_color_matrix=bt709,format=yuv420p,setparams=range=unknown:colorspace=unknown[out0]" \
    $x264 -crf 26 -c:a aac -b:a 64k -movflags +faststart
make unnamed-scope.mp4 "$(pictures 1280 536 10),scale=out_color_matrix=bt709,format=yuv420p,setparams=range=unknown:colorspace=unknown[out0]" \
    $x264 -crf 26 -c:a aac -b:a 64k -movflags +faststart
make hdr10.mkv "$(pictures 160 120 25),scale=out_color_matrix=bt2020,format=yuv420p10le,setparams=range=tv:colorspace=bt2020nc:color_primaries=bt2020:color_trc=smpte2084[out0]" \
    $x264 -c:a libopus -b:a 48k

# Shape.
make sar-dvd-wide.mp4 "$(pictures 180 120 25),format=yuv420p,setsar=32/27[out0]" $x264 -c:a aac -b:a 64k -movflags +faststart
make sar-dvd-narrow.mp4 "$(pictures 180 120 25),format=yuv420p,setsar=8/9[out0]" $x264 -c:a aac -b:a 64k -movflags +faststart
make sar-hdv.mp4 "$(pictures 240 180 25),format=yuv420p,setsar=4/3[out0]" $x264 -c:a aac -b:a 64k -movflags +faststart
make sar-container.mkv "$plain" $x264 -c:a libopus -b:a 48k -bsf:v h264_metadata=sample_aspect_ratio=1/1 -aspect 8:3
ffmpeg -loglevel error -y -display_rotation -90 -i compat/sar-dvd-wide.mp4 -c copy -movflags +faststart compat/sar-turned.mp4
ffmpeg -loglevel error -y -display_rotation 180 -i compat/range-limited.mp4 -c copy -movflags +faststart compat/turn-180.mp4
ffmpeg -loglevel error -y -display_rotation 90 -i compat/range-limited.mp4 -c copy -movflags +faststart compat/turn-270.mp4
make size-213x120.mp4 "$(pictures 213 120 25),format=yuv444p[out0]" $x264 -c:a aac -b:a 64k -movflags +faststart
make size-161x121.webm "$(pictures 161 121 25),format=yuv420p[out0]" -c:v libvpx-vp9 -crf 16 -b:v 0 -g 25 -c:a libopus -b:a 48k

# Times.
uneven="$(pictures 160 120 25),format=yuv420p,setpts='(N+2*floor(N/5))/25/TB'[out0]"
ffmpeg -loglevel error -y -f lavfi -i "$uneven" -f lavfi -i "$tone" -map 0:v -map 1:a -frames:v 40 -t 2.2 \
    -fps_mode vfr $x264 -c:a libopus -b:a 48k compat/times-uneven.mkv
ffmpeg -loglevel error -y -f lavfi -i "$uneven" -f lavfi -i "$tone" -map 0:v -map 1:a -frames:v 40 -t 2.2 \
    -fps_mode vfr $x264 -c:a aac -b:a 64k -movflags +faststart compat/times-uneven.mp4
ffmpeg -loglevel error -y -f lavfi -i "$(pictures 160 120 50),format=yuv420p,select='if(lt(t,1),not(mod(n,2)),1)'[out0]" \
    -f lavfi -i "$tone" -map 0:v -map 1:a -t 2 -fps_mode vfr $x264 -c:a libopus -b:a 48k compat/times-rates.mkv
make fps-23976.mp4 "$(pictures 160 120 24000/1001),format=yuv420p[out0]" $x264 -c:a aac -b:a 64k -movflags +faststart
make fps-50.mp4 "$(pictures 160 120 50),format=yuv420p[out0]" $x264 -g 50 -c:a aac -b:a 64k -movflags +faststart
make fps-60.mp4 "$(pictures 160 120 60),format=yuv420p[out0]" $x264 -g 60 -c:a aac -b:a 64k -movflags +faststart
ffmpeg -loglevel error -y -itsoffset 0.5 -f lavfi -i "$plain" -f lavfi -i "$tone" -map 0:v -map 1:a -t 2 \
    $x264 -c:a libopus -b:a 48k compat/late-pictures.mkv
ffmpeg -loglevel error -y -itsoffset 0.5 -f lavfi -i "$plain" -f lavfi -i "$tone" -map 0:v -map 1:a -t 2 \
    $x264 -c:a aac -b:a 64k -movflags +faststart compat/late-pictures.mp4
ffmpeg -loglevel error -y -f lavfi -i "$plain" -itsoffset 0.5 -f lavfi -i "$tone" -map 0:v -map 1:a -t 2 \
    $x264 -c:a libopus -b:a 48k compat/late-sound.mkv
make bframes.mp4 "$plain" $x264 -bf 3 -b_strategy 0 -c:a aac -b:a 64k -movflags +faststart
make interlaced.mpg "$plain" -c:v mpeg2video -q:v 3 -g 12 -flags +ilme+ildct -top 1 -c:a mp2 -b:a 96k

# Tracks.
ffmpeg -loglevel error -y -f lavfi -i "$plain" -t 2 $x264 -movflags +faststart compat/only-pictures.mp4
ffmpeg -loglevel error -y -f lavfi -i "$tone" -t 2 -c:a libmp3lame -b:a 64k compat/only-sound.mp3
ffmpeg -loglevel error -y -f lavfi -i "$tone" -t 2 -c:a aac -b:a 64k compat/only-sound.m4a
ffmpeg -loglevel error -y -f lavfi -i "$tone" -t 2 -c:a libopus -b:a 48k compat/only-sound.opus
ffmpeg -loglevel error -y -f lavfi -i "$tone" -t 2 -c:a flac compat/only-sound.flac
ffmpeg -loglevel error -y -f lavfi -i "$tone" -t 2 -c:a pcm_s16le compat/only-sound.wav
ffmpeg -loglevel error -y -f lavfi -i "$(pictures 160 120 1)[out0]" -frames:v 1 "$work/cover.png"
ffmpeg -loglevel error -y -f lavfi -i "$tone" -i "$work/cover.png" -map 0:a -map 1:v -t 4 -c:a libmp3lame -b:a 64k \
    -c:v png -id3v2_version 3 -metadata:s:v title="Album cover" -metadata:s:v comment="Cover (front)" \
    -disposition:v attached_pic compat/cover.mp3
ffmpeg -loglevel error -y -f lavfi -i "$plain" -f lavfi -i "$tone" -f lavfi -i "$high" -map 0:v -map 1:a -map 2:a -t 2 \
    $x264 -c:a libopus -b:a 48k \
    -metadata:s:a:0 language=eng -metadata:s:a:0 title=Main -disposition:a:0 0 \
    -metadata:s:a:1 language=deu -metadata:s:a:1 title=Kommentar -disposition:a:1 default compat/two-tracks.mkv
ffmpeg -loglevel error -y -f lavfi -i "$plain" -f lavfi -i "$tone" -f lavfi -i "$high" -map 0:v -map 1:a -map 2:a -t 2 \
    $x264 -c:a aac -b:a 64k -metadata:s:a:0 language=eng -metadata:s:a:1 language=deu \
    -movflags +faststart compat/two-tracks.mp4

# Sound. Every channel has the tone.
sound() {
    out=$1
    rate=$2
    layout=$3
    shift 3
    ffmpeg -loglevel error -y -f lavfi -i "$plain" -f lavfi -i "$tone,aformat=channel_layouts=mono" \
        -filter_complex "[1:a]aresample=$rate,pan=$layout[a]" -map 0:v -map "[a]" -t 2 $x264 "$@" "compat/$out"
}
six="5.1|FL=c0|FR=c0|FC=c0|LFE=c0|BL=c0|BR=c0"
sound sound-mp3-44-2.mkv 44100 "stereo|FL=c0|FR=c0" -c:a libmp3lame -b:a 96k
sound sound-mp3-48-1.avi 48000 "mono|FC=c0" -bf 0 -c:a libmp3lame -b:a 64k
sound sound-aac-48-6.mp4 48000 "$six" -c:a aac -b:a 192k -movflags +faststart
sound sound-aac-44-1.mp4 44100 "mono|FC=c0" -c:a aac -b:a 64k -movflags +faststart
sound sound-opus-48-6.mkv 48000 "$six" -c:a libopus -b:a 160k
sound sound-vorbis-48-6.mkv 48000 "$six" -c:a libvorbis -q:a 3
sound sound-flac-44-6.mkv 44100 "$six" -c:a flac
sound sound-pcm-48-1.mov 48000 "mono|FC=c0" -c:a pcm_s16le
sound sound-pcm24-44-2.mkv 44100 "stereo|FL=c0|FR=c0" -c:a pcm_s24le

# Faults.
make whole.mkv "$plain" $x264 -c:a libopus -b:a 48k
cut() {
    head -c "$(($(stat -c %s "$1") * 6 / 10))" "$1" > "compat/$2"
}
cut compat/whole.mkv cut.mkv
cut compat/range-limited.mp4 cut.mp4
cut compat/h264.ts cut.ts
make whole.mp4 "$plain" $x264 -c:a aac -b:a 64k
cut compat/whole.mp4 cut-index.mp4
damage() {
    cp "$1" "compat/$2"
    dd if=/dev/zero of="compat/$2" bs=1 count=4000 seek="$(($(stat -c %s "$1") / 2))" conv=notrunc status=none
}
damage compat/whole.mkv damaged.mkv
damage compat/range-limited.mp4 damaged.mp4
rm compat/whole.mkv compat/whole.mp4
echo "This file is a text, whatever its name says." > compat/not-video.mp4
: > compat/empty.mp4
# A transport stream is a row of packets, so two of them in a row are one.
ffmpeg -loglevel error -y -f lavfi -i "$plain" -f lavfi -i "$tone" -map 0:v -map 1:a -t 1 \
    $x264 -c:a aac -b:a 64k "$work/small.ts"
ffmpeg -loglevel error -y -f lavfi -i "$(pictures 240 180 25),format=yuv420p,setparams=range=tv:colorspace=smpte170m[out0]" \
    -f lavfi -i "$tone" -map 0:v -map 1:a -ss 1 -t 1 -output_ts_offset 1 $x264 -c:a aac -b:a 64k "$work/large.ts"
cat "$work/small.ts" "$work/large.ts" > compat/size-change.ts
