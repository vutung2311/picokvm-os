package main

import (
	"encoding/json"
	"runtime"
	"sync/atomic"
	"testing"
)

func TestVpnUpdateDisplayStateJSONTags(t *testing.T) {
	data, err := json.Marshal(VpnUpdateDisplayState{
		TailScaleState: "logined",
		ZeroTierState:  "connected",
	})
	if err != nil {
		t.Fatalf("marshal failed: %v", err)
	}
	var decoded map[string]string
	if err := json.Unmarshal(data, &decoded); err != nil {
		t.Fatalf("unmarshal failed: %v", err)
	}
	if decoded["tailscale_state"] != "logined" {
		t.Fatalf("expected tailscale_state='logined', got %q", decoded["tailscale_state"])
	}
	if decoded["zerotier_state"] != "connected" {
		t.Fatalf("expected zerotier_state='connected', got %q", decoded["zerotier_state"])
	}
}

func TestZeroTierNetworkIDValidation(t *testing.T) {
	valid := []string{"8056c2e21c000001", "ABCDEF0123456789"}
	for _, id := range valid {
		if err := validateZeroTierNetworkID(id); err != nil {
			t.Errorf("expected %q to be valid, got %v", id, err)
		}
	}

	invalid := []string{"", "-D/tmp/evil", "--help", "8056c2e21c00000", "8056c2e21c000001a", "8056c2e21c00000g"}
	for _, id := range invalid {
		if err := validateZeroTierNetworkID(id); err == nil {
			t.Errorf("expected %q to be rejected", id)
		}
	}
}

func TestHandleActionRejectsInvalidZeroTierID(t *testing.T) {
	resp := handleAction(CtrlAction{
		Action: "login_zerotier",
		Seq:    7,
		Params: map[string]interface{}{"network_id": "-D/tmp/pwn"},
	})
	if resp.Seq != 7 || resp.Error == "" {
		t.Fatalf("expected validation error for flag-like network_id, got %+v", resp)
	}

	respLogout := handleAction(CtrlAction{
		Action: "logout_zerotier",
		Seq:    8,
		Params: map[string]interface{}{"network_id": "--invalid"},
	})
	if respLogout.Seq != 8 || respLogout.Error == "" {
		t.Fatalf("expected validation error on logout_zerotier for flag-like network_id, got %+v", respLogout)
	}
}

func TestWorkerPoolSubmitAndClose(t *testing.T) {
	pool := newWorkerPool(2, 4)
	var count atomic.Int64
	for i := 0; i < 4; i++ {
		if !pool.Submit(func() { count.Add(1) }) {
			t.Fatalf("expected submit %d to succeed", i)
		}
	}
	pool.Close()
	if count.Load() != 4 {
		t.Fatalf("expected all 4 tasks to complete before Close returns, got %d", count.Load())
	}
	if pool.Submit(func() {}) {
		t.Fatal("expected Submit after Close to return false")
	}
}

func TestWorkerPoolQueueFullReturnsFalse(t *testing.T) {
	pool := newWorkerPool(1, 1)
	defer pool.Close()

	block := make(chan struct{})
	started := make(chan struct{})
	if !pool.Submit(func() {
		close(started)
		<-block
	}) {
		t.Fatal("expected first submit to succeed")
	}
	<-started

	// Fill the 1-slot queue
	if !pool.Submit(func() {}) {
		t.Fatal("expected queued submit to succeed")
	}
	// Third submit must fail immediately without blocking
	if pool.Submit(func() {}) {
		t.Fatal("expected Submit on full queue to return false")
	}
	close(block)
}

func BenchmarkWorkerPoolSubmit(b *testing.B) {
	pool := newWorkerPool(2, 65536)
	defer pool.Close()

	var count int64
	task := func() {
		atomic.AddInt64(&count, 1)
	}

	b.ReportAllocs()
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		for !pool.Submit(task) {
			runtime.Gosched()
		}
	}
}
