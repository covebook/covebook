-- 이탈 기록(2026-12-14 '사용자가 떠났을 때 가입 주차별 재방문, 주마다 이탈 이유, 마지막에 어디서 떠났는지'): 관리자 화면 '이탈'(admin_churn.go)이 읽는다.
-- 화면 기록(events)은 90일 뒤 지우고 탈퇴하면 계정과 함께 지우므로, 이탈을 보려면 아래 셋을 따로 남겨야 한다.

-- 1) 마지막으로 화면을 연 시각과 그 화면. 화면 기록을 받을 때마다 고친다(events.go). 오래 안 온 사람이 '어디서 떠났나'가 된다.
--    last_seen_at은 V2부터 있었지만 고치는 곳이 없어 가입 시각에 머물러 있었다. 지금 있는 화면 기록의 마지막 시각으로 올린다
ALTER TABLE users ADD COLUMN IF NOT EXISTS last_screen TEXT;
UPDATE users u SET last_seen_at = GREATEST(u.last_seen_at, e.at), last_screen = e.name
FROM (SELECT DISTINCT ON (user_id) user_id, at, name FROM events ORDER BY user_id, at DESC, id DESC) e
WHERE e.user_id = u.id;

-- 2) 앱을 쓴 주(한국 시간, 월요일 시작). 가입 주차별 재방문을 90일 넘게 보려고 주마다 한 줄만 둔다. 계정을 지우면 같이 지워진다.
--    지금까지는 화면 기록과 책 · 갈피 · 감상 · 독서 기록을 남긴 때로 채운다
CREATE TABLE IF NOT EXISTS active_weeks (
    user_id BIGINT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    week    DATE NOT NULL,
    PRIMARY KEY (user_id, week)
);
INSERT INTO active_weeks(user_id, week)
SELECT DISTINCT user_id, date_trunc('week', t AT TIME ZONE 'Asia/Seoul')::date FROM (
    SELECT user_id, at AS t FROM events
    UNION ALL SELECT user_id, created_at FROM my_books
    UNION ALL SELECT user_id, created_at FROM bookmarks
    UNION ALL SELECT user_id, created_at FROM essays
    UNION ALL SELECT user_id, started_at FROM sessions
) x WHERE t IS NOT NULL
ON CONFLICT DO NOTHING;

-- 3) 탈퇴한 사람의 이탈 기록: 사용자 번호 없이 남는다(누구인지 알 수 없는 통계). 탈퇴를 접수할 때 한 줄 만든다(deletion.go requestDeletion).
--    signup_week: 가입한 주(월요일), days: 가입부터 탈퇴까지 날 수, weeks: 앱을 쓴 주가 가입 주에서 몇 주 뒤였나(0 = 가입 주)
--    last_screen: 탈퇴 직전에 마지막으로 연 화면(내 정보 · 계정 화면은 뺀다), stage: 어디까지 써 봤나(signup 가입만 · book 책 등록 · record 갈피나 감상 · paid 결제)
--    reason: 앱에서 고른 탈퇴 이유(고르지 않으면 NULL, 글은 받지 않는다), via: app(앱 탈퇴) | apple(Apple 계정에서 연결을 끊음)
CREATE TABLE IF NOT EXISTS churn_exits (
    id          BIGSERIAL PRIMARY KEY,
    signup_week DATE NOT NULL,
    left_at     TIMESTAMPTZ NOT NULL DEFAULT now(),
    days        INT NOT NULL DEFAULT 0,
    weeks       SMALLINT[] NOT NULL DEFAULT '{}',
    last_screen TEXT,
    stage       TEXT NOT NULL CHECK (stage IN ('signup', 'book', 'record', 'paid')),
    reason      TEXT CHECK (length(reason) <= 32),
    via         TEXT NOT NULL DEFAULT 'app' CHECK (via IN ('app', 'apple'))
);
CREATE INDEX IF NOT EXISTS churn_exits_signup_idx ON churn_exits(signup_week);
CREATE INDEX IF NOT EXISTS churn_exits_left_idx ON churn_exits(left_at);
