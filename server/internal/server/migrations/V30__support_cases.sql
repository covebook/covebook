-- 결제 문의 기록(2026-12-05, 이슈 #51): 청약철회 · 해지 · 환불 같은 문의를 언제 받고 언제 회신했고 무엇을 했는지 적는 장부다.
-- 전자상거래법 시행령 제6조가 소비자 불만 · 분쟁 처리 기록을 3년 두라고 해서 있다. 닫은 뒤 3년이 지난 줄은 지운다(supportCleanup).
-- 계정이 지워져도 기록은 남는다. 그때 user_id는 비워 계정과의 연결을 끊는다(결제 기록과 같은 방식, ON DELETE SET NULL).
-- 앱 문의는 계정과 함께 지워지므로 inquiry_id는 번호만 남아 아무것도 가리키지 않는다.
-- 이메일 · 전화 · 주문 번호는 칸을 두지 않는다.
CREATE TABLE IF NOT EXISTS support_cases (
    id          BIGSERIAL PRIMARY KEY,
    created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
    received_at TIMESTAMPTZ NOT NULL,              -- 문의를 받은 시각(적은 시각과 다를 수 있다)
    channel     TEXT NOT NULL CHECK (channel IN ('app','email','store','other')),
    kind        TEXT NOT NULL CHECK (kind IN ('withdrawal','refund','no_entitlement','double_charge','sub_state','other')),
    user_id     BIGINT REFERENCES users(id) ON DELETE SET NULL,      -- 누구의 문의인지. 모르거나 탈퇴했으면 NULL
    inquiry_id  BIGINT,                            -- 앱 문의에서 온 것이면 그 번호(가리키지 않는다. 문의가 지워지면 번호만 남는다)
    summary     TEXT NOT NULL,                     -- 무슨 문의였는지 짧게
    action      TEXT NOT NULL DEFAULT '',          -- 무엇을 보고 무엇을 했는지
    acked_at    TIMESTAMPTZ,                       -- 받았다고 회신한 시각(약관의 회신 기한을 재는 값)
    closed_at   TIMESTAMPTZ,                       -- 처리를 끝낸 시각
    created_by  TEXT NOT NULL,                     -- 적은 운영자(조작 기록의 actor와 같은 값)
    updated_by  TEXT NOT NULL DEFAULT ''
);
CREATE INDEX IF NOT EXISTS support_cases_open_idx ON support_cases(received_at) WHERE closed_at IS NULL;
CREATE INDEX IF NOT EXISTS support_cases_closed_idx ON support_cases(closed_at) WHERE closed_at IS NOT NULL;
