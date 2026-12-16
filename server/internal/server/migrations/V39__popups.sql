-- 홈 화면 팝업(2026-12-17 사용자 '홈 화면에 팝업창을 백엔드로 띄울 수 있게, 관리자 페이지에서 몇 번 보이게 할 건지'):
-- 운영자가 관리자 화면에서 만들고 켜면, 앱이 책장 탭을 열 때 물어 보고(GET /popups/next) 띄운다. 앱을 새로 올리지 않는다. popups.go가 읽고 쓴다

-- 팝업 그림: 몇 장뿐이고 작아서(1MB까지) 사진 저장소 대신 여기에 둔다. id는 내용의 해시라 같은 그림은 한 줄이다
CREATE TABLE IF NOT EXISTS popup_images (
    id         TEXT PRIMARY KEY,
    type       TEXT NOT NULL CHECK (type IN ('image/jpeg', 'image/png', 'image/webp')),
    data       BYTEA NOT NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS popups (
    id         BIGSERIAL PRIMARY KEY,
    title      TEXT NOT NULL CHECK (length(title) BETWEEN 1 AND 60),
    body       TEXT NOT NULL DEFAULT '' CHECK (length(body) <= 500),
    image_id   TEXT REFERENCES popup_images(id),
    -- 단추: 글이 비었으면 '확인'만 있는 안내. link는 앱 안 화면 이름이나 https 주소
    button     TEXT NOT NULL DEFAULT '' CHECK (length(button) <= 16),
    link       TEXT NOT NULL DEFAULT '' CHECK (length(link) <= 500),
    audience   TEXT NOT NULL DEFAULT 'all' CHECK (audience IN ('all', 'free', 'plus', 'admin')),
    platform   TEXT NOT NULL DEFAULT 'all' CHECK (platform IN ('all', 'android', 'ios')),
    -- 한 사람에게 모두 몇 번(0이면 제한 없음), 다시 보일 때까지의 사이(open 앱을 열 때마다 | day 하루에 한 번 | week 일주일에 한 번)
    max_shows  INT NOT NULL DEFAULT 1 CHECK (max_shows BETWEEN 0 AND 100),
    every      TEXT NOT NULL DEFAULT 'day' CHECK (every IN ('open', 'day', 'week')),
    starts_at  TIMESTAMPTZ,
    ends_at    TIMESTAMPTZ CHECK (ends_at IS NULL OR starts_at IS NULL OR ends_at > starts_at),
    -- 만들면 꺼져 있다. 운영자가 켜야 보인다
    enabled    BOOLEAN NOT NULL DEFAULT false,
    created_by TEXT NOT NULL DEFAULT '',
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_by TEXT NOT NULL DEFAULT '',
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- 누가 어느 팝업을 몇 번 봤는지. 계정이나 팝업을 지우면 같이 지워진다
CREATE TABLE IF NOT EXISTS popup_views (
    popup_id   BIGINT NOT NULL REFERENCES popups(id) ON DELETE CASCADE,
    user_id    BIGINT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    shown      INT NOT NULL DEFAULT 0,
    last_at    TIMESTAMPTZ,
    clicked_at TIMESTAMPTZ, -- 단추를 처음 누른 때
    hidden_at  TIMESTAMPTZ, -- '다시 보지 않기'를 누른 때
    PRIMARY KEY (popup_id, user_id)
);
CREATE INDEX IF NOT EXISTS popup_views_user_idx ON popup_views(user_id);
