-- 정기 푸시(2026-12-26 사용자 '정기푸쉬 알림이라던가 그런것도 다 설정할 수 있게'). 규칙 하나가 회차마다 push_messages 한 줄을 만든다(push_schedule.go).
-- 같은 회차는 push_messages의 UNIQUE(kind, source)가 한 번만 만들게 한다(source = 'schedule:규칙 번호:날짜')
CREATE TABLE IF NOT EXISTS push_schedules (
    id         BIGSERIAL PRIMARY KEY,
    title      TEXT NOT NULL CHECK (length(title) BETWEEN 1 AND 60),
    body       TEXT NOT NULL DEFAULT '' CHECK (length(body) <= 200),
    link       TEXT NOT NULL DEFAULT '' CHECK (length(link) <= 500),
    audience   TEXT NOT NULL DEFAULT 'all' CHECK (audience IN ('all', 'free', 'plus', 'admin')),
    platform   TEXT NOT NULL DEFAULT 'all' CHECK (platform IN ('all', 'ios', 'android')),
    every      TEXT NOT NULL CHECK (every IN ('day', 'week', 'month')),
    weekdays   SMALLINT[] NOT NULL DEFAULT '{}' CHECK (weekdays <@ ARRAY[0,1,2,3,4,5,6]::smallint[]), -- 매주일 때 요일(0 일요일)
    month_day  SMALLINT NOT NULL DEFAULT 0 CHECK (month_day BETWEEN 0 AND 31), -- 매달일 때 날. 그 달에 없으면 마지막 날
    minute     INTEGER NOT NULL CHECK (minute >= 480 AND minute < 1260), -- 한국 시간 0시부터 센 분. 밤(21시 ~ 8시)은 고를 수 없다
    ends_on    DATE, -- 이날까지(한국 시간)
    enabled    BOOLEAN NOT NULL DEFAULT true,
    next_at    TIMESTAMPTZ, -- 다음 회차. 꺼져 있거나 끝났으면 비어 있다
    created_by TEXT NOT NULL DEFAULT '',
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    CHECK (every <> 'week' OR cardinality(weekdays) > 0),
    CHECK (every <> 'month' OR month_day > 0),
    CHECK (enabled OR next_at IS NULL)
);
CREATE INDEX IF NOT EXISTS push_schedules_due_idx ON push_schedules (next_at) WHERE next_at IS NOT NULL;
ALTER TABLE push_messages ADD COLUMN IF NOT EXISTS schedule_id BIGINT REFERENCES push_schedules(id) ON DELETE SET NULL;
CREATE INDEX IF NOT EXISTS push_messages_schedule_idx ON push_messages (schedule_id) WHERE schedule_id IS NOT NULL;
