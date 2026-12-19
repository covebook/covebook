package server

import (
	"context"
	"errors"
	"os"
	"strings"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
)

// 개발 서버(APP_ENV=dev, 2026-12-18 사용자 'dev 브랜치는 개발자들이 쓰게, KoDeploy에도 dev 서버용 앱 하나'). 값이 없으면 운영이다.
// 개발 서버는 운영과 같은 카카오 · Apple · Google 앱을 쓴다(같은 앱 id라 나눌 수 없다). 그래서 개발 서버에서 한 일이 운영 계정에 닿지 않게 막는다:
//   - 탈퇴해도 카카오 연결 끊기 · Apple 토큰 회수를 하지 않는다. 하면 카카오 · Apple이 운영 서버로 알려 같은 사람의 운영 계정이 막힌다(kakaoUnlink · appleNotification)
//   - 사진 저장소 열쇠 앞에 dev/를 붙인다(devKey). 환경 변수를 통째로 복사해 같은 버킷을 보게 돼도 운영 사진과 삭제 기록(deletion.go)을 건드리지 않는다
//   - 운영 DB로는 켜지지 않고, 운영 서버도 개발 DB로는 켜지지 않는다(CheckEnvDB)
func devServer() bool { return strings.TrimSpace(os.Getenv("APP_ENV")) == "dev" }

const devPrefix = "dev/"

// devKey는 저장소(S3)에서 쓸 열쇠다. DB에는 앞말 없는 열쇠를 적는다
func devKey(key string) string {
	if devServer() {
		return devPrefix + key
	}
	return key
}

// devSetting은 이 DB가 개발 서버의 것이라는 표시다(app_settings의 이름). 개발 서버가 빈 DB로 처음 켜질 때 남긴다
const devSetting = "dev_server"

var (
	errDevOnProdDB = errors.New("APP_ENV=dev but this database is not a development database; use an empty one")
	errProdOnDevDB = errors.New("this database belongs to the development server; set APP_ENV=dev or use the production database")
)

// CheckEnvDB는 서버와 DB의 짝이 맞는지 본다. 마이그레이션 전에 불러, 개발 중인 마이그레이션이 운영 DB에 적용되지 않게 한다
func CheckEnvDB(ctx context.Context, db *pgxpool.Pool) error {
	var users, settings bool
	if err := db.QueryRow(ctx, "SELECT to_regclass('users') IS NOT NULL, to_regclass('app_settings') IS NOT NULL").Scan(&users, &settings); err != nil {
		return err
	}
	marked := false
	if settings {
		err := db.QueryRow(ctx, "SELECT enabled FROM app_settings WHERE name=$1", devSetting).Scan(&marked)
		if err != nil && !errors.Is(err, pgx.ErrNoRows) {
			return err
		}
	}
	switch {
	case devServer() && users && !marked:
		return errDevOnProdDB
	case !devServer() && marked:
		return errProdOnDevDB
	}
	return nil
}

// MarkDevDB는 개발 서버의 DB에 표시를 남긴다(마이그레이션 뒤)
func MarkDevDB(ctx context.Context, db *pgxpool.Pool) error {
	if !devServer() {
		return nil
	}
	_, err := db.Exec(ctx, "INSERT INTO app_settings(name,enabled,updated_by) VALUES($1,true,'server') ON CONFLICT (name) DO NOTHING", devSetting)
	return err
}
