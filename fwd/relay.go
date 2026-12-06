package main

import (
	"bufio"
	"io"
	"net"
	"time"
)

// Relay passes one request line from in to the helper's socket and its one response line back
// to out. It is the forced command of the SSH key a cell's app server uses to reach this
// server's helper (`qpbx-fwd -relay`): the helper behind the socket validates the request as
// it does any other.
func Relay(in io.Reader, out io.Writer, socket string) error {
	line, err := readLine(bufio.NewReaderSize(in, 64<<10))
	if err != nil {
		return err
	}
	conn, err := net.DialTimeout("unix", socket, 5*time.Second)
	if err != nil {
		return err
	}
	defer conn.Close()
	_ = conn.SetDeadline(time.Now().Add(30 * time.Second))
	if _, err := conn.Write(append(line, '\n')); err != nil {
		return err
	}
	reply, err := readLine(bufio.NewReader(conn))
	if err != nil {
		return err
	}
	_, err = out.Write(append(reply, '\n'))
	return err
}
