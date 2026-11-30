-- 내 태그(앱 내 책, 2026-11-30): 책마다 사용자가 붙인 이름 목록(붙인 차례). 없으면 NULL. 필터는 앱이 한다
ALTER TABLE my_books ADD COLUMN tags TEXT[];
-- 감상 사진(앱 기록 > 감상, 2026-11-30): [{"fileId": "...", "ratio": 1.33}] 붙인 차례. 파일은 사용자별 files와 같은 저장소(파일 id = 앱 파일 이름)
ALTER TABLE essays ADD COLUMN photos JSONB;
