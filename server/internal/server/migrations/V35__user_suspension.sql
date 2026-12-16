-- 이용 정지(2026-12-16 '유저 관리할 수 있는 거, 정지나 삭제'): 운영자가 관리자 화면 '회원'에서 건다(admin_moderation.go).
-- suspended_at이 있으면 그 계정의 앱 요청을 받지 않는다(server.go user). 기록은 지우지 않고, 풀면 그대로 이어진다.
-- suspended_reason은 운영자만 보는 짧은 까닭이다(앱에 내보내지 않는다). 풀면 둘 다 비운다
ALTER TABLE users ADD COLUMN IF NOT EXISTS suspended_at TIMESTAMPTZ;
ALTER TABLE users ADD COLUMN IF NOT EXISTS suspended_reason TEXT CHECK (length(suspended_reason) <= 300);
