-- 책 메모(2026-12-16 사용자 '평가 탭에 책 메모: 등장인물, 줄거리 정리, 궁금한 점 등 자유롭게'): 책 하나에 글 하나.
-- NULL은 받은 적 없음, 빈 글은 지움. 이 칸을 모르는 옛 앱이 책을 고쳐 보내도 있던 글을 지킨다(sync.go kept)
ALTER TABLE my_books ADD COLUMN IF NOT EXISTS memo TEXT;
