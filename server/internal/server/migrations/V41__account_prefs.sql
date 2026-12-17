-- 계정에 저장하는 꾸미기 · 목록(2026-12-17 사용자 '벽지 선반 이런 건 전부 계정 단위야, 폰 단위는 아님'): 전에는 폰에만 있어
-- 새 폰에서 로그인하면 기본 벽지 · 선반으로 돌아왔다. 한 줄이 값 하나이고 늦게 고친 쪽이 남는다(sync_prefs.go).
--  * skin          선반 · 틀 · 벽지('밝은 나무,흰 벽,흰 벽지' 같은 열쇠 셋)
--  * spine:<책 id>  책마다 고른 옆면 모양. spine은 따로 고르지 않은 책의 기본값
--  * read-list     읽기 탭에 추가해 둔 책
CREATE TABLE IF NOT EXISTS account_prefs (
    user_id    BIGINT      NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    key        TEXT        NOT NULL CHECK (length(key) BETWEEN 1 AND 90),
    value      TEXT        NOT NULL CHECK (length(value) <= 20000),
    updated_at TIMESTAMPTZ NOT NULL,  -- 앱에서 고친 때
    rev        BIGINT      NOT NULL,
    PRIMARY KEY (user_id, key)
);
CREATE INDEX IF NOT EXISTS account_prefs_rev_idx ON account_prefs (user_id, rev);
