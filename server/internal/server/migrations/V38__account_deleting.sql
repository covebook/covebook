-- 탈퇴를 접수해 지우기를 기다리는 계정. 지금까지는 '로그인 토큰이 하나도 없는 계정'으로 짐작해서,
-- 애플 설정에서 연결을 끊어 로그아웃된 계정도 탈퇴한 계정으로 보고 다시 로그인하지 못하게 막았다(2026-12-17 전체 QA)
ALTER TABLE users ADD COLUMN IF NOT EXISTS deleting_at TIMESTAMPTZ;
