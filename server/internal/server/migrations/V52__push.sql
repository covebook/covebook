-- 앱 밖으로 가는 푸시(2026-12-25 사용자 '푸쉬알림 일단 결제엔 넣고 어드민페이지에도 기능 넣어줬으면'). push.go가 읽고 쓴다.
-- 결제 고지의 기준은 앱 안 알림함이고(ADR-0003 L8) 푸시는 보조다

-- 푸시를 받을 기기: 로그인 하나에 하나. 로그아웃하면 그 로그인(api_tokens)이 끊겨 보내지 않고, 계정을 지우면 함께 지워진다.
-- fid는 Firebase가 앱 설치마다 주는 번호다(광고 식별자가 아니다)
CREATE TABLE IF NOT EXISTS push_devices (
    id         BIGSERIAL PRIMARY KEY,
    token_hash TEXT NOT NULL UNIQUE REFERENCES api_tokens(token_hash) ON DELETE CASCADE,
    fid        TEXT NOT NULL UNIQUE CHECK (length(fid) BETWEEN 10 AND 512),
    platform   TEXT NOT NULL CHECK (platform IN ('ios', 'android')),
    service    BOOLEAN NOT NULL, -- 결제 · 문의 답변을 받을지
    news       BOOLEAN NOT NULL, -- 운영자가 보내는 소식을 받을지
    seen_at    TIMESTAMPTZ NOT NULL DEFAULT now() -- 앱이 마지막으로 알려 준 때. 60일이 지나면 보내지 않는다
);

-- 보낼 글 하나. 결제 고지와 문의 답변은 (kind, source_id)가 유일해 같은 일로 두 번 만들지 않는다
CREATE TABLE IF NOT EXISTS push_messages (
    id           BIGSERIAL PRIMARY KEY,
    kind         TEXT NOT NULL CHECK (kind IN ('iap', 'reply', 'news', 'test')),
    source       TEXT, -- iap: 고지 번호, reply: 문의 번호와 답한 때
    user_id      BIGINT REFERENCES users(id) ON DELETE CASCADE, -- 한 사람에게 보낼 때
    title        TEXT NOT NULL CHECK (length(title) BETWEEN 1 AND 60),
    body         TEXT NOT NULL DEFAULT '' CHECK (length(body) <= 200),
    link         TEXT NOT NULL DEFAULT '' CHECK (length(link) <= 500),
    audience     TEXT NOT NULL DEFAULT 'all' CHECK (audience IN ('all', 'free', 'plus', 'admin')),
    platform     TEXT NOT NULL DEFAULT 'all' CHECK (platform IN ('all', 'ios', 'android')),
    status       TEXT NOT NULL DEFAULT 'scheduled' CHECK (status IN ('scheduled', 'sending', 'done', 'canceled')),
    scheduled_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    created_by   TEXT NOT NULL DEFAULT '',
    created_at   TIMESTAMPTZ NOT NULL DEFAULT now(),
    finished_at  TIMESTAMPTZ,
    UNIQUE (kind, source),
    CHECK (kind = 'news' OR user_id IS NOT NULL)
);
CREATE INDEX IF NOT EXISTS push_messages_due_idx ON push_messages (scheduled_at) WHERE status IN ('scheduled', 'sending');
CREATE INDEX IF NOT EXISTS push_messages_user_idx ON push_messages (user_id);

-- 기기마다 보낸 결과. 보낼 때 next_at을 뒤로 밀어 두고(그사이 다른 서버가 집지 않는다) 끝나면 상태를 적는다
CREATE TABLE IF NOT EXISTS push_deliveries (
    id         BIGSERIAL PRIMARY KEY,
    message_id BIGINT NOT NULL REFERENCES push_messages(id) ON DELETE CASCADE,
    device_id  BIGINT REFERENCES push_devices(id) ON DELETE SET NULL,
    status     TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'sent', 'failed', 'skipped')),
    attempts   INTEGER NOT NULL DEFAULT 0,
    next_at    TIMESTAMPTZ NOT NULL DEFAULT now(),
    error      TEXT NOT NULL DEFAULT '',
    sent_at    TIMESTAMPTZ,
    opened_at  TIMESTAMPTZ,
    UNIQUE (message_id, device_id)
);
CREATE INDEX IF NOT EXISTS push_deliveries_due_idx ON push_deliveries (next_at) WHERE status = 'pending';
CREATE INDEX IF NOT EXISTS push_deliveries_device_idx ON push_deliveries (device_id);
