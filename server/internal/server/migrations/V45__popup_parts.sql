-- 홈 팝업을 더 세세하게(2026-12-18 사용자 '확인 버튼 말고 좌측에도 회색선 버튼 추가할 수 있게, 각각 어디로 갈 수 있게, 사진,
-- 팝업이랑 들어가서 누르는 게시물이랑 알람 내용 다르게, 알람 가게 할 건지 말 건지'). popups.go가 읽고 쓴다.
-- 팝업 · 알림 한 줄 · 게시물(알림이나 팝업 단추로 여는 그 안내의 페이지)이 각자 내용을 가진다. 비운 칸은 팝업 것을 그대로 쓴다

-- 팝업 왼쪽 회색 단추: 글이 비면 '닫기'. 여는 곳이 비면 누르면 닫히기만 한다(앱 이름 · https 주소는 오른쪽 단추와 같은 규칙)
ALTER TABLE popups ADD COLUMN IF NOT EXISTS left_button TEXT NOT NULL DEFAULT '' CHECK (length(left_button) <= 16);
ALTER TABLE popups ADD COLUMN IF NOT EXISTS left_link TEXT NOT NULL DEFAULT '' CHECK (length(left_link) <= 500);

-- 팝업으로 띄울지. 끄면 알림에만 남는다(알림까지 끄면 보일 곳이 없어 저장하지 않는다)
ALTER TABLE popups ADD COLUMN IF NOT EXISTS show_popup BOOLEAN NOT NULL DEFAULT true;

-- 알림 한 줄의 제목 · 내용
ALTER TABLE popups ADD COLUMN IF NOT EXISTS inbox_title TEXT NOT NULL DEFAULT '' CHECK (length(inbox_title) <= 60);
ALTER TABLE popups ADD COLUMN IF NOT EXISTS inbox_body TEXT NOT NULL DEFAULT '' CHECK (length(inbox_body) <= 500);

-- 게시물: 제목 · 그림('' 팝업 그림 그대로 | 'none' 그림 없음 | 그림 번호) · 글(detail, 비면 팝업 내용) · 아래 단추
ALTER TABLE popups ADD COLUMN IF NOT EXISTS page_title TEXT NOT NULL DEFAULT '' CHECK (length(page_title) <= 60);
ALTER TABLE popups ADD COLUMN IF NOT EXISTS page_image TEXT NOT NULL DEFAULT '' CHECK (length(page_image) <= 64);
ALTER TABLE popups ADD COLUMN IF NOT EXISTS page_button TEXT NOT NULL DEFAULT '' CHECK (length(page_button) <= 16);
ALTER TABLE popups ADD COLUMN IF NOT EXISTS page_link TEXT NOT NULL DEFAULT '' CHECK (length(page_link) <= 500);

-- 지금까지 게시물은 '팝업 내용 + 자세한 글(detail) + 팝업 단추'였다. 보이던 그대로 detail을 게시물 글 전체로, 단추를 게시물 단추로 옮긴다
UPDATE popups SET detail = left(body || E'\n\n' || detail, 5000) WHERE detail <> '' AND body <> '';
UPDATE popups SET page_button = button, page_link = link WHERE link NOT IN ('', 'page') AND page_link = '';

-- 왼쪽 단추를 처음 누른 때(관리자 화면의 '왼쪽 단추 누름')
ALTER TABLE popup_views ADD COLUMN IF NOT EXISTS left_at TIMESTAMPTZ;
