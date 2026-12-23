#!/usr/bin/env python3
"""CP949(EUC-KR을 넓힌 한글 윈도우 인코딩) → 유니코드 표를 lib/gen/cp949.g.dart로 만든다.

한국어 엑셀의 'CSV(쉼표로 분리)'가 이 인코딩으로 저장된다(domain/book_list_import.dart).
앞 바이트 0x81~0xFE, 뒤 바이트 0x41~0xFE를 차례로 훑어 한 글자씩 잇고, 빈 자리는 U+FFFD, 빈 자리만 이어지면 묶는다.
  python3 tool/gen_cp949.py
"""
from pathlib import Path

rows = []
for lead in range(0x81, 0xFF):
    s = ''
    for trail in range(0x41, 0xFF):
        try:
            c = bytes([lead, trail]).decode('cp949')
        except UnicodeDecodeError:
            c = '\uFFFD'
        assert len(c) == 1 and ord(c) < 0x10000
        s += c
    s = s.rstrip('\uFFFD')
    # 눈에 안 보이는 글자와 다트에서 뜻이 있는 글자만 \u로 적는다
    rows.append(''.join(f'\\u{{{ord(c):X}}}' if c in "'\\$\uFFFD" or not c.isprintable() else c for c in s))

out = Path(__file__).parent.parent / 'lib/gen/cp949.g.dart'
out.write_text(
    '// tool/gen_cp949.py가 만든 파일(고치지 않는다): CP949 앞 바이트 0x81부터 한 줄씩, 뒤 바이트 0x41부터 한 글자씩. 없는 글자는 U+FFFD, 줄 끝의 빈 자리는 뺐다\n'
    'const cp949Rows = [\n' + ''.join(f"  '{r}',\n" for r in rows) + '];\n', encoding='utf-8')
print(out, out.stat().st_size)
