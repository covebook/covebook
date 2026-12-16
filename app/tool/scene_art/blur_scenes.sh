#!/usr/bin/env bash
# 타이머 화면 배경 영상 만들기(2026-12-16 사용자 시안 '뒷배경으로 블러처리해서 은은하게 영상이 보이는 거'):
# 원본(이 폴더의 rain-window.mp4 · fireplace.mp4, 사용자가 준 파일)을 360x640으로 줄이고 흐려 assets/scenes/*-blur.mp4 와 첫 장면 그림(*-blur.jpg)을 만든다.
# 흐림은 미리 해 둔다: 휴대폰이 매 장면 흐리지 않아도 되고, 흐린 영상은 작은 크기로도 똑같이 보여 앱이 약 20MB 줄었다.
# 세기 9(폭 360 기준): 시안의 빗속 창가와 견줘 잰 값은 9~11이고, 11이면 빗물 · 물결의 움직임이 거의 사라져 그 안에서 가장 약한 쪽을 골랐다.
# 빗속 창가는 채도를 1.3으로 올린다: 시안의 커튼 (166, 108, 61) · 유리 (24, 61, 102)와 견주면 원본은 덮개를 얹었을 때 색이 빠져 보였다.
# 쓰는 법: FFMPEG=/path/to/ffmpeg tool/scene_art/blur_scenes.sh
set -euo pipefail
cd "$(dirname "$0")"
FF="${FFMPEG:-ffmpeg}"
OUT=../../assets/scenes
for n in rain-window fireplace; do
  sat=1; [ "$n" = rain-window ] && sat=1.3
  "$FF" -v error -y -i "$n.mp4" -an -map_metadata -1 \
    -vf "scale=360:640:force_original_aspect_ratio=increase:flags=area,crop=360:640,gblur=sigma=9:steps=3,eq=saturation=$sat,format=yuv420p" \
    -c:v libx264 -profile:v high -preset veryslow -crf 14 -x264-params "aq-mode=3:deblock=1,1" -movflags +faststart "$OUT/$n-blur.mp4"
  "$FF" -v error -y -i "$OUT/$n-blur.mp4" -frames:v 1 -q:v 3 "$OUT/$n-blur.jpg"
done
