-- 운영자 2단계 인증(2026-12-02 '2단계 인증을 서버가 강제'): 구글 로그인 뒤 인증 앱의 6자리 코드(TOTP, RFC 6238)를 한 번 더 받는다.
-- secret은 서버 키로 암호화해 둔다(키가 없는 환경은 그대로). confirmed_at이 비어 있으면 아직 등록을 끝내지 않은 것이다.
-- last_step은 마지막으로 받아 준 코드의 30초 구간 번호다: 같은 코드를 두 번 받지 않는다.
CREATE TABLE IF NOT EXISTS admin_totp (
    user_id      BIGINT PRIMARY KEY REFERENCES users(id) ON DELETE CASCADE,
    secret       TEXT NOT NULL,
    confirmed_at TIMESTAMPTZ,
    last_step    BIGINT NOT NULL DEFAULT 0,
    created_at   TIMESTAMPTZ NOT NULL DEFAULT now()
);
