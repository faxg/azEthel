package cli

import (
	"context"
	"fmt"
	"os"
	"regexp"
	"strings"
	"time"
)

type source struct {
	name, url, ref, commit string
	files                  []string
	markers                map[string][]string
}

var sources = []source{
	{
		name: "ethelapp", url: "https://gitlab.com/ethz-ai-for-education/ethel/ethelapp.git",
		ref: "refs/tags/deploy-ethelapp-prod-20261122T204717Z", commit: "f9dd2ba7ba34bd91d0bdb48816a70a4c5b770aed",
		files:   []string{"backend/Dockerfile", "backend/alembic.ini", "scripts/make_ethelapp_admin.py", "package.json", "package-lock.json"},
		markers: map[string][]string{"backend/Dockerfile": {"FROM node:", "COPY backend", "VCS_REF", "EXPOSE 8000"}},
	},
	{
		name: "ethelflow", url: "https://gitlab.com/ethz-ai-for-education/ethel/ethelflow.git",
		ref: "refs/tags/deploy-ethelflow-prod-20261122T204637Z", commit: "ba14c73b38d3a4a7ced312b2894631cf7e8fd555",
		files: []string{"ethelflow.Dockerfile", "alembic.ini", "scripts/create_api_key.py", "DEPLOYMENT.md", "requirements_lock.txt", "ethelflow/assets/requirements-azure-blob.txt"},
		markers: map[string][]string{
			"ethelflow.Dockerfile": {"AS runtime", "SOURCE_REVISION", "ETHELFLOW_INSTALL_AZURE_BLOB"},
			"DEPLOYMENT.md": {
				"ETHELFLOW_RUNTIME_MODE=deployed", "python -m ethelflow",
				"ethelflow.agents.embedding", "ethelflow.agents.search_vectors",
				"ethelflow.agents.retrieve_chunks", "ethelflow.agents.complete_template",
				"ethelflow.agents.reasoning", "ethelflow.agents.file_to_text",
				"ethelflow.agents.provider_files", "ethelflow.derivation_worker",
				"ethelflow.agents.store_text", "ethelflow.agents.chunk_text",
				"ethelflow.agents.store_chunks", "ethelflow.agents.store_vectors",
				"--check-ready", "create_api_key.py",
			},
		},
	},
}

var shaPattern = regexp.MustCompile(`^[0-9a-fA-F]{40}$`)

func selectRef(ctx context.Context, runner commandRunner, src source, ref string) (string, error) {
	if shaPattern.MatchString(ref) {
		return strings.ToLower(ref), nil
	}
	if ref == "" || strings.HasPrefix(ref, "-") || (strings.HasPrefix(ref, "refs/") &&
		!strings.HasPrefix(ref, "refs/heads/") && !strings.HasPrefix(ref, "refs/tags/")) {
		return "", fmt.Errorf("use a branch, tag or full commit SHA")
	}
	candidates := []string{ref}
	if !strings.HasPrefix(ref, "refs/") {
		candidates = []string{"refs/heads/" + ref, "refs/tags/" + ref}
	}
	for _, candidate := range candidates {
		if _, err := runner.Run(ctx, time.Minute, "", "git", "check-ref-format", candidate); err != nil {
			return "", fmt.Errorf("could not validate ref %q: %w", ref, err)
		}
	}
	args := append([]string{"git", "ls-remote", "--refs", "--", src.url}, candidates...)
	output, err := runner.Run(ctx, time.Minute, "", args...)
	if err != nil {
		return "", fmt.Errorf("could not list refs; check GitLab connectivity and access: %w", err)
	}
	matches := map[string]bool{}
	for _, line := range strings.Split(output, "\n") {
		_, name, ok := strings.Cut(line, "\t")
		for _, candidate := range candidates {
			if ok && name == candidate {
				matches[name] = true
			}
		}
	}
	if len(matches) == 0 {
		return "", fmt.Errorf("ref %q was not found", ref)
	}
	if len(matches) != 1 {
		return "", fmt.Errorf("ref %q is ambiguous; use refs/heads/ or refs/tags/", ref)
	}
	for name := range matches {
		return name, nil
	}
	panic("unreachable")
}

func resolveSource(ctx context.Context, runner commandRunner, src source, requested *string) (commit string, err error) {
	ref := src.ref
	if requested != nil {
		ref = *requested
	}
	ref, err = selectRef(ctx, runner, src, ref)
	if err != nil {
		return "", err
	}
	dir, err := os.MkdirTemp("", "azethel-source-")
	if err != nil {
		return "", fmt.Errorf("create temporary source repository: %w", err)
	}
	defer func() {
		if cleanupErr := os.RemoveAll(dir); cleanupErr != nil && err == nil {
			err = fmt.Errorf("clean temporary source repository: %w", cleanupErr)
		}
	}()
	run := func(args ...string) (string, error) {
		return runner.Run(ctx, time.Minute, dir, append([]string{"git"}, args...)...)
	}
	if _, err = run("init", "--quiet"); err != nil {
		return "", err
	}
	if _, err = run("fetch", "--quiet", "--depth=1", "--no-tags", "--", src.url, ref); err != nil {
		return "", fmt.Errorf("could not fetch %q as a commit; check ref and repository access: %w", ref, err)
	}
	commit, err = run("rev-parse", "--verify", "FETCH_HEAD^{commit}")
	if err != nil {
		return "", err
	}
	expected := ""
	if requested == nil {
		expected = src.commit
	} else if shaPattern.MatchString(ref) {
		expected = ref
	}
	if expected != "" && commit != expected {
		return "", fmt.Errorf("resolved %q to %s, not expected %s", ref, commit, expected)
	}
	for _, file := range src.files {
		kind, err := run("ls-tree", "--format=%(objecttype)", commit, "--", file)
		if err != nil {
			return "", err
		}
		if kind != "blob" {
			return "", fmt.Errorf("commit %s lacks required file %s", commit, file)
		}
	}
	for file, markers := range src.markers {
		content, err := run("show", commit+":"+file)
		if err != nil {
			return "", err
		}
		for _, marker := range markers {
			if !strings.Contains(content, marker) {
				return "", fmt.Errorf("commit %s lacks build contract %q in %s", commit, marker, file)
			}
		}
	}
	return commit, nil
}

func sourceChecks(ctx context.Context, runner commandRunner, selected []source, appRef, flowRef *string) []Check {
	result := make([]Check, 0, len(selected))
	refs := []*string{appRef, flowRef}
	for i, src := range selected {
		if ctx.Err() != nil {
			break
		}
		commit, err := resolveSource(ctx, runner, src, refs[i])
		if err != nil {
			result = append(result, Check{src.name, Fail, err.Error()})
		} else {
			result = append(result, Check{src.name, Pass, commit})
		}
	}
	return result
}
