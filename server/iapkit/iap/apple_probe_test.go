package iap

import (
	"context"
	"errors"
	"testing"
)

type fakeProbeAPI struct {
	code   int
	body   string
	err    error
	asked  string
	status string
}

func (f *fakeProbeAPI) SendRequestTestNotification(ctx context.Context) (int, []byte, error) {
	return f.code, []byte(f.body), f.err
}

func (f *fakeProbeAPI) GetTestNotificationStatus(ctx context.Context, token string) (int, []byte, error) {
	f.asked = token
	return f.code, []byte(f.status), f.err
}

func TestAppleProbe(t *testing.T) {
	ctx := context.Background()
	a := &Apple{probe: &fakeProbeAPI{code: 200, body: `{"testNotificationToken":"abc"}`}}
	if token, err := a.Probe(ctx); err != nil || token != "abc" {
		t.Fatalf("token %q %v", token, err)
	}
	for name, api := range map[string]*fakeProbeAPI{
		"http error":     {code: 404, body: `{"errorCode":4040009}`},
		"no token":       {code: 200, body: `{}`},
		"not json":       {code: 200, body: `oops`},
		"network":        {err: errors.New("down")},
		"not configured": nil,
	} {
		a := &Apple{}
		if api != nil {
			a.probe = api
		}
		if token, err := a.Probe(ctx); err == nil || token != "" {
			t.Fatalf("%s: token %q err %v", name, token, err)
		}
	}
}

func TestAppleProbeResult(t *testing.T) {
	ctx := context.Background()
	for name, c := range map[string]struct {
		status   string
		code     int
		result   string
		ok, sent bool
		fails    bool
	}{
		"delivered":  {`{"signedPayload":"x","sendAttempts":[{"attemptDate":10,"sendAttemptResult":"SUCCESS"}]}`, 200, "SUCCESS", true, true, false},
		"refused":    {`{"sendAttempts":[{"attemptDate":10,"sendAttemptResult":"UNSUCCESSFUL_HTTP_RESPONSE_CODE"}]}`, 200, "UNSUCCESSFUL_HTTP_RESPONSE_CODE", false, true, false},
		"not yet":    {`{"sendAttempts":[]}`, 200, "", false, false, false},
		"no field":   {`{}`, 200, "", false, false, false},
		"http error": {`{"errorCode":4040008}`, 404, "", false, false, true},
		"not json":   {`oops`, 200, "", false, false, true},
		// 순서와 상관없이 가장 늦은 시도를 본다: 처음에는 실패했다가 다시 보내 성공한 경우와 그 반대
		"retry won":   {`{"sendAttempts":[{"attemptDate":20,"sendAttemptResult":"SUCCESS"},{"attemptDate":10,"sendAttemptResult":"TIMED_OUT"}]}`, 200, "SUCCESS", true, true, false},
		"latest lost": {`{"sendAttempts":[{"attemptDate":10,"sendAttemptResult":"SUCCESS"},{"attemptDate":20,"sendAttemptResult":"TLS_ISSUE"}]}`, 200, "TLS_ISSUE", false, true, false},
	} {
		api := &fakeProbeAPI{code: c.code, status: c.status}
		result, ok, sent, err := (&Apple{probe: api}).ProbeResult(ctx, "abc")
		if (err != nil) != c.fails || result != c.result || ok != c.ok || sent != c.sent {
			t.Fatalf("%s: %q ok=%v sent=%v err=%v", name, result, ok, sent, err)
		}
		if api.asked != "abc" {
			t.Fatalf("%s: asked %q", name, api.asked)
		}
	}
	if _, _, _, err := (&Apple{}).ProbeResult(ctx, "abc"); err == nil {
		t.Fatalf("not configured should fail")
	}
}
