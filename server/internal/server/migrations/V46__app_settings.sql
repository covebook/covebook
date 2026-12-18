-- 관리자 페이지에서 켜고 끄는 설정(2026-12-18 사용자 '관리자 페이지에서 기능 끄고 킬 수 있게'). 지금은 AI로 책 목록 읽기(name='ai_import') 하나다. ai_switch.go가 읽고 쓴다.
-- 줄이 없으면 켜짐이다. 키가 없는 서버는 켜 두어도 쓰이지 않는다
CREATE TABLE IF NOT EXISTS app_settings (
    name       TEXT PRIMARY KEY CHECK (length(name) BETWEEN 1 AND 40),
    enabled    BOOLEAN NOT NULL,
    updated_by TEXT NOT NULL DEFAULT '', -- 조작 기록(admin_audit)의 actor와 같은 이름. 이메일 같은 개인정보는 들어가지 않는다
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
