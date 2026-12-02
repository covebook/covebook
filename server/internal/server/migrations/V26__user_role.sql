-- 사용자 등급(2026-12-02 '어드민은 유저 등급으로'): 운영자는 앱 계정과 같은 계정이고 등급만 다르다.
-- 등급은 운영자만 바꾼다(POST /admin/users/{id}/role). 사용자가 보내는 요청(동기화, 프로필)은 이 칸을 건드리지 못한다.
ALTER TABLE users ADD COLUMN IF NOT EXISTS role TEXT NOT NULL DEFAULT 'user' CHECK (role IN ('user', 'admin'));
