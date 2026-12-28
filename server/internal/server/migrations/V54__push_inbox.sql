-- 받은 소식이 앱 '알림'에도 남는다(2026-12-28): 푸시를 누르면 알림 화면이 열리는데 그 글이 거기 없었다. popups.go가 읽는다.
-- 누가 받았는지는 기기와 따로 적는다: 로그아웃하면 기기 줄이 지워진다
ALTER TABLE push_deliveries ADD COLUMN IF NOT EXISTS user_id BIGINT REFERENCES users(id) ON DELETE CASCADE;
ALTER TABLE push_deliveries ADD COLUMN IF NOT EXISTS read_at TIMESTAMPTZ; -- 앱 '알림'에서 봤거나 푸시를 눌렀다. opened_at은 푸시를 누른 것만
UPDATE push_deliveries p SET user_id=t.user_id FROM push_devices d JOIN api_tokens t ON t.token_hash=d.token_hash WHERE d.id=p.device_id AND p.user_id IS NULL;
CREATE INDEX IF NOT EXISTS push_deliveries_user_idx ON push_deliveries (user_id);
