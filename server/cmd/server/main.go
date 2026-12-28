package main

import (
	"context"
	"log"
	"net/http"
	"os"
	"strings"
	"time"

	"github.com/jackc/pgx/v5/pgxpool"
	"github.com/yuntyu01/chaekjang-hankyeon/server/internal/server"
)

func normalizeDatabaseURL(url string) string {
	url = strings.TrimPrefix(url, "jdbc:")
	if strings.HasPrefix(url, "postgresql+psycopg2://") {
		return "postgresql://" + strings.TrimPrefix(url, "postgresql+psycopg2://")
	}
	return url
}

// defaultMaxConns는 DATABASE_URL에 pool_max_conns가 없을 때의 연결 풀 크기다.
const defaultMaxConns = 10

func main() {
	ctx := context.Background()
	url := os.Getenv("DATABASE_URL")
	if url == "" {
		log.Fatal("DATABASE_URL is required")
	}
	url = normalizeDatabaseURL(url)
	cfg, err := pgxpool.ParseConfig(url)
	if err != nil {
		// pgx parse errors may contain the original URL, including its password.
		log.Fatal("DATABASE_URL is invalid; check its format")
	}
	// 연결 풀 크기를 정해 둔다. 기본값은 max(4, CPU 수)라 작은 컨테이너에서는 4개다.
	// 결제 트랜잭션이 잠금을 기다리는 동안(최대 5초) 다른 요청이 쓸 연결이 모자라지 않게 늘린다.
	// DB의 max_connections(PostgreSQL 기본 100)를 넘지 않는 선에서, 주소에 pool_max_conns가 있으면 그것을 따른다
	if !strings.Contains(url, "pool_max_conns") {
		cfg.MaxConns = defaultMaxConns
	}
	db, err := pgxpool.NewWithConfig(ctx, cfg)
	if err != nil {
		log.Fatal("database pool could not be created")
	}
	defer db.Close()
	if err = db.Ping(ctx); err != nil {
		log.Fatal(err)
	}
	logDBLimits(ctx, db)
	// 개발 서버가 운영 DB를, 운영 서버가 개발 DB를 쓰지 않게 마이그레이션 전에 본다(env.go)
	if err = server.CheckEnvDB(ctx, db); err != nil {
		log.Fatal(err)
	}
	if err = server.Migrate(ctx, db); err != nil {
		log.Fatal(err)
	}
	if err = server.MarkDevDB(ctx, db); err != nil {
		log.Fatal(err)
	}
	port := os.Getenv("PORT")
	if port == "" {
		port = "8080"
	}
	app := server.New(db)
	if app.ConfigError != nil {
		log.Fatal(app.ConfigError)
	}
	// 복원된 DB에 과거 삭제 요청을 다시 적용한 뒤에만 요청을 받는다.
	if err = app.InitializeDeletion(ctx); err != nil {
		log.Fatal("account deletion journal initialization failed")
	}
	app.StartDeletionWorker(ctx)
	app.StartFileSweeper(ctx)     // 지운 기록의 사진 정리(하루 한 번)
	app.StartIAPWorker(ctx)       // 결제가 꺼져 있으면 아무 일도 하지 않는다
	app.StartPushWorker(ctx)      // 푸시(FCM_SERVICE_ACCOUNT가 있을 때만)
	app.StartDownloadsWorker(ctx) // 스토어 다운로드 수(6시간마다). 값을 넣지 않은 스토어는 건너뛴다
	srv := &http.Server{Addr: ":" + port, Handler: app.Handler(), ReadHeaderTimeout: 10 * time.Second,
		// 붙들고만 있는 연결을 끊는다. 큰 요청이 쓸 수 있는 시간(server.go requestTimeLarge 5분)보다 길게
		ReadTimeout: 6 * time.Minute, WriteTimeout: 10 * time.Minute, IdleTimeout: 2 * time.Minute, MaxHeaderBytes: 64 << 10}
	log.Printf("listening on :%s", port)
	log.Fatal(srv.ListenAndServe())
}

// logDBLimits는 DB가 받는 연결 수와 우리 풀 크기를 켤 때 한 줄 남긴다. 배포 중에는 새·옛 서버가 겹쳐 풀의 두 배를 쓴다.
// 그 두 배가 DB 한도(관리용으로 떼어 둔 자리 제외)에 가까우면 경고한다. 실패해도 서버는 뜬다(확인용일 뿐이다)
func logDBLimits(ctx context.Context, db *pgxpool.Pool) {
	var max, reserved, inUse int
	err := db.QueryRow(ctx, `SELECT current_setting('max_connections')::int, current_setting('superuser_reserved_connections')::int,
		(SELECT count(*) FROM pg_stat_activity)::int`).Scan(&max, &reserved, &inUse)
	if err != nil {
		log.Printf("db limits: check failed: %v", err)
		return
	}
	pool := int(db.Config().MaxConns)
	log.Printf("db limits: max_connections=%d reserved=%d in_use_now=%d pool_max=%d", max, reserved, inUse, pool)
	if pool*2 > max-reserved {
		log.Printf("db limits: WARNING pool_max x2 (deploy overlap) exceeds what the database accepts; lower pool_max_conns in DATABASE_URL")
	}
}
