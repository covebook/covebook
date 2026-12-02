-- 화면별 이용 기록(2026-12-02 '화면별 행동 기록'): 누가 어느 화면을 언제 열었는지만 둔다. 내용(책, 글, 검색어)은 담지 않는다.
-- name은 서버가 아는 모양만 받는다(/book, /me/plans, tab/home). 90일 지난 줄은 지운다. 계정을 지우면 같이 지워진다.
CREATE TABLE IF NOT EXISTS events (
    id      BIGSERIAL PRIMARY KEY,
    user_id BIGINT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    name    TEXT NOT NULL,
    at      TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS events_at_idx ON events(at);
CREATE INDEX IF NOT EXISTS events_user_idx ON events(user_id);
