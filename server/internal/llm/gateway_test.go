package llm

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"strings"
	"sync"
	"testing"
)

type transport func(*http.Request) (*http.Response, error)

func (f transport) RoundTrip(r *http.Request) (*http.Response, error) { return f(r) }
func TestFallbackAndCooldown(t *testing.T) {
	var mu sync.Mutex
	calls := []string{}
	client := &http.Client{Transport: transport(func(r *http.Request) (*http.Response, error) {
		mu.Lock()
		defer mu.Unlock()
		key := r.Header.Get("Authorization")
		calls = append(calls, key)
		status := 200
		body := `{"choices":[{"finish_reason":"stop","message":{"content":"ok"}}]}`
		if key == "Bearer sk-first" {
			status = 429
			body = `{"error":{"message":"quota"}}`
		}
		return &http.Response{StatusCode: status, Body: io.NopCloser(strings.NewReader(body)), Header: make(http.Header)}, nil
	})}
	g, e := New("sk-first,sk-second", "", "model", client)
	if e != nil {
		t.Fatal(e)
	}
	if g.Available() != 2 {
		t.Fatal(g.Available())
	}
	for i := 0; i < 2; i++ {
		out, e := g.Generate(context.Background(), Request{Prompt: "hello", JSON: true})
		if e != nil || out.Text != "ok" || out.KeyLabel != "openai#2" {
			t.Fatalf("%+v %v", out, e)
		}
	}
	if len(calls) != 3 || calls[0] != "Bearer sk-first" || calls[2] != "Bearer sk-second" {
		t.Fatalf("cooldown calls: %v", calls)
	}
}

// 선불 잔액이 떨어지면(402) 그 키를 잠시 쉬게 하고 다음 키로 넘어간다(2026-12-17: 잘못된 요청으로 보고 거기서 멈췄다)
func TestNoCreditFallsBack(t *testing.T) {
	client := &http.Client{Transport: transport(func(r *http.Request) (*http.Response, error) {
		status, body := 200, `{"choices":[{"finish_reason":"stop","message":{"content":"ok"}}]}`
		if r.Header.Get("Authorization") == "" {
			status, body = 402, `{"error":{"code":402,"message":"Your prepayment credits are depleted.","status":"RESOURCE_EXHAUSTED"}}`
		}
		return &http.Response{StatusCode: status, Body: io.NopCloser(strings.NewReader(body)), Header: make(http.Header)}, nil
	})}
	g, e := New("gemini:one,openai:two", "gemini-model", "openai-model", client)
	if e != nil {
		t.Fatal(e)
	}
	if out, e := g.Generate(context.Background(), Request{Prompt: "hi"}); e != nil || out.KeyLabel != "openai#1" {
		t.Fatalf("%+v %v", out, e)
	}
	g, _ = New("gemini:one", "gemini-model", "", client)
	var le *Error
	if _, e = g.Generate(context.Background(), Request{Prompt: "hi"}); !errors.As(e, &le) || le.Kind != "quota" {
		t.Fatal(e)
	}
}
func TestBadRequestStopsFallback(t *testing.T) {
	calls := 0
	client := &http.Client{Transport: transport(func(r *http.Request) (*http.Response, error) {
		calls++
		return &http.Response{StatusCode: 400, Body: io.NopCloser(strings.NewReader(`{"error":{"message":"bad"}}`)), Header: make(http.Header)}, nil
	})}
	g, e := New("gemini:one,openai:two", "gemini-model", "openai-model", client)
	if e != nil {
		t.Fatal(e)
	}
	_, e = g.Generate(context.Background(), Request{Prompt: "hi"})
	if e == nil || calls != 1 {
		t.Fatalf("error=%v calls=%d", e, calls)
	}
}
func TestKeyConfiguration(t *testing.T) {
	if _, e := New("unknown", "x", "x", nil); e == nil {
		t.Fatal("invalid key accepted")
	}
	g, e := New("AIzaabc,sk-test", "", "model", nil)
	if e != nil || g.Available() != 1 {
		t.Fatalf("gateway=%+v error=%v", g, e)
	}
}

// 지시는 시스템 자리에, 사용자의 글은 사용자 자리에만 들어간다. 온도 0도 빠지지 않고 보낸다
func TestSystemTemperatureSchema(t *testing.T) {
	var sent []map[string]any
	client := &http.Client{Transport: transport(func(r *http.Request) (*http.Response, error) {
		body := map[string]any{}
		if err := json.NewDecoder(r.Body).Decode(&body); err != nil {
			t.Error(err)
		}
		sent = append(sent, body)
		reply := `{"candidates":[{"finishReason":"STOP","content":{"parts":[{"text":"{}"}]}}]}`
		if strings.Contains(r.URL.Host, "openai") {
			reply = `{"choices":[{"finish_reason":"stop","message":{"content":"{}"}}]}`
		}
		return &http.Response{StatusCode: 200, Body: io.NopCloser(strings.NewReader(reply)), Header: make(http.Header)}, nil
	})}
	zero := 0.0
	for _, keys := range []string{"gemini:one", "openai:one"} {
		g, err := New(keys, "gemini-model", "openai-model", client)
		if err != nil {
			t.Fatal(err)
		}
		for _, r := range []Request{{System: "지시", Prompt: "글", JSON: true, Temperature: &zero, Schema: map[string]any{"type": "OBJECT"}}, {Prompt: "글"}} {
			if _, err = g.Generate(context.Background(), r); err != nil {
				t.Fatal(err)
			}
		}
	}
	str := func(v any) string { b, _ := json.Marshal(v); return string(b) }
	if got := str(sent[0]); got != `{"contents":[{"parts":[{"text":"글"}]}],"generationConfig":{"responseMimeType":"application/json","responseSchema":{"type":"OBJECT"},"temperature":0},"systemInstruction":{"parts":[{"text":"지시"}]}}` {
		t.Error(got)
	}
	if got := str(sent[1]); got != `{"contents":[{"parts":[{"text":"글"}]}],"generationConfig":{}}` {
		t.Error(got)
	}
	if got := str(sent[2]["messages"]); got != `[{"content":"지시","role":"system"},{"content":[{"text":"글","type":"text"}],"role":"user"}]` || sent[2]["temperature"] != 0.0 {
		t.Error(got, sent[2]["temperature"])
	}
	if _, has := sent[3]["temperature"]; has || len(sent[3]["messages"].([]any)) != 1 {
		t.Error(str(sent[3]))
	}
}
