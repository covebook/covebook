-- 운영자 조작 기록(2026-12-02): 누가 · 언제 · 무엇을 했는지만 둔다. 요청 본문, 토큰, 코드, 비밀번호, IP는 담지 않는다.
-- user_id는 등급(구글) 로그인 세션의 사용자 번호다. 운영자 계정이 지워져도 기록은 남아야 해서 users를 가리키지 않는다(번호만 저장).
-- 3년 지난 줄은 지운다(adminAuditCleanup).
CREATE TABLE IF NOT EXISTS admin_audit (
    id      BIGSERIAL PRIMARY KEY,
    at      TIMESTAMPTZ NOT NULL DEFAULT now(),
    actor   TEXT NOT NULL,                -- 세션 이름 또는 토큰 이름(등급 세션은 user:번호)
    user_id BIGINT,                       -- 등급 세션의 사용자 번호. 아니면 NULL
    method  TEXT NOT NULL,
    path    TEXT NOT NULL,                -- 쿼리 문자열 없이 경로만(대상 번호가 들어 있다)
    status  INT NOT NULL,
    detail  TEXT NOT NULL DEFAULT ''      -- 짧은 설명(바뀐 등급, 로그인 방식 같은 것). 비밀 값은 넣지 않는다
);
CREATE INDEX IF NOT EXISTS admin_audit_at_idx ON admin_audit(at);
