-- 사진만 있는 갈피(글이 빈 갈피)를 지우면 쓰지 않는 사진을 정리하느라 사진 칸을 비우는데, '글이나 사진 하나는 있어야 한다'는 검사에 걸려
-- 그 사람의 동기화가 통째로 멈췄다(2026-12-17 전체 QA). 지운 갈피, 사진 파일을 잃은 갈피도 받는다: 글이나 사진이 있는지는 앱이 저장할 때 막는다
DO $$
DECLARE c TEXT;
BEGIN
    FOR c IN SELECT conname FROM pg_constraint
             WHERE conrelid = 'bookmarks'::regclass AND contype = 'c' AND pg_get_constraintdef(oid) LIKE '%photo_file_id%' LOOP
        EXECUTE format('ALTER TABLE bookmarks DROP CONSTRAINT %I', c);
    END LOOP;
END $$;
