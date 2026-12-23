package server

import (
	"strings"
	"testing"
	"time"
)

// 하루는 한국 시간 0시부터: UTC 15:00 = 한국 다음 날 0시
func TestInquiryDay(t *testing.T) {
	at := time.Date(2026, 11, 30, 14, 59, 59, 0, time.UTC) // 한국 23:59:59
	start, next := inquiryDay(at)
	if got := start.UTC(); !got.Equal(time.Date(2026, 11, 29, 15, 0, 0, 0, time.UTC)) {
		t.Fatalf("start %v", got)
	}
	if got := next.UTC(); !got.Equal(time.Date(2026, 11, 30, 15, 0, 0, 0, time.UTC)) {
		t.Fatalf("next %v", got)
	}
	start2, _ := inquiryDay(at.Add(time.Second)) // 한국 0시 정각은 새 날
	if !start2.Equal(next) {
		t.Fatalf("midnight belongs to the new day: %v", start2)
	}
}

func TestCheckInquiry(t *testing.T) {
	ok, err := checkInquiry(inquiryInput{Category: " bug ", Body: "  책이 안 보여요  ", ReplyEmail: " me@example.com "})
	if err != nil || ok.Category != "bug" || ok.Body != "책이 안 보여요" || ok.ReplyEmail != "me@example.com" {
		t.Fatalf("%+v %v", ok, err)
	}
	if _, err := checkInquiry(inquiryInput{Category: "payment", Body: "환불해 주세요"}); err != nil {
		t.Fatalf("payment %v", err)
	}
	for _, in := range []inquiryInput{
		{Category: "bug", Body: " "},
		{Category: "money", Body: "x"},
		{Category: "idea", Body: strings.Repeat("가", inquiryBodyMax+1)},
		{Category: "idea", Body: "x", ReplyEmail: "not-an-email"},
		{Category: "idea", Body: "x", ReplyEmail: "Name <me@example.com>"},
	} {
		if _, err := checkInquiry(in); err == nil {
			t.Fatalf("should fail %+v", in)
		}
	}
	if v := shortText(strings.Repeat("a", inquiryShortMax+5)); len(v.(string)) != inquiryShortMax {
		t.Fatalf("short text not cut")
	}
	if shortText("  ") != nil {
		t.Fatalf("blank = NULL")
	}
}
