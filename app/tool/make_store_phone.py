# 스토어 '책장 위젯' 비교의 휴대폰 그림(assets/store/phone.webp)을 2026-12-15 사용자 시안에서 만든다.
# 시안의 오른쪽 휴대폰을 오려 책장과 다른 회사 앱 로고를 배경으로 메운다: 책장은 앱이 사용자의 첫 줄로 그리고(features/iap/widget_compare.dart),
# 앱 자리에는 같은 자리 · 같은 크기의 일반 아이콘을 놓는다(유료 상품 화면에 남의 상표를 쓰지 않는다).
#   쓰는 법: python3 tool/make_store_phone.py <시안 1179×2556 png>
import os, sys
import cv2
import numpy as np

im = cv2.imread(sys.argv[1])[:, :, :3]
L, T, W, H = 608, 1278, 402, 780  # 휴대폰 테두리까지
p = im[T:T + H, L:L + W].astype(np.float32)

# 메울 곳(오린 그림 좌표): 책장(투명 위젯)의 윤곽과 앱 열두 자리
hole = np.zeros((H, W), np.uint8)
cv2.fillPoly(hole, [np.array([(44, 266), (82, 260), (84, 249), (138, 249), (140, 254), (180, 251), (236, 262), (262, 264), (266, 258), (292, 258), (297, 266), (320, 266), (360, 394), (378, 396), (378, 428), (26, 428), (26, 396), (44, 396)], np.int32)], 255)
for cy in (1771, 1842):
    for cx in (693, 771, 850, 928):
        cv2.circle(hole, (cx - L, cy - T), 29, 255, -1)
for cx in (687, 769, 851, 933):
    cv2.circle(hole, (cx - L, 1948 - T), 31, 255, -1)

# 둘레 색에서 안쪽으로 고르게 번지게 푼다(작은 그림에서 시작해 두 배씩 키우며 다듬는다), 벽지 결만큼 잡티
def harmonic(img, m):
    h, w = img.shape[:2]
    if min(h, w) > 24:
        s = cv2.resize(img * (1 - m)[..., None], (w // 2, h // 2), interpolation=cv2.INTER_AREA)
        k = cv2.resize(1 - m, (w // 2, h // 2), interpolation=cv2.INTER_AREA)
        small = harmonic(s / np.maximum(k, 1e-3)[..., None], (k < 0.05).astype(np.float32))
        img = np.where(m[..., None] > 0, cv2.resize(small, (w, h), interpolation=cv2.INTER_CUBIC), img)
    for _ in range(60):
        img = np.where(m[..., None] > 0, cv2.blur(img, (3, 3)), img)
    return img

m = (hole > 0).astype(np.float32)
noise = cv2.GaussianBlur(np.random.default_rng(7).normal(0, 3, (H, W)).astype(np.float32), (3, 3), 0)
p = harmonic(p, m) + (noise * m)[..., None]

# 바깥을 투명하게: 휴대폰 둥근 윤곽(흰 종이 바탕과 그림자는 뺀다)
img = np.clip(p, 0, 255).astype(np.uint8)
S = 8
mask = np.zeros((H * S, W * S), np.uint8)
x0, y0, x1, y1, r = int(2.5 * S), int(3.5 * S), int((W - 3) * S), int((H - 5) * S), 62 * S
cv2.rectangle(mask, (x0 + r, y0), (x1 - r, y1), 255, -1)
cv2.rectangle(mask, (x0, y0 + r), (x1, y1 - r), 255, -1)
for cx, cy in ((x0 + r, y0 + r), (x1 - r, y0 + r), (x0 + r, y1 - r), (x1 - r, y1 - r)):
    cv2.circle(mask, (cx, cy), r, 255, -1)
mask = cv2.resize(mask, (W, H), interpolation=cv2.INTER_AREA)
out = os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'assets', 'store', 'phone.webp')
cv2.imwrite(out, np.dstack([img, mask]), [cv2.IMWRITE_WEBP_QUALITY, 92])
print(out, img.shape, os.path.getsize(out))
