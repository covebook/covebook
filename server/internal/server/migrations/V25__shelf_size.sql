-- 책장에서 고친 책 크기(2026-12-02 사용자 '책장에서 책 조정할 때 측면이랑 크기 조정'): 책장에 그리는 높이 · 두께 mm. 없으면 판형 · 쪽수대로.
-- 옛 앱은 이 칸을 보내지 않아 비어 있게 된다(앱은 받은 칸이 없으면 기기 값을 지킨다)
ALTER TABLE my_books ADD COLUMN IF NOT EXISTS shelf_height_mm DOUBLE PRECISION;
ALTER TABLE my_books ADD COLUMN IF NOT EXISTS shelf_thick_mm DOUBLE PRECISION;
