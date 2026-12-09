package server

import "testing"

// 등록 주소의 QR 무늬: 정사각형이고, 둘레 여백 안쪽 왼쪽 위에 위치 찾기 무늬(7칸 검은 줄)가 있다
func TestQRRows(t *testing.T) {
	rows := qrRows("otpauth://totp/x:user1?secret=JBSWY3DPEHPK3PXP&issuer=x")
	if len(rows) < 21 {
		t.Fatalf("rows=%d", len(rows))
	}
	for _, r := range rows {
		if len(r) != len(rows) {
			t.Fatalf("정사각형이 아니다: %d x %d", len(r), len(rows))
		}
	}
	top := -1
	for i, r := range rows {
		if j := indexByte(r, '1'); j >= 0 {
			top = i
			if r[j:j+7] != "1111111" || r[j+7] != '0' {
				t.Fatalf("위치 찾기 무늬가 아니다: %q", r)
			}
			break
		}
	}
	if top <= 0 {
		t.Fatalf("둘레 여백이 없다: top=%d", top)
	}
}

func indexByte(s string, c byte) int {
	for i := 0; i < len(s); i++ {
		if s[i] == c {
			return i
		}
	}
	return -1
}
