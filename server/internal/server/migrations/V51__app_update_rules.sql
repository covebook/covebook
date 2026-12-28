-- 앱 업데이트 권유 · 강제(2026-12-25 사용자 '업데이트도 강제성 있이 없이 권유 이런것도 있지않나'). app_update.go가 읽고 쓴다.
-- 스토어마다 한 줄. 빈 글이면 그 단계를 쓰지 않는다. 줄이 없으면 둘 다 쓰지 않는다
CREATE TABLE IF NOT EXISTS app_update_rules (
    platform          TEXT PRIMARY KEY CHECK (platform IN ('ios', 'android')),
    min_version       TEXT NOT NULL DEFAULT '', -- 이보다 옛 앱은 업데이트해야 쓸 수 있다
    recommend_version TEXT NOT NULL DEFAULT '', -- 이보다 옛 앱에는 업데이트를 권한다(닫을 수 있다)
    message           TEXT NOT NULL DEFAULT '', -- 창에 보일 까닭(비면 기본 문구)
    updated_by        TEXT NOT NULL DEFAULT '', -- 조작 기록(admin_audit)의 actor와 같은 이름
    updated_at        TIMESTAMPTZ NOT NULL DEFAULT now()
);
-- 로그인한 기기의 앱 버전: 몇 대가 권유 · 강제를 받을지 미리 본다. 앱이 홈을 열 때 보낸다(platform과 같은 요청). 이 판 전의 앱은 비어 있다(모름)
ALTER TABLE api_tokens ADD COLUMN IF NOT EXISTS app_version TEXT CHECK (app_version ~ '^\d{1,4}\.\d{1,4}\.\d{1,4}$');
