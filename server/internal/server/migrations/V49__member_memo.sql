-- 운영자가 회원에게 붙이는 메모(2026-12-24 사용자 '관리자 페이지 유저항목에 메모 남기게 해줘').
-- 한 사람에 하나이고 운영자만 본다. 앱에는 내보내지 않는다. 계정을 지우면 이 줄과 함께 지워진다
ALTER TABLE users ADD COLUMN IF NOT EXISTS admin_memo TEXT CHECK (char_length(admin_memo) <= 1000);
ALTER TABLE users ADD COLUMN IF NOT EXISTS admin_memo_at TIMESTAMPTZ;
ALTER TABLE users ADD COLUMN IF NOT EXISTS admin_memo_by TEXT;
