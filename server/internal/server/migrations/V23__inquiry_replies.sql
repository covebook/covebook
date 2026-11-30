-- 문의 답장(2026-11-30 사용자 '답장 받을 이메일 없애고 앱 안에서 받게'): 운영자가 적은 답 · 답한 때 · 사용자가 앱에서 읽은 때.
-- 답하기: UPDATE inquiries SET reply='…', replied_at=now(), status='answered' WHERE id=…; (앱 내 정보 › 문의하기에 '새 답변'으로 뜬다)
ALTER TABLE inquiries ADD COLUMN reply TEXT, ADD COLUMN replied_at TIMESTAMPTZ, ADD COLUMN reply_read_at TIMESTAMPTZ;
CREATE INDEX inquiries_unread_reply_idx ON inquiries (user_id) WHERE replied_at IS NOT NULL AND reply_read_at IS NULL;
