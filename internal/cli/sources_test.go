package cli

import (
	"encoding/json"
	"net/url"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func sourceFixture(t *testing.T) (source, func(...string) string) {
	t.Helper()
	if _, err := exec.LookPath("git"); err != nil {
		t.Skip("Git required")
	}
	root := t.TempDir()
	git := func(args ...string) string {
		t.Helper()
		output, err := (systemRunner{}).Run(t.Context(), time.Minute, root, append([]string{"git"}, args...)...)
		if err != nil {
			t.Fatal(err)
		}
		return output
	}
	git("init", "--quiet", "--initial-branch=main")
	writeFixture(t, root, "Dockerfile", "FROM scratch\n")
	git("add", "Dockerfile")
	git("-c", "user.name=Test", "-c", "user.email=test@example.com", "commit", "--quiet", "-m", "Build contract")
	commit := git("rev-parse", "HEAD")
	git("-c", "user.name=Test", "-c", "user.email=test@example.com", "tag", "-am", "release", "release")
	path := filepath.ToSlash(root)
	if !strings.HasPrefix(path, "/") {
		path = "/" + path
	}
	u := url.URL{Scheme: "file", Path: path}
	return source{name: "fixture", url: u.String(), ref: "refs/tags/release", commit: commit, files: []string{"Dockerfile"}, markers: map[string][]string{"Dockerfile": {"FROM scratch"}}}, git
}

func TestSourceResolutionPinsTagsSHAsAndBuildContracts(t *testing.T) {
	src, git := sourceFixture(t)
	runner := systemRunner{}
	upper := strings.ToUpper(src.commit)
	for _, ref := range []*string{nil, &upper} {
		commit, err := resolveSource(t.Context(), runner, src, ref)
		if err != nil || commit != src.commit {
			t.Fatalf("cannot resolve pin: %s %v", commit, err)
		}
	}
	git("branch", "release")
	ref := "release"
	if _, err := resolveSource(t.Context(), runner, src, &ref); err == nil || !strings.Contains(err.Error(), "ambiguous") {
		t.Fatalf("ambiguous ref accepted: %v", err)
	}
	ref = "refs/heads/release"
	if _, err := resolveSource(t.Context(), runner, src, &ref); err != nil {
		t.Fatal(err)
	}
	for _, tc := range []struct {
		name   string
		change func(*source)
		want   string
	}{
		{"moved pin", func(s *source) { s.commit = strings.Repeat("0", 40) }, "not expected"},
		{"missing file", func(s *source) { s.files = []string{"absent"} }, "lacks required file"},
		{"missing marker", func(s *source) { s.markers = map[string][]string{"Dockerfile": {"NOT PRESENT"}} }, "lacks build contract"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			changed := src
			tc.change(&changed)
			_, err := resolveSource(t.Context(), runner, changed, nil)
			if err == nil || !strings.Contains(err.Error(), tc.want) {
				t.Fatalf("expected %s: %v", tc.want, err)
			}
		})
	}
}

func TestSourceFailuresDoNotHideOtherSource(t *testing.T) {
	src, _ := sourceFixture(t)
	app, out, _ := testApp(t)
	app.runner = systemRunner{}
	bad := src
	bad.name, bad.files = "ethelapp", []string{"absent"}
	src.name = "ethelflow"
	app.sources = []source{bad, src}
	if code := app.Execute(t.Context(), Request{Command: "refs"}); code != 0 {
		t.Fatalf("code %d: %s", code, out)
	}
	var r report
	if err := json.Unmarshal(out.Bytes(), &r); err != nil || r.Ready ||
		findCheck(t, r.Checks, "ethelapp").Status != Fail || findCheck(t, r.Checks, "ethelflow").Status != Pass {
		t.Fatalf("lost source failure: %v %+v", err, r)
	}
	for _, expected := range []string{src.commit, "rerun this command"} {
		if !strings.Contains(out.String(), expected) {
			t.Errorf("missing %q: %s", expected, out)
		}
	}
	for _, ref := range []string{"--upload-pack=bad", "refs/remotes/main", "", "bad ref"} {
		if _, err := selectRef(t.Context(), systemRunner{}, src, ref); err == nil {
			t.Errorf("invalid ref accepted: %q", ref)
		}
	}
}
