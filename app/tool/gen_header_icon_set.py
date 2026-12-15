# 책장 머리 아이콘 한 벌(스토어 · 꾸미기 · 책장에 꽂기 · 알림 · 내 정보)을 사용자 그림에서 만든다(2026-12-14 사용자 '상단 아이콘 디자인 이걸로 바꿔줘 전부 우측으로').
# 원본: tool/header_art/header-clay-set.png(받은 그림에서 아이콘 줄만 자른 것, 흰 바탕 위 흰 점토 다섯 개)
# 규칙은 gen_header_clay_icons.py(공유 아이콘)와 같다: 바탕과의 어둡기 차이 = 투명도, 색 = 가장 어두운 그늘 색. 흰 머리줄 위에서 원본과 같은 밝기로 보인다.
# 배율: 앞 아이콘(붓 · + · 사람)과 겹쳐 재니 37dp 칸이 이 그림에서 153px이다. 다섯 개를 같은 배율, 같은 높이 가운데로 잘라 1x/2x/3x(37 · 74 · 111px)로 쓴다
import os
import numpy as np
from PIL import Image

root = os.path.dirname(os.path.abspath(__file__))
src = np.asarray(Image.open(os.path.join(root, 'header_art', 'header-clay-set.png')).convert('RGB')).astype(np.float32)
L = src.mean(2)
bg = float(np.median(L[:60]))
c = src[L < 150].mean(0)
D = np.clip(bg - L, 0, None)
D *= np.clip((D - 1.5) / 3.0, 0, 1)  # 바탕 종이결 · JPEG 잡티(±2)는 투명하게
alpha = np.clip(D / (bg - c.mean()), 0, 1)
SIDE, CY = 153, 171.5
centers = {'store': 96.0, 'decorate': 270.5, 'add': 448.5, 'notification': 809.0, 'profile': 976.5}
out = os.path.join(root, '..', 'assets', 'header')
for name, cx in centers.items():
    x0, y0 = cx - SIDE / 2, CY - SIDE / 2
    a = Image.fromarray(alpha, 'F')
    for d, px in (('', 37), ('2.0x', 74), ('3.0x', 111)):
        m = np.clip(np.asarray(a.resize((px, px), Image.LANCZOS, box=(x0, y0, x0 + SIDE, y0 + SIDE))), 0, 1)
        rgba = np.zeros((px, px, 4), np.uint8)
        rgba[..., :3] = np.round(c)
        rgba[..., 3] = np.round(m * 255)
        Image.fromarray(rgba, 'RGBA').save(os.path.join(out, d, f'{name}.png'), optimize=True)
    edge = max(m[0].max(), m[-1].max(), m[:, 0].max(), m[:, -1].max())
    print(name, 'edge alpha %.3f' % edge, 'max %.2f' % m.max())
print('bg', bg, 'shade', [round(float(v)) for v in c])
