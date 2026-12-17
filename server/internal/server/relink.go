package server

import (
	"context"
	"errors"
	"net/http"

	"github.com/jackc/pgx/v5"
)

// 카카오 · 애플 설정에서 이 앱의 연결을 끊은 계정(users.relink, V42).
//   - 계정과 기록은 두고 그 계정의 앱 요청을 401로 거절한다. 앱은 code를 보고 '다시 연결해 주세요' 화면으로 막는다
//     (옛 앱은 401이면 동기화만 멈춘다)
//   - 막힌 동안에도 되는 것: 다시 로그인하기(loginUser), 내 정보 · 문의 · 회원탈퇴 · 결제(userAny)
//   - 다시 로그인하면 풀린다(recordSwitch). 같은 계정을 쓰는 다른 기기도 함께 풀린다
//   - 다른 로그인이 하나라도 남은 계정은 막지 않는다. 끊은 로그인만 지운다
var (
	relinkKakao    = apiError{401, "relink_kakao", "카카오 연결이 끊겼어요. 다시 연결해 주세요"}
	relinkApple    = apiError{401, "relink_apple", "Apple 연결이 끊겼어요. 다시 연결해 주세요"}
	relinkAny      = apiError{401, "relink_any", "로그인 연결이 끊겼어요. 다시 로그인해 주세요"}
	relinkMismatch = apiError{409, "relink_mismatch", "처음 쓰던 계정이 아니에요. 전에 로그인한 계정으로 다시 연결해 주세요"}
)

// relinkError는 users.relink 값에 맞는 응답이다. 값이 없으면 nil
func relinkError(v *string) error {
	if v == nil {
		return nil
	}
	switch *v {
	case "kakao":
		return relinkKakao
	case "apple":
		return relinkApple
	}
	return relinkAny
}

func needsRelink(err error) bool {
	return errors.Is(err, relinkKakao) || errors.Is(err, relinkApple) || errors.Is(err, relinkAny)
}

// loginUser는 연결이 끊긴 계정도 받는다. 로그인하는 곳에서만 쓴다(정지된 계정은 그대로 막는다)
func (s *Server) loginUser(r *http.Request) (int64, error) {
	user, err := s.user(r)
	if needsRelink(err) {
		return user, nil
	}
	return user, err
}

// checkRelink는 연결이 끊긴 계정이 끊은 그 계정으로 다시 로그인하는지 본다. 다른 계정이면 relinkMismatch
func checkRelink(ctx context.Context, tx pgx.Tx, source int64, provider, subject string) error {
	var wrong bool
	if err := tx.QueryRow(ctx, `SELECT COALESCE((SELECT relink IN ('kakao','apple') FROM users WHERE id=$1), false)
		AND NOT EXISTS (SELECT 1 FROM auth_identities WHERE user_id=$1 AND provider=$2 AND subject=$3)`, source, provider, subject).Scan(&wrong); err != nil {
		return err
	}
	if wrong {
		return relinkMismatch
	}
	return nil
}

// disconnect는 공급자 쪽에서 끊긴 로그인을 계정에 반영한다. gone이면 공급자 계정 자체가 없어져 같은 계정으로 돌아올 수 없다.
// 같은 알림이 다시 와도 결과가 같다. known은 그 로그인을 쓰는 계정이 있었는지, blocked는 '다시 연결'로 막았는지다
func disconnect(ctx context.Context, tx pgx.Tx, provider, subject string, gone bool) (known, blocked bool, err error) {
	var user int64
	err = tx.QueryRow(ctx, "SELECT user_id FROM auth_identities WHERE provider=$1 AND subject=$2 FOR UPDATE", provider, subject).Scan(&user)
	if errors.Is(err, pgx.ErrNoRows) {
		return false, false, nil
	}
	if err != nil {
		return false, false, err
	}
	var others bool
	if err = tx.QueryRow(ctx, "SELECT EXISTS (SELECT 1 FROM auth_identities WHERE user_id=$1 AND NOT (provider=$2 AND subject=$3))", user, provider, subject).Scan(&others); err != nil {
		return true, false, err
	}
	if others || gone {
		if _, err = tx.Exec(ctx, "DELETE FROM auth_identities WHERE provider=$1 AND subject=$2", provider, subject); err != nil {
			return true, false, err
		}
	}
	if others {
		return true, false, nil
	}
	state := provider
	if gone {
		state = "any"
	}
	if _, err = tx.Exec(ctx, "UPDATE users SET relink=$2 WHERE id=$1", user, state); err != nil {
		return true, true, err
	}
	// 카카오에서 받은 이메일과 닉네임은 연결을 끊으면 지운다(다시 연결하면 새로 받는다). 애플은 처음 한 번만 주므로 둔다
	if provider == "kakao" {
		if _, err = tx.Exec(ctx, "UPDATE auth_identities SET email=NULL WHERE provider=$1 AND subject=$2", provider, subject); err != nil {
			return true, true, err
		}
		if _, err = tx.Exec(ctx, "UPDATE users SET nickname=NULL WHERE id=$1", user); err != nil {
			return true, true, err
		}
	}
	return true, true, nil
}
