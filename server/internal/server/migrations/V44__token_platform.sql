-- 로그인한 기기가 아이폰인지 안드로이드인지(2026-12-18 사용자 '관리자 페이지에 유저 iOS인지 안드로이드인지도 볼 수 있나').
-- 앱은 홈을 열 때 알림을 물으며 platform=ios|android를 붙여 보낸다(GET /popups/next, /popups). 그 요청의 로그인 토큰에 적어 둔다.
-- 이미 나간 앱도 보내는 값이라 앱을 고치지 않아도 된다. 이 판 전에 만든 로그인은 앱을 다시 열 때까지 비어 있다(모름)
ALTER TABLE api_tokens ADD COLUMN IF NOT EXISTS platform TEXT CHECK (platform IN ('ios', 'android'));
