-- 홈 팝업을 알림에 남기기(2026-12-17 사용자 '이런 거 띄우면 홈 알람 아이콘에 빨간색 점 뜨고 알람에 기록되고 누르면 페이지 따로 생기고'):
-- 앱의 '알림'에 한 줄로 남고, 누르면 그 안내의 페이지(그림 · 짧은 글 · 자세한 글 · 단추)가 열린다. popups.go가 읽고 쓴다
ALTER TABLE popups ADD COLUMN IF NOT EXISTS detail TEXT NOT NULL DEFAULT '' CHECK (length(detail) <= 5000);
ALTER TABLE popups ADD COLUMN IF NOT EXISTS inbox BOOLEAN NOT NULL DEFAULT true;
-- 처음 켠 때. 알림에 적는 날짜(시작을 정했으면 둘 가운데 늦은 쪽)
ALTER TABLE popups ADD COLUMN IF NOT EXISTS published_at TIMESTAMPTZ;
UPDATE popups SET published_at = updated_at WHERE enabled AND published_at IS NULL;
-- 스토어로 보내는 팝업(구매 권유)은 알림에 남기지 않는다(ADR-0003 L7: 결제 고지와 구매 권유를 섞지 않는다)
UPDATE popups SET inbox = false WHERE link = 'store';

-- 알림에서 읽은 때(알림 화면을 열었거나, 팝업에서 단추 · '다시 보지 않기'를 누른 때)
ALTER TABLE popup_views ADD COLUMN IF NOT EXISTS read_at TIMESTAMPTZ;
