// This file is compiled into the optional 2026.12.28 console build.
package psiphon

import (
	"fmt"
	"os"
	"regexp"
	"strings"
	"sync"
	"time"
)

var historyLock sync.Mutex
var historyCode = regexp.MustCompile("^[0-9A-HJKMNP-TV-Z]{6}$")
var historyRegion = regexp.MustCompile("^[A-Z]{2}$")
var historyProtocol = regexp.MustCompile("^[A-Za-z0-9_.+-]{1,64}$")

func recordAetherServer(code, region, protocol string) {
	if !historyCode.MatchString(code) || !historyProtocol.MatchString(protocol) {
		return
	}
	if !historyRegion.MatchString(region) {
		region = "--"
	}
	historyLock.Lock()
	defer historyLock.Unlock()
	writeHistory("/var/run/aether-psiphon", code, region, protocol)
}

func writeHistory(dir, code, region, protocol string) {
	path := dir + "/recent"
	// Store only per-installation codes. Aether consumes and filters stderr.
	old, _ := os.ReadFile(path)
	tmp, err := os.CreateTemp(dir, ".recent-")
	if err != nil {
		return
	}
	defer os.Remove(tmp.Name())
	lines := strings.Split(string(old), "\n")
	count := 0
	for _, line := range lines {
		if strings.HasPrefix(line, code+" ") {
			fields := strings.Fields(line)
			if len(fields) == 5 {
				fmt.Sscan(fields[4], &count)
			}
			break
		}
	}
	if _, err = fmt.Fprintf(tmp, "%s %s %s %d %d\n", code, region, protocol, time.Now().Unix(), count+1); err != nil {
		tmp.Close()
		return
	}
	n := 1
	for _, line := range lines {
		if n >= 100 {
			break
		}
		if line == "" || strings.HasPrefix(line, code+" ") {
			continue
		}
		if _, err = fmt.Fprintln(tmp, line); err != nil {
			tmp.Close()
			return
		}
		n++
	}
	if tmp.Close() == nil {
		_ = os.Rename(tmp.Name(), path)
	}
}

// Keep only the last denial time. Never store a destination or alert text.
func recordPolicyAlert() {
	const dir = "/var/run/aether-psiphon"
	tmp, err := os.CreateTemp(dir, ".policy-")
	if err != nil {
		return
	}
	defer os.Remove(tmp.Name())
	_, err = fmt.Fprintln(tmp, time.Now().Unix())
	if tmp.Close() == nil && err == nil {
		_ = os.Rename(tmp.Name(), dir+"/policy")
	}
}
