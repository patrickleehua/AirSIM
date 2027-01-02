package main

import (
	"bytes"
	"encoding/hex"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
)

// The router's own SMS codec, on this computer or in its OpenWrt image.
func protocolCodec() string {
	return filepath.Join(os.Getenv("PROTOCOL_DIR"), "fixtures/sms-pdu.awk")
}

func protocolAWK(t *testing.T, input string, env []string, args ...string) string {
	t.Helper()
	cmd := exec.Command("awk", append(args, "-f", protocolCodec())...)
	cmd.Env = append(append(os.Environ(), "LC_ALL=C"), env...)
	cmd.Stdin = strings.NewReader(input)
	out, err := cmd.Output()
	if err != nil {
		t.Fatal(args, err)
	}
	return strings.TrimSuffix(string(out), "\n")
}

// The same message as the recipient's network delivers it. The router's codec
// decodes received messages only.
func protocolDeliver(t *testing.T, request string) string {
	t.Helper()
	head, body, ok := strings.Cut(strings.TrimPrefix(request, "AT+CMGS="), "\r")
	pdu, err := hex.DecodeString(strings.TrimSuffix(body, "\x1a"))
	length, _ := strconv.Atoi(head)
	if !ok || err != nil || !strings.HasSuffix(body, "\x1a") || length != len(pdu)-1 || len(pdu) > 160 || pdu[0] != 0 || pdu[1] != 0x51 {
		t.Fatalf("request %q: %v", request, err)
	}
	address := 2 + (int(pdu[3])+1)/2 // length, type and digits
	rest := pdu[3+address:]
	stamp := []byte{0x72, 0x10, 0x20, 0x21, 0x43, 0x65, 0x00}
	return strings.ToUpper(hex.EncodeToString(bytes.Join([][]byte{{0, 0x40}, pdu[3 : 3+address], rest[:2], stamp, rest[3:]}, nil)))
}

func TestProtocolLongSMSReadByTheRouterCodec(t *testing.T) {
	gsm := strings.ReplaceAll(mu300GSMAlphabet, "\x1b", "") + "^{}\\[~]|€"
	for name, text := range map[string]string{
		"whole GSM table":   strings.Repeat(strings.ReplaceAll(gsm, "\r", ""), 3),
		"escape at the cut": strings.Repeat("x", 152) + "€" + strings.Repeat("{", 90),
		"ten GSM parts":     strings.Repeat("0123456789", 153),
		"Chinese":           strings.Repeat("长短信，分段发送。", 30),
		"emoji at the cut":  strings.Repeat("短", 66) + "😀" + strings.Repeat("👍🏽", 50),
		"ten UCS-2 parts":   strings.Repeat("0短", 335),
	} {
		parts, isGSM := mu300SplitSMS(text)
		var lines []string
		for i, part := range parts {
			request := mu300SMSPartCommand([]string{"+8613800138000", "10086"}[len(text)%2], isGSM, part, 255, len(parts), i+1)
			lines = append([]string{fmt.Sprintf("%d\t%s", i, protocolDeliver(t, request))}, lines...) // last part first
		}
		decoded := protocolAWK(t, strings.Join(lines, "\n")+"\n", nil, "-v", "mode=decode", "-F\t")
		grouped := strings.Split(protocolAWK(t, decoded+"\n", nil, "-v", "mode=group"), "\n")
		got, keys := make([]string, len(parts)), map[string]bool{}
		for _, line := range grouped {
			f := strings.Split(line, "\t")
			number, _ := strconv.Atoi(f[5])
			if len(f) != 8 || f[1] != []string{"+8613800138000", "10086"}[len(text)%2] || f[3] != "255" || f[4] != strconv.Itoa(len(parts)) || number < 1 || number > len(parts) {
				t.Fatalf("%s: record %q", name, line)
			}
			got[number-1], keys[f[7]] = f[6], true
		}
		if want := strings.ReplaceAll(text, "\n", " "); strings.Join(got, "") != want || len(keys) != 1 || len(grouped) != len(parts) {
			t.Errorf("%s: %d parts, %d messages, text %q", name, len(grouped), len(keys), strings.Join(got, ""))
		}
	}
}

// The Agent decides the length, the router's tool decides the coding: both must
// count the same, or a short SMS is refused after the Agent promised it.
func TestProtocolShortSMSLengthMatchesTheRouterCodec(t *testing.T) {
	texts := []string{"a\tb", "中", "😀", strings.Repeat("x", 160), strings.Repeat("€", 80), strings.Repeat("短", 70), strings.Repeat("😀", 35), mu300GSMAlphabet[:40]}
	for r := rune(32); r < 0x180; r++ { // all of GSM but the Greek letters, and as many that are not
		if r < 127 || r > 159 {
			texts = append(texts, string(r))
		}
	}
	for _, r := range "ΔΦΓΛΩΠΨΣΘΞ€\n" {
		texts = append(texts, string(r))
	}
	for _, text := range texts {
		parts, gsm := mu300SplitSMS(text)
		out := protocolAWK(t, "", []string{"MU300_PDU_NUMBER=10086", "MU300_PDU_TEXT=" + text}, "-v", "mode=encode")
		_, pdu, _ := strings.Cut(out, " ") // 00 11 00 05 81 0180F6 00 DCS AA UDL
		coding, units := "08", 2*len(parts[0])
		if gsm {
			coding, units = "00", len(parts[0])
		}
		if want := fmt.Sprintf("%sAA%02X", coding, units); len(parts) != 1 || len(pdu) < 24 || pdu[18:24] != want {
			t.Errorf("%q: router %s, Agent %s in %d parts", text, out, want, len(parts))
		}
	}
}

func TestProtocolEmojiSupportIsSeenInTheRouterCodec(t *testing.T) {
	if !mu300SMSCodecHasEmoji(protocolCodec()) {
		t.Error("the current router codec was not recognised")
	}
	if old := os.Getenv("PROTOCOL_OLD_CODEC"); old != "" && mu300SMSCodecHasEmoji(old) {
		t.Error("the router codec without emoji was accepted")
	}
}
