-- 별점 반 개 단위(2026-12-02 사용자 '1개 단위로 되는 거 같은데 반개 단위로 설정할 수 있게 해줘'): 0.5 ~ 5, 0.5 간격.
-- 있던 정수 별점은 그대로(3 → 3.0). 공개 후기(book_reviews)의 별점은 정수 그대로 둔다
ALTER TABLE my_books DROP CONSTRAINT IF EXISTS my_books_rating_check;
ALTER TABLE my_books ALTER COLUMN rating TYPE NUMERIC(2,1) USING rating::numeric;
ALTER TABLE my_books ADD CONSTRAINT my_books_rating_check CHECK (rating BETWEEN 0.5 AND 5 AND rating * 2 = trunc(rating * 2));

ALTER TABLE bookcase_books DROP CONSTRAINT IF EXISTS bookcase_books_rating_check;
ALTER TABLE bookcase_books ALTER COLUMN rating TYPE NUMERIC(2,1) USING rating::numeric;
ALTER TABLE bookcase_books ADD CONSTRAINT bookcase_books_rating_check CHECK (rating BETWEEN 0.5 AND 5 AND rating * 2 = trunc(rating * 2));
