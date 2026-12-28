# 책장 머리 아이콘 한 벌(스토어 · 꾸미기 · 책장에 꽂기 · 알림 · 내 정보 · 지난 책장 공유)을 사용자 그림에서 만든다(2026-12-25 사용자 '아이콘들 이걸로 바꿔서 통일시켜줘').
# 원본: tool/header_art/header-clay-set.png(받은 그림에서 아이콘 줄만 자른 것, 흰 바탕 위 흰 점토 여섯 개)
# 규칙: 바탕과의 어둡기 차이 = 투명도, 색 = 가장 어두운 그늘 색. 흰 머리줄 위에서 원본과 같은 밝기로 보인다.
# 배율: 받은 그림의 책장 폭(2004px)이 화면의 책장 폭(384.8dp)과 같게 맞추면 37dp 칸이 193px이다(+ 몸통 26.6dp, 앞 그림과 같은 크기).
# 여섯 개를 같은 배율, 같은 높이 가운데로 잘라 1x/2x/3x(37 · 74 · 111px)로 쓴다
import os
import numpy as np
from PIL import Image

root = os.path.dirname(os.path.abspath(__file__))
src = np.asarray(Image.open(os.path.join(root, 'header_art', 'header-clay-set.png')).convert('RGB')).astype(np.float32)
L = src.mean(2)
bg = float(np.median(L[:40]))
c = src[L < 170].mean(0)
D = np.clip(bg - L, 0, None)
D *= np.clip((D - 1) / 2.0, 0, 1)  # 바탕 잡티(±1)는 투명하게
# 명암은 받은 그림과 거의 같게(흰 면 1.05배, 옆면 · 그림자 1.1배), 가장 깊은 틈은 원본(105)보다 옅게 DEEP에서 눌러 진한 선으로 보이지 않게 한다.
# 2026-12-25: 그림자 1.5배 · DEEP 130으로 진하게 했다가 사용자 '아이콘 명암 너무 진한데'로 낮췄다
SOFT, DEEP = 70.0, 90.0
t = np.clip((D - 10) / 35, 0, 1)
D *= 1.05 + 0.05 * t * t * (3 - 2 * t)
D = np.where(D > SOFT, SOFT + (DEEP - SOFT) * np.tanh((D - SOFT) / (DEEP - SOFT)), D)
c = bg - (bg - c) * DEEP / (bg - c.mean())
alpha = np.clip(D / DEEP, 0, 1).astype(np.float32)
SIDE, CY = 193, 148.5
centers = {'store': 118.0, 'decorate': 368.5, 'add': 624.0, 'notification': 875.5, 'profile': 1134.5, 'share': 1400.0}
out = os.path.join(root, '..', 'assets', 'header')
# 칸 끝에서 그림자가 뚝 끊기지 않게 마지막 6px에서 옅어진다
r = np.minimum(np.arange(SIDE), np.arange(SIDE)[::-1])
fade = np.clip((r + 0.5) / 6, 0, 1).astype(np.float32)
fade = np.minimum.outer(fade, fade)
for name, cx in centers.items():
    x0, y0 = round(cx - SIDE / 2), round(CY - SIDE / 2)
    cut = alpha[y0:y0 + SIDE, x0:x0 + SIDE]
    edge = max(cut[0].max(), cut[-1].max(), cut[:, 0].max(), cut[:, -1].max())
    a = Image.fromarray(cut * fade, 'F')
    for d, px in (('', 37), ('2.0x', 74), ('3.0x', 111)):
        m = np.clip(np.asarray(a.resize((px, px), Image.LANCZOS)), 0, 1)
        rgba = np.zeros((px, px, 4), np.uint8)
        rgba[..., :3] = np.round(c)
        rgba[..., 3] = np.round(m * 255)
        Image.fromarray(rgba, 'RGBA').save(os.path.join(out, d, f'{name}.png'), optimize=True)
    print(name, cut.shape, 'edge alpha %.3f' % edge, 'max %.2f' % m.max())
print('bg', bg, 'shade', [round(float(v)) for v in c])
