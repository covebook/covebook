-- 로그인 보안(2026-12-18).
-- 1) 브라우저 로그인: 전에는 공급자가 돌려보낸 그 자리에서 로그인을 '시작한 쪽' 계정에 붙였다. 남이 시작한 로그인 주소를 받아 로그인하면
--    내 카카오 · 구글 · 애플이 그 사람 계정에 붙을 수 있었다. 이제 확인한 신원은 표(ticket)에만 적어 두고, 시작한 앱이 표를 낼 때 붙인다(login.go).
--    result_user_id는 배포 중 잠깐 함께 도는 옛 서버만 쓴다.
ALTER TABLE google_login_tickets ALTER COLUMN result_user_id DROP NOT NULL,
    ADD COLUMN IF NOT EXISTS subject TEXT, ADD COLUMN IF NOT EXISTS email TEXT, ADD COLUMN IF NOT EXISTS nickname TEXT;
ALTER TABLE apple_login_tickets ALTER COLUMN result_user_id DROP NOT NULL,
    ADD COLUMN IF NOT EXISTS subject TEXT, ADD COLUMN IF NOT EXISTS email TEXT, ADD COLUMN IF NOT EXISTS sealed_refresh TEXT;
ALTER TABLE kakao_logins ADD COLUMN IF NOT EXISTS subject TEXT, ADD COLUMN IF NOT EXISTS email TEXT, ADD COLUMN IF NOT EXISTS nickname TEXT;
-- 2) 로그아웃한 로그인 토큰. 줄은 남긴다(마지막으로 쓴 때를 운영자 통계가 본다)
ALTER TABLE api_tokens ADD COLUMN IF NOT EXISTS revoked_at TIMESTAMPTZ;
