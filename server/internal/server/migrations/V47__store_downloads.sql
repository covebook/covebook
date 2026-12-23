-- 두 스토어의 날마다 앱을 받은 수(관리자 화면 '다운로드', store_downloads.go). 스토어 보고서를 받아 채우고 사람 정보는 들어가지 않는다.
-- day는 스토어가 적은 날짜 그대로다(애플은 미국 태평양 시간의 하루). 줄이 없는 날은 스토어가 아직 주지 않은 날이다
CREATE TABLE IF NOT EXISTS store_downloads (
    store      TEXT NOT NULL CHECK (store IN ('apple', 'google')),
    day        DATE NOT NULL,
    downloads  INTEGER NOT NULL CHECK (downloads >= 0), -- 처음 받은 수(애플은 계정, 구글은 기기)
    again      INTEGER CHECK (again >= 0),              -- 지웠다 다시 받은 수. 보고서에 없으면 NULL
    fetched_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    PRIMARY KEY (store, day)
);
