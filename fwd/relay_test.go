package main

import (
	"bytes"
	"net"
	"path/filepath"
	"strings"
	"testing"
)

func TestRelayPassesOneLineEachWay(t *testing.T) {
	sock := filepath.Join(t.TempDir(), "fwd.sock")
	ln, err := net.Listen("unix", sock)
	if err != nil {
		t.Fatal(err)
	}
	defer ln.Close()
	srv := &Server{Runner: &fakeRunner{}, Table: "inet qpbx", Sets: testSets, StatePath: filepath.Join(t.TempDir(), "s.json")}
	go func() {
		conn, err := ln.Accept()
		if err == nil {
			srv.serve(conn)
		}
	}()

	var out bytes.Buffer
	in := strings.NewReader(`{"op":"add","set":"nope_v4","address":"203.0.113.7"}` + "\n")
	if err := Relay(in, &out, sock); err != nil {
		t.Fatal(err)
	}
	// The helper behind the socket judged it: an unknown set is refused there.
	if !strings.Contains(out.String(), `"ok":false`) || strings.Count(out.String(), "\n") != 1 {
		t.Fatalf("reply %q", out.String())
	}
}

func TestRelayWithoutHelper(t *testing.T) {
	err := Relay(strings.NewReader("{}\n"), &bytes.Buffer{}, filepath.Join(t.TempDir(), "none.sock"))
	if err == nil {
		t.Fatal("no socket: want an error")
	}
}
