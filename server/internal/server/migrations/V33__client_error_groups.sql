-- 앱 오류 묶음의 상태와 메모(2026-12-12): 운영자가 적는 값만 둔다. 오류 기록(client_errors)은 그대로 30일 보관이다.
-- status: open(미해결) | resolved(해결함) | ignored(무시). 줄이 없는 묶음은 open으로 본다.
-- resolved_version: 해결로 둘 때 그 묶음에서 본 가장 새 앱 판. 해결한 뒤 이보다 새 판에서 다시 나오면 화면이 '다시 나타남'으로 보인다
-- (Crashlytics의 regressed 규칙. 같은 판이나 옛 판에서 나는 것은 아직 업데이트하지 않은 사람이라 다시 나타남으로 보지 않는다).
-- note: 운영자 메모. 사용자를 알아볼 수 있는 값(이메일, 이름)은 적지 않는다.
-- 사용자 번호를 가리키지 않고 개인정보가 없어서 오류 기록과 따로 남는다(묶음이 30일 동안 안 나와도 상태는 남는다).
-- 바꾸는 요청은 조작 기록(admin_audit)에 남는다.
CREATE TABLE IF NOT EXISTS client_error_groups (
    fingerprint      TEXT PRIMARY KEY CHECK (length(fingerprint) <= 128),
    status           TEXT NOT NULL DEFAULT 'open' CHECK (status IN ('open', 'resolved', 'ignored')),
    note             TEXT NOT NULL DEFAULT '' CHECK (length(note) <= 4000),
    resolved_at      TIMESTAMPTZ,
    resolved_version TEXT NOT NULL DEFAULT '',
    updated_at       TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_by       TEXT NOT NULL DEFAULT ''
);
