-- 앱 안 문의(내 정보 › 문의하기, 2026-11-30): 누가(user_id) · 언제(created_at) · 무엇을(category · body).
-- 한 사람이 한국 시간 하루(0시 기준)에 3개까지(서버가 보낼 때 센다). 앱 버전 · 기기(플랫폼 · OS)는 답할 때 상황을 알려고 함께 둔다.
-- 답장 받을 이메일은 적은 사람만. 회원탈퇴하면 함께 지운다(users ON DELETE CASCADE). status: open(새 문의) | answered(답함)
CREATE TABLE inquiries (
    id           BIGSERIAL PRIMARY KEY,
    user_id      BIGINT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    category     TEXT NOT NULL,
    body         TEXT NOT NULL,
    reply_email  TEXT,
    app_version  TEXT,
    platform     TEXT,
    os_version   TEXT,
    status       TEXT NOT NULL DEFAULT 'open',
    created_at   TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX inquiries_user_created_idx ON inquiries (user_id, created_at DESC);
CREATE INDEX inquiries_open_idx ON inquiries (created_at) WHERE status = 'open';
