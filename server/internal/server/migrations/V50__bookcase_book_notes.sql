-- 연도 책장에 그해 책 메모와 태그도 남긴다(2026-12-24 사용자 '2026 기준으로': 지난 책장에서 연 책 정보가 모두 그해 값이게).
-- NULL은 받은 적 없음(이 칸을 모르는 옛 앱이 남긴 책장, 앱은 지금 값을 보인다), 빈 글 · 빈 목록은 그해에 없었음
ALTER TABLE bookcase_books ADD COLUMN IF NOT EXISTS memo TEXT;
ALTER TABLE bookcase_books ADD COLUMN IF NOT EXISTS tags TEXT[];
