package psiphon

import (
	"fmt"
	"os"
	"strings"
	"testing"
)

func TestRecent(t *testing.T) {
	d := t.TempDir()
	for i := 0; i < 105; i++ {
		writeHistory(d, fmt.Sprintf("%06d", i), "DE", "SSH")
	}
	writeHistory(d, "000010", "NL", "OSSH")
	b, err := os.ReadFile(d + "/recent")
	lines := strings.Split(strings.TrimSpace(string(b)), "\n")
	if err != nil || len(lines) != 100 || !strings.HasPrefix(lines[0], "000010 NL OSSH ") ||
		!strings.HasSuffix(lines[0], " 2") || strings.Count(string(b), "000010 ") != 1 || strings.Contains(string(b), "000004 ") {
		t.Fatal("invalid history")
	}
}
