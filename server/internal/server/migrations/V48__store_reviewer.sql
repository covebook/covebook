-- 스토어 심사 계정(2026-12-23 사용자 '심사위원들까지 들어가서 몇 명인지 진짜 보기 힘든데 걸러서 진짜만 보게').
-- 비어 있으면 서버가 이메일 모양과 쓴 기간으로 가린다(admin_members.go isReviewer).
-- 자동으로 못 가리는 계정(애플 심사)이나 잘못 가린 계정은 운영자가 관리자 화면 '회원'에서 정한다: true 심사 계정, false 진짜 회원.
-- 회원 수와 통계에서 빼는 데만 쓴다. 앱에서 쓸 수 있는 것은 달라지지 않는다
ALTER TABLE users ADD COLUMN IF NOT EXISTS store_reviewer BOOLEAN;
