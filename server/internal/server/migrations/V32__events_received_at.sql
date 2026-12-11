-- 화면 기록의 하루 상한을 서버가 받은 시각으로 센다(2026-12-11).
-- 전에는 앱이 말한 시각(at)으로 세어, 앱이 agoSec을 24시간으로 보내면 그 줄이 상한 계산에서 빠졌다.
-- 이미 있는 줄은 at을 받은 시각으로 친다.
ALTER TABLE events ADD COLUMN IF NOT EXISTS received_at TIMESTAMPTZ;
UPDATE events SET received_at = at WHERE received_at IS NULL;
ALTER TABLE events ALTER COLUMN received_at SET DEFAULT now();
ALTER TABLE events ALTER COLUMN received_at SET NOT NULL;
CREATE INDEX IF NOT EXISTS events_user_received_idx ON events(user_id, received_at);
