-- 앱 오류 기록(2026-12-11): 앱이 잡은 오류를 운영자가 보게 한다(관리자 화면 '앱 오류', GET /admin/errors).
-- 담는 것: 오류 종류, 메시지(300자까지), 스택(코드 위치 줄만), 앱 버전, OS, 그때의 화면 이름, 계정 번호.
-- 책 · 글 · 검색어를 따로 담지 않는다. 30일 지난 줄은 지운다. 계정을 지우면 같이 지워진다.
-- at은 앱이 말한 시각(오류가 난 때), received_at은 서버가 받은 시각이다. 하루 상한과 보관 기간은 received_at으로 센다
-- (앱이 at을 며칠 전으로 보내 상한을 피하지 못하게).
-- fingerprint는 서버가 만든다(종류 + 우리 코드의 맨 위 스택 줄). 같은 오류를 한 줄로 묶는 데 쓴다.
CREATE TABLE IF NOT EXISTS client_errors (
    id          BIGSERIAL PRIMARY KEY,
    user_id     BIGINT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    at          TIMESTAMPTZ NOT NULL DEFAULT now(),
    received_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    fingerprint TEXT NOT NULL,
    kind        TEXT NOT NULL,
    type        TEXT NOT NULL,
    message     TEXT NOT NULL DEFAULT '',
    stack       TEXT NOT NULL DEFAULT '',
    app_version TEXT NOT NULL DEFAULT '',
    os          TEXT NOT NULL DEFAULT '',
    screen      TEXT NOT NULL DEFAULT ''
);
CREATE INDEX IF NOT EXISTS client_errors_at_idx ON client_errors(at);
CREATE INDEX IF NOT EXISTS client_errors_fp_idx ON client_errors(fingerprint, at);
CREATE INDEX IF NOT EXISTS client_errors_user_idx ON client_errors(user_id, received_at);
CREATE INDEX IF NOT EXISTS client_errors_received_idx ON client_errors(received_at);
