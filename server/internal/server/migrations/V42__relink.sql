-- 카카오 · 애플 설정에서 이 앱의 연결을 끊은 계정(2026-12-17 사용자 '다시 연결하라고 하고 앱 사용 못 하게').
-- 값이 있으면 그 계정의 요청을 401 relink_*로 거절하고(server.go auth), 앱은 '다시 연결해 주세요' 화면으로 막는다. 기록은 그대로 둔다.
-- 다시 로그인하면 비운다(relink.go).
--  * kakao · apple  끊은 그 계정으로 다시 로그인해야 풀린다
--  * any            카카오 계정 자체가 없어져 다시 연결할 수 없다. 어느 로그인으로든 이 계정을 이어 쓴다
ALTER TABLE users ADD COLUMN IF NOT EXISTS relink TEXT CHECK (relink IN ('kakao', 'apple', 'any'));
